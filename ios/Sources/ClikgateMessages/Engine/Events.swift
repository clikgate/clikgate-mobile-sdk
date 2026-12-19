import Foundation

/// Views, taps, dismissals, slide views and skipped renders, on their way to Clikgate.
///
/// - **Offline first.** Every event is kept in a small file (per key mode) and sent in batches of up to 100 when
///   the phone is online; it stays until the server took it. Events older than 7 days are dropped unsent.
/// - **Sent once.** Each event has an id made on the phone; the server stores each id once, so a batch sent again
///   after a lost answer counts nothing twice.
/// - **Nothing personal.** Message, slide, button and link ids, the action type, the reason, the language code,
///   times and visibility. Never text, values, screen content, or device or person ids (the core's request
///   context adds the installation id as it does for every SDK call).
final class MsgEventQueue: MsgSkipReporting, @unchecked Sendable {
    static let maxAgeSeconds = 7 * 86_400.0
    static let batchSize = 100
    static let maxKept = 2_000

    private let server: MsgServer
    private let queue: MsgWorkQueue
    private let gate: MsgGate
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var pending: [[String: Any]] = []
    private var file: URL?
    private var sending = false
    private var saveScheduled = false
    private var flushScheduled = false
    private var failures = 0
    /// Waits before a flush after an event (tests set 0).
    var flushDelay = 2.0

    init(server: MsgServer, queue: MsgWorkQueue, gate: MsgGate, now: @escaping @Sendable () -> Date = { Date() }) {
        self.server = server
        self.queue = queue
        self.gate = gate
        self.now = now
    }

    /// Where events are kept for this key mode; what the file holds is added to what is waiting. Work queue.
    func use(file url: URL) {
        let saved = MsgFile.read(url) as? [Any] ?? []
        lock.lock()
        let known = Self.ids(pending)
        var merged: [[String: Any]] = []
        for item in saved {
            if let event = item as? [String: Any], !known.has(event.at("event_id") as? String ?? "") { merged.append(event) }
        }
        for event in pending { merged.append(event) }
        pending = merged
        file = url
        lock.unlock()
        dropOld()
        scheduleSave()
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return pending.count
    }

    var waiting: [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return pending
    }

    // MARK: Adding

    /// Adds one event. `fields` are the event's own fields (`slide_id`, `button_id`, `reason`…).
    func add(_ type: String, message: MsgRef, fields: [String: Any] = [:]) {
        guard MsgPattern.isId(message.id, prefix: "iam_") else { return }
        var event: [String: Any] = [
            "event_id": UUID().uuidString.lowercased(), "type": type, "message_id": message.id,
            "occurred_at": Self.timestamp(now()), "preview": message.isPreview,
        ]
        if let version = message.version, version >= 1 { event["version"] = version }
        if let variant = message.variant { event["variant"] = variant }
        if let place = message.placeKey { event["place_key"] = place }
        // Which grant of a flow the message came with (not on a slide's or a story's own events)
        if let grant = message.grant, !type.hasPrefix("inapp_s") { event["grant_id"] = grant }
        for (key, value) in fields { event[key] = value }
        lock.lock()
        pending.append(event)
        if pending.count > Self.maxKept { pending.removeFirst(pending.count - Self.maxKept) }
        lock.unlock()
        MsgDebugLog.note(message.id, "event \(type)")
        scheduleSave()
        scheduleFlush(after: flushDelay)
    }

    /// The guard's "message not shown" reports become `inapp_render_skipped` events (the guard sends at most one
    /// per message, version and reason in a session).
    func messageSkipped(_ reason: MsgSkipReason, message: MsgRef?, site: MsgSite) {
        guard let message = message, reason != .faultInjected else { return }
        MsgDebugLog.note(message.id, "not shown: \(reason.code) at \(site.rawValue)")
        var fields: [String: Any] = ["reason": reason.code]
        if let detail = message.detail { fields["detail"] = detail }
        add("inapp_render_skipped", message: message, fields: fields)
    }

    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    // MARK: Sending

    private func scheduleFlush(after seconds: Double) {
        lock.lock()
        let first = !flushScheduled
        flushScheduled = true
        lock.unlock()
        guard first else { return }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0, seconds)) { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            self.flushScheduled = false
            self.lock.unlock()
            self.queue.async { self.flush() }
        }
    }

    /// Sends what is waiting, a batch at a time. Does nothing while the module may not use the network.
    func flush() {
        dropOld()
        guard gate.mayUseNetwork else { return }
        lock.lock()
        guard !sending, !pending.isEmpty else { lock.unlock(); return }
        sending = true
        var batch: [[String: Any]] = []
        for event in pending where batch.count < Self.batchSize { batch.append(event) }
        lock.unlock()
        let ids = Self.ids(batch)
        server.post("v1/sdk/inapp/events", json: ["events": batch]) { [weak self] response in
            guard let self = self else { return }
            self.queue.async { self.sent(ids, response) }
        }
    }

    private func sent(_ ids: [String], _ response: MsgHTTPResponse?) {
        let status = response?.status ?? 0
        // Taken (2xx), or refused for good (4xx other than "too many" and "timeout"): either way, never again
        let done = (200..<300).contains(status) || ((400..<500).contains(status) && status != 408 && status != 429)
        if status == 401 || status == 403, let code = response?.errorCode { server.report(serverError: code) }
        lock.lock()
        sending = false
        if done {
            pending = Self.keeping(pending) { !ids.has($0.at("event_id") as? String ?? "") }
            failures = 0
        } else {
            failures += 1
        }
        let more = !pending.isEmpty
        let wait = done ? 0.2 : min(300, 5 * pow(2, Double(min(failures, 6))))
        lock.unlock()
        scheduleSave()
        if more { scheduleFlush(after: wait) }
    }

    private func dropOld() {
        let oldest = now().addingTimeInterval(-Self.maxAgeSeconds)
        lock.lock()
        pending = Self.keeping(pending) { event in
            guard let text = event.at("occurred_at") as? String, let date = MsgJSON.date(text) else { return false }
            return date >= oldest
        }
        lock.unlock()
    }

    /// The events' ids.
    private static func ids(_ events: [[String: Any]]) -> [String] {
        var out: [String] = []
        for event in events {
            if let id = event.at("event_id") as? String { out.append(id) }
        }
        return out
    }

    /// The events `keep` says yes to, in order.
    @inline(never)
    private static func keeping(_ events: [[String: Any]], _ keep: ([String: Any]) -> Bool) -> [[String: Any]] {
        var out: [[String: Any]] = []
        for event in events where keep(event) { out.append(event) }
        return out
    }

    // MARK: Keeping

    private func scheduleSave() {
        lock.lock()
        let first = !saveScheduled
        saveScheduled = true
        lock.unlock()
        guard first else { return }
        queue.async { [weak self] in self?.save() }
    }

    /// Writes what is waiting to the file. Work queue.
    func save() {
        lock.lock()
        saveScheduled = false
        let list = pending, target = file
        lock.unlock()
        MsgFile.write(list, to: target)
    }
}
