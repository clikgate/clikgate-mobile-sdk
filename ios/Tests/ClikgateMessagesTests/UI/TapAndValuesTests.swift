import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// Taps on any block as they are drawn and touched, and the cover over the app's own values in a picture for the
/// dashboard.
@MainActor
final class TapAndValuesTests: XCTestCase {
    private final class Performer: MsgActionPerforming {
        var done: [String] = []
        func perform(_ action: MsgSafeAction, message: MsgRef, blockId: String?) { done.append(blockId ?? "") }
    }

    private func content(_ extra: [String: Any] = [:]) -> [String: Any] {
        var tap: [String: Any] = ["action": ["type": "deep_link", "path": "/offers"], "label": "l_tap"]
        for (key, value) in extra { tap[key] = value }
        return ["schema_version": 2, "design_mode": "custom",
                "root": ["id": "root", "type": "container", "style": ["padding": 16, "spacing": 30, "background": "#FFFFFF"], "children": [
                    ["id": "h", "type": "heading", "text": "t_title"],
                    ["id": "offer", "type": "text", "text": "t_go", "tap": tap],
                    ["id": "b", "type": "text", "text": "t_body"],
                ]]]
    }

    private func surface(_ stage: Stage, _ content: [String: Any], untappable: [String] = []) throws -> (MsgSurfaceView, MsgPrepared) {
        let request = try stage.request(content, format: "inline_card", width: 360)
        request.env.texts["l_tap"] = "Open the offer"
        request.env.untappable = untappable
        let done = expectation(description: "prepared")
        let result = Locked<MsgPrepared?>(nil)
        stage.runtime.prepare(request) { prepared in
            result.value = prepared
            done.fulfill()
        }
        wait(for: [done], timeout: 15)
        let prepared = try XCTUnwrap(result.value)
        let surface = try XCTUnwrap(stage.runtime.makeSurface(prepared))
        stage.root.view.addSubview(surface)
        return (surface, prepared)
    }

    private func view(_ surface: MsgSurfaceView, _ id: String) throws -> MsgBoxView {
        func all(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(all) }
        return try XCTUnwrap(all(surface).compactMap { $0 as? MsgBoxView }.first { $0.box.id == id })
    }

    func testATappableBlockTakesTouchesInAnAreaOf44PointsAndRunsItsCheckedAction() throws {
        let stage = Stage(self)
        let performer = Performer()
        stage.runtime.performer = performer
        let (surface, prepared) = try surface(stage, content())
        let block = try view(surface, "offer")
        let frame = block.convert(block.bounds, to: surface)
        XCTAssertLessThan(frame.height, 44)
        let area = try XCTUnwrap(prepared.surfaces.first?.hits.first { $0.box.id == "offer" })
        XCTAssertGreaterThanOrEqual(area.h, 44 - 0.01)
        XCTAssertGreaterThanOrEqual(area.w, 44 - 0.01)
        // Everywhere in its area the touch is the block's; just outside it, not
        for y in [frame.midY, CGFloat(area.y) + 1, CGFloat(area.y + area.h) - 1] {
            XCTAssertTrue(surface.hitTest(CGPoint(x: frame.midX, y: y), with: nil) === block, "\(y)")
        }
        for y in [CGFloat(area.y) - 2, CGFloat(area.y + area.h) + 2] {
            XCTAssertFalse(surface.hitTest(CGPoint(x: frame.midX, y: y), with: nil) === block, "\(y)")
        }
        // A screen reader finds one element with its label, as large as the area
        XCTAssertTrue(block.isAccessibilityElement)
        XCTAssertEqual(block.accessibilityLabel, "Open the offer")
        XCTAssertTrue(block.accessibilityTraits.contains(.button))
        let own = UIAccessibility.convertToScreenCoordinates(block.bounds, in: block)
        XCTAssertEqual(block.accessibilityFrame.height / own.height, CGFloat(area.h) / frame.height, accuracy: 0.03)
        // Pressed, it dims; let go, it is as it was
        block.isHighlighted = true
        XCTAssertEqual(block.alpha, 0.6, accuracy: 0.01)
        block.isHighlighted = false
        XCTAssertEqual(block.alpha, 1, accuracy: 0.01)
        block.fire()
        XCTAssertEqual(performer.done, ["offer"])
        XCTAssertTrue(block.accessibilityActivate())
        XCTAssertEqual(performer.done, ["offer", "offer"])
        XCTAssertEqual(stage.reports.count, 0)
    }

    func testWithoutThePressEffectNothingDims() throws {
        let stage = Stage(self)
        let (surface, _) = try surface(stage, content(["press_effect": "none"]))
        let block = try view(surface, "offer")
        block.isHighlighted = true
        XCTAssertEqual(block.alpha, 1, accuracy: 0.01)
    }

    func testABlockWhoseActionIsNotAllowedIsDrawnTheSameAndTakesNoTouches() throws {
        let stage = Stage(self)
        let performer = Performer()
        stage.runtime.performer = performer
        let (allowed, _) = try surface(stage, content())
        let (surface, prepared) = try surface(stage, content(), untappable: ["offer"])
        let block = try view(surface, "offer")
        XCTAssertEqual(block.frame, try view(allowed, "offer").frame, "nothing moves")
        XCTAssertEqual(surface.bounds.size, allowed.bounds.size)
        XCTAssertTrue(prepared.surfaces.first?.hits.isEmpty ?? false)
        let frame = block.convert(block.bounds, to: surface)
        XCTAssertFalse(surface.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil) is MsgBoxView, "a touch there is nobody's")
        XCTAssertNil(surface.tappable(at: CGPoint(x: frame.midX, y: frame.midY)))
        XCTAssertFalse(block.accessibilityTraits.contains(.button))
        XCTAssertEqual(stage.reports.count, 0, "the message shows; nothing is skipped")
        // What decides it: the same check as at every tap, with this person's values
        let layout = try MsgLayoutParser.parse(content(["action": ["type": "custom", "key": "open_help"]]), format: "inline_card")
        var policy = MsgActionPolicy()
        policy.customKeys = ["open_help"]
        XCTAssertEqual(layout.untappable(policy: policy, values: nil), [])
        policy.customKeys = ["something_else"]
        XCTAssertEqual(layout.untappable(policy: policy, values: nil), ["offer"])
    }

    // MARK: The app's own values in a picture

    private func picture(_ stage: Stage, of view: UIView, _ prepared: MsgPrepared) throws -> (pixels: [UInt8], width: Int, height: Int) {
        let done = expectation(description: "picture")
        let result = Locked<Data?>(nil)
        stage.runtime.picture(of: view, prepared) { png, _, _, _ in
            result.value = png
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        let image = try XCTUnwrap(UIImage(data: try XCTUnwrap(result.value)))
        let shown = UIImageView(image: image)
        shown.frame = CGRect(origin: .zero, size: view.bounds.size)
        return shown.bitmap()
    }

    func testAPictureForTheDashboardAlwaysCoversTheWordsThatHoldTheAppsValues() throws {
        let stage = Stage(self)
        // A phone that an earlier build paired with "show my values" kept beside the pairing: the pairing stands,
        // the choice counts for nothing
        let file = stage.folder.appendingPathComponent("signing.json")
        XCTAssertTrue(MsgFile.write(["#": MsgPairCode.newPreviewId(), "#+": Date().timeIntervalSince1970 + 3_600, "#v": true] as [String: Any], to: file))
        stage.services.signing.use(file: file, test: true)
        XCTAssertTrue(stage.services.signing.isPaired)
        let (surface, prepared) = try surface(stage, content())
        prepared.localTextIds = ["t_title"]
        let heading = try view(surface, "h"), body = try view(surface, "b")
        let covered = heading.convert(heading.bounds, to: surface), open = body.convert(body.bounds, to: surface)
        let veiled = try picture(stage, of: surface, prepared)
        // Every pixel of the heading's box is the cover's grey; the text beside it is as drawn
        for point in [CGPoint(x: covered.minX + 1, y: covered.minY + 1), CGPoint(x: covered.midX, y: covered.midY), CGPoint(x: covered.maxX - 2, y: covered.maxY - 2)] {
            let p = pixel(veiled, x: Int(point.x), y: Int(point.y))
            XCTAssertTrue(p.r == p.g && p.g == p.b && p.r > 100 && p.r < 160, "\(point): \(p)")
        }
        let beside = pixel(veiled, x: Int(open.maxX - 1), y: Int(open.maxY) + 4)
        XCTAssertTrue(beside.r > 240 && beside.g > 240 && beside.b > 240, "\(beside)")
        // The view on the phone itself is never covered
        let live = surface.bitmap()
        let corner = pixel(live, x: Int(covered.maxX - 2), y: Int(covered.maxY - 2))
        XCTAssertTrue(corner.r > 240, "\(corner)")
        // The old choice is taken off the phone the next time the pairing is written
        stage.services.signing.setPaired(true, id: MsgPairCode.newPreviewId())
        XCTAssertTrue(stage.services.signing.save())
        let kept = try XCTUnwrap(MsgFile.read(file) as? [String: Any])
        XCTAssertNotNil(kept["#"])
        XCTAssertNil(kept["#v"])
    }

    func testAPictureForTheDashboardCoversACountdownsAndAProgressBarsLabelThatHoldsAnAppsValue() throws {
        let stage = Stage(self)
        stage.services.signing.use(file: stage.folder.appendingPathComponent("signing.json"), test: true)
        stage.services.signing.setPaired(true)
        let content: [String: Any] = ["schema_version": 2, "design_mode": "custom",
            "root": ["id": "root", "type": "container", "style": ["padding": 16, "spacing": 30, "background": "#FFFFFF"], "children": [
                ["id": "ends", "type": "countdown", "to": "2099-01-01T00:00:00Z", "label": "t_title"],
                ["id": "done", "type": "progress", "goal_keys": ["first_deposit"], "label": "t_go"],
                ["id": "b", "type": "text", "text": "t_body"],
            ]]]
        let (surface, prepared) = try surface(stage, content)
        prepared.localTextIds = ["t_title", "t_go"]
        let veiled = try picture(stage, of: surface, prepared)
        for id in ["ends", "done"] {
            let block = try view(surface, id)
            let covered = block.convert(block.bounds, to: surface)
            XCTAssertGreaterThan(covered.height, 4, id)
            // Every pixel of the block that draws the label is the cover's grey
            for point in [CGPoint(x: covered.minX + 1, y: covered.minY + 1), CGPoint(x: covered.midX, y: covered.midY), CGPoint(x: covered.maxX - 2, y: covered.maxY - 2)] {
                let p = pixel(veiled, x: Int(point.x), y: Int(point.y))
                XCTAssertTrue(p.r == p.g && p.g == p.b && p.r > 100 && p.r < 160, "\(id) \(point): \(p)")
            }
        }
        // A label without a value of the app's is as drawn
        prepared.localTextIds = ["t_go"]
        let partly = try picture(stage, of: surface, prepared)
        let ends = try view(surface, "ends")
        let open = ends.convert(ends.bounds, to: surface)
        let corner = pixel(partly, x: Int(open.maxX - 2), y: Int(open.maxY - 2))
        XCTAssertFalse(corner.r == corner.g && corner.g == corner.b && corner.r > 100 && corner.r < 160, "\(corner)")
    }
}
