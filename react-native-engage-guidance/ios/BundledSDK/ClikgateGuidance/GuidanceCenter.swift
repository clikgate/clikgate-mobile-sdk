import Foundation
import UIKit
@_spi(ClikgateEngage) import ClikgateReactNative

/// The guidance add-on's own calls to Clikgate and its choice of what to show: the list of guidance messages for
/// this installation (`GET /v1/sdk/guidance/manifest`), handed to Clikgate Engage as it comes, and, in an app with
/// a test key only, the names of the anchors each screen has (`POST /v1/sdk/guidance/anchors`) for the dashboard's
/// list. Both follow the Clikgate SDK's own rules (nothing before `configure`, after an opt-out or before the
/// installation is registered) and say which installation asks, never who uses it.
///
/// The list is asked for once after each answer to Engage's own manifest call (the app opened, or Clikgate said
/// something changed), so never more often than Engage asks, and not at all while Engage may not. After a call
/// that failed the next waits a minute, then twice as long each time, to an hour (and at least what `Retry-After`
/// asks, to a quarter of an hour); a refused key or a switched-off organisation waits the hour. A failed call is
/// never tried again by itself: the next one follows Engage's next answer, so the add-on keeps Engage's pace in
/// Low Data Mode too.
@MainActor
final class GuidanceCenter {
    /// Anchors are reported once a minute at most.
    static let anchorEvery = 60.0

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
    /// Engage's last manifest answer the list was asked for; `due`: the list is owed a call.
    private var seen: Date?
    private var due = false
    private var failures = 0
    private var nextFetch = Date.distantPast
    private var fetching = false
    /// True in an app with a test key (known from the first call on).
    private var isTest = false
    private var anchorsDirty = true, changing = false
    private var lastScreen: String?
    private var looking = false
    /// What was last reported (the screen and its names), and when.
    private var reported = ""
    private var reportedAt = Date.distantPast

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
            // (Only that message is read again; one that ended is at its first step for the next reading. One
            // that no longer passes Engage's check leaves)
            guard self.presenter.isShowing, let at = self.ids.firstIndex(of: id) else { return }
            if !self.engine.again((self.entries[at] as? [String: Any]) ?? [:]) {
                DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.presenter.dismiss(nil) } }
            }
        }
        // What the last launch kept shows offline, each message checked again by Engage; its `ETag` goes with the
        // first call, so an unchanged list isn't downloaded again
        if let file = host.file, let kept = GuidanceHost.read(file) as? [String: Any] {
            etag = kept["etag"] as? String
            use((kept["messages"] as? [Any]) ?? [])
        }
    }

    private func use(_ list: [Any]) {
        entries = Array(list.prefix(50))
        ids = entries.compactMap { ($0 as? [String: Any])?["id"] as? String }
        docs.clear()
        let docs = self.docs
        engine.set(entries) { docs.turn($0) }
    }

    /// A view was named or un-named: looked at once, a moment later (a screen names its views one after another).
    func anchorsChanged() {
        guard !changing else { return }
        changing = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.changing = false
                self?.refresh(changed: true)
            }
        }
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
        if changed || screen != lastScreen {
            presenter.screenChanged()
            anchorsDirty = true
        }
        lastScreen = screen
        // Engage's manifest call was answered since the list was last asked for: the list is owed one call
        if let checked = engine.checked, checked != seen {
            seen = checked
            due = true
        }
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

    /// One call when the list is owed one and no wait runs, never two at once. An unchanged list (`304`) keeps
    /// what there is.
    func fetch() {
        let now = host.now()
        guard due, !fetching, now >= nextFetch else { return }
        fetching = true
        due = false
        host.context { [self] ctx in
            // The SDK may not call Clikgate now: asked again after Engage's next answer
            guard let ctx = ctx else { return fetching = false }
            isTest = ctx.sdkKey.hasPrefix("cg_sdk_test_")
            var req = GuidanceHost.request(ctx, "v1/sdk/guidance/manifest", nil)
            req.setValue(etag, forHTTPHeaderField: "If-None-Match")
            host.transport(req) { [self] data, http in
                fetching = false
                let status = http?.statusCode ?? 0
                let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                if status == 200, let json = json {
                    use((json["messages"] as? [Any]) ?? [])
                    etag = http?.value(forHTTPHeaderField: "ETag")
                    var kept: [String: Any] = ["messages": entries]
                    kept["etag"] = etag
                    if let file = host.file { GuidanceHost.write(kept, file) }
                }
                if status == 200 || status == 304 { return failures = 0 }
                var wait = 3_600.0
                if status == 401 || status == 403 {
                    // A key Clikgate refuses (the SDK is told, as for its own calls), or guidance switched off for
                    // the organisation (nothing to show): no hurry to ask again
                    if let code = (json?["error"] as? [String: Any])?["code"] as? String,
                       code == ClikgateError.invalidSdkKey || code == ClikgateError.sdkDisabled { host.report(code) }
                    if status == 403 {
                        use([])
                        etag = nil
                        if let file = host.file { try? FileManager.default.removeItem(at: file) }
                    }
                } else {
                    // No answer, or a failure: the wait grows each time
                    failures = min(failures + 1, 7)
                    wait = min(wait, 60 * Double(1 << (failures - 1)))
                }
                nextFetch = now.addingTimeInterval(max(wait, GuidanceHost.retryAfter(http)))
            }
        }
    }

    /// Test mode only (an app with a test key): the screen's anchors, when they changed, at most once a minute.
    /// Nothing is looked at in an app with a live key, or while the anchors are as they were.
    func reportAnchors() {
        guard isTest, anchorsDirty, let screen = engine.screen, !screen.isEmpty else { return }
        let now = host.now()
        guard now.timeIntervalSince(reportedAt) >= Self.anchorEvery else { return }
        anchorsDirty = false
        let names = Array(anchors.present(in: window()).prefix(100))
        let all = screen + "|" + names.joined(separator: ",")
        if reported == all { return }
        reported = all
        reportedAt = now
        host.context { [host] ctx in
            guard let ctx = ctx, ctx.sdkKey.hasPrefix("cg_sdk_test_") else { return }
            let req = GuidanceHost.request(ctx, "v1/sdk/guidance/anchors", ["app_version": host.appVersion(), "screens": [["screen": screen, "anchors": names]]])
            host.transport(req) { _, _ in }
        }
    }
}
