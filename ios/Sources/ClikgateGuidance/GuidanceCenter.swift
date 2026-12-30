import Foundation
import UIKit
@_spi(ClikgateEngage) import Clikgate

/// The guidance add-on's own calls to Clikgate and its choice of what to show: the list of guidance messages for
/// this installation (`GET /v1/sdk/guidance/manifest`), and, in an app with a test key only, the names of the
/// anchors each screen has (`POST /v1/sdk/guidance/anchors`) for the dashboard's list. Both follow the Clikgate
/// SDK's own rules (nothing before `configure`, after an opt-out or before the installation is registered) and
/// say which installation asks, never who uses it.
@MainActor
final class GuidanceCenter {
    struct Host: Sendable {
        var context: @Sendable () async throws -> ClikgateRequestContext
        var transport: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)
        var now: @Sendable () -> Date
        var appVersion: @Sendable () -> String
    }

    /// The list is asked for at most this often, whatever the server says; anchors of a screen once a minute.
    static let minRefresh = 60.0, maxRefresh = 86_400.0, anchorEvery = 60.0

    private let engine: GuidanceEngine
    private let presenter: GuidancePresenter
    private let anchors: GuidanceAnchors
    private let host: Host
    private var entries: [[String: Any]] = []
    private var etag: String?
    private var nextFetch = Date.distantPast
    private var fetching = false
    /// What was last reported for each screen, and when.
    private var reported: [String: (names: [String], at: Date)] = [:]

    init(engine: GuidanceEngine, presenter: GuidancePresenter, anchors: GuidanceAnchors? = nil, host: Host) {
        self.engine = engine
        self.presenter = presenter
        self.anchors = anchors ?? .shared
        self.host = host
    }

    /// The app opened, its screen changed or its anchors did: the list is refreshed when that is due, the screen's
    /// anchors are reported (Test mode), and the first message that fits is shown.
    func refresh() {
        Task {
            await fetch()
            await reportAnchors()
            evaluate()
        }
    }

    /// Shows the first message of the list, in the server's order, that is for this screen, passes Engage's check
    /// and may show now. One at a time.
    func evaluate() {
        guard !presenter.isShowing else { return }
        for entry in entries {
            guard let message = engine.check(entry), let content = GuidanceContent(message),
                  content.screen == nil || content.screen == engine.screen, engine.mayShow(entry, begin: false) else { continue }
            if presenter.show(content, entry: entry) { return }
        }
    }

    private func request(_ ctx: ClikgateRequestContext, _ path: String, _ method: String) -> URLRequest {
        var req = URLRequest(url: ctx.apiBaseUrl.appendingPathComponent(path))
        req.httpMethod = method
        req.timeoutInterval = 20
        req.setValue(ctx.sdkKey, forHTTPHeaderField: "Clikgate-SDK-Key")
        req.setValue(ctx.sdkVersion, forHTTPHeaderField: "Clikgate-SDK-Version")
        req.setValue(ctx.nativeSdkVersion, forHTTPHeaderField: "Clikgate-SDK-Native-Version")
        req.setValue(ctx.installationId, forHTTPHeaderField: "Clikgate-Installation-Id")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return req
    }

    /// One call when the list is due, never two at once. An unchanged list (`304`) keeps what there is; a failure
    /// or a refusal waits (five minutes, or what the server asks, to a quarter of an hour) before the next.
    func fetch() async {
        let now = host.now()
        guard !fetching, now >= nextFetch, let ctx = try? await host.context() else { return }
        fetching = true
        defer { fetching = false }
        var req = request(ctx, "v1/sdk/guidance/manifest", "GET")
        req.setValue(etag, forHTTPHeaderField: "If-None-Match")
        var wait = 300.0
        if let (data, http) = try? await host.transport(req) {
            if http.statusCode == 200, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                entries = ((json["messages"] as? [Any]) ?? []).prefix(50).compactMap { $0 as? [String: Any] }
                etag = http.value(forHTTPHeaderField: "ETag")
                wait = (json["refresh_seconds"] as? NSNumber)?.doubleValue ?? wait
            } else if http.statusCode == 403 {
                // Switched off for the organisation: nothing to show, and no hurry to ask again
                entries = []
                wait = 3_600
            }
            // (However long an answer asks for, a quarter of an hour at most; a wait that isn't a number is none)
            if let asked = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init), asked.isFinite, asked > 0 { wait = max(wait, min(asked, 900)) }
        }
        nextFetch = now.addingTimeInterval(min(Self.maxRefresh, max(Self.minRefresh, wait)))
    }

    /// Test mode only: the screen's anchors, when they changed, at most once a minute for a screen.
    func reportAnchors() async {
        guard engine.isTest, let screen = engine.screen, !screen.isEmpty else { return }
        let names = Array(anchors.present().prefix(100)), now = host.now()
        if let last = reported[screen], last.names == names || now.timeIntervalSince(last.at) < Self.anchorEvery { return }
        guard let ctx = try? await host.context(), ctx.sdkKey.hasPrefix("cg_sdk_test_") else { return }
        reported[screen] = (names, now)
        if reported.count > 50 { reported = [screen: (names, now)] }
        var req = request(ctx, "v1/sdk/guidance/anchors", "POST")
        req.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["app_version": host.appVersion(),
                                                                    "screens": [["screen": screen, "anchors": names]]])
        _ = try? await host.transport(req)
    }
}
