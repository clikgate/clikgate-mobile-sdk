import CoreText
import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// What happens inside a box when it is drawn (nothing here moves a box): the frame's scale and place, label lines,
/// countdown digits, the progress fill, a pop-up taller than its space, and the widths each format gets.
@MainActor
final class DrawingRulesTests: XCTestCase {
    private func content(_ children: [[String: Any]], rootStyle: [String: Any] = ["background": "#FFFFFF"]) -> [String: Any] {
        ["schema_version": 1, "design_mode": "custom", "root": ["id": "root", "type": "container", "style": rootStyle, "children": children]]
    }

    private func surface(_ stage: Stage, _ content: [String: Any], format: String = "inline_card", width: CGFloat = 360, rtl: Bool = false,
                         goals: [String] = []) throws -> (MsgSurfaceView, MsgPrepared) {
        let request = try stage.request(content, format: format, width: width, rtl: rtl)
        request.env.goalsDone = goals
        let done = expectation(description: "prepared")
        let result = Locked<MsgPrepared?>(nil)
        stage.runtime.prepare(request) { prepared in
            result.value = prepared
            done.fulfill()
        }
        wait(for: [done], timeout: 15)
        let prepared = try XCTUnwrap(result.value)
        let view = try XCTUnwrap(stage.runtime.makeSurface(prepared))
        stage.root.view.addSubview(view)
        return (view, prepared)
    }

    /// The rows (or columns) of `rect`, in pixels of a surface drawn at 2 pixels a unit, that hold a pixel darker than
    /// mid grey: where the ink is.
    private func ink(_ bitmap: (pixels: [UInt8], width: Int, height: Int), _ rect: CGRect, rows: Bool) -> [Int] {
        let xs = max(0, Int(rect.minX * 2))..<min(bitmap.width, Int(rect.maxX * 2))
        let ys = max(0, Int(rect.minY * 2))..<min(bitmap.height, Int(rect.maxY * 2))
        func dark(_ x: Int, _ y: Int) -> Bool {
            let p = pixel(bitmap, x: x, y: y)
            return Int(p.r) + Int(p.g) + Int(p.b) < 3 * 128
        }
        return rows ? ys.filter { y in xs.contains { dark($0, y) } } : xs.filter { x in ys.contains { dark(x, $0) } }
    }

    func testADesignFrameIsNeverDrawnWiderThan540AndIsCentredInAWiderSpace() throws {
        let stage = Stage(self)
        let (view, prepared) = try surface(stage, stage.cardContent(), width: 700)
        let layout = try XCTUnwrap(prepared.surfaces.first)
        XCTAssertEqual(layout.scale, 540.0 / 360, accuracy: 1e-9)
        XCTAssertEqual(view.bounds.width, 700, accuracy: 0.01)
        XCTAssertEqual(view.bounds.height, CGFloat(layout.height * 540 / 360), accuracy: 0.01)
        let root = try XCTUnwrap(view.reportedBoxes(in: view).first)
        XCTAssertEqual(root.x, 80, accuracy: 0.01)
        XCTAssertEqual(root.w, 540, accuracy: 0.01)
        // Text is drawn at its size on the frame; the frame is scaled as one picture
        let heading = try XCTUnwrap(layout.boxes.first { $0.id == "h" })
        let drawn = try XCTUnwrap(view.subviews.first?.subviews.compactMap { $0 as? MsgBoxView }.first { $0.box.id == "h" })
        XCTAssertEqual(drawn.bounds.width, CGFloat(heading.w), accuracy: 0.01)
        XCTAssertEqual(view.subviews.first?.transform.a ?? 0, 540 / 360, accuracy: 1e-6)
    }

    func testALabelsLinesAreCentredInsideItsPaddingAndFollowItsAlignmentRightToLeft() throws {
        let stage = Stage(self)
        let button: [String: Any] = ["id": "go", "type": "button", "text": "t_go", "action": ["type": "close"], "variant": "text",
                                     "style": ["padding": [4, 8, 24, 8], "height": 80, "width": 300, "text_align": "start", "color": "#000000"]]
        for rtl in [false, true] {
            let (view, prepared) = try surface(stage, content([button]), rtl: rtl)
            let box = try XCTUnwrap(prepared.surfaces.first?.boxes.first { $0.id == "go" })
            let bitmap = view.bitmap(scale: 2)
            let inside = CGRect(x: box.x + 2, y: box.y + 2, width: box.w - 4, height: box.h - 4)
            let rows = ink(bitmap, inside, rows: true)
            let columns = ink(bitmap, inside, rows: false)
            XCTAssertFalse(rows.isEmpty, "the label is drawn")
            // In the height inside the padding: 4 + (52 − 18.75) / 2 = 20.6 to 39.4, about 30 down
            let middle = Double(rows.min()! + rows.max()!) / 4
            XCTAssertEqual(middle, box.y + 30, accuracy: 3, "rtl \(rtl)")
            // `start` is the left, and the right in right to left
            let centre = Double(columns.min()! + columns.max()!) / 4
            if rtl { XCTAssertGreaterThan(centre, box.x + box.w / 2) } else { XCTAssertLessThan(centre, box.x + box.w / 2) }
        }
    }

    func testALineWithDirectionMarksIsDrawnAsWithout() throws {
        let stage = Stage(self)
        func columns(_ words: String) throws -> [Int] {
            let label: [String: Any] = ["id": "b", "type": "badge", "text": "t_x", "style": ["width": 300, "letter_spacing": 2, "color": "#000000",
                                                                                         "background": "#FFFFFF"]]
            let request = try stage.request(content([label]), format: "inline_card", width: 360)
            request.env.texts["t_x"] = words
            let prepared = try stage.services.preparer.prepare(request, deadline: .none)
            let view = try XCTUnwrap(stage.runtime.makeSurface(prepared))
            let box = try XCTUnwrap(prepared.surfaces.first?.boxes.first { $0.id == "b" })
            XCTAssertEqual(box.text?.lines, [words])
            return ink(view.bitmap(scale: 2), CGRect(x: box.x, y: box.y, width: box.w, height: box.h), rows: false)
        }
        // Centred: the same pixels with the marks at either end as without them
        let plain = try columns("Ada")
        XCTAssertFalse(plain.isEmpty)
        XCTAssertEqual(try columns("\u{2068}Ada\u{2069}"), plain)
        XCTAssertEqual(try columns("\u{200E}Ada\u{200F}"), plain)
    }

    func testCountdownDigitsAreOneLineScaledDownToFitInFixedWidthFigures() throws {
        let stage = Stage(self)
        let countdown: [String: Any] = ["id": "c", "type": "countdown", "to": "2099-01-01T00:00:00Z", "style": ["width": 60, "font_size": 40]]
        let (view, prepared) = try surface(stage, content([countdown, ["id": "s", "type": "spacer"]], rootStyle: ["background": "#FFFFFF", "padding": 20]))
        let box = try XCTUnwrap(prepared.surfaces.first?.boxes.first { $0.id == "c" })
        let columns = ink(view.bitmap(scale: 2), CGRect(x: 0, y: box.y, width: 360, height: box.h), rows: false)
        XCTAssertFalse(columns.isEmpty, "the digits are drawn")
        XCTAssertGreaterThanOrEqual(Double(columns.min()!) / 2, box.x - 0.5)
        XCTAssertLessThanOrEqual(Double(columns.max()!) / 2, box.x + box.w + 0.5, "never wider than the box")
        // Fixed-width figures: every digit as wide as every other, in the system font and in a font file
        let file = try XCTUnwrap(Bundle.module.resourceURL).appendingPathComponent("Fixtures").appendingPathComponent("Inter-Bold.ttf")
        let inter = try XCTUnwrap((CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor])?.first)
        for font in [MsgFontBook().font(MsgFontSpec(family: nil, weight: 700, size: 28)), CTFontCreateWithFontDescriptor(inter, 28, nil)] {
            func width(_ text: String) -> Double {
                let attributed = CFAttributedStringCreate(nil, text as CFString, NSDictionary(object: MsgBoxView.figures(font), forKey: kCTFontAttributeName as NSString))!
                return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed), nil, nil, nil)
            }
            XCTAssertEqual(width("1111"), width("8888"), accuracy: 0.01)
        }
    }

    func testTheProgressFillGrowsFromTheStartSide() throws {
        let stage = Stage(self)
        let bar: [String: Any] = ["id": "p", "type": "progress", "goal_keys": ["a", "b", "c", "d"], "style": ["color": "#000000"]]
        for rtl in [false, true] {
            let (view, prepared) = try surface(stage, content([bar], rootStyle: ["background": "#FFFFFF", "padding": 20]), rtl: rtl, goals: ["a"])
            let box = try XCTUnwrap(prepared.surfaces.first?.boxes.first { $0.id == "p" })
            XCTAssertEqual(box.progressDone, 1)
            let columns = ink(view.bitmap(scale: 2), CGRect(x: box.x, y: box.y, width: box.w, height: box.h), rows: false)
            XCTAssertFalse(columns.isEmpty)
            let filled = Double(columns.max()! - columns.min()!) / 2
            XCTAssertEqual(filled, box.w / 4, accuracy: 2, "a quarter")
            if rtl {
                XCTAssertEqual(Double(columns.max()!) / 2, box.x + box.w, accuracy: 1.5, "from the right")
            } else {
                XCTAssertEqual(Double(columns.min()!) / 2, box.x, accuracy: 1.5, "from the left")
            }
        }
    }

    func testAPopUpTallerThanItsSpaceScrollsAndIsNeverScaledDown() throws {
        let stage = Stage(self)
        let host = try XCTUnwrap(stage.runtime.overlayHost(near: stage.root.view))
        let tall = content([["id": "i", "type": "image", "asset_id": stage.image, "alt": "t_alt", "aspect": 0.1]])
        for (format, style) in [("dialog", MsgOverlayStyle.dialog), ("bottom_sheet", .sheet), ("full_screen", .fullScreen)] {
            let prepared = try XCTUnwrap(stage.prepare(self, tall, format: format, width: host.contentWidth(for: style)))
            let surface = try XCTUnwrap(stage.runtime.makeSurface(prepared))
            let request = MsgOverlayRequest(style: style, message: stage.message, rules: prepared.layout.dismiss, surface: surface, backdrop: .white,
                                            onDismiss: { _ in })
            XCTAssertTrue(host.present(request, animated: false), format)
            let controller = try XCTUnwrap(host.controller)
            controller.view.layoutIfNeeded()
            XCTAssertEqual(surface.bounds.height, CGFloat(try XCTUnwrap(prepared.surfaces.first).pointHeight), accuracy: 0.01, format)
            XCTAssertTrue(controller.scroll.isScrollEnabled, format)
            XCTAssertEqual(controller.scroll.contentSize.height, surface.bounds.height, accuracy: 0.5, format)
            XCTAssertLessThanOrEqual(controller.card.frame.maxY, controller.view.bounds.maxY + 0.5, format)
            XCTAssertGreaterThan(surface.bounds.height, controller.scroll.bounds.height, format)
            host.dismiss(.closeButton, animated: false)
        }
    }

    /// The suite's table of the width each format gets: pop-ups from the screen's width, carousel slides from the
    /// place's (an inline place itself is as wide as the app makes it).
    func testTheWidthEachFormatGets() throws {
        let suite = try XCTUnwrap(TestFiles.json("layout_conformance.json") as? [String: Any])
        let rows = try XCTUnwrap((suite["tables"] as? [String: Any])?["available_widths"] as? [[String: Any]])
        var compared = 0
        for row in rows {
            let screen = CGFloat((row["screen_width"] as? NSNumber)?.doubleValue ?? 0)
            let available = CGFloat((row["available_width"] as? NSNumber)?.doubleValue ?? 0)
            switch row["format"] as? String {
            case "dialog":
                XCTAssertEqual(MsgOverlayMetrics.contentWidth(.dialog, containerWidth: screen), available, accuracy: 1e-4, "\(row)")
            case "bottom_sheet":
                XCTAssertEqual(MsgOverlayMetrics.contentWidth(.sheet, containerWidth: screen), available, accuracy: 1e-4, "\(row)")
            case "full_screen":
                XCTAssertEqual(MsgOverlayMetrics.contentWidth(.fullScreen, containerWidth: screen), available, accuracy: 1e-4, "\(row)")
            case "inline_carousel":
                let slides = try XCTUnwrap(row["slide_width"] as? [String: Double])
                var settings = MsgCarouselSettings()
                XCTAssertEqual(MsgCarouselView.slideWidth(for: available, settings: settings, pageCount: 2), CGFloat(slides["full"] ?? 0), accuracy: 1e-4)
                settings.slideSize = .peek
                XCTAssertEqual(MsgCarouselView.slideWidth(for: available, settings: settings, pageCount: 2), CGFloat(slides["peek"] ?? 0), accuracy: 1e-4)
            default:
                continue
            }
            compared += 1
        }
        XCTAssertEqual(compared, 40)
    }
}
