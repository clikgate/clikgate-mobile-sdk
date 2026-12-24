import Foundation
import UIKit
import UserNotifications
#if !CLIKGATE_POD_SINGLE_MODULE
@_spi(ClikgateEngage) import Clikgate
#endif

// The `ClikgatePush` product: flow pushes Clikgate sends for the app. Opened pushes, the app's own push opt-out and the
// notification permission. A module of its own, so the core SDK keeps its size budget: the core only finds it (by its
// Objective-C name, `ClikgatePushExtras`) to send the permission and opt-out with the push token.

extension Clikgate {
    /// Call with `response.notification.request.content.userInfo` from
    /// `userNotificationCenter(_:didReceive:withCompletionHandler:)`. For a push Clikgate sent for a flow, reports
    /// that it was opened and returns true; for any other push it does nothing and returns false. Each push is
    /// reported once, however often this is called with it (the last 20 are remembered across launches). Called
    /// before `configure` or before the first install has finished, up to 5 opens wait and are reported then.
    @discardableResult @objc(handlePushOpened:)
    public func handlePushOpened(_ userInfo: [AnyHashable: Any]) -> Bool {
        guard let id = PushModule.deliveryId(userInfo) else { return false }
        PushModule.live.opened(id)
        return true
    }

    /// The person turned the app's marketing push off (`true`) or back on (`false`) in the app's own settings.
    /// Clikgate never sends a flow push to a device that is opted out. Kept on the device (also when called before
    /// `configure`) and sent with the push token.
    @objc public func setPushOptOut(_ optOut: Bool) {
        PushModule.live.setOptOut(optOut)
    }
}

/// What the core sends with the push token, found by the core through the Objective-C runtime.
@objc(ClikgateReactNativePushExtras)
final class ClikgatePushExtras: NSObject {
    /// `notifications` and `opt_out` (each when known) and `tag`, another one after every change of them; nil when
    /// neither is known, so the token alone goes as before.
    @objc static func extras() -> NSDictionary? { PushModule.live.extras() }
}

/// The module's state: the opt-out, the last notification permission read, the opened pushes reported
/// (`push.json` next to the core's files) and the opens waiting to be sent (in memory).
final class PushModule: @unchecked Sendable {
    /// Everything outside the module, replaceable in tests.
    final class Host: @unchecked Sendable {
        /// The core's request context (`install_pending` and the core's other gates throw).
        var context: @Sendable () async throws -> ClikgateRequestContext
        var transport: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
        /// A server answer the core acts on (`invalid_sdk_key`, `sdk_disabled`, `installation_unknown`).
        var report: @Sendable (String) -> Void
        /// The permission or opt-out changed: the core sends the token again (its next flush).
        var changed: @Sendable () -> Void
        /// Returns once the first install is done (or the core's wait for it ended).
        var installed: @Sendable () async -> Void
        var permission: @Sendable () async -> String?
        var sleep: @Sendable (Double) async -> Void
        var now: @Sendable () -> Date
        var jitter: @Sendable () -> Double
        /// Starts the foreground observer; called once, on first use.
        var observe: @Sendable (@escaping @Sendable () -> Void) -> Void
        /// Starts work nobody waits for.
        var run: @Sendable (@escaping @Sendable () async -> Void) -> Void

        init(context: @escaping @Sendable () async throws -> ClikgateRequestContext,
             transport: @escaping @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse),
             report: @escaping @Sendable (String) -> Void, changed: @escaping @Sendable () -> Void,
             installed: @escaping @Sendable () async -> Void, permission: @escaping @Sendable () async -> String?,
             sleep: @escaping @Sendable (Double) async -> Void, now: @escaping @Sendable () -> Date,
             jitter: @escaping @Sendable () -> Double,
             observe: @escaping @Sendable (@escaping @Sendable () -> Void) -> Void,
             run: @escaping @Sendable (@escaping @Sendable () async -> Void) -> Void) {
            self.context = context; self.transport = transport; self.report = report; self.changed = changed
            self.installed = installed; self.permission = permission; self.sleep = sleep; self.now = now
            self.jitter = jitter; self.observe = observe; self.run = run
        }
    }

    static let live = PushModule(file: PushModule.defaultFile(), host: .live)

    /// Opens sent in an hour, at most; opens waiting, at most; delivery IDs remembered.
    static let openCap = 30, waitingCap = 5, kept = 20
    /// "Changed" signals to the core in an hour, at most (a toggle in a loop can't make the token go each time).
    static let changeCap = 20

    private let lock = NSLock()
    private let file: URL
    private let host: Host
    private var loaded = false, started = false, sending = false
    private var optOut: Bool?, notifications: String?, recent: [String] = []
    /// Raised by every change of the two and kept, so a value set back has another tag than the first time.
    private var revision = 0
    private var waiting: [String] = []
    private var hour = Date.distantPast, opens = 0, changes = 0

    init(file: URL, host: Host) {
        self.file = file
        self.host = host
    }

    // MARK: Opt-out and permission

    func setOptOut(_ value: Bool) {
        let new = locked { () -> Bool in
            guard optOut != value else { return false }
            optOut = value
            revision += 1
            persist()
            return true
        }
        start()
        if new { changed() }
    }

    func extras() -> NSDictionary? {
        let (n, o, rev, ready) = locked { (notifications, optOut, revision, !waiting.isEmpty && !sending) }
        start()
        // The core asks when it starts: opens from before `configure` go now
        if ready { host.run { await self.send() } }
        guard n != nil || o != nil else { return nil }
        let d = NSMutableDictionary()
        d["notifications"] = n
        d["opt_out"] = o
        // Never the same again after a change: the core may read it, send the value changed meanwhile, and find it back
        d["tag"] = (n ?? "") + (o.map { $0 ? "1" : "0" } ?? "") + ".\(rev)"
        return d
    }

    /// No answer (not asked yet, or none in time) keeps what was known.
    func refreshPermission() async {
        guard let p = await host.permission() else { return }
        let new = locked { () -> Bool in
            guard notifications != p else { return false }
            notifications = p
            revision += 1
            persist()
            return true
        }
        if new { changed() }
    }

    private func changed() {
        // Past the cap, the newest goes with the core's next flush anyway (its token hash includes the tag)
        let ok = locked { () -> Bool in
            newHour()
            changes += 1
            return changes <= Self.changeCap
        }
        if ok { host.changed() }
    }

    /// Starts a new hour when the last one is over (or the clock was set back). Under the lock.
    private func newHour() {
        let now = host.now(), age = now.timeIntervalSince(hour)
        if age >= 3600 || age < 0 { hour = now; opens = 0; changes = 0 }
    }

    // MARK: Opened pushes

    /// The delivery ID of a push Clikgate sent for a flow: APNs `cg.t == "fp"` → `cg.d`, FCM data `cg_t` → `cg_d`.
    static func deliveryId(_ userInfo: [AnyHashable: Any]) -> String? {
        let cg = userInfo["cg"] as? [AnyHashable: Any]
        guard ((cg?["t"] ?? userInfo["cg_t"]) as? String) == "fp" else { return nil }
        return (cg?["d"] ?? userInfo["cg_d"]) as? String
    }

    /// A delivery ID as Clikgate makes them, reported once; up to 5 wait for the SDK to be ready.
    func opened(_ id: String) {
        guard id.range(of: "^pdl_[0-9A-Z]{26}$", options: .regularExpression) != nil else { return }
        let add = locked { () -> Bool in
            guard waiting.count < Self.waitingCap, !recent.contains(id), !waiting.contains(id) else { return false }
            waiting.append(id)
            return true
        }
        start()
        if add { host.run { await self.send() } }
    }

    /// Sends what waits, one at a time. Stops (keeping them) while the core isn't ready; before the first install it
    /// tries once more when that is done.
    func send(afterInstall: Bool = false) async {
        guard locked({ () -> Bool in
            guard !sending, !waiting.isEmpty else { return false }
            sending = true
            return true
        }) else { return }
        do {
            repeat {
                let ctx = try await host.context()
                if let id = take() { await post(id, ctx) }
            } while locked({ () -> Bool in
                sending = !waiting.isEmpty
                return sending
            })
        } catch {
            locked { sending = false }
            if !afterInstall, (error as? ClikgateError)?.code == ClikgateError.installPending {
                await host.installed()
                await send(afterInstall: true)
            }
        }
    }

    /// The next open to send, remembered as reported; nil when the hour's are used up (it is dropped).
    private func take() -> String? {
        locked {
            let id = waiting.removeFirst()
            newHour()
            opens += 1
            guard opens <= Self.openCap else { return nil }
            recent.append(id)
            if recent.count > Self.kept { recent.removeFirst() }
            persist()
            return id
        }
    }

    /// `POST /v1/sdk/push/opened`, 5 attempts with the core's backoff; a `Retry-After` is waited for (never less than
    /// the usual wait) unless it's over 5 minutes, which drops the open. The core is asked again before each attempt.
    func post(_ id: String, _ ctx: ClikgateRequestContext) async {
        var ctx = ctx
        for attempt in 1...5 {
            var req = URLRequest(url: ctx.apiBaseUrl.appendingPathComponent("v1/sdk/push/opened"))
            req.httpMethod = "POST"
            req.timeoutInterval = 10
            // Who opened is never sent: the key, the SDK version and the installation only (no identity token)
            req.setValue(ctx.sdkKey, forHTTPHeaderField: "Clikgate-SDK-Key")
            req.setValue(ctx.sdkVersion, forHTTPHeaderField: "Clikgate-SDK-Version")
            req.setValue(ctx.installationId, forHTTPHeaderField: "Clikgate-Installation-Id")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: ["delivery_id": id])
            var retryAfter: Double?
            if let (data, http) = try? await host.transport(req) {
                let s = http.statusCode
                if (200..<300).contains(s) { return }
                guard s == 408 || s == 429 || s >= 500 else {
                    let e = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
                    if let code = (e?["error"] as? [String: Any])?["code"] as? String,
                       [ClikgateError.invalidSdkKey, ClikgateError.sdkDisabled, ClikgateError.installationUnknown].contains(code) {
                        host.report(code)
                    }
                    return
                }
                retryAfter = (http.value(forHTTPHeaderField: "Retry-After")).flatMap(Double.init)
            }
            guard attempt < 5 else { return }
            let usual = max(0, min(60, pow(2, Double(attempt - 1))) * (1 + 0.2 * host.jitter()))
            let wait = retryAfter.map { max($0 * (1 + 0.25 * abs(host.jitter())), usual) } ?? usual
            guard wait <= 300 else { return }
            await host.sleep(wait)
            // Tracking turned off, consent withdrawn or the key refused meanwhile: no further request
            guard let next = try? await host.context() else { return }
            ctx = next
        }
    }

    // MARK: Start, storage

    /// On first use: the permission is read now and each time the app is active again, and what waits is sent.
    private func start() {
        guard locked({ () -> Bool in
            defer { started = true }
            return !started
        }) else { return }
        let refresh: @Sendable () -> Void = { [self] in
            host.run {
                await self.refreshPermission()
                await self.send()
            }
        }
        host.observe(refresh)
        refresh()
    }

    /// Runs `body` under the lock, with the saved state read.
    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        load()
        return body()
    }

    /// Under the lock.
    private func load() {
        guard !loaded else { return }
        loaded = true
        guard let d = try? Data(contentsOf: file),
              let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return }
        optOut = j["opt_out"] as? Bool
        notifications = j["notifications"] as? String
        revision = (j["revision"] as? Int) ?? 0
        recent = (j["recent_push_opens"] as? [String]) ?? []
    }

    /// Under the lock.
    private func persist() {
        var j: [String: Any] = ["recent_push_opens": recent, "revision": revision]
        j["opt_out"] = optOut
        j["notifications"] = notifications
        guard let d = try? JSONSerialization.data(withJSONObject: j) else { return }
        var dir = file.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // As the core makes it: its files must not come back on another phone from a backup
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        try? d.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// `Application Support/Clikgate/push.json`, beside the core's files.
    static func defaultFile() -> URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Clikgate/push.json")
    }

    /// `read`'s answer, or nil when none came within `seconds`: a system service that doesn't answer can't hold
    /// anything up.
    static func answer(within seconds: Double, _ read: (@escaping @Sendable (String?) -> Void) -> Void) async -> String? {
        let once = Once()
        return await withCheckedContinuation { c in
            once.set(c)
            read { once.resume($0) }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { once.resume(nil) }
        }
    }

    final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var c: CheckedContinuation<String?, Never>?
        private var value: String??

        func set(_ c: CheckedContinuation<String?, Never>) {
            lock.lock()
            if let v = value { lock.unlock(); c.resume(returning: v); return }
            self.c = c
            lock.unlock()
        }

        func resume(_ v: String?) {
            lock.lock()
            guard value == nil else { lock.unlock(); return }
            value = .some(v)
            let c = self.c
            self.c = nil
            lock.unlock()
            c?.resume(returning: v)
        }
    }
}

extension PushModule.Host {
    static let live = PushModule.Host(
        context: { try await Clikgate.shared.requestContext(wait: true) },
        transport: { req in
            try await withCheckedThrowingContinuation { c in
                PushModule.session.dataTask(with: req) { data, response, error in
                    if let http = response as? HTTPURLResponse { c.resume(returning: (data ?? Data(), http)) }
                    else { c.resume(throwing: error ?? URLError(.badServerResponse)) }
                }.resume()
            }
        },
        report: { Clikgate.shared.reportServerError(code: $0, feature: nil) },
        changed: { Clikgate.shared.reportServerError(code: "push_extras_changed", feature: nil) },
        installed: { _ = try? await Clikgate.shared.attribution() },
        permission: {
            // In an app or its extension only: elsewhere (a logic test without a host app) the center raises
            guard Bundle.main.bundleURL.pathExtension.hasPrefix("app") else { return nil }
            return await PushModule.answer(within: 1) { done in
                UNUserNotificationCenter.current().getNotificationSettings {
                    // notDetermined 0, denied 1, authorized 2, provisional 3, ephemeral 4
                    let r = $0.authorizationStatus.rawValue
                    done(r == 0 ? nil : r == 1 ? "denied" : r == 2 ? "allowed" : "provisional")
                }
            }
        },
        sleep: { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
        now: { Date() },
        jitter: { Double.random(in: -1...1) },
        observe: { run in
            _ = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                                       queue: nil) { _ in run() }
        },
        run: { work in Task { await work() } }
    )
}

extension PushModule {
    /// (No redirect is followed: the call carries the SDK key, which goes to the API's own address only)
    static let session = Clikgate.session(configuration)
    static let configuration: URLSessionConfiguration = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        return c
    }()
}
