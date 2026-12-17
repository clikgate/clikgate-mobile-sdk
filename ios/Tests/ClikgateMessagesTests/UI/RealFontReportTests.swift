import CryptoKit
import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The real-font report of the shared layout rules: every case and variant of the conformance suite laid out with the
/// system's own text engine (CoreText) and drawn by the real views, once with the stand-in font (Inter 4.1, the two
/// files in `Fixtures`) and once with the system font. Each report lists, for every box, the renderer's own layout in
/// frame units, its lines and their widths, its font size and shrink, its caption, and the view as drawn in device
/// pixels from the frame's top-left. The release pipeline checks them against the reference (`scripts/real_font_report.sh`).
///
/// With `CLIKGATE_LAYOUT_REPORTS` set to a folder (xcodebuild passes `TEST_RUNNER_CLIKGATE_LAYOUT_REPORTS`), the
/// reports are written there as `layout-report-ios-stand_in.json` and `layout-report-ios-system.json`.
///
/// The designs with a Question or a Reveal block are in the report of what draws them (``BlocksRealFontReportTests``,
/// `layout-report-ios-blocks-….json`); Clikgate Engage alone draws neither.
@MainActor
class RealFontReportTests: XCTestCase {
    /// True where the optional blocks are drawn (the blocks add-on's own report).
    var blocks: Bool { false }

    /// Puts a layout's block in `state` before it is laid out (only where the blocks are drawn).
    func inState(_ layout: MsgLayout, _ state: String) {}

    /// What a box of an optional block reports besides.
    func more(_ box: MsgBox, _ item: inout [String: Any]) {}

    /// The texts of the states a frame's block isn't showing, by state; nil for a frame without such a block.
    func otherStates(_ surface: MsgSurfaceLayout) -> [String: Any]? { nil }

    private static let fonts = [
        "Inter-Regular.ttf": "40d692fce188e4471e2b3cba937be967878f631ad3ebbbdcd587687c7ebe0c82",
        "Inter-Bold.ttf": "288316099b1e0a47a4716d159098005eef7c0066921f34e3200393dbdb01947f",
    ]

    private func url(_ name: String) throws -> URL {
        try XCTUnwrap(Bundle.module.resourceURL).appendingPathComponent("Fixtures").appendingPathComponent(name)
    }

    func testTheStandInFontIsInter41Unchanged() throws {
        for (name, sha256) in Self.fonts {
            let data = try TestFiles.fixture(name)
            XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), sha256, name)
        }
        XCTAssertTrue(try String(contentsOf: url("LICENSE-Inter.txt"), encoding: .utf8).contains("SIL Open Font License"))
    }

    func testEveryCaseWithTheStandInFontAndTheSystemFont() throws {
        let suite = try XCTUnwrap(TestFiles.json("layout_conformance.json") as? [String: Any])
        let cases = try XCTUnwrap(suite["cases"] as? [[String: Any]])
        let folder = ProcessInfo.processInfo.environment["CLIKGATE_LAYOUT_REPORTS"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        for font in ["stand_in", "system"] {
            let report = try self.report(cases, standIn: font == "stand_in")
            let written = try XCTUnwrap(report["cases"] as? [[String: Any]])
            XCTAssertEqual(written.count, blocks ? 577 : 414, font)
            guard let folder = folder else { continue }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try JSONSerialization.data(withJSONObject: report, options: [.sortedKeys])
            try data.write(to: folder.appendingPathComponent("layout-report-ios-\(blocks ? "blocks-" : "")\(font).json"))
        }
    }

    /// Lays out and draws every case and variant, and reads back what was drawn.
    private func report(_ cases: [[String: Any]], standIn: Bool) throws -> [String: Any] {
        let stage = Stage(self)
        stage.services.setStyles(MsgThemeStyles(theme: MsgTheme()))
        if standIn {
            stage.services.fonts.setFaces([try XCTUnwrap(MsgFontFace(file: url("Inter-Regular.ttf"), weight: 400)),
                                           try XCTUnwrap(MsgFontFace(file: url("Inter-Bold.ttf"), weight: 700))], family: "Inter")
        }
        // The suite's pictures, at their pixel sizes
        var stored: [String: MsgAssetRef] = [:]
        var density = 2.0
        let out = NSMutableArray()
        for item in cases {
            if item["state"] != nil, !blocks { continue }
            let parsed = try MsgLayoutParser.parse(item["layout"], format: item["format"] as? String ?? "")
            if let state = item["state"] as? String { inState(parsed, state) }
            // (A picture the suite gives no size for takes the 16:9 shape of an unknown one: drawn from a 16:9 file)
            var sizes = item["images"] as? [String: [Int]] ?? [:]
            for asset in parsed.assetIds where sizes[asset] == nil { sizes[asset] = [1_600, 900] }
            for (asset, size) in sizes where stored[asset] == nil {
                let data = TestImages.data(width: size[0], height: size[1])
                let ref = try XCTUnwrap(MsgAssetRef(sha256: MsgDigest.sha256Hex(data), bytes: data.count))
                XCTAssertEqual(stage.services.store.store(data, as: ref), .stored)
                stored[asset] = ref
            }
            for variant in item["variants"] as? [[String: Any]] ?? [] {
                var env = MsgLayoutEnvironment(width: (item["frame_width"] as? NSNumber)?.doubleValue ?? 360)
                env.texts = item["texts"] as? [String: String] ?? [:]
                env.now = try XCTUnwrap(MsgJSON.date(item["clock"] as? String ?? ""))
                env.goalsDone = item["goals_done"] as? [String] ?? []
                env.textScale = (variant["text_setting"] as? NSNumber)?.doubleValue ?? 1
                env.textScaleCap = (variant["text_cap"] as? NSNumber)?.doubleValue ?? 1.3
                env.isRTL = variant["direction"] as? String == "rtl"
                env.isDark = variant["appearance"] as? String == "dark"
                env.fontFamily = standIn ? "Inter" : nil
                var frames: [[String: Any]] = []
                if let layout = MsgRules.slides(of: parsed, now: env.now, goalsDone: env.goalsDone, ready: parsed.assetIds) {
                    var assets: [String: MsgAssetRef] = [:]
                    for id in layout.assetIds { assets[id] = stored[id] }
                    let request = MsgPrepareRequest(message: stage.message, layout: layout, env: env, assets: assets,
                                                    screenScale: Double(stage.window.screen.scale))
                    density = request.screenScale
                    let prepared = try stage.services.preparer.prepare(request, deadline: .none)
                    for index in prepared.surfaces.indices {
                        let view = try XCTUnwrap(stage.runtime.makeSurface(prepared, index: index))
                        frames.append(frame(view, density: density))
                    }
                }
                var entry = variant
                entry["name"] = item["name"]
                entry["frame_width"] = item["frame_width"]
                entry["frames"] = frames
                out.add(entry)
            }
        }
        XCTAssertEqual(stage.reports.count, 0, "nothing refused")
        var report: [String: Any] = ["platform": "ios", "font": standIn ? "stand_in" : "system", "density": density, "cases": out]
        // Without the blocks, the report is of the designs that have none (the reference checks those)
        if !blocks {
            var names: [String] = []
            for item in cases where item["state"] == nil {
                if let name = item["name"] as? String, !names.contains(name) { names.append(name) }
            }
            report["subset"] = names
        }
        return report
    }

    /// One frame: each box's own layout in frame units and its text, and its view as drawn, in device pixels from the
    /// frame's top-left.
    private func frame(_ view: MsgSurfaceView, density: Double) -> [String: Any] {
        view.layoutIfNeeded()
        let content = view.subviews[0]
        let origin = content.convert(content.bounds, to: view).origin
        var boxes: [[String: Any]] = []
        // (The view of each box, as the surface made it: an add-on's part is a view of its own kind)
        for (box, drawn) in zip(view.surface.boxes, view.blockViews) {
            let rect = drawn.convert(drawn.bounds, to: view)
            var item = facts(box)
            item["x"] = box.x
            item["y"] = box.y
            item["w"] = box.w
            item["h"] = box.h
            item["drawn"] = ["x": Double(rect.minX - origin.x) * density, "y": Double(rect.minY - origin.y) * density,
                             "w": Double(rect.width) * density, "h": Double(rect.height) * density]
            if let caption = box.caption {
                item["caption_lines"] = caption.text.lines
                item["caption_widths"] = caption.text.widths
            }
            boxes.append(item)
        }
        XCTAssertEqual(boxes.count, view.surface.boxes.count, "a view for every box")
        var entry: [String: Any] = ["slide_id": view.surface.slideId.map { $0 as Any } ?? NSNull(), "boxes": boxes]
        if let others = otherStates(view.surface) { entry["other_states"] = others }
        return entry
    }

    /// A box's id and its text facts: lines, their widths, shrink and font size.
    func facts(_ box: MsgBox) -> [String: Any] {
        var item: [String: Any] = ["id": box.id]
        if let text = box.text {
            item["lines"] = text.lines
            item["line_widths"] = text.widths
            item["shrink"] = box.shrink
        }
        if let size = box.fontSize { item["font_size"] = size }
        more(box, &item)
        return item
    }
}
