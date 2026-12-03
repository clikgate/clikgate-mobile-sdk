import Foundation

/// Asks Clikgate whether anything changed for this app's messages (`GET v1/sdk/inapp/version`, a few hundred bytes),
/// and has the manifest asked for only when it did. It is the module's server: every request of the module passes
/// through it, so it knows when Clikgate last answered, and it counts its own calls where they are made.
///
/// - **How often:** every `interval` seconds (the app's setting, 60 to 900, default 180), or Clikgate's own minimum
///   when that is longer, and at least every 600 seconds in Low Data Mode. A turn is skipped when any request
///   succeeded within that time, but never twice in a row.
/// - **Foreground only:** ``background()`` cancels the timer, a random wait and the preview wait.
/// - **At most** 60 version calls and 240 preview waits in any hour, however they are asked for.
/// - **A failure** waits 60, 120, 240, 480, then 900 seconds; nothing shows, and the stored manifest stays.
/// - **A changed version** has the manifest asked for after a random wait of up to 30 seconds.
/// - **A paired phone** waits for its previews (`POST v1/sdk/inapp/preview/wait`) while in the foreground: in a loop
///   while the dashboard has a preview session open, else once per the time the answer names.
/// - **Guarded:** each turn of the timer and the reading of each answer run inside the Engage guard, off the main
///   thread; when one fails, the next turn is still set.
///
/// Times are counted on a clock that only moves forward; Clikgate's own time is kept from its last answer.
final class MsgVersionCheck: MsgServer, @unchecked Sendable {
    static let path = "v1/sdk/inapp/version", waitPath = "v1/sdk/inapp/preview/wait"
    /// The guarded step of the timer and of reading an answer. (Not in `MsgSite.extra`: the fault walk draws
    /// messages and never runs the timer; `VersionCheckTests` injects its faults.)
    static let site = MsgSite("version.check")
    private let inner: MsgServer
    private let gate: MsgGate
    private let guardian: MsgGuard
    private let lock = NSLock()
    /// Tests: the clock, the waits (run by hand), the random wait in seconds.
    var clock: MsgClock = MsgSystemClock()
    var later: (@Sendable (Double, @escaping @Sendable () -> Void) -> Void)?
    var jitter: Double?
    /// Asks for the manifest (any thread).
    var onChange: (@Sendable () -> Void)?
    private var interval = 180.0, remote = 0.0, lowData = false, front = false, skipped = false
    private var version: String?, previewId: String?
    /// Seconds on the clock: when any request last succeeded, and the version check; Clikgate's time less the clock.
    private var answered = -1e9, checked = -1e9, offset = 0.0
    private var calls: [Double] = [], waits: [Double] = []
    private var failures = 0, waitFailures = 0, turn = 0

    init(_ inner: MsgServer, gate: MsgGate, guardian: MsgGuard) {
        self.inner = inner
        self.gate = gate
        self.guardian = guardian
    }

    private var time: Double { Double(clock.nowNanos()) / 1e9 }

    // MARK: Settings

    /// The app's interval in seconds: 60 to 900, with one debug log line for a value outside.
    func setInterval(_ seconds: Double) {
        let used = seconds.isNaN ? 180 : min(900, max(60, seconds))
        if used != seconds { MsgDebugLog.note(nil, "checkInterval clamped to \(Int(used)) s") }
        lock.lock(); interval = used; lock.unlock()
    }

    func setLowData(_ on: Bool) { lock.lock(); lowData = on; lock.unlock() }

    /// The seconds between checks now.
    var effective: Double {
        lock.lock(); defer { lock.unlock() }
        return effectiveLocked
    }

    private var effectiveLocked: Double { max(max(interval, remote), lowData ? 600 : 0) }

    /// Clikgate's time: from its last answer, moved on by the clock (the phone's own date until Clikgate answered).
    var now: Date {
        lock.lock(); defer { lock.unlock() }
        return offset == 0 ? Date() : Date(timeIntervalSince1970: offset + time)
    }

    // MARK: The app's moments

    /// The app is in front: a check now (`cold`: the app opened; else unless one succeeded within the interval),
    /// then the timer, and a paired phone's preview wait.
    func foreground(cold: Bool) { start(cold ? 2 : 1) }

    /// The network came back: one check, in the foreground.
    func reconnected() { startIfFront(3) }

    /// The phone's preview ID while it is paired (nil: not paired): its preview wait starts or stops.
    func pair(_ id: String?) {
        lock.lock(); previewId = id; lock.unlock()
        startIfFront(0)
    }

    /// The app left the front: nothing more is asked until it is back.
    func background() { lock.lock(); front = false; turn += 1; lock.unlock() }

    private func startIfFront(_ how: Int) {
        lock.lock(); let on = front; lock.unlock()
        if on { start(how) }
    }

    /// `how`: 0 the timer and the preview wait again, 1 back in front, 2 the app opened, 3 a reconnect.
    private func start(_ how: Int) {
        lock.lock()
        front = true
        turn += 1
        let mine = turn, wait = effectiveLocked, since = time - checked
        lock.unlock()
        if how > 1 || how == 1 && since >= wait { check(mine, fetchFirst: how != 2) } else { schedule(mine, max(0, wait - since)) }
        waitForPreviews(mine)
    }

    // MARK: Checking

    private func current(_ mine: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return front && turn == mine
    }

    private func after(_ seconds: Double, _ run: @escaping @Sendable () -> Void) {
        if let later = later { return later(seconds, run) }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: run)
    }

    private func schedule(_ mine: Int, _ seconds: Double) { after(seconds) { [weak self] in self?.tick(mine) } }

    /// The timer's turn: skipped when Clikgate answered anything within the interval, but never twice in a row.
    private func tick(_ mine: Int) {
        guard current(mine) else { return }
        guarded(mine) { [self] in
            lock.lock()
            let since = time - answered, wait = effectiveLocked, skip = since + 0.5 < wait && !skipped
            skipped = skip
            lock.unlock()
            if skip { return schedule(mine, wait - since) }
            check(mine, fetchFirst: true)
        }
    }

    /// Runs a step inside the Engage guard. When it fails (reported and counted there), the next turn is still
    /// set, an interval from now: a fault never stops the checks, nor runs them in a loop.
    private func guarded(_ mine: Int, _ body: () throws -> Void) {
        let ran: Bool? = guardian.run(Self.site) { try body(); return true }
        if ran == nil, current(mine) { schedule(mine, effective) }
    }

    private func check(_ mine: Int, fetchFirst: Bool) {
        lock.lock()
        var headers = ["X-Clikgate-Check-Interval": String(Int(interval))]
        let known = version
        lock.unlock()
        if let known = known { headers["If-None-Match"] = "\"" + known + "\"" }
        get(Self.path, headers: headers) { [weak self] response in
            guard let self = self, self.current(mine) else { return }
            self.guarded(mine) { self.read(response, mine, known: known, fetchFirst: fetchFirst) }
        }
    }

    private func read(_ response: MsgHTTPResponse?, _ mine: Int, known: String?, fetchFirst: Bool) {
        let status = response?.status ?? 0
        let object = status == 200 ? MsgFile.object(response?.body) : nil
        let ok = object != nil || status == 304
        lock.lock()
        failures = ok ? 0 : failures + 1
        if ok { checked = time }
        if let object = object {
            remote = MsgJSON.number(object.at("min_interval_seconds")) ?? 0
            if let text = object.at("server_time") as? String, let date = MsgJSON.date(text) { offset = date.timeIntervalSince1970 - checked }
            if let named = object.at("version") as? String, named.utf8.count <= 32 { version = named }
        }
        let changed = ok && version != known && (known != nil || fetchFirst)
        let wait = ok ? effectiveLocked : Self.backoff(failures)
        lock.unlock()
        schedule(mine, wait)
        // Not every phone at the same moment: a random wait first, given up when the app leaves the front
        guard changed else { return }
        after(jitter ?? Double(arc4random_uniform(31))) { [weak self] in
            if self?.current(mine) == true { self?.onChange?() }
        }
    }

    /// The wait after `failures` failures in a row: 60, 120, 240, 480, then 900 seconds.
    static func backoff(_ failures: Int) -> Double { [60.0, 120, 240, 480, 900][min(max(failures, 1), 5) - 1] }

    // MARK: Previews

    /// A paired phone in the foreground asks whether the dashboard has a preview for it.
    private func waitForPreviews(_ mine: Int) {
        lock.lock(); let id = previewId; lock.unlock()
        guard let id = id, current(mine) else { return }
        post(Self.waitPath, json: ["preview_id": id]) { [weak self] response in
            guard let self = self, self.current(mine) else { return }
            let ran: Bool? = self.guardian.run(Self.site) { self.waited(response, mine); return true }
            // (A failed step waits as after a failed answer)
            if ran == nil { self.waited(nil, mine) }
        }
    }

    private func waited(_ response: MsgHTTPResponse?, _ mine: Int) {
        let object = response?.isSuccess == true ? MsgFile.object(response?.body) : nil
        lock.lock()
        waitFailures = object == nil ? waitFailures + 1 : 0
        var wait = Self.backoff(waitFailures)
        if object?.at("session_open") as? Bool == true {
            wait = 0
        } else if let object = object {
            wait = min(900, max(15, MsgJSON.number(object.at("retry_after_seconds")) ?? effectiveLocked))
        }
        lock.unlock()
        // A preview, Show now or a limits reset is waiting: the manifest at once
        if object?.at("pending") as? Bool == true { onChange?() }
        if wait == 0 { return waitForPreviews(mine) }
        after(wait) { [weak self] in self?.waitForPreviews(mine) }
    }

    // MARK: The module's server

    /// Every request of the module. A version call or preview wait past its hourly cap, or while the module may not
    /// use the network, isn't made (nil, as offline). A success of any is noted.
    func send(_ path: String, method: String, query: [String: String], headers: [String: String], body: Data?,
              completion: @escaping @Sendable (MsgHTTPResponse?) -> Void) {
        if path == Self.path || path == Self.waitPath, !allowed(path == Self.path) { return completion(nil) }
        inner.send(path, method: method, query: query, headers: headers, body: body, completion: noting(completion))
    }

    /// Counts a version call (`version`) or preview wait in the last hour, at most 60 and 240.
    @inline(never)
    private func allowed(_ version: Bool) -> Bool {
        guard gate.mayUseNetwork else { return false }
        lock.lock(); defer { lock.unlock() }
        let now = time
        var list = version ? calls : waits
        while let first = list.first, first + 3_600 <= now { list.removeFirst() }
        guard list.count < (version ? 60 : 240) else { return false }
        list.append(now)
        if version { calls = list } else { waits = list }
        return true
    }

    @inline(never)
    private func noting(_ completion: @escaping @Sendable (MsgHTTPResponse?) -> Void) -> @Sendable (MsgHTTPResponse?) -> Void {
        { [weak self] response in
            if let self = self, let status = response?.status, status < 400 {
                self.lock.lock(); self.answered = self.time; self.lock.unlock()
            }
            completion(response)
        }
    }

    func report(serverError code: String) { inner.report(serverError: code) }

    func mode(completion: @escaping @Sendable (String?) -> Void) { inner.mode(completion: completion) }
}
