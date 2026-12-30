import SwiftUI
import XCTest
@_spi(ClikgateEngage) import Clikgate
@testable import ClikgateGuidance

/// Clikgate Engage as the tests' add-on sees it.
@MainActor
final class FakeEngine: GuidanceEngine {
    var screen: String? = "home"
    var isTest = true
    var allowed = true
    var refused: Set<String> = []
    var events: [(String, [String: Any])] = []
    var begun = 0, ended = 0
    var drawnRoots: [[String: Any]] = []
    var tapped: ((String) -> Void)?

    func check(_ entry: [String: Any]) -> [String: Any]? {
        refused.contains((entry["id"] as? String) ?? "") ? nil : entry["message"] as? [String: Any]
    }
    func mayShow(_ entry: [String: Any], begin: Bool) -> Bool {
        if allowed, begin { begun += 1 }
        return allowed
    }
    func ended(_ entry: [String: Any]) { ended += 1 }
    func draw(_ root: [String: Any], of entry: [String: Any], width: CGFloat, tapped: @escaping (String) -> Void) -> GuidanceDrawn? {
        guard root["type"] as? String != "broken" else { return nil }
        drawnRoots.append(root)
        self.tapped = tapped
        return GuidanceDrawn(view: UIView(), height: 80, background: .systemBackground)
    }
    func words(_ id: String?, of entry: [String: Any]) -> String? { id.map { "<\($0)>" } ?? "Close" }
    func record(_ type: String, of entry: [String: Any], _ fields: [String: Any]) { events.append((type, fields)) }
}

@MainActor
final class GuidanceTests: XCTestCase {
    private var window: UIWindow!
    private var anchors: GuidanceAnchors!
    private var engine: FakeEngine!
    private var presenter: GuidancePresenter!
    private var button: UIView!

    override func setUp() async throws {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        window.isHidden = false
        anchors = GuidanceAnchors()
        engine = FakeEngine()
        presenter = GuidancePresenter(engine: engine, anchors: anchors) { [unowned self] in self.window }
        presenter.anchorWait = 0.3
        presenter.viewAfter = 0.05
        presenter.watchEvery = 0.05
        button = UIView(frame: CGRect(x: 40, y: 400, width: 120, height: 44))
        window.rootViewController?.view.addSubview(button)
        anchors.set(button, "deposit_button")
    }

    override func tearDown() async throws {
        presenter.dismiss("close")
        window.isHidden = true
        window = nil
    }

    private func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    private func message(_ format: String, anchor: String = "deposit_button", _ extra: [String: Any] = [:]) -> [String: Any] {
        var content: [String: Any] = ["schema_version": 2, "root": ["type": "container", "id": "root"],
                                      "anchor": ["name": anchor, "placement": "auto"], "dismiss": ["close_button": false, "tap_outside": true]]
        if format == "coach_marks" {
            content = ["schema_version": 2, "dismiss": ["close_button": false],
                       "steps": [["id": "s1", "anchor": ["name": "deposit_button"], "root": ["id": "r1"]],
                                 ["id": "s2", "anchor": ["name": "balance_card"], "root": ["id": "r2"]],
                                 ["id": "s3", "anchor": ["name": "help"], "root": ["id": "r3"]]],
                       "controls": ["next": "t_next", "back": "t_back", "skip": "t_skip", "done": "t_done", "counter": true]]
        }
        for (key, value) in extra { content[key] = value }
        return ["format": format, "screen": "home", "content": content]
    }

    private func entry(_ message: [String: Any], id: String = "iam_01JE0000000000000000000001") -> [String: Any] {
        ["id": id, "version": 2, "message": message]
    }

    @discardableResult
    private func show(_ message: [String: Any]) -> Bool {
        guard let content = GuidanceContent(message) else { return false }
        return presenter.show(content, entry: entry(message))
    }

    private func buttons(_ view: UIView?) -> [UIButton] {
        guard let view = view else { return [] }
        return (view as? UIButton).map { [$0] } ?? view.subviews.flatMap { buttons($0) }
    }

    // MARK: Anchors

    func testAnchorNames() {
        for good in ["deposit_button", "a", "b2_c", String(repeating: "a", count: 60)] { XCTAssertTrue(GuidanceAnchors.isName(good), good) }
        for bad in ["", "Deposit", "2go", "_x", "deposit-button", "deposit button", String(repeating: "a", count: 61), "dépôt"] {
            XCTAssertFalse(GuidanceAnchors.isName(bad), bad)
        }
        let view = UIView()
        view.clikgateAnchor = "Not A Name"
        XCTAssertNil(view.clikgateAnchor)
        view.clikgateAnchor = "pay_button"
        XCTAssertEqual(view.clikgateAnchor, "pay_button")
        view.clikgateAnchor = nil
        XCTAssertNil(view.clikgateAnchor)
    }

    func testAnAnchorIsOnTheScreenOnlyWhenItCanBeSeen() {
        XCTAssertEqual(anchors.frame("deposit_button", in: window), CGRect(x: 40, y: 400, width: 120, height: 44))
        XCTAssertNil(anchors.frame("renamed_button", in: window))
        button.isHidden = true
        XCTAssertNil(anchors.frame("deposit_button", in: window))
        button.isHidden = false
        button.superview?.alpha = 0
        XCTAssertNil(anchors.frame("deposit_button", in: window), "inside something see-through")
        button.superview?.alpha = 1
        button.frame.origin.y = 2_000
        XCTAssertNil(anchors.frame("deposit_button", in: window), "scrolled off the screen")
        button.frame = CGRect(x: 40, y: 400, width: 0, height: 44)
        XCTAssertNil(anchors.frame("deposit_button", in: window), "no size")
        button.frame = CGRect(x: 40, y: 400, width: 120, height: 44)
        button.removeFromSuperview()
        XCTAssertNil(anchors.frame("deposit_button", in: window))
        XCTAssertEqual(anchors.present(), [])
    }

    func testASwiftUIViewIsNamedWithoutChangingItsLayout() async {
        let plain = UIHostingController(rootView: Text("Deposit").padding(20))
        let named = UIHostingController(rootView: Text("Deposit").padding(20).clikgateAnchor("swiftui_deposit"))
        XCTAssertEqual(plain.sizeThatFits(in: CGSize(width: 300, height: 300)), named.sizeThatFits(in: CGSize(width: 300, height: 300)))
        window.rootViewController = named
        window.layoutIfNeeded()
        await wait(0.2)
        let frame = GuidanceAnchors.shared.frame("swiftui_deposit", in: window)
        XCTAssertNotNil(frame)
        XCTAssertGreaterThan(frame?.width ?? 0, 40)
    }

    // MARK: The message

    func testReadsTheThreeFormatsAndNothingElse() {
        XCTAssertEqual(GuidanceContent(message("tooltip", ["auto_dismiss_seconds": 5]))?.autoDismiss, 5)
        XCTAssertNil(GuidanceContent(message("spotlight", ["auto_dismiss_seconds": 5]))?.autoDismiss, "a spotlight never goes by itself")
        XCTAssertNil(GuidanceContent(message("tooltip", ["auto_dismiss_seconds": 120]))?.autoDismiss)
        XCTAssertEqual(GuidanceContent(message("tooltip"))?.closeButton, false)
        XCTAssertEqual(GuidanceContent(message("spotlight"))?.closeButton, true, "always a way out")
        XCTAssertEqual(GuidanceContent(message("coach_marks"))?.closeButton, true)
        XCTAssertEqual(GuidanceContent(message("coach_marks"))?.steps.count, 3)
        XCTAssertNil(GuidanceContent(message("dialog")))
        XCTAssertNil(GuidanceContent(message("tooltip", anchor: "Bad Name")))
        XCTAssertNil(GuidanceContent(message("coach_marks", ["steps": [["id": "s1", "anchor": ["name": "a"], "root": [:]]]])), "a tour has 2 to 5 steps")
    }

    // MARK: Placement

    func testTheBubbleStaysInsideTheWindowAndBesideItsAnchor() {
        let bounds = CGRect(x: 0, y: 47, width: 390, height: 763), size = CGSize(width: 320, height: 120)
        let low = GuidancePlace.make(anchor: CGRect(x: 300, y: 700, width: 80, height: 44), size: size, bounds: bounds, placement: 0, rightToLeft: false)
        XCTAssertEqual(low.side, 1, "no room below: above")
        XCTAssertEqual(low.frame.maxY, 690)
        XCTAssertLessThanOrEqual(low.frame.maxX, 378)
        XCTAssertEqual(low.frame.minX + low.arrow, 340, accuracy: 0.5, "the arrow is at the anchor")
        let high = GuidancePlace.make(anchor: CGRect(x: 10, y: 60, width: 60, height: 44), size: size, bounds: bounds, placement: 1, rightToLeft: false)
        XCTAssertEqual(high.side, 2, "asked above without room: below")
        XCTAssertGreaterThanOrEqual(high.frame.minX, 12)
        let side = GuidancePlace.make(anchor: CGRect(x: 10, y: 300, width: 40, height: 40), size: CGSize(width: 200, height: 100), bounds: bounds, placement: 4, rightToLeft: false)
        XCTAssertEqual(side.side, 4)
        XCTAssertEqual(side.frame.minX, 60)
        let turned = GuidancePlace.make(anchor: CGRect(x: 10, y: 300, width: 40, height: 40), size: CGSize(width: 200, height: 100), bounds: bounds, placement: 3, rightToLeft: true)
        XCTAssertEqual(turned.side, 4, "start is the right-hand side in a right-to-left app")
        for place in [low, high, side, turned] {
            XCTAssertTrue(bounds.contains(place.frame), "\(place)")
        }
        XCTAssertFalse(low.frame.intersects(CGRect(x: 300, y: 700, width: 80, height: 44)))
    }

    // MARK: Showing

    func testATooltipShowsAtItsAnchorAndCountsAsSeenAfterAMoment() async {
        XCTAssertTrue(show(message("tooltip")))
        XCTAssertNotNil(presenter.overlay?.superview)
        XCTAssertEqual(presenter.overlay?.dims, false)
        XCTAssertEqual(presenter.overlay?.bubble.frame.minY, 454, "below the anchor")
        XCTAssertTrue(engine.events.isEmpty)
        await wait(0.15)
        XCTAssertEqual(engine.events.map(\.0), ["inapp_view"])
        // The app under a tooltip stays usable; a tap outside closes it when the design says so
        XCTAssertNil(presenter.overlay?.hitTest(CGPoint(x: 300, y: 100), with: nil))
        await wait(0.05)
        XCTAssertFalse(presenter.isShowing)
        XCTAssertEqual(engine.events.last?.0, "inapp_dismiss")
        XCTAssertEqual(engine.ended, 1)
    }

    func testAMissingAnchorShowsNothingAndIsReportedOnce() async {
        XCTAssertTrue(show(message("tooltip", anchor: "renamed_button")))
        XCTAssertNil(presenter.overlay, "nothing while the anchor is looked for")
        await wait(0.5)
        XCTAssertFalse(presenter.isShowing)
        XCTAssertNil(presenter.overlay)
        XCTAssertEqual(engine.events.map(\.0), ["inapp_render_skipped"])
        XCTAssertEqual(engine.events.first?.1["reason"] as? String, "anchor_not_found")
        XCTAssertEqual(engine.events.first?.1["detail"] as? String, "renamed_button")
        XCTAssertEqual(engine.ended, 1)
        show(message("tooltip", anchor: "renamed_button"))
        await wait(0.5)
        XCTAssertEqual(engine.events.count, 1, "once for a message in a session")
    }

    func testAnAnchorThatAppearsWithinItsWaitIsFound() async {
        button.isHidden = true
        show(message("tooltip"))
        await wait(0.1)
        button.isHidden = false
        await wait(0.3)
        XCTAssertNotNil(presenter.overlay?.superview)
        XCTAssertTrue(engine.events.allSatisfy { $0.0 != "inapp_render_skipped" })
    }

    func testOneAtATimeAndOnlyWhenEngageAllows() {
        engine.allowed = false
        XCTAssertFalse(show(message("tooltip")))
        engine.allowed = true
        XCTAssertTrue(show(message("spotlight")))
        XCTAssertFalse(show(message("tooltip")), "never on top of another")
        XCTAssertEqual(engine.begun, 1)
    }

    func testASpotlightDimsAllButItsAnchorAndAlwaysHasAWayOut() async {
        show(message("spotlight", ["dismiss": ["close_button": false, "tap_outside": false]]))
        let overlay = presenter.overlay
        XCTAssertEqual(overlay?.dims, true)
        XCTAssertEqual(overlay?.accessibilityViewIsModal, true)
        // The dim takes a tap (the app under it isn't reached) and doesn't close; the anchor's hole lets it through
        XCTAssertTrue(overlay?.hitTest(CGPoint(x: 300, y: 100), with: nil) === overlay)
        await wait(0.05)
        XCTAssertTrue(presenter.isShowing)
        let close = buttons(overlay?.bubble).first
        XCTAssertEqual(close?.accessibilityLabel, "Close")
        XCTAssertGreaterThanOrEqual(close?.frame.width ?? 0, 44)
        XCTAssertGreaterThanOrEqual(close?.frame.height ?? 0, 44)
        XCTAssertNil(overlay?.hitTest(CGPoint(x: 100, y: 420), with: nil), "the lit-up part itself is reached")
        await wait(0.05)
        XCTAssertFalse(presenter.isShowing, "and the spotlight goes")
    }

    func testVoiceOversEscapeAlwaysCloses() {
        show(message("spotlight"))
        XCTAssertEqual(presenter.overlay?.accessibilityPerformEscape(), true)
        XCTAssertFalse(presenter.isShowing)
        XCTAssertEqual(engine.events.last?.1["how"] as? String, "back")
    }

    func testATooltipGoesAfterItsTime() async {
        show(message("tooltip", ["auto_dismiss_seconds": 3]))
        XCTAssertTrue(presenter.isShowing)
        // (Three seconds is the shortest a design may ask for)
        await wait(3.3)
        XCTAssertFalse(presenter.isShowing)
        XCTAssertEqual(engine.events.last?.1["how"] as? String, "auto")
    }

    func testItGoesWhenItsAnchorDoes() async {
        show(message("spotlight"))
        button.removeFromSuperview()
        await wait(0.2)
        XCTAssertFalse(presenter.isShowing)
        XCTAssertNil(presenter.overlay)
    }

    func testAButtonOfTheMessageClosesIt() {
        show(message("tooltip"))
        engine.tapped?("b1")
        XCTAssertFalse(presenter.isShowing)
        XCTAssertTrue(engine.events.allSatisfy { $0.0 != "inapp_dismiss" }, "Engage reported the tap already")
    }

    func testATourGoesStepByStepAndEndsAtAMissingAnchor() async {
        let card = UIView(frame: CGRect(x: 20, y: 100, width: 350, height: 90))
        window.rootViewController?.view.addSubview(card)
        anchors.set(card, "balance_card")
        show(message("coach_marks"))
        var titles = buttons(presenter.overlay?.bubble).compactMap { $0.title(for: .normal) }
        XCTAssertEqual(titles, ["<t_skip>", "<t_next>", "\u{2715}"], "no Back on the first step")
        await wait(0.1)
        buttons(presenter.overlay?.bubble).first { $0.title(for: .normal) == "<t_next>" }?.sendActions(for: .touchUpInside)
        XCTAssertEqual(presenter.step, 1)
        titles = buttons(presenter.overlay?.bubble).compactMap { $0.title(for: .normal) }
        XCTAssertEqual(titles, ["<t_skip>", "<t_back>", "<t_next>", "\u{2715}"])
        XCTAssertEqual(engine.drawnRoots.last?["id"] as? String, "r2")
        await wait(0.1)
        buttons(presenter.overlay?.bubble).first { $0.title(for: .normal) == "<t_back>" }?.sendActions(for: .touchUpInside)
        XCTAssertEqual(presenter.step, 0)
        buttons(presenter.overlay?.bubble).first { $0.title(for: .normal) == "<t_next>" }?.sendActions(for: .touchUpInside)
        buttons(presenter.overlay?.bubble).first { $0.title(for: .normal) == "<t_next>" }?.sendActions(for: .touchUpInside)
        // The third step's anchor ("help") isn't on the screen: the tour ends there and says so
        await wait(0.5)
        XCTAssertFalse(presenter.isShowing)
        let skipped = engine.events.first { $0.0 == "inapp_render_skipped" }
        XCTAssertEqual(skipped?.1["slide_id"] as? String, "s3")
        XCTAssertEqual(skipped?.1["detail"] as? String, "help")
        XCTAssertEqual(engine.events.filter { $0.0 == "inapp_view" }.count, 1)
        XCTAssertEqual(Set(engine.events.filter { $0.0 == "inapp_slide_view" }.compactMap { $0.1["slide_id"] as? String }), ["s1", "s2"])
    }

    func testSkipEndsATour() {
        let card = UIView(frame: CGRect(x: 20, y: 100, width: 350, height: 90))
        window.rootViewController?.view.addSubview(card)
        anchors.set(card, "balance_card")
        show(message("coach_marks"))
        buttons(presenter.overlay?.bubble).first { $0.title(for: .normal) == "<t_skip>" }?.sendActions(for: .touchUpInside)
        XCTAssertFalse(presenter.isShowing)
        XCTAssertEqual(engine.events.last?.1["how"] as? String, "skip")
        XCTAssertEqual(engine.events.last?.1["slide_id"] as? String, "s1")
    }

    // MARK: Clikgate

    private final class Net: @unchecked Sendable {
        let lock = NSLock()
        var requests: [URLRequest] = []
        var answers: [String: (Int, String, [String: String])] = [:]
        var now = Date(timeIntervalSince1970: 1_798_000_000)
        var key = "cg_sdk_test_abc"
        var host: GuidanceCenter.Host {
            GuidanceCenter.Host(
                context: { [self] in
                    ClikgateRequestContext(installationId: "0b0e7a2c-1111-4222-8333-444455556666", sdkKey: lock.withLock { key }, environment: "sandbox",
                                           apiBaseUrl: URL(string: "https://sdk.example.test")!, identityToken: "secret-token", customerUserId: "user_8841",
                                           sdkVersion: "ios/2.3.0", nativeSdkVersion: nil)
                },
                transport: { [self] req in
                    lock.withLock {
                        requests.append(req)
                        let (status, body, headers) = answers[req.url?.path ?? ""] ?? (500, "{}", [:])
                        return (Data(body.utf8), HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
                    }
                },
                now: { [self] in lock.withLock { now } }, appVersion: { "3.4.1" })
        }
        func count(_ path: String) -> Int { lock.withLock { requests.filter { $0.url?.path == path }.count } }
    }

    func testTheListIsFetchedSparinglyAndTheFirstFittingMessageShows() async throws {
        let net = Net()
        let other = entry(message("tooltip", ["anchor": ["name": "deposit_button"]]).merging(["screen": "settings"]) { $1 }, id: "iam_other")
        let refused = entry(message("tooltip"), id: "iam_refused")
        let mine = entry(message("spotlight"), id: "iam_mine")
        let body = String(decoding: try JSONSerialization.data(withJSONObject: ["messages": [other, refused, mine], "refresh_seconds": 300]), as: UTF8.self)
        net.answers["/v1/sdk/guidance/manifest"] = (200, body, ["ETag": "\"m1\""])
        engine.refused = ["iam_refused"]
        engine.isTest = false
        let center = GuidanceCenter(engine: engine, presenter: presenter, anchors: anchors, host: net.host)
        await center.fetch()
        await center.fetch()
        XCTAssertEqual(net.count("/v1/sdk/guidance/manifest"), 1, "not again before its time")
        XCTAssertNil(net.requests.first?.value(forHTTPHeaderField: "Clikgate-Identity-Token"))
        center.evaluate()
        XCTAssertEqual(presenter.overlay?.dims, true, "the one for this screen that Engage accepted")
        net.lock.withLock { net.now = net.now.addingTimeInterval(301) }
        await center.fetch()
        XCTAssertEqual(net.requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"m1\"")
    }

    func testAnchorsAreReportedInTestModeOnlyAndSparingly() async {
        let net = Net()
        net.answers["/v1/sdk/guidance/anchors"] = (200, "{\"recorded\":1}", [:])
        let center = GuidanceCenter(engine: engine, presenter: presenter, anchors: anchors, host: net.host)
        await center.reportAnchors()
        await center.reportAnchors()
        XCTAssertEqual(net.count("/v1/sdk/guidance/anchors"), 1, "unchanged: not again")
        let sent = (net.requests.last?.httpBody).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        XCTAssertEqual(sent?["app_version"] as? String, "3.4.1")
        XCTAssertEqual((sent?["screens"] as? [[String: Any]])?.first?["screen"] as? String, "home")
        XCTAssertEqual((sent?["screens"] as? [[String: Any]])?.first?["anchors"] as? [String], ["deposit_button"])
        let card = UIView(frame: CGRect(x: 20, y: 100, width: 350, height: 90))
        window.rootViewController?.view.addSubview(card)
        anchors.set(card, "balance_card")
        await center.reportAnchors()
        XCTAssertEqual(net.count("/v1/sdk/guidance/anchors"), 1, "at most once a minute for a screen")
        net.lock.withLock { net.now = net.now.addingTimeInterval(61) }
        await center.reportAnchors()
        XCTAssertEqual(net.count("/v1/sdk/guidance/anchors"), 2)
        // A live key's app reports nothing
        let live = Net()
        live.key = "cg_sdk_live_abc"
        engine.isTest = false
        let quiet = GuidanceCenter(engine: engine, presenter: presenter, anchors: anchors, host: live.host)
        await quiet.reportAnchors()
        engine.isTest = true
        await quiet.reportAnchors()
        XCTAssertEqual(live.count("/v1/sdk/guidance/anchors"), 0)
    }

    func testWithoutEngagesWayInTheAddOnStaysOff() {
        XCTAssertNil(ClikgateGuidance.engine)
        XCTAssertFalse(ClikgateGuidance.install())
        XCTAssertNil(ClikgateGuidance.center)
    }
}
