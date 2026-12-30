import Foundation
@_spi(ClikgateEngage) import Clikgate

/// Tells Clikgate that this build of the app carries the add-on, and what it can draw, so a message is only counted
/// for and sent to phones that can show it.
///
/// One small call (`POST /v1/sdk/addons`) for each app version and add-on version, and again after the time the
/// server names (30 days). Never at every start: what was reported is remembered in a file of the add-on's own. The
/// call carries the add-on's name and version, the app's version and the names of what it draws; nothing about the
/// person. It follows the Clikgate SDK's own rules: nothing is sent before `configure`, after an opt-out, while
/// consent is awaited or before the installation is registered.
final class AddOnReport: @unchecked Sendable {
    /// Everything outside, replaceable in tests.
    struct Host: Sendable {
        var context: @Sendable () async throws -> ClikgateRequestContext
        var transport: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
        /// A server answer the core acts on (`invalid_sdk_key`, `sdk_disabled`, `installation_unknown`).
        var report: @Sendable (String) -> Void
        /// Returns once the first install is done (or the core's wait for it ended).
        var installed: @Sendable () async -> Void
        var now: @Sendable () -> Date
        var appVersion: @Sendable () -> String
    }

    /// The longest wait after a failure, and the bounds of the server's "report again after".
    static let maxWait = 86_400.0, minAgain = 3_600.0, maxAgain = 7_776_000.0

    private let lock = NSLock()
    private let addon: String, version: String
    private let file: URL
    private let host: Host
    private var busy = false

    init(addon: String, version: String, file: URL, host: Host) {
        self.addon = addon
        self.version = version
        self.file = file
        self.host = host
    }

    /// What is sent as `capabilities`: lower-case names, sorted, each once.
    static func names(_ capabilities: [String]) -> [String] {
        Array(Set(capabilities)).sorted()
    }

    /// True when a report is due: nothing was reported yet, the app, the add-on or what it draws changed, or the
    /// time to report again has come; and no wait after a failure is running.
    func isDue(_ capabilities: [String]) -> Bool {
        let kept = read(), now = host.now().timeIntervalSince1970
        if let wait = kept["retry_at"] as? Double, now < wait, wait - now <= Self.maxWait { return false }
        guard kept["app_version"] as? String == host.appVersion(), kept["addon_version"] as? String == version,
              kept["capabilities"] as? String == Self.names(capabilities).joined(separator: ","),
              let at = kept["reported_at"] as? Double, let again = kept["again_after"] as? Double else { return true }
        // (A clock set back counts as time passed)
        return now < at || now - at >= again
    }

    /// Reports when a report is due; one attempt, never two at once. After a failure the next attempt waits (a
    /// minute, doubling up to a day, or as long as the server asks), across launches.
    func reportIfDue(_ capabilities: [String], afterInstall: Bool = false) async {
        guard isDue(capabilities) else { return }
        guard take(true) else { return }
        defer { take(false) }
        let ctx: ClikgateRequestContext
        do {
            ctx = try await host.context()
        } catch {
            // Not configured, opted out, the key refused: nothing is sent. Before the first install: once more after it
            guard !afterInstall, (error as? ClikgateError)?.code == ClikgateError.installPending else { return }
            await host.installed()
            take(false)
            return await reportIfDue(capabilities, afterInstall: true)
        }
        let names = Self.names(capabilities), app = host.appVersion()
        var req = URLRequest(url: ctx.apiBaseUrl.appendingPathComponent("v1/sdk/addons"))
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        // Which installation has the add-on, never who uses it: no identity token
        req.setValue(ctx.sdkKey, forHTTPHeaderField: "Clikgate-SDK-Key")
        req.setValue(ctx.sdkVersion, forHTTPHeaderField: "Clikgate-SDK-Version")
        req.setValue(ctx.nativeSdkVersion, forHTTPHeaderField: "Clikgate-SDK-Native-Version")
        req.setValue(ctx.installationId, forHTTPHeaderField: "Clikgate-Installation-Id")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["addon": addon, "version": version, "app_version": app,
                                                                    "capabilities": names])
        let now = host.now().timeIntervalSince1970
        var retryAfter: Double?
        if let (data, http) = try? await host.transport(req) {
            let status = http.statusCode
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            if status == 200 {
                let again = (json?["report_again_after_seconds"] as? NSNumber)?.doubleValue ?? 2_592_000
                return write(["app_version": app, "addon_version": version, "capabilities": names.joined(separator: ","),
                              "reported_at": now, "again_after": min(Self.maxAgain, max(Self.minAgain, again))])
            }
            if let code = (json?["error"] as? [String: Any])?["code"] as? String,
               [ClikgateError.invalidSdkKey, ClikgateError.sdkDisabled, ClikgateError.installationUnknown].contains(code) {
                host.report(code)
            }
            // (A wait that isn't a number is none; a long one counts as a quarter of an hour)
            retryAfter = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? min($0, 900) : nil }
        }
        // Anything else (the installation isn't known yet, the key was refused, too many calls, a server or network
        // failure): nothing is remembered as reported, and the next attempt waits
        var kept = read()
        let failures = min(((kept["failures"] as? Int) ?? 0) + 1, 12)
        kept["failures"] = failures
        kept["retry_at"] = now + min(Self.maxWait, max(retryAfter ?? 0, 60 * pow(2, Double(failures - 1))))
        write(kept)
    }

    /// Takes the one attempt at a time (true when it was free), or gives it back.
    @discardableResult
    private func take(_ on: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let free = !busy
        busy = on
        return free
    }

    private func read() -> [String: Any] {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
    }

    private func write(_ kept: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: kept) else { return }
        lock.lock(); defer { lock.unlock() }
        var dir = file.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // As the core makes it: its files must not come back on another phone from a backup
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// `Application Support/Clikgate/<name>`, beside the core's files.
    static func file(_ name: String) -> URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Clikgate/" + name)
    }
}

extension AddOnReport.Host {
    static let live = AddOnReport.Host(
        context: { try await Clikgate.shared.requestContext(wait: true) },
        transport: { req in
            try await withCheckedThrowingContinuation { c in
                AddOnReport.session.dataTask(with: req) { data, response, error in
                    if let http = response as? HTTPURLResponse { c.resume(returning: (data ?? Data(), http)) }
                    else { c.resume(throwing: error ?? URLError(.badServerResponse)) }
                }.resume()
            }
        },
        report: { Clikgate.shared.reportServerError(code: $0, feature: nil) },
        installed: { _ = try? await Clikgate.shared.attribution() },
        now: { Date() },
        appVersion: { (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0" }
    )
}

extension AddOnReport {
    /// (No redirect is followed: the call carries the SDK key, which goes to the API's own address only)
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        return Clikgate.session(c)
    }()
}
