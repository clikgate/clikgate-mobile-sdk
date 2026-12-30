import Foundation
import UIKit
@_spi(ClikgateEngage) import Clikgate

/// The guidance add-on's own calls to Clikgate and its choice of what to show: the list of guidance messages for
/// this installation (`GET /v1/sdk/guidance/manifest`), handed to Clikgate Engage as it comes, and, in an app with
/// a test key only, the names of the anchors each screen has (`POST /v1/sdk/guidance/anchors`) for the dashboard's
/// list. Both follow the Clikgate SDK's own rules (nothing before `configure`, after an opt-out or before the
/// installation is registered) and say which installation asks, never who uses it.
@MainActor
final class GuidanceCenter {
    /// The list is asked for at most this often, whatever the server says; anchors of a screen once a minute.
    static let minRefresh = 60.0, maxRefresh = 86_400.0, anchorEvery = 60.0

    private let engine: GuidanceEngine
    private let presenter: GuidancePresenter
    private let anchors: GuidanceAnchors
    private let host: GuidanceHost
    /// The app's window in front (for a host's own anchors).
    var window: () -> UIWindow? = { nil }
    let docs = GuidanceDocs()
    /// The list as Clikgate sent it, and its messages' IDs in its order.
    private var entries: [Any] = []
    private var ids: [String] = []
    private var etag: String?
    private var nextFetch = Date.distantPast
    private var fetching = false
    private var lastScreen: String?
    private var looking = false
    /// What was last reported for each screen, and when.
    private var reported: [String: (names: [String], at: Date)] = [:]

    init(engine: GuidanceEngine, presenter: GuidancePresenter, anchors: GuidanceAnchors? = nil, host: GuidanceHost) {
        self.engine = engine
        self.presenter = presenter
        self.anchors = anchors ?? .shared
        self.host = host
        // Engage read the messages (again): a moment later, once it has them, the first that fits is shown
        let look: @MainActor @Sendable () -> Void = { [weak self] in self?.lookSoon() }
        docs.onRead = { DispatchQueue.main.async { MainActor.assumeIsolated(look) } }
        presenter.onStep = { [weak self] id, step in
            guard let self = self else { return }
            self.docs.setStep(id, step)
            self.hand(redraw: step > 0 || self.presenter.isShowing ? id : nil)
        }
        // What the last launch kept shows offline, each message checked again by Engage
        if let file = host.file, let kept = GuidanceHost.read(file) as? [Any] { use(kept) }
    }

    private func use(_ list: [Any]) {
        entries = Array(list.prefix(50))
        ids = entries.compactMap { ($0 as? [String: Any])?["id"] as? String }
        docs.keep(ids)
        hand(redraw: nil)
    }

    private func hand(redraw: String?) {
        let docs = self.docs
        engine.set(entries, redraw: redraw) { docs.turn($0) }
    }

    private func lookSoon() {
        guard !looking else { return }
        looking = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated {
                self?.looking = false
                self?.evaluate()
            }
        }
    }

    /// The app opened, or a second passed: when the screen or its anchors changed, a message that missed its anchor
    /// may be tried again; the list is refreshed when that is due, the screen's anchors are reported (Test mode),
    /// and the first message that fits is shown.
    func refresh(changed: Bool = false) {
        let screen = engine.screen
        if changed || screen != lastScreen { presenter.screenChanged() }
        lastScreen = screen
        fetch()
        reportAnchors()
        evaluate()
    }

    /// Shows the first message of the list, in the server's order, that is for this screen and may show now. One
    /// at a time.
    func evaluate() {
        guard !presenter.isShowing else { return }
        let screen = engine.screen
        for id in ids {
            guard let content = docs.content(id), content.screen == nil || content.screen == screen else { continue }
            if presenter.show(content, id: id) { return }
        }
    }

    /// One call when the list is due, never two at once. An unchanged list (`304`) keeps what there is; a failure
    /// or a refusal waits (five minutes, or what the server asks, to a quarter of an hour) before the next.
    func fetch() {
        let now = host.now()
        guard !fetching, now >= nextFetch else { return }
        fetching = true
        host.context { [self] ctx in
            guard let ctx = ctx else {
                // The SDK may not call Clikgate now: asked again in a minute
                fetching = false
                return nextFetch = now.addingTimeInterval(Self.minRefresh)
            }
            var req = GuidanceHost.request(ctx, "v1/sdk/guidance/manifest", nil)
            req.setValue(etag, forHTTPHeaderField: "If-None-Match")
            host.transport(req) { [self] data, http in
                fetching = false
                var wait = 300.0
                if http?.statusCode == 200, let json = data.flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] {
                    use((json["messages"] as? [Any]) ?? [])
                    if let file = host.file { GuidanceHost.write(entries, file) }
                    etag = http?.value(forHTTPHeaderField: "ETag")
                    wait = (json["refresh_seconds"] as? NSNumber)?.doubleValue ?? wait
                } else if http?.statusCode == 403 {
                    // Switched off for the organisation: nothing to show, and no hurry to ask again
                    use([])
                    if let file = host.file { try? FileManager.default.removeItem(at: file) }
                    wait = 3_600
                }
                wait = max(wait, GuidanceHost.retryAfter(http))
                nextFetch = now.addingTimeInterval(min(Self.maxRefresh, max(Self.minRefresh, wait)))
            }
        }
    }

    /// Test mode only (an app with a test key): the screen's anchors, when they changed, at most once a minute for
    /// a screen.
    func reportAnchors() {
        guard let screen = engine.screen, !screen.isEmpty else { return }
        let names = Array(anchors.present(in: window()).prefix(100)), now = host.now()
        if let last = reported[screen], last.names == names || now.timeIntervalSince(last.at) < Self.anchorEvery { return }
        // (Noted first: an app with a live key, or one that may not call Clikgate, isn't asked again every second)
        reported[screen] = (names, now)
        if reported.count > 50 { reported = [screen: (names, now)] }
        host.context { [host] ctx in
            guard let ctx = ctx, ctx.sdkKey.hasPrefix("cg_sdk_test_") else { return }
            let req = GuidanceHost.request(ctx, "v1/sdk/guidance/anchors", ["app_version": host.appVersion(), "screens": [["screen": screen, "anchors": names]]])
            host.transport(req) { _, _ in }
        }
    }
}
