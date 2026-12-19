import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

@MainActor
final class PlaceTests: XCTestCase {
    /// A screen like an app's: a title, a place, and content below it, in a stack with spacing.
    private func screen(_ stage: Stage) -> (stack: UIStackView, above: UIView, place: MsgPlaceView, below: UIView) {
        func bar(_ height: CGFloat, _ color: UIColor) -> UIView {
            let view = UIView()
            view.backgroundColor = color
            view.heightAnchor.constraint(equalToConstant: height).isActive = true
            return view
        }
        let above = bar(60, .blue), below = bar(200, .green), place = MsgPlaceView()
        let rest = UIView()   // takes whatever height is left, as the rest of a screen does
        rest.setContentHuggingPriority(.defaultLow, for: .vertical)
        let stack = UIStackView(arrangedSubviews: [above, place, below, rest])
        stack.axis = .vertical
        stack.spacing = 12
        stack.frame = CGRect(x: 16, y: 80, width: stage.window.bounds.width - 32, height: 1_600)   // as long as a scrolling screen
        stack.alignment = .fill
        stage.root.view.addSubview(stack)
        stack.layoutIfNeeded()
        return (stack, above, place, below)
    }

    func testAnEmptyPlaceTakesNoSpaceAndLeavesNoGap() {
        let stage = Stage(self)
        let screen = screen(stage)
        XCTAssertTrue(screen.place.isEmpty)
        XCTAssertTrue(screen.place.isHidden)
        XCTAssertEqual(screen.place.currentHeight, 0)
        XCTAssertEqual(screen.place.intrinsicContentSize.height, 0)
        // The content below sits exactly one spacing under the content above: as if the place weren't there
        XCTAssertEqual(screen.below.frame.minY, screen.above.frame.maxY + 12, accuracy: 0.01)
    }

    func testAPlaceKnowsTheWidthToLayOutForBeforeItShowsAnything() {
        let stage = Stage(self)
        let screen = screen(stage)
        // Hidden in a stack it has no width of its own yet; it answers with the space it will get
        XCTAssertEqual(screen.place.layoutWidth, stage.window.bounds.width - 32, accuracy: 0.01)
        let lone = MsgPlaceView()
        XCTAssertEqual(lone.layoutWidth, 0)
    }

    func testAMessageAppearsInOneStepAndTheScreenMakesRoomOnce() throws {
        let stage = Stage(self)
        let screen = screen(stage)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: screen.place.layoutWidth))
        var heights: [CGFloat] = []
        screen.place.onHeightChange = { height, _ in heights.append(height) }
        XCTAssertTrue(stage.runtime.show(prepared, in: screen.place, animated: false))
        screen.stack.layoutIfNeeded()
        let height = ceil(CGFloat(prepared.surfaces[0].pointHeight) * 2) / 2   // up to the next pixel of this 2x screen
        XCTAssertEqual(heights, [height], "one change of height: from nothing to the finished message")
        XCTAssertFalse(screen.place.isHidden)
        XCTAssertEqual(screen.place.frame.height, height, accuracy: 0.01)
        XCTAssertEqual(screen.place.frame.minY, screen.above.frame.maxY + 12, accuracy: 0.01)
        XCTAssertEqual(screen.below.frame.minY, screen.place.frame.maxY + 12, accuracy: 0.01)
        XCTAssertEqual(screen.place.content?.frame.origin, .zero)
        XCTAssertEqual(screen.place.content?.frame.width ?? 0, screen.place.bounds.width, accuracy: 0.01)
        XCTAssertLessThanOrEqual(screen.place.content?.frame.height ?? 1e9, height, "nothing of the message is cut off")
        // Laying the screen out again changes nothing
        screen.stack.setNeedsLayout()
        screen.stack.layoutIfNeeded()
        XCTAssertEqual(heights.count, 1)
    }

    func testClearingCollapsesBackToNothing() throws {
        let stage = Stage(self)
        let screen = screen(stage)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: screen.place.layoutWidth))
        weak var shown: UIView?
        autoreleasepool {
            XCTAssertTrue(stage.runtime.show(prepared, in: screen.place, animated: false))
            screen.stack.layoutIfNeeded()
            shown = screen.place.content
            XCTAssertNotNil(shown)
            screen.place.clear(animated: false)
            screen.stack.layoutIfNeeded()
        }
        wait(2, "the message's views to go") { shown == nil }
        XCTAssertTrue(screen.place.isEmpty)
        XCTAssertTrue(screen.place.isHidden)
        XCTAssertEqual(screen.place.currentHeight, 0)
        XCTAssertEqual(screen.below.frame.minY, screen.above.frame.maxY + 12, accuracy: 0.01)
        // Clearing an empty place is nothing
        screen.place.clear(animated: true)
        XCTAssertEqual(screen.place.subviews.count, 0)
    }

    func testAnAnimatedAppearanceEndsAtTheSameHeight() throws {
        let stage = Stage(self)
        let screen = screen(stage)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: screen.place.layoutWidth))
        XCTAssertTrue(stage.runtime.show(prepared, in: screen.place, animated: true))
        let height = ceil(CGFloat(prepared.surfaces[0].pointHeight) * 2) / 2
        XCTAssertEqual(screen.place.currentHeight, height, accuracy: 0.01)
        wait(3, "the place to settle") { abs(screen.place.frame.height - height) < 0.01 && (screen.place.content?.alpha ?? 0) == 1 }
        screen.place.clear(animated: true)
        wait(3, "the place to collapse") { screen.place.isHidden && screen.place.subviews.isEmpty }
        XCTAssertEqual(screen.below.frame.minY, screen.above.frame.maxY + 12, accuracy: 0.5)
    }

    func testReplacingAMessageKeepsOneMessageInThePlace() throws {
        let stage = Stage(self)
        let screen = screen(stage)
        let first = try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: screen.place.layoutWidth))
        let second = try XCTUnwrap(stage.prepare(self, stage.cardContent(picture: false, suffix: "2"), width: screen.place.layoutWidth))
        XCTAssertTrue(stage.runtime.show(first, in: screen.place, animated: false))
        XCTAssertTrue(stage.runtime.show(second, in: screen.place, animated: false))
        screen.stack.layoutIfNeeded()
        XCTAssertEqual(screen.place.subviews.count, 1)
        XCTAssertEqual(screen.place.currentHeight, CGFloat(second.surfaces[0].pointHeight), accuracy: 0.5)
    }

    func testADesignFrameMessageFollowsThePlacesWidthByScaling() throws {
        let stage = Stage(self)
        let screen = screen(stage)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: screen.place.layoutWidth))
        XCTAssertTrue(stage.runtime.show(prepared, in: screen.place, animated: false))
        screen.stack.layoutIfNeeded()
        let before = screen.place.currentHeight
        var widths: [CGFloat] = []
        screen.place.onWidthChange = { widths.append($0) }
        // The phone turns: the place is wider now
        screen.stack.frame.size.width = 700
        screen.stack.layoutIfNeeded()
        screen.stack.layoutIfNeeded()
        XCTAssertEqual(screen.place.bounds.width, 700, accuracy: 0.01)
        XCTAssertEqual(screen.place.content?.bounds.width ?? 0, 700, accuracy: 0.01)
        // The frame grows to 540 points, no further, and is centred in the wider place
        XCTAssertEqual(screen.place.currentHeight, before * 540 / (stage.window.bounds.width - 32), accuracy: 1)
        XCTAssertEqual(screen.place.frame.height, screen.place.currentHeight, accuracy: 0.05)
        // The new width is told once, after the layout pass: whatever the answer does to the place (another
        // message, none) never happens inside the screen's own layout
        XCTAssertEqual(widths, [])
        wait(2, "the width to be told") { widths == [700] }
        spin(0.05)
        XCTAssertEqual(widths, [700])
    }

    func testAMessageBuiltForAnotherWidthIsScaledToThePlaceBeforeItIsSeen() throws {
        let stage = Stage(self)
        let screen = screen(stage)
        // Prepared for a guess of the width (a place that has never been on screen), 30 points too narrow
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: screen.place.layoutWidth - 30))
        XCTAssertTrue(stage.runtime.show(prepared, in: screen.place, animated: false))
        screen.stack.layoutIfNeeded()
        screen.stack.layoutIfNeeded()
        let surface = try XCTUnwrap(screen.place.content as? MsgSurfaceView)
        XCTAssertEqual(surface.bounds.width, screen.place.bounds.width, accuracy: 0.5)
        XCTAssertEqual(surface.frame.origin, .zero)
        XCTAssertEqual(screen.place.frame.height, screen.place.currentHeight, accuracy: 0.01)
        XCTAssertLessThanOrEqual(surface.bounds.height, screen.place.currentHeight + 0.01)
        XCTAssertGreaterThan(surface.bounds.height, screen.place.currentHeight - 1)
    }

    func testAFailureWhileShowingLeavesThePlaceEmpty() throws {
        let stage = Stage(self)
        let screen = screen(stage)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: screen.place.layoutWidth))
        for site in [MsgSite.surfaceBuild, .componentMake, .placeAttach] {
            MsgFault.arm(site, .error(nil), times: 1)
            XCTAssertFalse(stage.runtime.show(prepared, in: screen.place, animated: false), site.rawValue)
            XCTAssertTrue(screen.place.isEmpty, site.rawValue)
            XCTAssertTrue(screen.place.isHidden, site.rawValue)
            MsgFault.disarmAll()
        }
        XCTAssertEqual(screen.below.frame.minY, screen.above.frame.maxY + 12, accuracy: 0.01)
        XCTAssertTrue(stage.runtime.show(prepared, in: screen.place, animated: false))
    }

    func testSwitchingMessagesOffClearsEveryPlaceAtOnce() throws {
        let stage = Stage(self)
        let screen = screen(stage)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: screen.place.layoutWidth))
        for close: (Stage) -> Void in [{ $0.services.gate.setEnabledInApp(false) }, { $0.services.gate.setRemote(.from(active: false, reason: "paused")) },
                                       { $0.services.gate.setRemote(.from(active: false, reason: "stopped")) }, { $0.host.set(MsgGate.featureKey, false); $0.services.gate.refresh() }] {
            stage.services.gate.setEnabledInApp(true)
            stage.services.gate.setRemote(.active)
            stage.host.set(MsgGate.featureKey, true)
            stage.services.gate.refresh()
            XCTAssertTrue(stage.runtime.show(prepared, in: screen.place, animated: false))
            close(stage)
            wait(2, "the place to clear") { screen.place.isEmpty }
            XCTAssertFalse(stage.runtime.show(prepared, in: screen.place, animated: false), "nothing is shown while off")
        }
    }

    func testThePlaceTellsWhenItComesOnScreenAndLeaves() {
        let stage = Stage(self)
        let place = MsgPlaceView()
        var events: [String] = []
        place.onAttach = { events.append("attach") }
        place.onDetach = { events.append("detach") }
        stage.root.view.addSubview(place)
        wait(2, "attach") { events == ["attach"] }
        place.removeFromSuperview()
        wait(2, "detach") { events == ["attach", "detach"] }
    }

    func testVisibilityCountsWhatIsInsideTheWindowAndInsideScrollViews() {
        let stage = Stage(self)
        let view = UIView(frame: CGRect(x: 0, y: 100, width: 100, height: 100))
        XCTAssertEqual(MsgVisibility.fraction(of: view), 0, "not in a window")
        stage.root.view.addSubview(view)
        XCTAssertEqual(MsgVisibility.fraction(of: view), 1, accuracy: 0.001)
        view.frame.origin.y = stage.window.bounds.height - 25
        XCTAssertEqual(MsgVisibility.fraction(of: view), 0.25, accuracy: 0.01)
        view.frame.origin.y = stage.window.bounds.height + 10
        XCTAssertEqual(MsgVisibility.fraction(of: view), 0)
        view.frame.origin.y = 100
        view.isHidden = true
        XCTAssertEqual(MsgVisibility.fraction(of: view), 0)
        view.isHidden = false
        stage.root.view.alpha = 0
        XCTAssertEqual(MsgVisibility.fraction(of: view), 0)
        stage.root.view.alpha = 1
        // Scrolled half out of a scroll view
        let scroll = UIScrollView(frame: CGRect(x: 0, y: 300, width: 200, height: 200))
        scroll.contentSize = CGSize(width: 200, height: 1_000)
        stage.root.view.addSubview(scroll)
        view.removeFromSuperview()
        view.frame = CGRect(x: 0, y: 150, width: 100, height: 100)
        scroll.addSubview(view)
        XCTAssertEqual(MsgVisibility.fraction(of: view), 0.5, accuracy: 0.01)
        scroll.contentOffset.y = 400
        XCTAssertEqual(MsgVisibility.fraction(of: view), 0)
        XCTAssertEqual(MsgVisibility.fraction(of: UIView(frame: .zero)), 0)
    }
}
