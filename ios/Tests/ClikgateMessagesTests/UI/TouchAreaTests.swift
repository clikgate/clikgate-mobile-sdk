import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// What is touched is at least 44 points across: a button, a message that is tapped as a whole, the close button.
/// No box moves for it: only where a touch counts grows.
@MainActor
final class TouchAreaTests: XCTestCase {
    private func surface(_ stage: Stage, _ content: [String: Any], width: CGFloat = 358) throws -> (MsgSurfaceView, MsgPrepared) {
        let prepared = try XCTUnwrap(stage.prepare(self, content, width: width))
        return (try XCTUnwrap(stage.runtime.makeSurface(prepared)), prepared)
    }

    private func button(_ surface: MsgSurfaceView, _ id: String = "go") throws -> MsgBoxView {
        func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
        return try XCTUnwrap(all(surface).compactMap { $0 as? MsgBoxView }.first { $0.box.id == id })
    }

    func testASmallButtonIs44PointsToTouchAndItsBoxStaysAsItIs() throws {
        let stage = Stage(self)
        // The app's theme sizes, as the module's start sets them (a bare stage has the design frame's, where every
        // button is at least 44 points tall)
        stage.services.setStyles(MsgThemeStyles(theme: MsgTheme()))
        // Match my app, small: a button 36 points tall between a heading and a text
        let content: [String: Any] = ["schema_version": 1, "design_mode": "match_app", "root": stage.block("root", "container", ["children": [
            stage.block("h", "heading", ["text": "t_title"]),
            stage.block("go", "button", ["text": "t_go", "style": ["size": "small"], "action": ["type": "close"]]),
            stage.block("body", "text", ["text": "t_body"]),
        ]])]
        let (surface, prepared) = try surface(stage, content)
        stage.root.view.addSubview(surface)
        let box = try XCTUnwrap(prepared.surfaces.first?.boxes.first { $0.id == "go" })
        XCTAssertEqual(box.h, 36, accuracy: 0.01)
        let button = try button(surface)
        let frame = button.convert(button.bounds, to: surface)
        XCTAssertEqual(frame.height, 36, accuracy: 0.01, "the box is not made taller")
        XCTAssertGreaterThan(frame.width, 44)
        // Four points above and below its box are the button's too
        for y in [frame.minY - 3.5, frame.minY + 1, frame.midY, frame.maxY - 1, frame.maxY + 3.5] {
            XCTAssertTrue(surface.hitTest(CGPoint(x: frame.midX, y: y), with: nil) === button, "\(y)")
        }
        for point in [CGPoint(x: frame.midX, y: frame.minY - 5), CGPoint(x: frame.midX, y: frame.maxY + 5), CGPoint(x: frame.minX - 2, y: frame.midY),
                      CGPoint(x: frame.maxX + 2, y: frame.midY)] {
            XCTAssertFalse(surface.hitTest(point, with: nil) === button, "\(point)")
        }
    }

    func testAButtonOnAScaledDownDesignIs44PointsOnTheScreen() throws {
        let stage = Stage(self)
        // A custom design on a place 288 points wide: 0.8 of the frame, so a button of 44 units is 35.2 points tall
        let content: [String: Any] = ["schema_version": 1, "design_mode": "custom", "root": stage.block("root", "container", [
            "style": ["padding": 20], "children": [
                stage.block("h", "heading", ["text": "t_title"]),
                stage.block("go", "button", ["text": "t_go", "action": ["type": "close"]]),
                stage.block("body", "text", ["text": "t_body"]),
            ]])]
        let (surface, _) = try surface(stage, content, width: 288)
        stage.root.view.addSubview(surface)
        let button = try button(surface)
        let frame = button.convert(button.bounds, to: surface)
        XCTAssertEqual(frame.height, 35.2, accuracy: 0.05)
        XCTAssertTrue(surface.hitTest(CGPoint(x: frame.midX, y: frame.minY - 4), with: nil) === button)
        XCTAssertTrue(surface.hitTest(CGPoint(x: frame.midX, y: frame.maxY + 4), with: nil) === button)
        XCTAssertFalse(surface.hitTest(CGPoint(x: frame.midX, y: frame.minY - 5.5), with: nil) === button)
    }

    func testAButtonAtTheEdgeOfItsMessageIsTouchedPastTheEdgeOfItsPlace() throws {
        let stage = Stage(self)
        // No padding: the small button's box ends where the message ends
        let content: [String: Any] = ["schema_version": 1, "design_mode": "custom", "root": stage.block("root", "container", ["children": [
            stage.block("h", "heading", ["text": "t_title"]),
            stage.block("go", "button", ["text": "t_go", "style": ["height": 30, "padding": [4, 20]], "action": ["type": "close"]]),
        ]])]
        let (surface, _) = try surface(stage, content, width: 288)
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 120, width: 288, height: surface.bounds.height))
        stage.root.view.addSubview(place)
        place.show(surface, height: surface.bounds.height, animated: false)
        place.layoutIfNeeded()
        let button = try button(surface)
        let frame = button.convert(button.bounds, to: stage.root.view)
        XCTAssertEqual(frame.maxY, place.frame.maxY, accuracy: 0.5, "the button ends at the place's edge")
        XCTAssertLessThan(frame.height, 44)
        let reach = (44 - frame.height) / 2
        // Below the place, as far as the button's 44 points reach: the button; further down: the app's own view
        XCTAssertTrue(stage.root.view.hitTest(CGPoint(x: frame.midX, y: frame.maxY + reach - 0.5), with: nil) === button)
        XCTAssertTrue(stage.root.view.hitTest(CGPoint(x: frame.midX, y: frame.maxY + reach + 1), with: nil) === stage.root.view)
        // Beside the button, outside the place, nothing of the message is touched
        XCTAssertTrue(stage.root.view.hitTest(CGPoint(x: frame.maxX + 60, y: frame.maxY + 2), with: nil) === stage.root.view)
        XCTAssertTrue(stage.root.view.hitTest(CGPoint(x: place.frame.midX, y: place.frame.minY - 2), with: nil) === stage.root.view)
    }

    func testAMessageTappedAsAWholeIsAtLeast44PointsToTouch() throws {
        let stage = Stage(self)
        // One line of small text, no padding: a banner some 18 points tall
        let content: [String: Any] = ["schema_version": 1, "design_mode": "custom", "root": stage.block("root", "container", ["children": [
            stage.block("h", "text", ["text": "t_go", "style": ["font_size": 13]]),
        ]])]
        let (surface, _) = try surface(stage, content, width: 360)
        let place = MsgPlaceView(frame: CGRect(x: 0, y: 120, width: 360, height: surface.bounds.height))
        stage.root.view.addSubview(place)
        place.show(surface, height: surface.bounds.height, animated: false)
        place.layoutIfNeeded()
        XCTAssertLessThan(place.frame.height, 30)
        let reach = (44 - place.frame.height) / 2
        let above = CGPoint(x: 180, y: place.frame.minY - reach + 1), below = CGPoint(x: 180, y: place.frame.maxY + reach - 1)
        // Without a tap on the whole message, a touch beside it is the app's
        XCTAssertTrue(stage.root.view.hitTest(above, with: nil) === stage.root.view)
        // With one, the message takes it
        var taps = 0
        surface.onSurfaceTap = { taps += 1 }
        XCTAssertTrue(stage.root.view.hitTest(above, with: nil) === surface)
        XCTAssertTrue(stage.root.view.hitTest(below, with: nil) === surface)
        XCTAssertTrue(stage.root.view.hitTest(CGPoint(x: 180, y: place.frame.midY), with: nil)?.isDescendant(of: surface) == true)
        XCTAssertTrue(stage.root.view.hitTest(CGPoint(x: 180, y: place.frame.minY - reach - 1), with: nil) === stage.root.view)
        XCTAssertTrue(stage.root.view.hitTest(CGPoint(x: 180, y: place.frame.maxY + reach + 1), with: nil) === stage.root.view)
        XCTAssertEqual(taps, 0)
        // A message that is 44 points or more takes nothing from around it
        let tall: [String: Any] = ["schema_version": 1, "design_mode": "custom", "root": stage.block("root", "container", [
            "style": ["padding": 20], "children": [stage.block("h", "text", ["text": "t_go"])]])]
        let (card, _) = try self.surface(stage, tall, width: 360)
        let other = MsgPlaceView(frame: CGRect(x: 0, y: 300, width: 360, height: card.bounds.height))
        stage.root.view.addSubview(other)
        other.show(card, height: card.bounds.height, animated: false)
        card.onSurfaceTap = {}
        XCTAssertGreaterThanOrEqual(other.frame.height, 44)
        XCTAssertTrue(stage.root.view.hitTest(CGPoint(x: 180, y: other.frame.minY - 1), with: nil) === stage.root.view)
        XCTAssertTrue(stage.root.view.hitTest(CGPoint(x: 180, y: other.frame.maxY + 1), with: nil) === stage.root.view)
    }
}
