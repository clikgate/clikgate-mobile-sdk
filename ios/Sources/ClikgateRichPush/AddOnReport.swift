import Foundation
#if !CLIKGATE_POD_SINGLE_MODULE
@_spi(ClikgateEngage) import Clikgate
@_spi(ClikgateRichPush) import ClikgateRichPushService
#endif

/// Tells Clikgate that this build of the app carries the add-on, and what it can draw, so a message is only counted
/// for and sent to phones that can show it.
///
/// One small call (`POST /v1/sdk/addons`) for each app version and add-on version, and again after the time the
/// server names (30 days). Never at every start: what was reported is remembered in a file of the add-on's own. The
/// call carries the add-on's name and version, the app's version and the names of what it draws; nothing about the
/// person. It follows the Clikgate SDK's own rules: it is only made once the SDK gave its request context (so not
/// before `configure`, after an opt-out, while consent is awaited or before the installation is registered).
struct AddOnReport {
    /// Everything outside, replaceable in tests.
    struct Host: Sendable {
        /// A server answer the core acts on (`invalid_sdk_key`, `sdk_disabled`, `installation_unknown`).
        var report: @Sendable (String) -> Void
        var now: @Sendable () -> Date
        var appVersion: @Sendable () -> String
    }

    /// The longest wait after a failure, and the bounds of the server's "report again after".
    static let maxWait = 86_400.0, minAgain = 3_600.0, maxAgain = 7_776_000.0

    let addon: String, version: String
    let file: URL
    let store: RichStore
    let host: Host

    /// What is sent as `capabilities`: lower-case names, sorted, each once.
    static func names(_ capabilities: [String]) -> [String] {
        Array(Set(capabilities)).sorted()
    }

    /// True when a report is due: nothing was reported yet, the app, the add-on or what it draws changed, or the
    /// time to report again has come; and no wait after a failure is running.
    func isDue(_ capabilities: [String]) -> Bool {
        let kept = store.read(file), now = host.now().timeIntervalSince1970
        if let wait = J.d(kept, "retry_at"), now < wait, wait - now <= Self.maxWait { return false }
        guard J.s(kept, "app_version") == host.appVersion(), J.s(kept, "addon_version") == version,
              J.s(kept, "capabilities") == Self.names(capabilities).joined(separator: ","),
              let at = J.d(kept, "reported_at"), let again = J.d(kept, "again_after") else { return true }
        // (A clock set back counts as time passed)
        return now < at || now - at >= again
    }

    /// Reports when a report is due; one attempt (the caller's queue runs one at a time). After a failure the
    /// next attempt waits (a minute, doubling up to a day, or as long as the server asks), across launches.
    func reportIfDue(_ capabilities: [String], _ config: RichConfig, _ loader: RichLoader) {
        guard isDue(capabilities), var request = config.request("v1/sdk/addons", method: "POST") else { return }
        let names = Self.names(capabilities), app = host.appVersion()
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["addon": addon, "version": version, "app_version": app,
                                                                        "capabilities": names])
        let answer = loader.fetch(request, max: 4_096, any: true), now = host.now().timeIntervalSince1970
        let json = answer.data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        if answer.status == 200 {
            let again = J.d(json, "report_again_after_seconds") ?? 2_592_000
            store.write(["app_version": app, "addon_version": version, "capabilities": names.joined(separator: ","),
                         "reported_at": now, "again_after": min(Self.maxAgain, max(Self.minAgain, again))], file)
            return
        }
        if let code = J.s(J.o(json, "error"), "code"),
           [ClikgateError.invalidSdkKey, ClikgateError.sdkDisabled, ClikgateError.installationUnknown].contains(code) {
            host.report(code)
        }
        // Anything else (the installation isn't known yet, the key was refused, too many calls, a server or network
        // failure): nothing is remembered as reported, and the next attempt waits (a long wait the server asks
        // for counts as a quarter of an hour)
        var kept = store.read(file) ?? [:]
        let failures = min((J.i(kept, "failures") ?? 0) + 1, 12)
        kept["failures"] = failures
        // (A key Clikgate refuses waits an hour at least)
        let least = answer.status == 401 || answer.status == 403 ? 3_600 : min(RichLoader.retryAfter(answer.head), 900)
        kept["retry_at"] = now + min(Self.maxWait, max(least, 60 * Double(1 << (failures - 1))))
        store.write(kept, file)
    }
}

extension AddOnReport.Host {
    static let live = AddOnReport.Host(
        report: { Clikgate.shared.reportServerError(code: $0, feature: nil) },
        now: { Date() },
        appVersion: { (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0" }
    )
}
