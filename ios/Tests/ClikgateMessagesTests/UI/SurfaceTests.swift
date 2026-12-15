import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

@MainActor
final class SurfaceTests: XCTestCase {
    func testEveryBlockBecomesAViewWhereTheEnginePutIt() throws {
        let stage = Stage(self)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: 328))
        let surface = try XCTUnwrap(stage.runtime.makeSurface(prepared))
        let layout = try XCTUnwrap(prepared.surfaces.first)
        XCTAssertEqual(surface.bounds.width, 328, accuracy: 0.01)
        XCTAssertEqual(surface.bounds.height, CGFloat(layout.pointHeight), accuracy: 0.01)
        stage.root.view.addSubview(surface)
        surface.frame.origin = CGPoint(x: 16, y: 112)

        // What was drawn, read back from the views, is what the engine worked out (to a hundredth of a point)
        let drawn = surface.reportedBoxes(in: stage.root.view)
        let meant = layout.reportedBoxes(originX: 16, originY: 112)
        XCTAssertEqual(drawn.map { $0.id }, ["root", "pic", "h", "body", "row", "go", "no"])
        XCTAssertEqual(drawn.count, meant.count)
        for (a, b) in zip(drawn, meant) {
            XCTAssertEqual(a.x, b.x, accuracy: 0.01, a.id)
            XCTAssertEqual(a.y, b.y, accuracy: 0.01, a.id)
            XCTAssertEqual(a.w, b.w, accuracy: 0.01, a.id)
            XCTAssertEqual(a.h, b.h, accuracy: 0.01, a.id)
            XCTAssertEqual(a.background, b.background, a.id)
            XCTAssertEqual(a.lines, b.lines, a.id)
        }
        XCTAssertEqual(drawn[0].background, "#0F3D3E")
        XCTAssertEqual(drawn[0].cornerRadius, 14 * 328.0 / 360, accuracy: 0.01)
        XCTAssertEqual(stage.reports.count, 0)
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: drawn.map { $0.json }))
    }

    func testTheSurfaceReallyDrawsItsBackgroundTextAndPicture() throws {
        let stage = Stage(self)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: 360))
        let surface = try XCTUnwrap(stage.runtime.makeSurface(prepared))
        stage.root.view.addSubview(surface)
        let bitmap = surface.bitmap(scale: 2)
        let boxes = try XCTUnwrap(prepared.surfaces.first).boxes
        func box(_ id: String) -> MsgBox { boxes.first { $0.id == id }! }
        // The card's background colour in its padding
        let edge = pixel(bitmap, x: Int(180 * 2), y: 8 * 2)
        XCTAssertEqual([edge.r, edge.g, edge.b], [0x0F, 0x3D, 0x3E])
        // The picture: the test image's dark green with a yellow middle
        let picture = box("pic")
        let middle = pixel(bitmap, x: Int((picture.x + picture.w / 2) * 2), y: Int((picture.y + picture.h / 2) * 2))
        XCTAssertGreaterThan(middle.r, 200)
        XCTAssertLessThan(middle.b, 80)
        // Ink in the heading's box that isn't the background (text was drawn there)
        let heading = box("h")
        var inked = 0
        for y in stride(from: Int(heading.y * 2), to: Int((heading.y + heading.h) * 2), by: 1) {
            for x in stride(from: Int(heading.x * 2), to: Int((heading.x + heading.w / 2) * 2), by: 1) {
                let p = pixel(bitmap, x: x, y: y)
                if abs(Int(p.r) - 0x0F) > 40 || abs(Int(p.g) - 0x3D) > 40 { inked += 1 }
            }
        }
        XCTAssertGreaterThan(inked, 50, "the heading's letters")
        // The primary button is filled with ink and has its label in white
        let go = box("go")
        let fill = pixel(bitmap, x: Int((go.x + 4) * 2), y: Int((go.y + go.h / 2) * 2))
        XCTAssertEqual([fill.r, fill.g, fill.b], [0x1A, 0x1A, 0x1A])
    }

    func testADesignFrameSurfaceScalesToANewWidthWithoutANewLayout() throws {
        let stage = Stage(self)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: 320))
        let surface = try XCTUnwrap(stage.runtime.makeSurface(prepared))
        stage.root.view.addSubview(surface)
        let before = surface.reportedBoxes(in: surface)
        XCTAssertTrue(surface.fits(width: 700))
        surface.rescale(toWidth: 400)
        XCTAssertEqual(surface.bounds.width, 400, accuracy: 0.01)
        for (a, b) in zip(before, surface.reportedBoxes(in: surface)) {
            XCTAssertEqual(b.x, a.x * 1.25, accuracy: 0.02, a.id)
            XCTAssertEqual(b.y, a.y * 1.25, accuracy: 0.02, a.id)
            XCTAssertEqual(b.w, a.w * 1.25, accuracy: 0.02, a.id)
            XCTAssertEqual(b.h, a.h * 1.25, accuracy: 0.02, a.id)
        }
        // Never past 540 points: a wider surface centres the frame
        surface.rescale(toWidth: 640)
        let after = surface.reportedBoxes(in: surface)
        XCTAssertEqual(surface.bounds.width, 640, accuracy: 0.01)
        for (a, b) in zip(before, after) {
            XCTAssertEqual(b.x, 50 + a.x * 1.6875, accuracy: 0.02, a.id)
            XCTAssertEqual(b.y, a.y * 1.6875, accuracy: 0.02, a.id)
            XCTAssertEqual(b.w, a.w * 1.6875, accuracy: 0.02, a.id)
            XCTAssertEqual(b.h, a.h * 1.6875, accuracy: 0.02, a.id)
        }
        XCTAssertEqual(surface.size(forWidth: 180).height, surface.bounds.height * 180 / 540, accuracy: 0.01)
        // Numbers that aren't a width change nothing
        surface.rescale(toWidth: .nan)
        surface.rescale(toWidth: -5)
        XCTAssertEqual(surface.bounds.width, 640, accuracy: 0.01)
    }

    func testAMatchMyAppSurfaceNeedsANewLayoutForANewWidth() throws {
        let stage = Stage(self)
        stage.services.setStyles(ReferenceStyles())
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(mode: "match_app"), width: 320))
        let surface = try XCTUnwrap(stage.runtime.makeSurface(prepared))
        XCTAssertTrue(surface.fits(width: 320))
        XCTAssertFalse(surface.fits(width: 400))
        surface.rescale(toWidth: 400)
        XCTAssertEqual(surface.bounds.width, 320, accuracy: 0.01)
    }

    func testAButtonTapRunsItsCheckedActionAndNothingElse() throws {
        final class Performer: MsgActionPerforming {
            var performed: [(MsgSafeAction, String?)] = []
            func perform(_ action: MsgSafeAction, message: MsgRef, blockId: String?) { performed.append((action, blockId)) }
        }
        let stage = Stage(self)
        let performer = Performer()
        stage.runtime.performer = performer
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: 328))
        let surface = try XCTUnwrap(stage.runtime.makeSurface(prepared))
        stage.root.view.addSubview(surface)
        let buttons = surface.subviews.flatMap { $0.subviews }.compactMap { $0 as? MsgBoxView }.filter { $0.box.kind == .button }
        XCTAssertEqual(buttons.map { $0.box.id }, ["go", "no"])
        XCTAssertTrue(buttons.allSatisfy { $0.isUserInteractionEnabled && $0.accessibilityTraits.contains(.button) })
        // On a narrow phone the design is scaled down and a 44-unit button is about 40 points tall on screen; the
        // touch area is still at least 44 points
        for button in buttons {
            XCTAssertLessThan(button.bounds.height * surface.scale, 44)
            let above = CGPoint(x: button.bounds.midX, y: -1.5), below = CGPoint(x: button.bounds.midX, y: button.bounds.maxY + 1.5)
            XCTAssertTrue(button.point(inside: above, with: nil) && button.point(inside: below, with: nil), button.box.id)
            XCTAssertFalse(button.point(inside: CGPoint(x: button.bounds.midX, y: -20), with: nil), button.box.id)
        }
        buttons[0].fire()
        buttons[1].fire()
        XCTAssertEqual(performer.performed.map { $0.0.target }, [.appPath("/wallet/fund", data: [:]), .close])
        XCTAssertEqual(performer.performed.map { $0.1 }, ["go", "no"])
        // Other blocks never take touches
        let others = surface.subviews.flatMap { $0.subviews }.compactMap { $0 as? MsgBoxView }.filter { $0.box.kind != .button }
        XCTAssertTrue(others.allSatisfy { !$0.isUserInteractionEnabled })
    }

    func testAMessageThatCanBeTappedAsAWholeSaysSoToScreenReaders() throws {
        let stage = Stage(self)
        var content = stage.cardContent()
        content["tap_action"] = ["type": "deep_link", "path": "/offers"]
        let prepared = try XCTUnwrap(stage.prepare(self, content, width: 328))
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 100, width: 328, height: 0))
        stage.root.view.addSubview(place)
        XCTAssertTrue(stage.runtime.show(prepared, in: place, animated: false))
        let surface = try XCTUnwrap(place.content as? MsgSurfaceView)
        XCTAssertNotNil(surface.onSurfaceTap)
        var said: [MsgBoxView] = []
        func elements(_ view: UIView) {
            if let box = view as? MsgBoxView, box.isAccessibilityElement { said.append(box) }
            view.subviews.forEach(elements)
        }
        elements(surface)
        XCTAssertGreaterThan(said.count, 3, "its picture, its texts and its buttons")
        for box in said {
            // Every one is a button: what the message says opens it, its buttons do what they say
            XCTAssertTrue(box.accessibilityTraits.contains(.button), box.box.id)
            guard box.box.kind != .button else { continue }
            // A screen reader activates it with a tap where it is, which lands on the message and not on a button
            let point = surface.convert(CGPoint(x: box.bounds.midX, y: box.bounds.midY), from: box)
            let hit = try XCTUnwrap(surface.hitTest(point, with: nil), box.box.id)
            XCTAssertTrue(hit.isDescendant(of: surface), box.box.id)
            XCTAssertNotEqual((hit as? MsgBoxView)?.box.kind, .button, box.box.id)
        }
        XCTAssertTrue(surface.gestureRecognizers?.contains { $0 is UITapGestureRecognizer && $0.isEnabled } == true)

        // A message without a tap of its own: its texts are only texts
        let plain = try XCTUnwrap(stage.runtime.makeSurface(try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: 328))))
        said = []
        elements(plain)
        for box in said where box.box.kind != .button {
            XCTAssertFalse(box.accessibilityTraits.contains(.button), box.box.id)
        }
        XCTAssertGreaterThan(said.count, 3)
    }

    func testAnActionThatFailsTheCheckAtTheTapIsNeverRun() throws {
        final class Performer: MsgActionPerforming {
            var count = 0
            func perform(_ action: MsgSafeAction, message: MsgRef, blockId: String?) { count += 1 }
        }
        let stage = Stage(self)
        let performer = Performer()
        stage.runtime.performer = performer
        var content = stage.cardContent(picture: false)
        var root = content["root"] as! [String: Any]
        root["children"] = [stage.block("bad", "button", ["text": "t_go", "action": ["type": "web", "url": "https://10.0.0.1/steal"]])]
        content["root"] = root
        let prepared = try XCTUnwrap(stage.prepare(self, content, width: 328))
        let surface = try XCTUnwrap(stage.runtime.makeSurface(prepared))
        let button = try XCTUnwrap(surface.subviews.flatMap { $0.subviews }.compactMap { $0 as? MsgBoxView }.first { $0.box.kind == .button })
        button.fire()
        XCTAssertEqual(performer.count, 0)
        XCTAssertEqual(stage.reports.reasons, [.actionUnsafe])
        // And with the gate closed a tap does nothing at all
        stage.reports.clear()
        stage.services.gate.setEnabledInApp(false)
        button.fire()
        XCTAssertEqual(stage.reports.count, 0)
    }

    func testAComponentThatFailsHidesTheWholeMessage() throws {
        struct Failing: MsgBlockComponent {
            func makeView(_ box: MsgBox, _ context: MsgSurfaceContext) throws -> UIView { throw MsgSkipReason.renderFailed }
        }
        let stage = Stage(self)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: 328))
        stage.runtime.components.register(Failing(), for: .badge)   // not used by this message: no effect
        XCTAssertNotNil(stage.runtime.makeSurface(prepared))
        stage.runtime.components.register(Failing(), for: .text)
        XCTAssertNil(stage.runtime.makeSurface(prepared))
        XCTAssertEqual(stage.reports.reasons, [.renderFailed])
    }

    func testFaultsWhileBuildingNeverReachAView() throws {
        let stage = Stage(self)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: 328))
        func copy(_ id: String) -> MsgPrepared {
            MsgPrepared(message: MsgRef(id: id), layout: prepared.layout, surfaces: prepared.surfaces, images: prepared.images,
                        env: prepared.env, screenScale: 2)
        }
        for (index, (site, kind, reason)) in [(MsgSite.surfaceBuild, MsgFault.Kind.error(nil), MsgSkipReason.faultInjected),
                                              (.componentMake, .error(nil), .faultInjected),
                                              (.componentMake, .corrupt, .layoutFailed)].enumerated() {   // a frame that isn't a number
            stage.reports.clear()
            MsgFault.arm(site, kind, times: 1)
            XCTAssertNil(stage.runtime.makeSurface(copy("message \(index)")), site.rawValue)
            XCTAssertEqual(stage.reports.reasons, [reason], site.rawValue)
            MsgFault.disarmAll()
        }
        XCTAssertNotNil(stage.runtime.makeSurface(copy("another")))
    }

    func testAPreparedMessageWithoutItsPictureIsNotDrawn() throws {
        let stage = Stage(self)
        var prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: 328))
        prepared.images.removeAll()
        XCTAssertNil(stage.runtime.makeSurface(prepared))
        XCTAssertEqual(stage.reports.reasons, [.assetMissing])
    }

    func testGeometryRefusesNumbersThatWouldStopTheApp() {
        XCTAssertNoThrow(try MsgGeometry.frame(x: 0, y: 0, w: 10, h: 10))
        for (x, y, w, h) in [(Double.nan, 0.0, 1.0, 1.0), (0, .infinity, 1, 1), (0, 0, -1, 1), (0, 0, 1, .nan), (1e9, 0, 1, 1), (0, 0, 1e9, 1)] {
            XCTAssertThrowsError(try MsgGeometry.frame(x: x, y: y, w: w, h: h))
        }
        XCTAssertEqual(MsgGeometry.clean(.nan), 0)
        XCTAssertEqual(MsgGeometry.clean(.infinity, fallback: 3), 3)
        XCTAssertEqual(MsgGeometry.clean(CGSize(width: -4, height: CGFloat.nan)), .zero)
    }

    func testGradientsFollowTheirAngle() {
        let size = CGSize(width: 200, height: 100)
        let up = MsgBoxView.gradientPoints(angle: 0, size: size)
        XCTAssertEqual(up.start.y, 1, accuracy: 1e-6)
        XCTAssertEqual(up.end.y, 0, accuracy: 1e-6)
        let right = MsgBoxView.gradientPoints(angle: 90, size: size)
        XCTAssertEqual(right.start.x, 0, accuracy: 1e-6)
        XCTAssertEqual(right.end.x, 1, accuracy: 1e-6)
        let none = MsgBoxView.gradientPoints(angle: 45, size: .zero)
        XCTAssertTrue(none.start.x.isFinite && none.end.y.isFinite)
    }

    func testAShadowsShapeGrowsAndShrinksWithItsSpreadAndItsCornersWithIt() throws {
        let stage = Stage(self)
        func content(shadow: [String: Any]?) -> [String: Any] {
            var style: [String: Any] = ["background": "#FFFFFF", "corner_radius": 10, "padding": 20]
            style["shadow"] = shadow
            return ["schema_version": 1, "design_mode": "custom",
                    "root": stage.block("root", "container", ["style": style, "children": [stage.block("t", "text", ["text": "t_title"])]])]
        }
        /// The root box's view and the bounds of its shadow's shape, measured from the box's own corner.
        func drawn(spread: Double) throws -> (view: MsgBoxView, shape: CGRect) {
            let prepared = try XCTUnwrap(stage.prepare(self, content(shadow: ["x": 0, "y": 4, "blur": 12, "spread": spread, "color": "#00000040"]),
                                                       width: 360))
            let surface = try XCTUnwrap(stage.runtime.makeSurface(prepared))
            stage.root.view.addSubview(surface)
            surface.layoutIfNeeded()
            let all = [surface] + surface.subviews + surface.subviews.flatMap { $0.subviews }
            let root = try XCTUnwrap(all.compactMap { $0 as? MsgBoxView }.first { $0.box.id == "root" })
            root.layoutIfNeeded()
            XCTAssertGreaterThan(root.layer.shadowOpacity, 0)
            XCTAssertEqual(root.layer.shadowRadius, 6, accuracy: 1e-6, "the system blurs with half the CSS blur")
            XCTAssertEqual(root.layer.shadowOffset, CGSize(width: 0, height: 4))
            let path = try XCTUnwrap(root.layer.shadowPath)
            return (root, path.isEmpty ? .null : path.boundingBoxOfPath)
        }
        let none = try drawn(spread: 0)
        let size = none.view.bounds.size
        XCTAssertGreaterThan(size.width, 100)
        XCTAssertEqual(none.shape.origin.x, 0, accuracy: 0.01)
        XCTAssertEqual(none.shape.size.width, size.width, accuracy: 0.01)
        XCTAssertEqual(none.shape.size.height, size.height, accuracy: 0.01)

        let wide = try drawn(spread: 8).shape
        XCTAssertEqual(wide.minX, -8, accuracy: 0.01, "grown by the spread on every side")
        XCTAssertEqual(wide.minY, -8, accuracy: 0.01)
        XCTAssertEqual(wide.width, size.width + 16, accuracy: 0.01)
        XCTAssertEqual(wide.height, size.height + 16, accuracy: 0.01)

        let tight = try drawn(spread: -6).shape
        XCTAssertEqual(tight.minX, 6, accuracy: 0.01, "a negative spread shrinks it")
        XCTAssertEqual(tight.minY, 6, accuracy: 0.01)
        XCTAssertEqual(tight.width, size.width - 12, accuracy: 0.01)
        XCTAssertEqual(tight.height, size.height - 12, accuracy: 0.01)

        XCTAssertTrue(try drawn(spread: -50).shape.isNull, "shrunk to nothing: no shadow at all")
        XCTAssertEqual(stage.reports.count, 0)
    }

    func testNothingIsDrawnWhileTheGateIsClosed() throws {
        let stage = Stage(self)
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), width: 328))
        stage.services.gate.setRemote(.from(active: false, reason: "paused"))
        XCTAssertNil(stage.runtime.makeSurface(prepared))
        XCTAssertNil(try stage.prepare(self, stage.cardContent(), width: 328))
        XCTAssertEqual(stage.reports.count, 0, "a pause isn't a failure")
    }
}
