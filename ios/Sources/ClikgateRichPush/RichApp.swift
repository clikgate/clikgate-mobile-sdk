import CryptoKit
import Foundation
import UIKit
@preconcurrency import UserNotifications
#if !CLIKGATE_POD_SINGLE_MODULE
@_spi(ClikgateEngage) import Clikgate
#endif

/// The app's side of rich pushes. Its files are the ones the notification extensions use (the App Group's
/// `Clikgate/rich` folder): `config.json` (written here), `shown/` (what the service extension drew), `events/`
/// (what waits to be told to Clikgate), `taps/` (the slide the expanded view was tapped on).
final class RichApp: @unchecked Sendable {
    /// Everything outside, replaceable in tests.
    struct Host: @unchecked Sendable {
        var root: (String?) -> URL?
        var context: @Sendable () async throws -> ClikgateRequestContext
        var installed: @Sendable () async -> Void
        var transport: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
        var now: @Sendable () -> Date
        /// The app's extensions: each one's Info.plist.
        var plugins: () -> [[String: Any]]
        var appId: () -> String
        var languages: () -> [String]
        /// The notifications on the phone: their identifiers and what they carry.
        var delivered: @Sendable () async -> [(String, [AnyHashable: Any])]
        var remove: @Sendable ([String]) -> Void
        var add: @Sendable (UNNotificationRequest) -> Void
        var register: @Sendable ([UNNotificationCategory]) -> Void
        var open: @MainActor (URL) -> Void
        var observe: (@escaping @Sendable () -> Void) -> Void
        var report: AddOnReport.Host
    }

    static let live = RichApp(host: .live)
    static let categories = ["cg_rp_big_image", "cg_rp_countdown", "cg_rp_progress", "cg_rp_carousel"]

    private let lock = NSLock()
    private let host: Host
    private var root: URL?
    private var group: String?
    private var keys: [String] = []
    private var started = false, busy = false
    private var handler: (@MainActor (ClikgateRichPushAction) -> Bool)?
    private var report: AddOnReport?

    init(host: Host) {
        self.host = host
    }

    func setHandler(_ handler: @escaping @MainActor (ClikgateRichPushAction) -> Bool) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    func install(keys: [String], group: String?) -> Bool {
        guard let root = host.root(group) else { return false }
        lock.lock()
        self.root = root
        self.group = group
        self.keys = keys
        let first = !started
        started = true
        if report == nil {
            report = AddOnReport(addon: "rich_push", version: ClikgateRichPush.version, file: AddOnReport.file("addon_rich_push.json"), host: host.report)
        }
        lock.unlock()
        guard first else { return true }
        // The categories the pushes come with: each tells the app when its notification is swiped away
        host.register(Self.categories.map { UNNotificationCategory(identifier: $0, actions: [], intentIdentifiers: [], options: [.customDismissAction]) })
        let work: @Sendable () -> Void = { [self] in Task { await self.refresh() } }
        host.observe(work)
        work()
        return true
    }

    /// What this build can draw: nothing without the service extension; the carousel only with the content
    /// extension too. An extension counts when it names the same App Group.
    func capabilities() -> [String] {
        var service = false, content = false
        for info in host.plugins() where info[Store.groupKey] != nil {
            let ext = info["NSExtension"] as? [String: Any], point = ext?["NSExtensionPointIdentifier"] as? String
            if point == "com.apple.usernotifications.service" { service = true }
            let named = (ext?["NSExtensionAttributes"] as? [String: Any])?["UNNotificationExtensionCategory"]
            if point == "com.apple.usernotifications.content-extension",
               (named as? [String])?.contains(Self.categories[3]) == true || named as? String == Self.categories[3] { content = true }
        }
        guard service else { return [] }
        return ["big_image", "countdown", "progress", "buttons", "cleanup"] + (content ? ["carousel"] : [])
    }

    private var store: Store? {
        lock.lock(); defer { lock.unlock() }
        return root.map(Store.init)
    }

    // MARK: Each time the app opens

    /// Leaves the extensions what they need, reports the add-on when that is due, applies the clean-ups Clikgate
    /// has for this installation and sends what waits. One at a time; nothing when the SDK may not call Clikgate.
    func refresh(afterInstall: Bool = false) async {
        guard let store = store else { return }
        guard let (keys, report) = take() else { return }
        defer { release() }
        let ctx: ClikgateRequestContext
        do {
            ctx = try await host.context()
        } catch {
            let code = (error as? ClikgateError)?.code
            // Opted out: the extensions are left nothing to ask Clikgate with, and draw nothing
            if code == ClikgateError.optedOut { try? FileManager.default.removeItem(at: store.file("", "config.json")) }
            guard !afterInstall, code == ClikgateError.installPending else { return }
            await host.installed()
            release()
            return await refresh(afterInstall: true)
        }
        var config: [String: Any] = ["key": ctx.sdkKey, "base": ctx.apiBaseUrl.absoluteString, "sv": ctx.sdkVersion,
                                     "inst": ctx.installationId, "app": host.appId(), "keys": keys, "lang": host.languages()]
        config["nv"] = ctx.nativeSdkVersion
        if (store.read(store.file("", "config.json")) as NSDictionary?) != config as NSDictionary { store.write(config, store.file("", "config.json")) }
        await report?.reportIfDue(capabilities())
        // A round of calls a minute at most, however often the app comes to the front; later after one that failed
        let gate = store.read(store.file("", "net.json")), at = host.now().timeIntervalSince1970
        if let next = gate?["next"] as? Double, at < next, next - at <= Self.maxWait { return }
        store.write(["failures": (gate?["failures"] as? Int) ?? 0, "next": at + Self.minGap], store.file("", "net.json"))
        guard await cleanUps(store, ctx), await send(store, ctx), await warm(store, ctx) else { return }
        store.write(["failures": 0, "next": at + Self.minGap], store.file("", "net.json"))
    }

    static let minGap = 60.0, maxWait = 3_600.0, maxRetryAfter = 900.0

    /// One call to Clikgate. No answer, `429` or a server's own failure makes the next round wait: a minute, then
    /// twice as long each time, to an hour at most (and at least what `Retry-After` asks, to a quarter of an hour).
    /// `403` (rich pushes are off for the organisation) waits the hour. Kept across restarts.
    private func call(_ req: URLRequest, _ store: Store) async -> (Data, HTTPURLResponse)? {
        let answer = try? await host.transport(req), status = answer?.1.statusCode ?? 0
        guard status == 0 || status == 403 || status == 429 || status >= 500 else { return answer }
        let file = store.file("", "net.json")
        let failures = min(((store.read(file)?["failures"] as? Int) ?? 0) + 1, 7)
        var wait = status == 403 ? Self.maxWait : min(Self.maxWait, Self.minGap * Double(1 << (failures - 1)))
        if let asked = answer?.1.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init), asked.isFinite, asked > 0 {
            wait = max(wait, min(asked, Self.maxRetryAfter))
        }
        store.write(["failures": failures, "next": host.now().timeIntervalSince1970 + wait], file)
        return nil
    }

    /// False while a wait after a failed call runs.
    private func mayCall(_ store: Store) -> Bool {
        let gate = store.read(store.file("", "net.json")), at = host.now().timeIntervalSince1970
        guard ((gate?["failures"] as? Int) ?? 0) > 0, let next = gate?["next"] as? Double else { return true }
        return at >= next || next - at > Self.maxWait
    }

    /// `GET /v1/sdk/rich-push/designs`: the app's live designs. The ones the phone doesn't hold yet are fetched and
    /// kept, so a push is drawn without a call; the service extension checks each when it draws it. Not in Low
    /// Data Mode.
    func warm(_ store: Store, _ ctx: ClikgateRequestContext) async -> Bool {
        var req = request(ctx, "v1/sdk/rich-push/designs")
        let kept = store.read(store.file("", "designs.json"))
        req.setValue(kept?["etag"] as? String, forHTTPHeaderField: "If-None-Match")
        guard let (data, http) = await call(req, store) else { return false }
        guard http.statusCode == 200, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return true }
        var all = true
        for raw in ((json["designs"] as? [Any]) ?? []).prefix(20) {
            guard let one = raw as? [String: Any], let id = one["id"] as? String, Store.safe(id), let version = one["version"] as? Int else { continue }
            let variants = (one["variants"] as? [String])?.filter(Store.safe) ?? []
            for variant in variants.isEmpty ? [nil] : variants.prefix(4).map(Optional.some) {
                let file = store.file("designs", "\(id).\(version).\(variant ?? "-").json")
                if FileManager.default.fileExists(atPath: file.path) { continue }
                var get = request(ctx, "v1/sdk/rich-push/designs/" + id)
                var parts = URLComponents(url: get.url ?? ctx.apiBaseUrl, resolvingAgainstBaseURL: false)
                parts?.queryItems = [URLQueryItem(name: "v", value: String(version))] + (variant.map { [URLQueryItem(name: "a", value: $0)] } ?? [])
                get.url = parts?.url
                get.allowsConstrainedNetworkAccess = false
                guard let (design, answer) = await call(get, store) else { return false }
                if answer.statusCode == 200, design.count <= 65_536 { store.write(design, file) } else { all = false }
            }
        }
        // (The list is asked for again while a design of it is still missing)
        if all, let etag = http.value(forHTTPHeaderField: "ETag") { store.write(["etag": etag], store.file("", "designs.json")) }
        return true
    }

    /// One round at a time: nil while another runs.
    private func take() -> ([String], AddOnReport?)? {
        lock.lock(); defer { lock.unlock() }
        guard !busy else { return nil }
        busy = true
        return (keys, report)
    }

    private func release() {
        lock.lock(); defer { lock.unlock() }
        busy = false
    }

    private func request(_ ctx: ClikgateRequestContext, _ path: String, method: String = "GET") -> URLRequest {
        var req = URLRequest(url: ctx.apiBaseUrl.appendingPathComponent(path))
        req.httpMethod = method
        req.timeoutInterval = 10
        // Which installation, never who: no identity token
        req.setValue(ctx.sdkKey, forHTTPHeaderField: "Clikgate-SDK-Key")
        req.setValue(ctx.sdkVersion, forHTTPHeaderField: "Clikgate-SDK-Version")
        req.setValue(ctx.nativeSdkVersion, forHTTPHeaderField: "Clikgate-SDK-Native-Version")
        req.setValue(ctx.installationId, forHTTPHeaderField: "Clikgate-Installation-Id")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return req
    }

    /// `POST /v1/sdk/rich-push/events`: one call with what waits (at most 100, none older than seven days). Each
    /// event stays until Clikgate has it; its ID makes a repeat count once.
    @discardableResult
    func send(_ store: Store, _ ctx: ClikgateRequestContext) async -> Bool {
        guard mayCall(store) else { return false }
        var events: [[String: Any]] = [], files: [URL] = []
        for file in store.files("events").prefix(100) {
            guard host.now().timeIntervalSince(Store.date(file)) < Store.keptSeconds, let event = store.read(file) else {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            events.append(event)
            files.append(file)
        }
        guard !events.isEmpty else { return true }
        var req = request(ctx, "v1/sdk/rich-push/events", method: "POST")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["events": events])
        guard let (_, http) = await call(req, store) else { return false }
        // (An answer that says these can't be taken, `400` or `422`, isn't asked again either)
        if http.statusCode == 200 || http.statusCode == 400 || http.statusCode == 422 { for file in files { try? FileManager.default.removeItem(at: file) } }
        return true
    }

    // MARK: Clean-ups

    /// `GET /v1/sdk/rich-push/cleanups`: the clean-ups of the last seven days for this installation, each applied
    /// once to a notification that is still on the phone. An unchanged list (`304`) costs nothing more.
    func cleanUps(_ store: Store, _ ctx: ClikgateRequestContext) async -> Bool {
        var req = request(ctx, "v1/sdk/rich-push/cleanups")
        let kept = store.read(store.file("", "cleanups.json"))
        req.setValue(kept?["etag"] as? String, forHTTPHeaderField: "If-None-Match")
        guard let (data, http) = await call(req, store) else { return false }
        guard http.statusCode == 200, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return true }
        for raw in ((json["cleanups"] as? [Any]) ?? []).prefix(100) {
            guard let one = raw as? [String: Any], let group = one["g"] as? String, Store.safe(group) else { continue }
            await apply(group, done: one["c"] as? String == "done", store)
        }
        if let etag = http.value(forHTTPHeaderField: "ETag") { store.write(["etag": etag], store.file("", "cleanups.json")) }
        return true
    }

    /// Takes the notification of `group` down, or sets it to its signed "done" words. Only a notification that is
    /// on the phone and that the service extension drew is touched, and only once.
    func apply(_ group: String, done: Bool, _ store: Store) async {
        let file = store.file("shown", group + ".json")
        var shown: [String] = []
        for (id, info) in await host.delivered() where Store.push(info)?["g"] as? String == group { shown.append(id) }
        guard let model = store.read(file) else {
            // Not drawn by the add-on (a plain push): "take it down" still does
            if !done, !shown.isEmpty { host.remove(shown) }
            return
        }
        try? FileManager.default.removeItem(at: file)
        guard !shown.isEmpty else { return }
        host.remove(shown)
        if done, let title = model["dt"] as? String {
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = (model["db"] as? String) ?? ""
            content.threadIdentifier = group
            host.add(UNNotificationRequest(identifier: group, content: content, trigger: nil))
        }
        store.addEvent("rich_push_cleaned", model, once: done ? "done" : "dismiss", extra: ["reason": done ? "done" : "dismiss"], now: host.now())
    }

    /// A background push that says "take it down" (`cg.t` is `rpc`, `cg.c` is `dismiss`).
    func cleanUp(_ userInfo: [AnyHashable: Any], _ completion: @escaping @Sendable () -> Void) -> Bool {
        guard let push = Store.push(userInfo), push["t"] as? String == "rpc", let group = push["g"] as? String else { return false }
        guard let store = store, push["c"] as? String == "dismiss" else {
            completion()
            return true
        }
        Task {
            await self.apply(group, done: false, store)
            if let ctx = try? await self.host.context() { await self.send(store, ctx) }
            completion()
        }
        return true
    }

    // MARK: Taps

    @MainActor
    func handle(_ content: UNNotificationContent, action: String) -> Bool {
        guard let push = Store.push(content.userInfo), push["t"] as? String == "rp" else { return false }
        guard let store = store else { return true }
        let group = (push["g"] as? String) ?? "", now = host.now()
        let model = store.read(store.file("shown", group + ".json"))
        // What the events name: the design as it was drawn, else as the push names it (a plain fallback)
        let ids = model ?? push
        var run: [String: Any]?
        var button: [String: Any]?
        if action == UNNotificationDismissActionIdentifier {
            store.addEvent("rich_push_dismissed", ids, once: "", now: now)
        } else if action == UNNotificationDefaultActionIdentifier {
            // A tap on a slide of the expanded view (noted by it a moment ago), else on the notification itself
            let tapFile = store.file("taps", group + ".json"), tap = store.read(tapFile)
            try? FileManager.default.removeItem(at: tapFile)
            var extra: [String: Any] = [:]
            run = model?["x"] as? [String: Any]
            if let slide = tap?["s"] as? String, let at = tap?["at"] as? Double, abs(now.timeIntervalSince1970 - at) < 60,
               let found = (model?["s"] as? [[String: Any]])?.first(where: { $0["i"] as? String == slide }) {
                extra["slide_id"] = slide
                run = (found["x"] as? [String: Any]) ?? run
            }
            if model == nil, let link = push["l"] as? String, link.hasPrefix("/") { run = ["k": "deep_link", "p": link] }
            store.addEvent("rich_push_opened", ids, once: String(Int(now.timeIntervalSince1970)), extra: extra, now: now)
        } else if action.hasPrefix("cg."), let found = (model?["a"] as? [[String: Any]])?.first(where: { $0["i"] as? String == String(action.dropFirst(3)) }) {
            button = found
            var extra: [String: Any] = ["button_id": found["i"] ?? ""]
            extra["answer"] = found["w"]
            store.addEvent("rich_push_button", ids, once: String(action.dropFirst(3)), extra: extra, now: now)
            run = found["x"] as? [String: Any]
            if found["k"] as? String == "remind_later", let hours = found["h"] as? Int, let model = model {
                remind(content, model, hours: hours, store)
            }
        } else {
            return true
        }
        perform(run, button)
        Task { if let ctx = try? await self.host.context() { await self.send(store, ctx) } }
        return true
    }

    /// "Remind me later": the same notification again after `hours`, made on the phone (no network, no new push).
    func remind(_ content: UNNotificationContent, _ model: [String: Any], hours: Int, _ store: Store) {
        guard let again = content.mutableCopy() as? UNMutableNotificationContent, let group = model["g"] as? String else { return }
        again.attachments = []
        if let first = (model["img"] as? [[String: Any]])?.first, let sha = first["h"] as? String, let ext = first["x"] as? String {
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + ext)
            if (try? FileManager.default.copyItem(at: store.file("assets", sha), to: copy)) != nil,
               let attachment = try? UNNotificationAttachment(identifier: "clikgate-image", url: copy) {
                again.attachments = [attachment]
            }
        }
        host.add(UNNotificationRequest(identifier: group, content: again,
                                       trigger: UNTimeIntervalNotificationTrigger(timeInterval: Double(hours) * 3_600, repeats: false)))
    }

    @MainActor
    private func perform(_ action: [String: Any]?, _ button: [String: Any]?) {
        let kind = ClikgateRichPushAction.Kind(rawValue: (action?["k"] as? String) ?? "") ?? .close
        guard action != nil || button != nil else { return }
        var data: [String: String] = [:]
        for (name, value) in (action?["q"] as? [String: Any]) ?? [:] { data[name] = (value as? String) ?? (value as? NSNumber)?.stringValue }
        let url = (action?["u"] as? String).flatMap(URL.init(string:))
        let made = ClikgateRichPushAction(kind: kind, path: action?["p"] as? String, data: data, url: url,
                                          messageId: action?["m"] as? String, key: action?["n"] as? String,
                                          buttonId: button?["i"] as? String, answer: button?["w"] as? String)
        lock.lock()
        let handler = self.handler
        lock.unlock()
        if handler?(made) != true, kind == .web, let url = url, url.scheme == "https" { host.open(url) }
    }
}

/// The App Group folder as the app's side uses it (the service extension has its own, larger, view of it).
struct Store {
    static let groupKey = "ClikgateAppGroup"
    static let keptSeconds = 604_800.0
    let root: URL

    func file(_ folder: String, _ name: String) -> URL {
        root.appendingPathComponent(folder, isDirectory: true).appendingPathComponent(name)
    }

    func read(_ file: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    func write(_ object: [String: Any], _ file: URL) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        write(data, file)
    }

    func write(_ data: Data, _ file: URL) {
        var dir = file.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func date(_ file: URL) -> Date {
        (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
    }

    /// The files of `folder`, oldest first.
    func files(_ folder: String) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: root.appendingPathComponent(folder), includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return all.sorted { Self.date($0) < Self.date($1) }
    }

    static func safe(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 80 && id.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 95 }
    }

    /// The Clikgate keys of a rich push or its clean-up, from either form (`cg` object, or flat `cg_…` texts).
    static func push(_ userInfo: [AnyHashable: Any]) -> [String: Any]? {
        let cg = userInfo["cg"] as? [AnyHashable: Any]
        var out: [String: Any] = [:]
        for key in ["t", "d", "m", "g", "a", "c", "l"] {
            guard let text = (cg?[key] ?? userInfo["cg_" + key]) as? String else { continue }
            guard key == "l" || safe(text) else { return nil }
            out[key] = text
        }
        let version = cg?["v"] ?? userInfo["cg_v"]
        out["v"] = (version as? NSNumber)?.intValue ?? (version as? String).flatMap(Int.init)
        guard let type = out["t"] as? String, type == "rp" || type == "rpc", out["m"] != nil, out["g"] != nil, out["v"] != nil else { return nil }
        return out
    }

    /// Keeps one event to send: IDs Clikgate made, fixed words and the time. As the service extension writes them.
    func addEvent(_ type: String, _ ids: [String: Any], once: String, extra: [String: Any] = [:], now: Date) {
        guard let delivery = ids["d"] as? String, let design = ids["m"] as? String else { return }
        var id = ""
        for byte in SHA256.hash(data: Data((type + "|" + delivery + "|" + once).utf8)).prefix(16) { id += String(byte >> 4, radix: 16) + String(byte & 15, radix: 16) }
        let stamp = ISO8601DateFormatter()
        stamp.formatOptions = [.withInternetDateTime]
        var event: [String: Any] = ["event_id": id, "type": type, "delivery_id": delivery, "design_id": design,
                                    "version": (ids["v"] as? Int) ?? 0, "at": stamp.string(from: now)]
        event["variant"] = ids["a"] as? String
        for (key, value) in extra { event[key] = value }
        write(event, file("events", id + ".json"))
    }
}

extension RichApp.Host {
    static let live = RichApp.Host(
        root: { group in
            guard let name = group ?? (Bundle.main.object(forInfoDictionaryKey: Store.groupKey) as? String), !name.isEmpty else { return nil }
            return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: name)?.appendingPathComponent("Clikgate/rich", isDirectory: true)
        },
        context: { try await Clikgate.shared.requestContext(wait: true) },
        installed: { _ = try? await Clikgate.shared.attribution() },
        transport: AddOnReport.Host.live.transport,
        now: { Date() },
        plugins: {
            var out: [[String: Any]] = []
            guard let dir = Bundle.main.builtInPlugInsURL else { return out }
            for bundle in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] {
                if let info = NSDictionary(contentsOf: bundle.appendingPathComponent("Info.plist")) as? [String: Any] { out.append(info) }
            }
            return out
        },
        appId: { Bundle.main.bundleIdentifier ?? "" },
        // The app's language first (what it is shown in), then the person's own
        languages: { Array((Bundle.main.preferredLocalizations.filter { $0 != "Base" } + Locale.preferredLanguages).prefix(6)) },
        delivered: {
            await withCheckedContinuation { c in
                UNUserNotificationCenter.current().getDeliveredNotifications { all in
                    c.resume(returning: all.map { ($0.request.identifier, $0.request.content.userInfo) })
                }
            }
        },
        remove: { UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: $0) },
        add: { UNUserNotificationCenter.current().add($0, withCompletionHandler: nil) },
        register: { ours in
            let center = UNUserNotificationCenter.current()
            center.getNotificationCategories { all in
                // The app's own categories stay; one of ours that is there already (with its buttons) stays as it is
                var kept = all
                for category in ours where !all.contains(where: { $0.identifier == category.identifier }) { kept.insert(category) }
                if kept.count != all.count { center.setNotificationCategories(kept) }
            }
        },
        open: { UIApplication.shared.open($0, options: [:], completionHandler: nil) },
        observe: { run in
            _ = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { _ in run() }
        },
        report: .live
    )
}
