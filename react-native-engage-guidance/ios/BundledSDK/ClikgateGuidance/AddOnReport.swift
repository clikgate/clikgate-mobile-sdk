import Foundation
@_spi(ClikgateEngage) import ClikgateReactNative

/// What the add-on needs from outside (replaceable in tests): the Clikgate SDK's request context, a call, the time,
/// the app's version and where its two small files are kept.
struct GuidanceHost {
    /// Calls back on the main thread with the request context, or nil while the SDK may not call Clikgate (before
    /// `configure`, after an opt-out, while consent is awaited, before the installation is registered).
    var context: @MainActor (@escaping @MainActor (ClikgateRequestContext?) -> Void) -> Void
    /// Makes the call and calls back on the main thread (nil: no answer).
    var transport: @MainActor (URLRequest, @escaping @MainActor (Data?, HTTPURLResponse?) -> Void) -> Void
    /// A server answer the core acts on (`invalid_sdk_key`, `sdk_disabled`, `installation_unknown`).
    var report: (String) -> Void
    var now: () -> Date
    var appVersion: () -> String
    /// Where the list of guidance messages is kept between launches (nil: nowhere).
    var file: URL?

    /// A call to the SDK API: the SDK key, the SDK's version and the installation; which installation asks, never
    /// who uses it (no identity token).
    static func request(_ ctx: ClikgateRequestContext, _ path: String, _ body: [String: Any]?) -> URLRequest {
        var req = URLRequest(url: ctx.apiBaseUrl.appendingPathComponent(path))
        req.timeoutInterval = 20
        req.setValue(ctx.sdkKey, forHTTPHeaderField: "Clikgate-SDK-Key")
        req.setValue(ctx.sdkVersion, forHTTPHeaderField: "Clikgate-SDK-Version")
        req.setValue(ctx.nativeSdkVersion, forHTTPHeaderField: "Clikgate-SDK-Native-Version")
        req.setValue(ctx.installationId, forHTTPHeaderField: "Clikgate-Installation-Id")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body = body {
            req.httpMethod = "POST"
            req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return req
    }

    /// The seconds an answer asks to wait, a quarter of an hour at most (0: none, or not a number).
    static func retryAfter(_ http: HTTPURLResponse?) -> Double {
        guard let asked = Double(http?.value(forHTTPHeaderField: "Retry-After") ?? ""), asked.isFinite, asked > 0 else { return 0 }
        return min(asked, 900)
    }

    /// `Application Support/Clikgate/<name>`, beside the core's files.
    static func file(_ name: String) -> URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("Clikgate/" + name)
    }

    static func read(_ file: URL) -> Any? {
        (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    static func write(_ json: Any, _ file: URL) {
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return }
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
}

/// Tells Clikgate that this build of the app carries the add-on, and what it can draw, so a message is only counted
/// for and sent to phones that can show it.
///
/// One small call (`POST /v1/sdk/addons`) for each app version and add-on version, and again after the time the
/// server names (30 days). Never at every start: what was reported is remembered in a file of the add-on's own. The
/// call carries the add-on's name and version, the app's version and the names of what it draws; nothing about the
/// person.
@MainActor
final class AddOnReport {
    /// The longest wait after a failure, and the bounds of the server's "report again after".
    static let maxWait = 86_400.0, minAgain = 3_600.0, maxAgain = 7_776_000.0

    private let addon: String, version: String
    private let file: URL
    private let host: GuidanceHost
    private var busy = false

    init(addon: String, version: String, file: URL, host: GuidanceHost) {
        self.addon = addon
        self.version = version
        self.file = file
        self.host = host
    }

    private var kept: [String: Any] { (GuidanceHost.read(file) as? [String: Any]) ?? [:] }

    /// True when a report is due: nothing was reported yet, the app, the add-on or what it draws changed, or the
    /// time to report again has come; and no wait after a failure is running.
    func isDue(_ names: [String]) -> Bool {
        let kept = self.kept, now = host.now().timeIntervalSince1970
        if let wait = kept["retry_at"] as? Double, now < wait, wait - now <= Self.maxWait { return false }
        guard kept["app_version"] as? String == host.appVersion(), kept["addon_version"] as? String == version,
              kept["capabilities"] as? String == names.joined(separator: ","),
              let at = kept["reported_at"] as? Double, let again = kept["again_after"] as? Double else { return true }
        // (A clock set back counts as time passed)
        return now < at || now - at >= again
    }

    /// Reports when a report is due; one attempt, never two at once. After a failure the next attempt waits (a
    /// minute, doubling up to a day, or as long as the server asks), across launches. `capabilities`: sorted.
    func reportIfDue(_ capabilities: [String]) {
        guard !busy, isDue(capabilities) else { return }
        busy = true
        host.context { [self] ctx in
            // Not configured, opted out, the key refused: nothing is sent, and it is tried the next time
            guard let ctx = ctx else { return busy = false }
            let app = host.appVersion()
            let req = GuidanceHost.request(ctx, "v1/sdk/addons", ["addon": addon, "version": version, "app_version": app, "capabilities": capabilities])
            host.transport(req) { [self] data, http in
                busy = false
                let now = host.now().timeIntervalSince1970
                let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                if http?.statusCode == 200 {
                    let again = (json?["report_again_after_seconds"] as? NSNumber)?.doubleValue ?? 2_592_000
                    return GuidanceHost.write(["app_version": app, "addon_version": version, "capabilities": capabilities.joined(separator: ","),
                                               "reported_at": now, "again_after": min(Self.maxAgain, max(Self.minAgain, again))], file)
                }
                if let code = (json?["error"] as? [String: Any])?["code"] as? String,
                   [ClikgateError.invalidSdkKey, ClikgateError.sdkDisabled, ClikgateError.installationUnknown].contains(code) {
                    host.report(code)
                }
                // Anything else: nothing is remembered as reported, and the next attempt waits
                var kept = self.kept
                let failures = min(((kept["failures"] as? Int) ?? 0) + 1, 12)
                kept["failures"] = failures
                // (A key Clikgate refuses waits an hour at least)
                let least = http?.statusCode == 401 || http?.statusCode == 403 ? 3_600 : GuidanceHost.retryAfter(http)
                kept["retry_at"] = now + min(Self.maxWait, max(least, 60 * Double(1 << (failures - 1))))
                GuidanceHost.write(kept, file)
            }
        }
    }
}

/// Carries a main-thread callback through a call that answers on another thread.
private struct Back<Value>: @unchecked Sendable {
    let done: @MainActor (Value) -> Void
}

extension GuidanceHost {
    @MainActor static let live = GuidanceHost(
        context: { done in
            Task { @MainActor in done(try? await Clikgate.shared.requestContext(wait: true)) }
        },
        transport: { req, done in
            let back = Back<(Data?, HTTPURLResponse?)>(done: { done($0.0, $0.1) })
            session.dataTask(with: req) { data, response, _ in
                let http = response as? HTTPURLResponse
                DispatchQueue.main.async { MainActor.assumeIsolated { back.done((http == nil ? nil : data, http)) } }
            }.resume()
        },
        report: { Clikgate.shared.reportServerError(code: $0, feature: nil) },
        now: { Date() },
        appVersion: { (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0" },
        file: file("guidance.json")
    )

    /// (No redirect is followed: the call carries the SDK key, which goes to the API's own address only)
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        return Clikgate.session(c)
    }()
}
