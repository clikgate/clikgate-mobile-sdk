import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The story player: opening behind the same checks as every message, time, touches, what holds time still,
/// memory, window sizes and closing.
@MainActor
final class StoryHostTests: XCTestCase {
    private func keyboard(_ name: Notification.Name, height: CGFloat) {
        let screen = UIScreen.main.bounds
        let frame = CGRect(x: 0, y: screen.maxY - height, width: screen.width, height: height)
        NotificationCenter.default.post(name: name, object: nil, userInfo: [
            UIResponder.keyboardFrameEndUserInfoKey: NSValue(cgRect: frame), UIResponder.keyboardAnimationDurationUserInfoKey: 0.0,
            UIResponder.keyboardAnimationCurveUserInfoKey: 7,
        ])
    }

    private func resize(_ s: StoryStage, _ size: CGSize) {
        s.host.window?.frame.size = size
        s.controller.view.frame = CGRect(origin: .zero, size: size)
        s.controller.view.setNeedsLayout()
        s.controller.view.layoutIfNeeded()
    }

    // MARK: Opening

    func testAStoryOpensInItsOwnWindowAfterEveryPartWasChecked() throws {
        let s = StoryStage(self)
        XCTAssertTrue(s.host.canOpen)
        s.openThree(self)
        // Every part was checked, without decoding a picture, before anything was drawn
        let firstDraw = try XCTUnwrap(s.asked.firstIndex { $0.pictures })
        XCTAssertEqual(Set(s.asked[..<firstDraw].map { $0.part }), ["p0", "p1", "p2"])
        XCTAssertEqual(s.asked[firstDraw].part, "p0")
        let window = try XCTUnwrap(s.host.window)
        XCTAssertFalse(window.isKeyWindow, "the app keeps the key window, and with it its keyboard and first responder")
        XCTAssertTrue(window.windowScene === s.stage.scene)
        XCTAssertGreaterThan(window.windowLevel.rawValue, s.stage.window.windowLevel.rawValue)
        XCTAssertTrue(s.stage.ambient.overlayIsOpen)
        XCTAssertTrue(s.host.isBusy)
        XCTAssertEqual(s.log, ["part 0/0 first"])
        XCTAssertEqual(s.host.position?.part, 0)
        XCTAssertTrue(s.host.clock.isRunning)
        XCTAssertEqual(s.host.clock.durationMilliseconds, 5_000)
        // The part sits in a column of 600 points at most, in the middle, from the top of the safe area
        let surface = try XCTUnwrap(s.host.currentSurface)
        let column = min(s.size.width, 600)
        XCTAssertEqual(surface.bounds.width, column, accuracy: 0.5)
        XCTAssertEqual(surface.convert(surface.bounds, to: s.controller.view).midX, s.size.width / 2, accuracy: 0.5)
        XCTAssertFalse(surface.isUserInteractionEnabled, "the story takes the touches and finds what is under each")
        XCTAssertEqual(s.closed, [])
        XCTAssertEqual(s.stage.reports.count, 0)
    }

    func testOnePartThatCannotBeShownKeepsTheWholeStoryClosed() {
        let s = StoryStage(self)
        s.broken = ["p2"]
        XCTAssertTrue(s.open([s.story("A", [s.part("p0"), s.part("p1"), s.part("p2")])]))
        wait(10, "the story to be given up") { s.closed == ["gone"] }
        XCTAssertFalse(s.asked.contains { $0.pictures }, "nothing of it was decoded or drawn")
        XCTAssertNil(s.host.window)
        XCTAssertFalse(s.host.isBusy)
        XCTAssertFalse(s.stage.ambient.overlayIsOpen)
        XCTAssertEqual(s.log, [])
        XCTAssertEqual(s.time.waiting, 0, "no timer was started")
    }

    func testAStoryWithNoPartsOrMoreThanTenIsNotOpened() {
        let s = StoryStage(self)
        XCTAssertTrue(s.open([s.story("A", (0..<11).map { s.part("p\($0)", picture: false) })]))
        XCTAssertEqual(s.closed, ["gone"])
        XCTAssertTrue(s.open([s.story("B", [])]))
        XCTAssertEqual(s.closed, ["gone", "gone"])
        XCTAssertFalse(s.open([s.story("C", [s.part("p0")])], start: 3), "no such story: nothing happens")
        XCTAssertEqual(s.closed, ["gone", "gone"])
        XCTAssertTrue(s.asked.isEmpty)
        XCTAssertFalse(s.host.isBusy)
    }

    func testAStoryAndAPopUpAreNeverUpTogether() throws {
        let s = StoryStage(self)
        let overlays = try XCTUnwrap(s.stage.runtime.overlayHost(near: s.stage.root.view))
        let dialog = try XCTUnwrap(s.stage.prepare(self, s.stage.cardContent(picture: false), format: "dialog", width: overlays.contentWidth(for: .dialog)))
        s.openThree(self)
        XCTAssertFalse(s.stage.runtime.present(dialog, near: s.stage.root.view) { _ in }, "a story is up")
        XCTAssertFalse(overlays.isPresenting)
        s.host.dismiss(MsgStoryEnd.close, animated: false)
        XCTAssertEqual(s.closed, ["close"])
        XCTAssertTrue(s.stage.runtime.present(dialog, near: s.stage.root.view) { _ in })
        XCTAssertFalse(s.host.canOpen)
        XCTAssertFalse(s.open([s.story("B", [s.part("q0")])]), "a pop-up is up")
        XCTAssertEqual(s.closed, ["close"])
    }

    func testAStoryDoesNotOpenWithTheKeyboardUpOrTheAppAwayOrWhenNotAllowed() {
        let s = StoryStage(self)
        let stories = [s.story("A", [s.part("p0")])]
        keyboard(UIResponder.keyboardWillChangeFrameNotification, height: 300)
        XCTAssertFalse(s.open(stories))
        keyboard(UIResponder.keyboardWillHideNotification, height: 0)
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        XCTAssertFalse(s.open(stories))
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        s.host.allowed = { false }
        XCTAssertFalse(s.open(stories))
        s.host.allowed = nil
        s.stage.services.gate.setRemote(.inactive(.paused))
        XCTAssertFalse(s.open(stories))
        XCTAssertTrue(s.asked.isEmpty)
        XCTAssertEqual(s.closed, [])
    }

    // MARK: Time

    func testPartsMoveOnByThemselvesEachAfterItsOwnTimeAndTheStoryEndsWatched() {
        let s = StoryStage(self)
        s.openThree(self, milliseconds: [0, 1_000, 20_000])
        s.time.advance(4_999)
        XCTAssertEqual(s.host.position?.part, 0)
        s.time.advance(1)
        s.waitPart(self, 0, 1)
        XCTAssertEqual(s.host.clock.durationMilliseconds, 3_000, "never under 3 seconds")
        s.time.advance(3_000)
        s.waitPart(self, 0, 2)
        XCTAssertEqual(s.host.clock.durationMilliseconds, 15_000, "never over 15 seconds")
        s.time.advance(14_999)
        XCTAssertEqual(s.closed, [])
        s.time.advance(1)
        wait(5, "the story to end") { s.closed == ["end"] }
        XCTAssertEqual(s.log, ["part 0/0 first", "part 0/1 first", "part 0/2 first", "left 0/2 end watched"])
        XCTAssertNil(s.host.window)
        XCTAssertFalse(s.stage.ambient.overlayIsOpen)
        XCTAssertFalse(s.host.clock.isRunning)
    }

    func testWithReducedMotionOrAScreenReaderNothingMovesOnByItselfAndTheControlsDo() {
        let s = StoryStage(self)
        s.host.moves = { false }
        s.host.chrome = s
        s.openThree(self)
        XCTAssertEqual(s.assisted, true, "the chrome is told to show next and back")
        XCTAssertFalse(s.host.clock.isRunning)
        s.time.advance(60_000)
        XCTAssertEqual(s.host.position?.part, 0)
        XCTAssertEqual(s.log, ["part 0/0 first"])
        s.controls?.next()
        s.waitPart(self, 0, 1)
        XCTAssertFalse(s.host.clock.isRunning)
        s.controls?.previous()
        s.waitPart(self, 0, 0)
        s.controls?.close()
        wait(5, "the story to close") { s.closed == ["close"] }
    }

    func testTheChromeIsDrawnOncePerStoryAndFollowsThePartsTime() throws {
        let s = StoryStage(self)
        s.host.chrome = s
        s.openThree(self)
        XCTAssertEqual(s.decorated, ["0"])
        XCTAssertEqual(s.assisted, false)
        XCTAssertEqual(s.controller.chromeView.subviews.filter { $0.tag == 77 }.count, 1)
        s.time.advance(1_200)
        s.host.touchBegan(s.free(0.8))
        s.time.advance(300)
        let held = try XCTUnwrap(s.progress.last)
        XCTAssertEqual(held.index, 0)
        XCTAssertEqual(held.count, 3)
        XCTAssertEqual(held.milliseconds, 5_000)
        XCTAssertEqual(held.elapsed, 1_400, "time stood still from the moment the hold began")
        XCTAssertFalse(held.running)
        s.host.touchEnded(s.free(0.8))
        XCTAssertEqual(s.progress.last?.running, true)
        // The close button is always there, and it is the chrome's own: the story's touches never see it
        XCTAssertTrue(s.controller.closeButton.superview === s.controller.chromeView)
        XCTAssertTrue(s.controller.closeButton.point(inside: CGPoint(x: -5, y: -5), with: nil), "44 points to touch")
        s.controller.closeButton.fire()
        wait(5, "the story to close") { s.closed == ["close"] }
        XCTAssertEqual(s.log.last, "left 0/0 close -")
    }

    // MARK: Touches

    func testATapGoesOnATapOnTheLeadingThirdGoesBackAndTheFirstPartStartsAgain() {
        let s = StoryStage(self)
        s.openThree(self)
        s.tap(s.free(0.8))
        s.waitPart(self, 0, 1)
        s.tap(s.free(0.34))
        s.waitPart(self, 0, 2)
        s.tap(s.free(0.32))
        s.waitPart(self, 0, 1)
        s.tap(s.free(0.1))
        s.waitPart(self, 0, 0)
        s.time.advance(2_000)
        s.tap(s.free(0.1))
        wait(5, "the first part to start again") { s.log.count == 6 }
        XCTAssertEqual(s.log, ["part 0/0 first", "part 0/1 first", "part 0/2 first", "part 0/1 again", "part 0/0 again", "part 0/0 again"])
        XCTAssertEqual(s.host.clock.elapsedMilliseconds, 0, "from its beginning")
        XCTAssertEqual(s.closed, [])
    }

    func testRightToLeftTheSidesAreMirrored() {
        let s = StoryStage(self)
        s.openThree(self)
        s.controller.view.semanticContentAttribute = .forceRightToLeft
        s.tap(s.free(0.2))
        s.waitPart(self, 0, 1)
        s.tap(s.free(0.9))
        s.waitPart(self, 0, 0)
        // The way back is a swipe in from the right edge
        let y = s.size.height / 2
        s.drag(from: CGPoint(x: s.size.width - 5, y: y), to: CGPoint(x: s.size.width - 140, y: y))
        wait(5, "the story to close") { s.closed == ["back"] }
    }

    func testHoldingStopsTimeAndLettingGoNeverMovesOn() {
        let s = StoryStage(self)
        s.openThree(self)
        let point = s.free(0.8)
        s.time.advance(1_000)
        s.host.touchBegan(point)
        s.time.advance(199)
        XCTAssertTrue(s.host.clock.isRunning)
        s.time.advance(1)
        XCTAssertFalse(s.host.clock.isRunning)
        XCTAssertEqual(s.host.clock.pausedFor, MsgStoryPause.hold)
        s.time.advance(30_000)
        XCTAssertEqual(s.host.position?.part, 0)
        s.host.touchEnded(point)
        XCTAssertTrue(s.host.clock.isRunning)
        XCTAssertEqual(s.host.clock.elapsedMilliseconds, 1_200)
        XCTAssertEqual(s.log, ["part 0/0 first"], "letting go is not a tap")
        s.time.advance(3_800)
        s.waitPart(self, 0, 1)
    }

    func testPullingDownMovesTheStoryAndClosesItPastAQuarterOrWhenFast() {
        let s = StoryStage(self)
        s.openThree(self)
        let from = CGPoint(x: s.size.width / 2, y: 80)
        // A short, slow pull springs back
        let short = s.size.height * 0.15
        s.drag(from: from, to: CGPoint(x: from.x, y: from.y + short), milliseconds: 600, lift: false)
        XCTAssertEqual(s.controller.frameView.transform.ty, short, accuracy: 0.5)
        XCTAssertLessThan(s.controller.shade.alpha, 1, "the app shows through")
        XCTAssertEqual(s.host.clock.pausedFor, MsgStoryPause.drag)
        s.host.touchEnded(CGPoint(x: from.x, y: from.y + short))
        XCTAssertEqual(s.controller.frameView.transform.ty, 0, accuracy: 0.5)
        XCTAssertTrue(s.host.clock.isRunning)
        XCTAssertEqual(s.closed, [])
        // Past a quarter of the height it closes
        s.drag(from: from, to: CGPoint(x: from.x, y: from.y + s.size.height * 0.3), milliseconds: 700)
        wait(5, "the story to close") { s.closed == ["swipe"] }
        XCTAssertEqual(s.log.last, "left 0/0 swipe -")

        // A fast flick closes too
        let t = StoryStage(self)
        t.openThree(self)
        t.drag(from: from, to: CGPoint(x: from.x, y: from.y + 60), milliseconds: 40)
        wait(5, "the story to close") { t.closed == ["swipe"] }
    }

    func testSwipingSidewaysChangesStoryAndTheEndOfOneGoesToTheNextNotSeen() {
        let s = StoryStage(self)
        s.host.chrome = s
        let stories = [s.story("A", [s.part("a0"), s.part("a1")]), s.story("B", [s.part("b0")]), s.story("C", [s.part("c0")], seen: true)]
        XCTAssertTrue(s.open(stories))
        wait(10, "the story to open") { s.host.isOpen }
        let y = s.size.height / 2, x = s.size.width * 0.7
        // Back from the first story: there is none
        s.drag(from: CGPoint(x: x, y: y), to: CGPoint(x: x + 120, y: y))
        spin(0.05)
        XCTAssertEqual(s.log, ["part 0/0 first"])
        // On to the next story
        s.drag(from: CGPoint(x: x, y: y), to: CGPoint(x: x - 120, y: y))
        s.waitPart(self, 1, 0)
        XCTAssertEqual(s.log.suffix(2), ["left 0/0 next -", "part 1/0 first"])
        XCTAssertEqual(s.decorated, ["0", "1"])
        XCTAssertEqual(s.controller.chromeView.subviews.filter { $0.tag == 77 }.count, 1, "the last story's chrome is gone")
        // And back
        s.drag(from: CGPoint(x: x, y: y), to: CGPoint(x: x + 120, y: y))
        s.waitPart(self, 0, 0)
        XCTAssertEqual(s.log.suffix(2), ["left 1/0 previous -", "part 0/0 first"])
        // Watched to its end: the next story was seen a moment ago and the one after it before, so the row is done
        s.tap(s.free(0.8))
        s.waitPart(self, 0, 1)
        s.time.advance(5_000)
        wait(5, "the row to end") { s.closed == ["end"] }
        XCTAssertEqual(s.log.last, "left 0/1 end watched")
    }

    func testTheEndOfAStoryOpensTheNextOneAndASwipeOnTheLastClosesTheRow() {
        let s = StoryStage(self)
        XCTAssertTrue(s.open([s.story("A", [s.part("a0")], seen: true), s.story("B", [s.part("b0")]), s.story("C", [s.part("c0")])], start: 1))
        wait(10, "the story to open") { s.host.isOpen }
        XCTAssertEqual(s.host.position?.story, 1)
        s.time.advance(5_000)
        s.waitPart(self, 2, 0)
        XCTAssertEqual(s.log, ["part 1/0 first", "left 1/0 next watched", "part 2/0 first"])
        XCTAssertEqual(s.closed, [], "the row is still up")
        let y = s.size.height / 2, x = s.size.width * 0.7
        s.drag(from: CGPoint(x: x, y: y), to: CGPoint(x: x - 120, y: y))
        wait(5, "the row to end") { s.closed == ["end"] }
        XCTAssertEqual(s.log.last, "left 2/0 end -")
    }

    func testAStoryOfTheRowThatCannotBeShownIsNeverHalfShown() {
        let s = StoryStage(self)
        s.broken = ["a1", "c0"]
        XCTAssertTrue(s.open([s.story("A", [s.part("a0"), s.part("a1")]), s.story("B", [s.part("b0")]), s.story("C", [s.part("c0")])], start: 1))
        wait(10, "the story to open") { s.host.isOpen }
        s.time.advance(1_000)
        // Back to a story with a part that can't be shown: the one that is up stays, and its time goes on
        let y = s.size.height / 2, x = s.size.width * 0.5
        s.drag(from: CGPoint(x: x, y: y), to: CGPoint(x: x + 120, y: y))
        wait(5, "the story that is up to go on") { s.host.clock.isRunning }
        XCTAssertEqual(s.host.position?.story, 1)
        XCTAssertEqual(s.log, ["part 1/0 first"])
        // On to one: the row is over
        s.time.advance(5_000)
        wait(5, "the row to end") { s.closed == ["end"] }
        XCTAssertEqual(s.log, ["part 1/0 first", "left 1/0 end watched"])
    }

    func testEscapeAndASwipeInFromTheLeadingEdgeGoBack() {
        let s = StoryStage(self)
        s.openThree(self)
        XCTAssertTrue(s.controller.accessibilityPerformEscape())
        wait(5, "the story to close") { s.closed == ["back"] }
        XCTAssertEqual(s.log.last, "left 0/0 back -")

        let t = StoryStage(self)
        t.openThree(self)
        let y = t.size.height / 2
        t.drag(from: CGPoint(x: 5, y: y), to: CGPoint(x: 140, y: y))
        wait(5, "the story to close") { t.closed == ["back"] }
    }

    func testASwipeBackFromTheLeadingEdgeGoesToTheStoryBeforeWhenThereIsOne() {
        let s = StoryStage(self)
        XCTAssertTrue(s.open([s.story("A", [s.part("a0")]), s.story("B", [s.part("b0")])], start: 1))
        wait(10, "the story to open") { s.host.isOpen }
        let y = s.size.height / 2
        s.drag(from: CGPoint(x: 5, y: y), to: CGPoint(x: 140, y: y))
        s.waitPart(self, 0, 0)
        XCTAssertEqual(s.closed, [], "the row stays up")
        XCTAssertEqual(s.log.suffix(2), ["left 1/0 previous -", "part 0/0 first"])
        // At the first story there is none before it: the same swipe is the way out
        s.drag(from: CGPoint(x: 5, y: y), to: CGPoint(x: 140, y: y))
        wait(5, "the story to close") { s.closed == ["back"] }
    }

    func testOnlyASwipeBackFromTheLeadingEdgeClosesNotAPullAHoldOrASwipeOnThatDriftedSideways() {
        let s = StoryStage(self)
        s.openThree(self)
        let h = s.size.height
        // A pull down that starts at the edge and drifts sideways, let go before a quarter of the height
        s.drag(from: CGPoint(x: 5, y: h * 0.3), to: CGPoint(x: 90, y: h * 0.3 + 120), milliseconds: 800)
        spin(0.3)
        XCTAssertEqual(s.closed, [])
        // Upward (the part's own content would scroll) with the same drift
        s.drag(from: CGPoint(x: 5, y: h * 0.7), to: CGPoint(x: 90, y: h * 0.7 - 200), milliseconds: 800)
        spin(0.05)
        XCTAssertEqual(s.closed, [])
        // A hold that wanders off sideways
        s.host.touchBegan(CGPoint(x: 5, y: h / 2))
        s.time.advance(300)
        s.host.touchMoved(CGPoint(x: 60, y: h / 2))
        s.host.touchMoved(CGPoint(x: 120, y: h / 2))
        s.time.advance(300)
        s.host.touchEnded(CGPoint(x: 120, y: h / 2))
        spin(0.05)
        XCTAssertEqual(s.closed, [])
        // A swipe on to the next story (there is none: the row ends), not "back"
        s.drag(from: CGPoint(x: 5, y: h / 2), to: CGPoint(x: -100, y: h / 2))
        wait(5, "the row to end") { s.closed == ["end"] }
    }

    // MARK: Buttons and tappable blocks

    func testAButtonRunsItsCheckedActionAndTheStoryCloses() throws {
        let s = StoryStage(self)
        s.openThree(self)
        let go = try XCTUnwrap(s.center(of: "go_p0"))
        s.host.touchBegan(go)
        XCTAssertEqual(s.view(of: "go_p0")?.isHighlighted, true)
        s.time.advance(400)
        XCTAssertTrue(s.host.clock.isRunning, "a finger on a button is not a hold")
        s.host.touchEnded(go)
        XCTAssertEqual(s.performer.done, ["go_p0"])
        wait(5, "the story to close") { s.closed == ["action"] }
        XCTAssertEqual(s.log, ["part 0/0 first", "left 0/0 action -"])

        let t = StoryStage(self)
        t.openThree(self)
        t.tap(try XCTUnwrap(t.center(of: "no_p0")))
        wait(5, "the story to close") { t.closed == ["close"] }
        XCTAssertEqual(t.performer.done, [], "closing is the story's own")
    }

    func testAfterAButtonThatKeepsTheStoryOpenTimeStandsStillUntilTheNextTouch() throws {
        let s = StoryStage(self)
        var got: [String] = []
        s.host.onAction = { action, _, block in
            got.append("\(block) \(action.target.kind == .close)")
            return false
        }
        s.openThree(self)
        s.tap(try XCTUnwrap(s.center(of: "go_p0")))
        XCTAssertEqual(got, ["go_p0 false"])
        XCTAssertEqual(s.performer.done, [])
        XCTAssertEqual(s.host.clock.pausedFor, MsgStoryPause.action)
        XCTAssertEqual(s.view(of: "go_p0")?.isHighlighted, false)
        s.time.advance(60_000)
        XCTAssertEqual(s.host.position?.part, 0)
        XCTAssertEqual(s.closed, [])
        s.tap(s.free(0.8))
        s.waitPart(self, 0, 1)
        XCTAssertTrue(s.host.clock.isRunning)
    }

    func testAFingerThatLeavesAButtonDoesNotTapIt() throws {
        let s = StoryStage(self)
        s.openThree(self)
        let go = try XCTUnwrap(s.center(of: "go_p0"))
        s.host.touchBegan(go)
        s.host.touchMoved(CGPoint(x: go.x + 30, y: go.y - 4))
        XCTAssertEqual(s.view(of: "go_p0")?.isHighlighted, false)
        s.host.touchEnded(CGPoint(x: go.x + 30, y: go.y - 4))
        XCTAssertEqual(s.performer.done, [])
        XCTAssertEqual(s.closed, [])
        XCTAssertEqual(s.log, ["part 0/0 first"])
    }

    private func tappableContent() -> [String: Any] {
        ["schema_version": 2, "design_mode": "custom",
         "root": ["id": "root", "type": "container", "style": ["padding": 16, "spacing": 30, "background": "#FFFFFF"], "children": [
            ["id": "h", "type": "heading", "text": "t_title"],
            ["id": "offer", "type": "text", "text": "t_go", "tap": ["action": ["type": "deep_link", "path": "/offers"], "label": "l_tap"]],
            ["id": "b", "type": "text", "text": "t_body"],
         ]]]
    }

    func testATappableBlockAnswersInItsWholeTouchAreaBeforeTheStorysOwnTap() throws {
        let s = StoryStage(self)
        XCTAssertTrue(s.open([s.story("A", [s.part("p0", content: tappableContent()), s.part("p1")])]))
        wait(10, "the story to open") { s.host.isOpen }
        let view = try XCTUnwrap(s.view(of: "offer"))
        let frame = view.convert(view.bounds, to: s.controller.view)
        XCTAssertLessThan(frame.height, 44, "the words themselves are smaller than a finger")
        XCTAssertTrue(view.isAccessibilityElement)
        XCTAssertEqual(view.accessibilityLabel, "Open the offer")
        XCTAssertTrue(view.accessibilityTraits.contains(.button))
        let own = UIAccessibility.convertToScreenCoordinates(view.bounds, in: view)
        XCTAssertEqual(view.accessibilityFrame.height / own.height, 44 / frame.height, accuracy: 0.03, "what a screen reader outlines is the touch area")
        // Just under the words: still its touch area, 44 points high
        let under = CGPoint(x: frame.midX, y: frame.maxY + min(3, (44 - frame.height) / 2 - 0.5))
        s.host.touchBegan(under)
        XCTAssertTrue(view.isHighlighted)
        XCTAssertEqual(view.alpha, 0.6, accuracy: 0.01, "pressed, it dims")
        s.time.advance(50)
        s.host.touchEnded(under)
        XCTAssertEqual(s.performer.done, ["offer"])
        wait(5, "the story to close") { s.closed == ["action"] }
    }

    func testABlockWhoseActionIsNotAllowedIsDrawnButNotTappable() throws {
        let s = StoryStage(self)
        s.untappable = ["offer"]
        XCTAssertTrue(s.open([s.story("A", [s.part("p0", content: tappableContent()), s.part("p1")])]))
        wait(10, "the story to open") { s.host.isOpen }
        let view = try XCTUnwrap(s.view(of: "offer"), "it is still drawn")
        XCTAssertFalse(view.accessibilityTraits.contains(.button))
        let center = try XCTUnwrap(s.center(of: "offer"))
        XCTAssertNil(s.host.currentSurface?.tappable(at: s.controller.view.convert(center, to: s.host.currentSurface)))
        s.tap(CGPoint(x: s.size.width * 0.8, y: center.y))
        s.waitPart(self, 0, 1)
        XCTAssertEqual(s.performer.done, [])
    }

    // MARK: What holds time still

    func testTimeStandsStillWhileTheAppIsAwayAndGoesOnWhereItWas() {
        let s = StoryStage(self)
        s.openThree(self)
        wait(10, "the next part to be ready") { s.host.holdsAhead }
        s.time.advance(1_500)
        // The app switcher, a call, a system sheet: the app is no longer active
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        XCTAssertFalse(s.host.clock.isRunning)
        XCTAssertEqual(s.host.clock.pausedFor, MsgStoryPause.away)
        XCTAssertFalse(s.host.holdsAhead, "away, only the part that is up keeps its pictures")
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        s.time.advance(600_000)
        XCTAssertEqual(s.host.position?.part, 0)
        XCTAssertEqual(s.log, ["part 0/0 first"])
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        XCTAssertFalse(s.host.clock.isRunning, "not until the app is active again")
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertTrue(s.host.clock.isRunning)
        XCTAssertEqual(s.host.clock.elapsedMilliseconds, 1_500)
        s.time.advance(3_499)
        XCTAssertEqual(s.host.position?.part, 0)
        s.time.advance(1)
        s.waitPart(self, 0, 1)
    }

    func testAFingerThatWasDownWhenTheAppWentAwayDoesNothingLater() {
        let s = StoryStage(self)
        s.openThree(self)
        let point = s.free(0.8)
        s.host.touchBegan(point)
        s.time.advance(300)
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        XCTAssertTrue(s.host.clock.isRunning, "the hold was let go of")
        s.host.touchEnded(point)
        XCTAssertEqual(s.log, ["part 0/0 first"])
    }

    func testTimeStandsStillWhileTheKeyboardIsUp() {
        let s = StoryStage(self)
        s.openThree(self)
        keyboard(UIResponder.keyboardWillChangeFrameNotification, height: 300)
        XCTAssertEqual(s.host.clock.pausedFor, MsgStoryPause.keyboard)
        s.time.advance(20_000)
        XCTAssertEqual(s.host.position?.part, 0)
        keyboard(UIResponder.keyboardWillHideNotification, height: 0)
        XCTAssertTrue(s.host.clock.isRunning)
        XCTAssertEqual(s.host.clock.elapsedMilliseconds, 0)
    }

    // MARK: Window sizes

    func testANewWindowSizeDrawsThePartAgainAndKeepsItsTime() throws {
        let s = StoryStage(self)
        s.openThree(self)
        s.time.advance(2_000)
        let first = try XCTUnwrap(s.host.currentSurface)
        // Split view, Stage Manager, a rotation: the window is another size
        resize(s, CGSize(width: 390, height: 844))
        XCTAssertFalse(s.host.clock.isRunning, "time stands still until the part is drawn again")
        wait(10, "the part to be drawn again") { s.host.currentSurface !== first && s.host.clock.isRunning }
        XCTAssertEqual(s.asked.last?.width ?? 0, 390, accuracy: 0.5)
        XCTAssertEqual(s.host.currentSurface?.bounds.width ?? 0, 390, accuracy: 0.5)
        XCTAssertEqual(s.log, ["part 0/0 first", "part 0/0 again"])
        XCTAssertEqual(s.host.clock.elapsedMilliseconds, 2_000)
        XCTAssertEqual(s.host.position?.part, 0)
        XCTAssertFalse(s.controller.scroll.isScrollEnabled)
        // Wide: the column stops at 600, in the middle
        resize(s, CGSize(width: 1_180, height: 820))
        wait(10, "the part to be drawn again") { abs((s.host.currentSurface?.bounds.width ?? 0) - 600) < 0.5 && s.host.clock.isRunning }
        let surface = try XCTUnwrap(s.host.currentSurface)
        XCTAssertEqual(surface.convert(surface.bounds, to: s.controller.view).midX, 590, accuracy: 0.5)
        XCTAssertEqual(s.host.clock.elapsedMilliseconds, 2_000)
        // The same size again: nothing is drawn again
        let count = s.asked.count
        resize(s, CGSize(width: 1_180, height: 820))
        spin(0.05)
        XCTAssertEqual(s.asked.filter { $0.part == "p0" }.count, s.asked[..<count].filter { $0.part == "p0" }.count)
        XCTAssertEqual(s.closed, [])
        XCTAssertEqual(s.stage.reports.count, 0)
    }

    func testAPartTallerThanTheWindowScrollsAndAPullOnlyStartsAtItsTop() throws {
        let s = StoryStage(self)
        s.openThree(self)
        let first = try XCTUnwrap(s.host.currentSurface)
        resize(s, CGSize(width: 390, height: 200))
        wait(10, "the part to be drawn again") { s.host.currentSurface !== first && s.host.clock.isRunning }
        let scroll = s.controller.scroll
        XCTAssertTrue(scroll.isScrollEnabled)
        XCTAssertGreaterThan(scroll.contentSize.height, scroll.bounds.height)
        XCTAssertEqual(s.host.currentSurface?.bounds.width ?? 0, 390, accuracy: 0.5, "never scaled down to fit")
        scroll.contentOffset.y = 40
        s.drag(from: CGPoint(x: 195, y: 40), to: CGPoint(x: 195, y: 160), milliseconds: 600)
        XCTAssertEqual(s.controller.frameView.transform.ty, 0, "the content scrolls; the story stays")
        XCTAssertEqual(s.closed, [])
    }

    // MARK: The crash note

    /// True while the note "a message is being drawn" stands on the phone.
    private func noted(_ s: StoryStage) -> Bool {
        let file = s.stage.folder.appendingPathComponent("state").appendingPathComponent("drawing.json")
        return (MsgFile.read(file) as? [String: Any])?["drawing"] as? Bool == true
    }

    func testAPartMadeAheadIsDrawnUnderACrashNoteOfItsOwn() {
        let s = StoryStage(self)
        XCTAssertTrue(s.open([s.story("A", [s.part("p0"), s.part("p1")])]))
        wait(10, "the story to open") { s.host.isOpen }
        wait(10, "the next part to be ready") { s.host.holdsAhead }
        wait(10, "the note to stand") { self.noted(s) }
        // The first part is up and the app kept running: its note is cleared, while the next part waits
        wait(10, "the note to be cleared") { !self.noted(s) }
        spin(0.5)
        XCTAssertTrue(s.host.holdsAhead)
        let before = s.asked.count
        s.tap(s.free(0.8))
        XCTAssertEqual(s.host.position?.part, 1, "it was ready")
        XCTAssertEqual(s.asked.count, before, "nothing was prepared at the tap")
        XCTAssertTrue(noted(s), "what is drawn now is drawn under a note")
        wait(10, "that note to be cleared too") { !self.noted(s) }
    }

    func testAPartMadeAheadLongAfterTheOneBeforeItCameUpLeavesNoCrashNoteStanding() {
        let s = StoryStage(self)
        // The next part takes its time (a slow phone, large pictures): it is ready after the first part's note was cleared
        let quick = s.part("p1")
        let slow = MsgStoryPart(id: "p1", milliseconds: 0) { width, pictures, done in
            if pictures { MsgMain.after(4) { quick.prepare(width, pictures, done) } } else { quick.prepare(width, pictures, done) }
        }
        XCTAssertTrue(s.open([s.story("A", [s.part("p0", milliseconds: 60_000), slow])]))
        wait(10, "the story to open") { s.host.isOpen }
        wait(10, "the first part's note to be cleared") { s.host.position?.part == 0 && !self.noted(s) }
        wait(10, "the next part to be ready") { s.host.holdsAhead }
        XCTAssertTrue(noted(s), "it was made under a note")
        // Nothing draws it while the person reads the part before it: the note doesn't stand all that time
        wait(6, "the note to be cleared") { !self.noted(s) }
        XCTAssertEqual(s.host.position?.part, 0)
        XCTAssertTrue(s.host.holdsAhead)
    }

    // MARK: Memory

    func testOnlyThePartThatIsUpAndTheNextOneHoldPictures() {
        let s = StoryStage(self)
        let parts = (0..<6).map { s.part("p\($0)") }
        autoreleasepool {
            XCTAssertTrue(s.open([s.story("A", parts)]))
            wait(10, "the story to open") { s.host.isOpen }
        }
        XCTAssertFalse(s.host.lean)
        for index in 1...3 {
            wait(10, "part \(index) to be ready ahead") { s.host.holdsAhead }
            // (In a pool of its own, as each turn of an app's run loop is: what the steps touch is let go of at once)
            autoreleasepool {
                let before = s.asked.count
                s.tap(s.free(0.8))
                s.waitPart(self, 0, index)
                XCTAssertFalse(s.asked[before...].contains { $0.part == "p\(index)" }, "it was ready: nothing was prepared at the tap")
            }
            wait(10, "the parts gone by to give their pictures back") { s.picturesHeld <= 2 }
        }
        XCTAssertFalse(s.asked.contains { $0.part == "p5" && $0.pictures }, "nothing further ahead is decoded")
        // The phone says memory is low: from here on only the part that is up
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertTrue(s.host.lean)
        XCTAssertFalse(s.host.holdsAhead)
        wait(10, "the part ahead to give its pictures back") { s.picturesHeld <= 1 }
        autoreleasepool {
            s.tap(s.free(0.8))
            s.waitPart(self, 0, 4)
            spin(0.1)
        }
        XCTAssertFalse(s.host.holdsAhead)
        wait(10, "the last part's pictures to be given back") { s.picturesHeld <= 1 }
        autoreleasepool { s.host.dismiss(MsgStoryEnd.close, animated: false) }
        wait(10, "every picture to be given back") { s.picturesHeld == 0 }
        s.stage.services.decoder.dropRecent()
        wait(5, "every decoded picture to be released") { s.stage.services.budget.usedBytes == 0 }
        XCTAssertEqual(s.stage.reports.count, 0)
    }

    // MARK: Closing and failing

    func testSwitchingMessagesOffTakesTheStoryDownAtOnce() {
        let s = StoryStage(self)
        s.openThree(self)
        s.stage.services.gate.setRemote(.inactive(.paused))
        wait(5, "the story to be gone") { s.closed == ["gone"] }
        XCTAssertNil(s.host.window)
        XCTAssertFalse(s.stage.ambient.overlayIsOpen)
        XCTAssertEqual(s.log.last, "left 0/0 gone -")
        s.time.advance(60_000)
        XCTAssertEqual(s.log.count, 2, "nothing runs after it")
    }

    func testAPartThatFailsLaterClosesTheStoryInsteadOfShowingHalfOfIt() {
        let s = StoryStage(self)
        s.host.memoryWarning()   // nothing prepared ahead: the part is prepared at the tap
        s.openThree(self)
        s.broken = ["p1"]
        s.tap(s.free(0.8))
        wait(5, "the story to be gone") { s.closed == ["gone"] }
        XCTAssertNil(s.host.window)
        XCTAssertEqual(s.log, ["part 0/0 first", "left 0/0 gone -"])
    }

    func testAFaultWhileOpeningOrDrawingAPartIsContainedAndReported() {
        for site in [MsgSite.storyOpen, .storyPart, .surfaceBuild] {
            let s = StoryStage(self)
            MsgFault.arm(site, .error(nil))
            XCTAssertTrue(s.open([s.story("A", [s.part("p0"), s.part("p1")])]))
            wait(10, "\(site.rawValue): the story to be given up") { s.closed == ["gone"] }
            MsgFault.disarmAll()
            XCTAssertNil(s.host.window, site.rawValue)
            XCTAssertFalse(s.host.isBusy, site.rawValue)
            XCTAssertFalse(s.stage.ambient.overlayIsOpen, site.rawValue)
            XCTAssertEqual(s.stage.reports.reasons, [.faultInjected], site.rawValue)
            XCTAssertEqual(s.log, [], "\(site.rawValue): nothing was counted as shown or left")
        }
    }

    func testClosingTwiceOrAfterTheStoryIsGoneDoesNothing() {
        let s = StoryStage(self)
        s.openThree(self)
        s.host.close()
        s.host.close()
        s.host.dismiss(MsgStoryEnd.swipe)
        s.tap(CGPoint(x: 300, y: 300))
        wait(5, "the story to close") { !s.host.isBusy }
        s.host.next()
        s.host.previous()
        s.host.touchBegan(CGPoint(x: 10, y: 10))
        s.host.touchEnded(CGPoint(x: 10, y: 10))
        s.time.advance(60_000)
        XCTAssertEqual(s.closed, ["close"])
        XCTAssertEqual(s.log, ["part 0/0 first", "left 0/0 close -"])
    }
}
