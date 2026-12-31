import SwiftUI
import XCTest
@_spi(ClikgateEngage) import Clikgate
@testable import ClikgateGuidance

/// Clikgate Engage as the tests' add-on sees it: it "draws" a place 80 points tall a moment after it is asked.
@MainActor
final class FakeEngine: GuidanceEngine {
    var screen: String? = "home"
    var allowed = true
    var draws = true
    var events: [(String, [String: Any])] = []
    var begun = 0
    var sets: [Int] = []
    var agains: [String] = []
    /// When Engage's own manifest call was last answered, and how often the add-on looked.
    var answered: Date?
    var looks = 0
    var checked: Date? { looks += 1; return answered }
    var turn: (@Sendable ([String: Any]) -> [String: Any]?)?
    var places: [String] = []
    var heights: [(@MainActor (CGFloat) -> Void)] = []

    func set(_ entries: [Any], turn: @escaping @Sendable ([String: Any]) -> [String: Any]?) {
        sets.append(entries.count)
        self.turn = turn
        // (As Engage does: every entry's document, taken as checked, goes through `turn`. An entry of the API's
        // own list carries its document as the text that was signed)
        for entry in entries {
            let listed = entry as? [String: Any]
            let text = (listed?["signed"] as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } as? [String: Any]
            _ = turn((listed?["doc"] as? [String: Any]) ?? text ?? [:])
        }
    }
    /// (What Engage answers when asked to read an entry again)
    var passes = true
    func again(_ entry: [String: Any]) -> Bool {
        agains.append((entry["id"] as? String) ?? "")
        return passes
    }
    func mayShow(_ id: String, begin: Bool) -> Bool {
        if allowed, begin { begun += 1 }
        return allowed
    }
    func place(_ key: String, onHeight: @escaping @MainActor (CGFloat) -> Void) -> UIView {
        places.append(key)
        heights.append(onHeight)
        if draws { DispatchQueue.main.async { MainActor.assumeIsolated { onHeight(80) } } }
        return UIView()
    }
    func record(_ type: String, _ id: String, _ fields: [String: Any]) { events.append((type, fields)) }
}

@MainActor
final class GuidanceTests: XCTestCase {
    private var window: UIWindow!
    private var anchors: GuidanceAnchors!
    private var engine: FakeEngine!
    private var presenter: GuidancePresenter!
    private var button: UIView!
    private let id = "iam_01JE0000000000000000000001", other = "iam_01JE0000000000000000000002"

    override func setUp() async throws {
        window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        window.isHidden = false
        anchors = GuidanceAnchors()
        engine = FakeEngine()
        presenter = GuidancePresenter(engine: engine, anchors: anchors) { [unowned self] in self.window }
        presenter.anchorWait = 0.3
        presenter.seenAfter = 0.05
        presenter.watchEvery = 0.05
        presenter.drawWait = 0.3
        presenter.languages = { ["en-NG"] }
        button = UIView(frame: CGRect(x: 40, y: 400, width: 120, height: 44))
        window.rootViewController?.view.addSubview(button)
        anchors.set(button, "deposit_button")
    }

    override func tearDown() async throws {
        presenter.dismiss(nil)
        window.isHidden = true
        window = nil
    }

    private func wait(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }

    private func message(_ format: String, anchor: String = "deposit_button", _ extra: [String: Any] = [:]) -> [String: Any] {
        var content: [String: Any] = ["schema_version": 2, "design_mode": "match_app", "root": ["type": "container", "id": "root"],
                                      "anchor": ["name": anchor, "placement": "auto"], "dismiss": ["close_button": false, "tap_outside": true]]
        if format == "coach_marks" {
            content = ["schema_version": 2, "dismiss": ["close_button": false],
                       "steps": [["id": "s1", "anchor": ["name": "deposit_button"], "root": ["id": "r1"]],
                                 ["id": "s2", "anchor": ["name": "balance_card"], "root": ["id": "r2"]],
                                 ["id": "s3", "anchor": ["name": "help"], "root": ["id": "r3"]]],
                       "controls": ["next": "t_next", "back": "t_back", "skip": "t_skip", "done": "t_done", "counter": true]]
        }
        for (key, value) in extra { content[key] = value }
        return ["format": format, "screen": "home", "content": content, "default_language": "fr",
                "translations": ["en": ["t_next": "Next one", "t_skip": "Skip tour"], "fr": ["t_next": "Suivant", "t_back": "Retour", "t_skip": "Passer"]]]
    }

    @discardableResult
    private func show(_ message: [String: Any], id shown: String? = nil) -> Bool {
        guard let content = GuidanceContent(message) else { return false }
        return presenter.show(content, id: shown ?? id)
    }

    private func buttons(_ view: UIView?) -> [UIButton] {
        guard let view = view else { return [] }
        return (view as? UIButton).map { [$0] } ?? view.subviews.flatMap { buttons($0) }
    }

    /// A tap on the bubble's button with `title` (the tests run without an app to send the action through).
    private func tap(_ title: String) {
        guard buttons(presenter.overlay?.bubble).contains(where: { $0.title(for: .normal) == title }) else { return XCTFail("no button \(title)") }
        if title == "\u{2715}" { presenter.closeTapped() }
        else if title.contains("kip") || title == "Passer" { presenter.skipTapped() }
        else if title == "Retour" { presenter.backTapped() }
        else { presenter.nextTapped() }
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
        let tour = GuidanceContent(message("coach_marks"))
        XCTAssertEqual(tour?.word("t_next", ["en-NG"]), "Next one")
        XCTAssertEqual(tour?.word("t_back", ["en-NG"]), "Retour", "the message's own language")
        XCTAssertNil(tour?.word("t_done", ["en-NG"]))
        XCTAssertNil(tour?.word(nil, ["en"]))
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

    func testATooltipShowsAtItsAnchorOnceEngageDrewIt() async {
        XCTAssertTrue(show(message("tooltip")))
        XCTAssertEqual(engine.places, ["cg_g_iam_01je0000000000000000000001"], "Engage draws it in a place of its own")
        XCTAssertFalse(presenter.isUp)
        XCTAssertEqual(engine.begun, 0)
        await wait(0.1)
        XCTAssertTrue(presenter.isUp)
        XCTAssertEqual(engine.begun, 1, "counted as one of the session's pop-ups when it comes up")
        XCTAssertNotNil(presenter.overlay?.superview)
        XCTAssertEqual(presenter.overlay?.dims, false)
        XCTAssertEqual(presenter.overlay?.bubble.frame.minY, 454, "below the anchor")
        XCTAssertEqual(presenter.overlay?.bubble.frame.height, 80)
        await wait(0.1)
        XCTAssertTrue(engine.events.isEmpty, "the view is Engage's to count")
        // The app under a tooltip stays usable; a tap outside closes it when the design says so
        XCTAssertNil(presenter.overlay?.hitTest(CGPoint(x: 300, y: 100), with: nil))
        await wait(0.05)
        XCTAssertFalse(presenter.isShowing)
        XCTAssertEqual(engine.events.map(\.0), ["inapp_dismiss"])
        XCTAssertEqual(engine.events.last?.1["reason"] as? String, "tap_outside")
    }

    func testWhenEngageDrawsNothingNothingShows() async {
        engine.draws = false
        show(message("tooltip"))
        await wait(0.5)
        XCTAssertFalse(presenter.isShowing)
        XCTAssertNil(presenter.overlay)
        XCTAssertEqual(engine.begun, 0)
        XCTAssertTrue(engine.events.isEmpty)
        // Not asked for again every second while the screen stays as it is
        XCTAssertFalse(show(message("tooltip")))
        XCTAssertEqual(engine.places.count, 1)
        presenter.screenChanged()
        XCTAssertTrue(show(message("tooltip")))
    }

    func testAMessageThatWasUpDoesNotComeBackInTheSession() async {
        // (The organisation allows several pop-ups in a session: Engage would say yes again)
        show(message("tooltip", ["dismiss": ["close_button": true]]))
        await wait(0.1)
        XCTAssertTrue(presenter.isUp)
        tap("\u{2715}")
        XCTAssertFalse(presenter.isShowing)
        XCTAssertEqual(engine.events.last?.1["reason"] as? String, "close_button", "Engage's own word for it")
        XCTAssertFalse(show(message("tooltip")), "closed: not back a second later")
        presenter.screenChanged()
        XCTAssertFalse(show(message("tooltip")), "nor on the next screen")
        XCTAssertEqual(engine.begun, 1, "one of the session's pop-ups, once")
        XCTAssertEqual(engine.places.count, 1)
        // The same after it went by itself, and after a finished tour
        presenter = GuidancePresenter(engine: engine, anchors: anchors) { [unowned self] in self.window }
        presenter.seenAfter = 0.05
        show(message("coach_marks", ["steps": [["id": "s1", "anchor": ["name": "deposit_button"], "root": ["id": "r1"]],
                                               ["id": "s2", "anchor": ["name": "deposit_button"], "root": ["id": "r2"]]]]))
        await wait(0.1)
        tap("Next one")
        tap("Done")
        XCTAssertFalse(show(message("coach_marks")), "a finished tour doesn't start again")
        XCTAssertEqual(engine.begun, 2)
    }

    func testItGoesWhenEngageTakesTheMessageDown() async {
        show(message("spotlight"))
        await wait(0.1)
        XCTAssertTrue(presenter.isUp)
        // One of the message's own buttons closed it: Engage told Clikgate already
        engine.heights.last?(0)
        XCTAssertFalse(presenter.isShowing)
        XCTAssertTrue(engine.events.isEmpty)
    }

    func testAMissingAnchorShowsNothingAndIsReportedOnce() async {
        XCTAssertTrue(show(message("tooltip", anchor: "renamed_button")))
        XCTAssertNil(presenter.overlay, "nothing while the anchor is looked for")
        await wait(0.5)
        XCTAssertFalse(presenter.isShowing)
        XCTAssertNil(presenter.overlay)
        XCTAssertEqual(engine.places, [], "Engage wasn't asked to draw it")
        XCTAssertEqual(engine.events.map(\.0), ["inapp_render_skipped"])
        XCTAssertEqual(engine.events.first?.1["reason"] as? String, "anchor_not_found")
        XCTAssertEqual(engine.events.first?.1["detail"] as? String, "renamed_button")
        XCTAssertFalse(show(message("tooltip", anchor: "renamed_button")), "not tried again on the same screen")
        presenter.screenChanged()
        XCTAssertTrue(show(message("tooltip", anchor: "renamed_button")))
        await wait(0.5)
        XCTAssertEqual(engine.events.count, 1, "told once for a message in a session")
    }

    func testAnAnchorThatAppearsWithinItsWaitIsFound() async {
        button.isHidden = true
        show(message("tooltip"))
        await wait(0.1)
        button.isHidden = false
        await wait(0.3)
        XCTAssertTrue(presenter.isUp)
        XCTAssertTrue(engine.events.isEmpty)
    }

    func testOneAtATimeAndOnlyWhenEngageAllows() async {
        engine.allowed = false
        XCTAssertFalse(show(message("tooltip")))
        engine.allowed = true
        XCTAssertTrue(show(message("spotlight")))
        XCTAssertFalse(show(message("tooltip")), "never on top of another")
        await wait(0.1)
        XCTAssertEqual(engine.begun, 1)
    }

    func testEngageMaySayNoAtTheLastMoment() async {
        show(message("spotlight"))
        engine.allowed = false
        await wait(0.1)
        XCTAssertFalse(presenter.isShowing, "a pop-up came up meanwhile")
        XCTAssertNil(presenter.overlay)
    }

    func testASpotlightDimsAllButItsAnchorAndAlwaysHasAWayOut() async {
        show(message("spotlight", ["dismiss": ["close_button": false, "tap_outside": false]]))
        await wait(0.1)
        let overlay = presenter.overlay
        XCTAssertEqual(overlay?.dims, true)
        XCTAssertEqual(overlay?.accessibilityViewIsModal, true)
        // The dim takes a tap (the app under it isn't reached) and doesn't close; the anchor's hole lets it through
        XCTAssertTrue(overlay?.hitTest(CGPoint(x: 300, y: 100), with: nil) === overlay)
        await wait(0.05)
        XCTAssertTrue(presenter.isShowing)
        let close = buttons(overlay?.bubble).first
        XCTAssertEqual(close?.title(for: .normal), "\u{2715}")
        XCTAssertFalse(close?.accessibilityLabel?.isEmpty ?? true)
        XCTAssertGreaterThanOrEqual(close?.frame.width ?? 0, 44)
        XCTAssertGreaterThanOrEqual(close?.frame.height ?? 0, 44)
        XCTAssertNil(overlay?.hitTest(CGPoint(x: 100, y: 420), with: nil), "the lit-up part itself is reached")
        await wait(0.05)
        XCTAssertFalse(presenter.isShowing, "and the spotlight goes")
    }

    func testVoiceOversEscapeAlwaysCloses() async {
        show(message("spotlight"))
        await wait(0.1)
        XCTAssertEqual(presenter.overlay?.accessibilityPerformEscape(), true)
        XCTAssertFalse(presenter.isShowing)
        XCTAssertEqual(engine.events.last?.1["reason"] as? String, "back")
    }

    func testATooltipGoesAfterItsTime() async {
        show(message("tooltip", ["auto_dismiss_seconds": 3]))
        await wait(0.1)
        XCTAssertTrue(presenter.isUp)
        // (Three seconds is the shortest a design may ask for)
        await wait(3.3)
        XCTAssertFalse(presenter.isShowing)
        XCTAssertEqual(engine.events.last?.1["reason"] as? String, "auto")
    }

    func testItFollowsItsAnchorAndGoesWhenItDoes() async {
        show(message("spotlight"))
        await wait(0.1)
        button.frame.origin.y = 200
        await wait(0.15)
        XCTAssertEqual(presenter.overlay?.bubble.frame.minY, 254)
        button.removeFromSuperview()
        await wait(0.2)
        XCTAssertFalse(presenter.isShowing)
        XCTAssertNil(presenter.overlay)
        XCTAssertTrue(engine.events.isEmpty, "the person didn't close it: nothing is told")
    }

    func testATourGoesStepByStepInOnePlaceAndEndsAtAMissingAnchor() async {
        let card = UIView(frame: CGRect(x: 20, y: 100, width: 350, height: 90))
        window.rootViewController?.view.addSubview(card)
        anchors.set(card, "balance_card")
        var steps: [Int] = []
        presenter.onStep = { _, step in steps.append(step) }
        show(message("coach_marks"))
        await wait(0.1)
        var titles = buttons(presenter.overlay?.bubble).compactMap { $0.title(for: .normal) }
        XCTAssertEqual(titles, ["Skip tour", "Next one", "\u{2715}"], "no Back on the first step; the person's language")
        XCTAssertEqual(presenter.overlay?.bubble.frame.minY, 454)
        await wait(0.1)
        tap("Next one")
        XCTAssertEqual(presenter.step, 1)
        XCTAssertEqual(steps, [1], "Engage is asked to draw the second step")
        titles = buttons(presenter.overlay?.bubble).compactMap { $0.title(for: .normal) }
        XCTAssertEqual(titles, ["Skip tour", "Retour", "Next one", "\u{2715}"], "a word the language lacks comes in the message's own")
        XCTAssertEqual(presenter.overlay?.bubble.frame.minY, 200, "below the second anchor")
        XCTAssertEqual(engine.places.count, 1, "the same place: one showing, one view")
        await wait(0.1)
        tap("Retour")
        XCTAssertEqual(presenter.step, 0)
        tap("Next one")
        tap("Next one")
        XCTAssertEqual(steps, [1, 0, 1, 2])
        // The third step's anchor ("help") isn't on the screen: the tour ends there and says so
        await wait(0.5)
        XCTAssertFalse(presenter.isShowing)
        XCTAssertEqual(steps.last, 0, "the next tour starts at its first step")
        let skipped = engine.events.first { $0.0 == "inapp_render_skipped" }
        XCTAssertEqual(skipped?.1["slide_id"] as? String, "s3")
        XCTAssertEqual(skipped?.1["detail"] as? String, "help")
        XCTAssertEqual(engine.events.filter { $0.0 == "inapp_slide_view" }.compactMap { $0.1["slide_id"] as? String }, ["s1", "s2"])
        XCTAssertEqual(engine.begun, 1)
    }

    func testSkipEndsATourAndDoneEndsItAtItsLastStep() async {
        show(message("coach_marks", ["steps": [["id": "s1", "anchor": ["name": "deposit_button"], "root": ["id": "r1"]],
                                               ["id": "s2", "anchor": ["name": "deposit_button"], "root": ["id": "r2"]]]]))
        await wait(0.1)
        tap("Skip tour")
        XCTAssertFalse(presenter.isShowing)
        XCTAssertEqual(engine.events.last?.1["reason"] as? String, "skip")
        XCTAssertEqual(engine.events.last?.1["slide_id"] as? String, "s1")
        // (Another tour: the one that was skipped doesn't return in this session)
        show(message("coach_marks", ["steps": [["id": "s1", "anchor": ["name": "deposit_button"], "root": ["id": "r1"]],
                                               ["id": "s2", "anchor": ["name": "deposit_button"], "root": ["id": "r2"]]]]), id: other)
        await wait(0.1)
        tap("Next one")
        XCTAssertEqual(buttons(presenter.overlay?.bubble).compactMap { $0.title(for: .normal) }, ["Retour", "Done", "\u{2715}"], "no Skip on the last step")
        tap("Done")
        XCTAssertEqual(engine.events.last?.1["reason"] as? String, "done")
        XCTAssertEqual(engine.events.last?.1["slide_id"] as? String, "s2")
    }

    // MARK: What Engage is handed

    func testACheckedDocumentIsTurnedIntoAMessageForItsOwnPlace() {
        let docs = GuidanceDocs()
        let signed: [String: Any] = ["message_id": id, "version": 3, "purpose": "inapp-message", "message": message("tooltip", ["dark": ["id": "d"], "auto_dismiss_seconds": 5])]
        let turned = docs.turn(signed)
        let made = turned?["message"] as? [String: Any], content = made?["content"] as? [String: Any]
        XCTAssertEqual(made?["format"] as? String, "inline_card")
        XCTAssertEqual(made?["place_key"] as? String, "cg_g_iam_01je0000000000000000000001")
        XCTAssertEqual(Set(content?.keys.map { $0 } ?? []), ["schema_version", "design_mode", "root", "dark"], "nothing Engage doesn't read")
        XCTAssertEqual(made?["screen"] as? String, "home")
        XCTAssertEqual(turned?["version"] as? Int, 3)
        XCTAssertEqual(docs.content(id)?.autoDismiss, 5)
        // A tour: the step it is at
        let tour: [String: Any] = ["message_id": id, "message": message("coach_marks")]
        XCTAssertEqual((((docs.turn(tour)?["message"] as? [String: Any])?["content"] as? [String: Any])?["root"] as? [String: Any])?["id"] as? String, "r1")
        docs.setStep(id, 2)
        XCTAssertEqual((((docs.turn(tour)?["message"] as? [String: Any])?["content"] as? [String: Any])?["root"] as? [String: Any])?["id"] as? String, "r3")
        // Anything else stays as it is, and a guidance message out of its shape is left for Engage to refuse
        XCTAssertNil(docs.turn(["message_id": "iam_x", "message": ["format": "dialog", "content": ["root": [:]]]]))
        XCTAssertNil(docs.turn(["message_id": "iam_y", "message": message("tooltip", anchor: "Bad Name")]))
        XCTAssertNil(docs.content("iam_y"))
        docs.clear()
        XCTAssertNil(docs.content(id))
    }

    // MARK: Clikgate

    private final class Net: @unchecked Sendable {
        let lock = NSLock()
        var requests: [URLRequest] = []
        var answers: [String: (Int, String, [String: String])] = [:]
        var now = Date(timeIntervalSince1970: 1_798_000_000)
        var key = "cg_sdk_test_abc"
        var reported: [String] = []
        /// False: the SDK may not call Clikgate now. `hold`: answers wait for `release()`.
        var allowed = true
        var hold = false
        private var held: [@MainActor () -> Void] = []
        @MainActor func release() {
            let all = lock.withLock { () -> [@MainActor () -> Void] in defer { held = [] }; return held }
            for answer in all { answer() }
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cg-guidance-" + UUID().uuidString + ".json")
        var host: GuidanceHost {
            GuidanceHost(
                context: { [self] done in
                    guard lock.withLock({ allowed }) else { return done(nil) }
                    done(ClikgateRequestContext(installationId: "0b0e7a2c-1111-4222-8333-444455556666", sdkKey: lock.withLock { key }, environment: "sandbox",
                                                apiBaseUrl: URL(string: "https://sdk.example.test")!, identityToken: "secret-token", customerUserId: "user_8841",
                                                sdkVersion: "ios/2.3.0", nativeSdkVersion: nil))
                },
                transport: { [self] req, done in
                    let (status, body, headers) = lock.withLock { () -> (Int, String, [String: String]) in
                        requests.append(req)
                        return answers[req.url?.path ?? ""] ?? (500, "{}", [:])
                    }
                    let answer: @MainActor () -> Void = { done(Data(body.utf8), HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: headers)) }
                    if lock.withLock({ hold }) { lock.withLock { held.append(answer) } } else { answer() }
                },
                report: { [self] code in lock.withLock { reported.append(code) } }, now: { [self] in lock.withLock { now } }, appVersion: { "3.4.1" }, file: file)
        }
        func count(_ path: String) -> Int { lock.withLock { requests.filter { $0.url?.path == path }.count } }
    }

    private func listed(_ id: String, _ message: [String: Any]) -> [String: Any] {
        ["id": id, "version": 2, "signed": "{}", "doc": ["message_id": id, "version": 2, "message": message] as [String: Any]]
    }

    private let listPath = "/v1/sdk/guidance/manifest"

    private func makeCenter(_ net: Net) -> GuidanceCenter {
        let made = GuidanceCenter(engine: engine, presenter: presenter, anchors: anchors, host: net.host)
        made.window = { [unowned self] in self.window }
        return made
    }

    /// Engage's own manifest call was answered (the app opened, or Clikgate said something changed), and a second
    /// passed.
    private func engageAsked(_ net: Net, _ center: GuidanceCenter, after seconds: Double = 0) {
        net.lock.withLock { net.now = net.now.addingTimeInterval(seconds) }
        engine.answered = net.lock.withLock { net.now }
        center.refresh()
    }

    private func tick(_ net: Net, _ center: GuidanceCenter, _ seconds: Double) {
        net.lock.withLock { net.now = net.now.addingTimeInterval(seconds) }
        center.refresh()
    }

    func testTheListIsHandedToEngageKeptForTheNextLaunchAndTheFirstFittingMessageShows() async throws {
        let net = Net()
        var elsewhere = message("tooltip")
        elsewhere["screen"] = "settings"
        let list = [listed("iam_other", elsewhere), listed("iam_mine", message("spotlight")), listed("iam_later", message("tooltip"))]
        let body = String(decoding: try JSONSerialization.data(withJSONObject: ["messages": list]), as: UTF8.self)
        net.answers[listPath] = (200, body, ["ETag": "\"m1\""])
        let center = makeCenter(net)
        XCTAssertEqual(engine.sets.count, 0, "nothing kept yet")
        engageAsked(net, center)
        XCTAssertEqual(net.count(listPath), 1)
        XCTAssertNil(net.requests.first?.value(forHTTPHeaderField: "Clikgate-Identity-Token"))
        XCTAssertEqual(net.requests.first?.value(forHTTPHeaderField: "Clikgate-Installation-Id"), "0b0e7a2c-1111-4222-8333-444455556666")
        XCTAssertEqual(engine.sets.last, 3, "Engage checks and reads every one")
        await wait(0.1)
        XCTAssertEqual(engine.places, ["cg_g_iam_mine"], "the first for this screen")
        XCTAssertEqual(presenter.overlay?.dims, true)
        engageAsked(net, center, after: 30)
        XCTAssertEqual(net.requests.last?.value(forHTTPHeaderField: "If-None-Match"), "\"m1\"")
        // The next launch has the list before Clikgate answers
        let again = FakeEngine()
        _ = GuidanceCenter(engine: again, presenter: GuidancePresenter(engine: again, anchors: anchors) { nil }, anchors: anchors, host: net.host)
        XCTAssertEqual(again.sets.first, 3)
        // ... and asks "has it changed?" with its first call, not for the whole list
        let next = FakeEngine(), later = GuidanceCenter(engine: next, presenter: GuidancePresenter(engine: next, anchors: anchors) { nil }, anchors: anchors, host: net.host)
        next.answered = net.lock.withLock { net.now }
        let before = net.count(listPath)
        later.refresh()
        XCTAssertEqual(net.count(listPath), before + 1)
        XCTAssertEqual(net.requests.last { $0.url?.path == listPath }?.value(forHTTPHeaderField: "If-None-Match"), "\"m1\"")
        // Switched off for the organisation: nothing is kept
        net.answers[listPath] = (403, "{\"error\":{\"code\":\"feature_disabled\"}}", [:])
        engageAsked(net, center, after: 30)
        XCTAssertEqual(engine.sets.last, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: net.file.path))
    }

    // MARK: When Clikgate is asked (the rule every timer of the SDK follows)

    func testTheListIsAskedForOnlyAfterEngageAskedForItsOwnAndOncePerAnswer() async {
        let net = Net()
        net.answers[listPath] = (200, "{\"messages\":[]}", ["ETag": "\"m1\""])
        let center = makeCenter(net)
        // An hour of the app in front, a look every second: Engage hasn't asked, so nothing is asked
        for _ in 0..<3_600 { tick(net, center, 1) }
        XCTAssertEqual(net.count(listPath), 0)
        engageAsked(net, center)
        for _ in 0..<3_600 { tick(net, center, 1) }
        XCTAssertEqual(net.count(listPath), 1, "once for Engage's answer, however long the app stays open")
        engageAsked(net, center, after: 5)
        engageAsked(net, center, after: 5)
        XCTAssertEqual(net.count(listPath), 3, "never more often than Engage asks")
    }

    func testAfterAFailureTheNextCallWaitsTwiceAsLongEachTimeToAnHour() async {
        let net = Net()
        net.answers[listPath] = (503, "{}", [:])
        let center = makeCenter(net)
        engageAsked(net, center)
        XCTAssertEqual(net.count(listPath), 1)
        // 60 s after the first failure, 120 s after the second, and so on to an hour; Engage asking meanwhile
        // doesn't shorten the wait
        var calls = 1
        for wait in [60.0, 120, 240, 480, 960, 1_920, 3_600, 3_600] {
            engageAsked(net, center, after: wait - 2)
            XCTAssertEqual(net.count(listPath), calls, "still waiting after \(wait - 2) s")
            tick(net, center, 3)
            calls += 1
            XCTAssertEqual(net.count(listPath), calls, "tried again \(wait) s after the failure")
        }
        // The server asks for longer (a quarter of an hour at most)
        net.answers[listPath] = (429, "{}", ["Retry-After": "86400"])
        engageAsked(net, center, after: 3_601)
        calls += 1
        XCTAssertEqual(net.count(listPath), calls)
        net.answers[listPath] = (200, "{\"messages\":[]}", [:])
        engageAsked(net, center, after: 3_601)
        XCTAssertEqual(net.count(listPath), calls + 1)
        // It works again: no call is owed, and the next failure starts at a minute
        tick(net, center, 7_200)
        XCTAssertEqual(net.count(listPath), calls + 1)
        net.answers[listPath] = (500, "{}", [:])
        engageAsked(net, center)
        engageAsked(net, center, after: 58)
        XCTAssertEqual(net.count(listPath), calls + 2)
        tick(net, center, 3)
        XCTAssertEqual(net.count(listPath), calls + 3)
    }

    func testARefusedKeyIsToldToTheSdkAndWaitsAnHour() async {
        let net = Net()
        net.answers[listPath] = (401, "{\"error\":{\"code\":\"invalid_sdk_key\"}}", [:])
        let center = makeCenter(net)
        engageAsked(net, center)
        XCTAssertEqual(net.reported, ["invalid_sdk_key"], "as for the SDK's own calls")
        for _ in 0..<59 { engageAsked(net, center, after: 60) }
        XCTAssertEqual(net.count(listPath), 1, "not asked again within the hour, whatever Engage does")
        engageAsked(net, center, after: 61)
        XCTAssertEqual(net.count(listPath), 2)
        // Guidance switched off for the organisation waits the hour too, and isn't the SDK's business
        net.answers[listPath] = (403, "{\"error\":{\"code\":\"feature_disabled\"}}", [:])
        engageAsked(net, center, after: 3_601)
        engageAsked(net, center, after: 3_599)
        XCTAssertEqual(net.count(listPath), 3)
        XCTAssertEqual(net.reported, ["invalid_sdk_key", "invalid_sdk_key"])
    }

    func testAFailedCallIsNeverTriedAgainByItself() async {
        let net = Net()
        net.answers[listPath] = (503, "{}", [:])
        let center = makeCenter(net)
        engageAsked(net, center)
        XCTAssertEqual(net.count(listPath), 1)
        // Two hours of the app in front: only Engage's next answer brings the next call (so the add-on keeps
        // Engage's pace, in Low Data Mode too)
        for _ in 0..<120 { tick(net, center, 60) }
        XCTAssertEqual(net.count(listPath), 1)
        engageAsked(net, center, after: 1)
        XCTAssertEqual(net.count(listPath), 2)
    }

    func testNeverTwoCallsAtOnceAndNoneWhileTheSdkMayNotCall() async {
        let net = Net()
        net.answers[listPath] = (200, "{\"messages\":[]}", [:])
        net.hold = true
        let center = makeCenter(net)
        engageAsked(net, center)
        engageAsked(net, center, after: 5)
        engageAsked(net, center, after: 5)
        XCTAssertEqual(net.count(listPath), 1, "the first one hasn't answered yet")
        net.release()
        tick(net, center, 1)
        XCTAssertEqual(net.count(listPath), 2, "the one that was owed meanwhile")
        net.release()
        // Opted out, consent awaited, not configured: no context, no call
        net.lock.withLock { net.allowed = false }
        engageAsked(net, center, after: 5)
        for _ in 0..<120 { tick(net, center, 1) }
        XCTAssertEqual(net.count(listPath), 2)
    }

    func testATourStepIsReadAgainByEngageAlone() async throws {
        let net = Net()
        let card = UIView(frame: CGRect(x: 20, y: 100, width: 350, height: 90))
        window.rootViewController?.view.addSubview(card)
        anchors.set(card, "balance_card")
        let body = String(decoding: try JSONSerialization.data(withJSONObject: ["messages": [listed(id, message("coach_marks"))]]), as: UTF8.self)
        net.answers[listPath] = (200, body, [:])
        let center = makeCenter(net)
        engageAsked(net, center)
        await wait(0.1)
        XCTAssertEqual(engine.sets.count, 1)
        tap("Next one")
        XCTAssertEqual(engine.agains, [id], "that one message, not the whole manifest")
        XCTAssertEqual(engine.sets.count, 1)
        let drawn = engine.turn?(["message_id": id, "message": message("coach_marks")])
        XCTAssertEqual((((drawn?["message"] as? [String: Any])?["content"] as? [String: Any])?["root"] as? [String: Any])?["id"] as? String, "r2")
        tap("Skip tour")
        XCTAssertEqual(engine.agains, [id], "nothing to draw once it is gone")
        XCTAssertEqual(engine.sets.count, 1)
        let first = engine.turn?(["message_id": id, "message": message("coach_marks")])
        XCTAssertEqual((((first?["message"] as? [String: Any])?["content"] as? [String: Any])?["root"] as? [String: Any])?["id"] as? String, "r1")
    }

    func testATourWhoseNextStepEngageRefusesLeaves() async throws {
        let net = Net()
        let card = UIView(frame: CGRect(x: 20, y: 100, width: 350, height: 90))
        window.rootViewController?.view.addSubview(card)
        anchors.set(card, "balance_card")
        let body = String(decoding: try JSONSerialization.data(withJSONObject: ["messages": [listed(id, message("coach_marks"))]]), as: UTF8.self)
        net.answers[listPath] = (200, body, [:])
        let center = makeCenter(net)
        engageAsked(net, center)
        await wait(0.1)
        XCTAssertTrue(presenter.isShowing)
        // (Its key was revoked a moment ago, say: Engage no longer reads it)
        engine.passes = false
        tap("Next one")
        await wait(0.1)
        XCTAssertFalse(presenter.isShowing)
        XCTAssertFalse(engine.events.contains { $0.0 == "inapp_dismiss" }, "it wasn't the person")
    }

    func testAnchorsAreReportedInTestModeOnlyAndSparingly() async {
        let net = Net()
        net.answers["/v1/sdk/guidance/anchors"] = (200, "{\"recorded\":1}", [:])
        net.answers[listPath] = (200, "{\"messages\":[]}", [:])
        let center = makeCenter(net)
        let host = UIView(frame: CGRect(x: 0, y: 600, width: 100, height: 40))
        window.rootViewController?.view.addSubview(host)
        var asked = 0
        anchors.add { _ in asked += 1; return ["rn_button": host, "Bad Name": host] }
        center.reportAnchors()
        XCTAssertEqual(asked, 0, "not before the app is known to have a test key")
        engageAsked(net, center)
        tick(net, center, 1)
        tick(net, center, 1)
        XCTAssertEqual(net.count("/v1/sdk/guidance/anchors"), 1, "unchanged: not again")
        XCTAssertEqual(asked, 1, "and the screen isn't looked through every second")
        let sent = (net.requests.last?.httpBody).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        XCTAssertEqual(sent?["app_version"] as? String, "3.4.1")
        XCTAssertEqual((sent?["screens"] as? [[String: Any]])?.first?["screen"] as? String, "home")
        XCTAssertEqual((sent?["screens"] as? [[String: Any]])?.first?["anchors"] as? [String], ["deposit_button", "rn_button"])
        let card = UIView(frame: CGRect(x: 20, y: 100, width: 350, height: 90))
        window.rootViewController?.view.addSubview(card)
        anchors.set(card, "balance_card")
        center.refresh(changed: true)
        XCTAssertEqual(net.count("/v1/sdk/guidance/anchors"), 1, "at most once a minute")
        tick(net, center, 61)
        XCTAssertEqual(net.count("/v1/sdk/guidance/anchors"), 2)
        // A live key's app reports nothing, and its screens are never looked through
        let live = Net()
        live.key = "cg_sdk_live_abc"
        live.answers[listPath] = (200, "{\"messages\":[]}", [:])
        let quiet = makeCenter(live)
        asked = 0
        engageAsked(live, quiet)
        quiet.refresh(changed: true)
        tick(live, quiet, 61)
        XCTAssertEqual(live.count("/v1/sdk/guidance/anchors"), 0)
        XCTAssertEqual(asked, 0)
    }

    func testManyViewsNamedAtOnceAreLookedAtOnce() async {
        let center = makeCenter(Net())
        anchors.onChange = { center.anchorsChanged() }
        // A screen names thirty views as it is set up
        for index in 0..<30 {
            let view = UIView(frame: CGRect(x: 0, y: CGFloat(index) * 10, width: 50, height: 8))
            window.rootViewController?.view.addSubview(view)
            anchors.set(view, "row_\(index)")
        }
        XCTAssertEqual(engine.looks, 0, "nothing inside the setter itself")
        await wait(0.1)
        XCTAssertEqual(engine.looks, 1, "one look for all of them")
    }

    func testAHostsOwnAnchorsAreFound() {
        let host = UIView(frame: CGRect(x: 0, y: 600, width: 100, height: 40))
        window.rootViewController?.view.addSubview(host)
        anchors.add { _ in ["rn_button": host] }
        XCTAssertEqual(anchors.frame("rn_button", in: window), CGRect(x: 0, y: 600, width: 100, height: 40))
        XCTAssertNil(anchors.frame("other", in: window))
        host.isHidden = true
        XCTAssertNil(anchors.frame("rn_button", in: window))
    }
}
