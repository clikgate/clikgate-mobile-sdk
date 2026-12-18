import ImageIO
import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The block components, and golden screenshots of every block and design mode: each layout is drawn by the real
/// components at 2x and compared with the reviewed picture in `Fixtures/goldens/<platform>`. Run with
/// `CLIKGATE_RECORD_GOLDENS=1` to record them again after a deliberate change (then review the pictures).
@MainActor
final class BlockAndGoldenTests: XCTestCase {
    private static let clock = MsgJSON.date("2026-01-01T00:00:00Z") ?? Date()

    private func stage(theme: Bool = true) -> Stage {
        let stage = Stage(self)
        MsgBlocks.register(in: stage.runtime.components) { _ in }
        if theme { stage.services.setStyles(MsgThemeStyles(theme: MsgTheme())) }
        return stage
    }

    private func surface(_ stage: Stage, _ content: [String: Any], format: String = "inline_card", width: CGFloat = 360, dark: Bool = false,
                         rtl: Bool = false, scale: Double = 1, texts: [String: String] = [:], index: Int = 0) throws -> MsgSurfaceView {
        var request = try stage.request(content, format: format, width: width, dark: dark, rtl: rtl)
        request.env.now = Self.clock
        request.env.textScale = scale
        request.env.goalsDone = ["signed_up"]
        for (key, value) in texts { request.env.texts[key] = value }
        let done = expectation(description: "prepared")
        let result = Locked<MsgPrepared?>(nil)
        stage.runtime.prepare(request) { prepared in
            result.value = prepared
            done.fulfill()
        }
        wait(for: [done], timeout: 15)
        let prepared = try XCTUnwrap(result.value, "prepared")
        return try XCTUnwrap(stage.runtime.makeSurface(prepared, index: index), "built")
    }

    private func root(_ children: [[String: Any]], style: [String: Any] = ["padding": 16, "spacing": 10, "background": "#FFFFFF"],
                      mode: String = "custom") -> [String: Any] {
        ["schema_version": 1, "design_mode": mode, "root": ["id": "root", "type": "container", "style": mode == "match_app" ? [:] : style,
                                                            "children": children]]
    }

    // MARK: Components

    func testEveryIconOfTheFixedSetHasAVectorAndAnUnknownOneIsRefused() {
        for name in MsgLayout.icons {
            let paths = MsgIconComponent.paths(name, size: CGSize(width: 24, height: 24))
            XCTAssertNotNil(paths, name)
            XCTAssertFalse(paths?.stroke.isEmpty == true && paths?.fill.isEmpty == true, name)
        }
        XCTAssertNil(MsgIconComponent.paths("rocket", size: CGSize(width: 24, height: 24)))
    }

    func testHeadingsAreHeadersButtonsAreButtonsAndDecorationsAreSkippedByScreenReaders() throws {
        let stage = stage()
        let view = try surface(stage, root([
            stage.block("h", "heading", ["text": "t_title"]), stage.block("d", "divider"), stage.block("i", "icon", ["name": "gift"]),
            stage.block("p", "progress", ["goal_keys": ["signed_up", "kyc_done"], "label": "t_body"]),
            stage.block("go", "button", ["text": "t_go", "action": ["type": "close"]]),
        ]))
        let boxes = Dictionary(uniqueKeysWithValues: view.subviews.flatMap { $0.subviews }.compactMap { $0 as? MsgBoxView }.map { ($0.box.id, $0) })
        XCTAssertTrue(boxes["h"]?.accessibilityTraits.contains(.header) == true)
        XCTAssertEqual(boxes["h"]?.accessibilityLabel, "Fund your wallet")
        XCTAssertTrue(boxes["go"]?.accessibilityTraits.contains(.button) == true)
        XCTAssertEqual(boxes["go"]?.accessibilityLabel, "Fund now")
        XCTAssertEqual(boxes["d"]?.isAccessibilityElement, false)
        XCTAssertEqual(boxes["i"]?.accessibilityElementsHidden, true)
        XCTAssertEqual(boxes["p"]?.accessibilityValue, "1/2")
        XCTAssertGreaterThanOrEqual(boxes["go"]?.bounds.height ?? 0, 44, "touch targets of at least 44")
    }

    func testACountdownTicksOnlyInAWindowAndSaysWhenItEnded() throws {
        let stage = stage()
        let target = Date().addingTimeInterval(1.2)
        let formatter = ISO8601DateFormatter()
        let view = try surface(stage, root([stage.block("c", "countdown", ["to": formatter.string(from: target), "on_end": "show_zero"])]))
        let box = try XCTUnwrap(view.subviews.flatMap { $0.subviews }.compactMap { $0 as? MsgBoxView }.first { $0.box.kind == .countdown })
        let ticker = try XCTUnwrap(box.subviews.compactMap { $0 as? MsgTicker }.first)
        XCTAssertFalse(ticker.isTicking, "no timer off screen")
        var ended: [String] = []
        ticker.onEnd = { ended.append($0.id) }
        let place = MsgPlaceView(frame: CGRect(x: 0, y: 0, width: 360, height: 0))
        stage.root.view.addSubview(place)
        place.addSubview(view)
        XCTAssertTrue(ticker.isTicking)
        view.removeFromSuperview()
        XCTAssertFalse(ticker.isTicking, "stops when it leaves the window")
        place.addSubview(view)
        wait(4, "the end", until: { !ticker.isTicking })
        XCTAssertTrue(ended.isEmpty, "a countdown that shows zero at its end isn't laid out again")
        XCTAssertTrue(box.accessibilityLabel?.isEmpty == false)
    }

    func testAScreenReaderHearsACountdownsCaptionAndTheTimeItHasLeft() throws {
        let stage = stage()
        let formatter = ISO8601DateFormatter()
        let view = try surface(stage, root([stage.block("c", "countdown", ["to": formatter.string(from: Date().addingTimeInterval(400_000)),
                                                                           "on_end": "show_zero", "label": "t_go"])]))
        let box = try XCTUnwrap(view.subviews.flatMap { $0.subviews }.compactMap { $0 as? MsgBoxView }.first { $0.box.kind == .countdown })
        let ticker = try XCTUnwrap(box.subviews.compactMap { $0 as? MsgTicker }.first)
        let end = try XCTUnwrap(box.box.block.countdownTo)
        XCTAssertTrue(box.isAccessibilityElement)
        XCTAssertFalse(ticker.isAccessibilityElement)
        /// What a screen reader reads with `left` seconds to go.
        func heard(_ left: TimeInterval) -> String {
            ticker.tick(at: end.addingTimeInterval(-left))
            return box.accessibilityLabel ?? ""
        }
        // The caption, then the time in words (in the phone's language), not the digits that are drawn
        let day = heard(93_784)
        XCTAssertEqual(day, "Fund now, " + MsgTicker.spoken(until: end, from: end.addingTimeInterval(-93_784)))
        let time = String(day.dropFirst("Fund now, ".count))
        XCTAssertFalse(time.isEmpty)
        XCTAssertFalse(time.contains(":"), time)
        for number in ["1", "2", "3"] { XCTAssertTrue(time.contains(number), "\(number) in \(time)") }
        if Locale.current.identifier.hasPrefix("en") { XCTAssertEqual(time, "1 day, 2 hours, 3 minutes") }
        // It is said anew each second, down to the end
        XCTAssertNotEqual(heard(59), heard(58))
        XCTAssertNotEqual(heard(1), heard(0))
        XCTAssertEqual(heard(0), heard(-5), "past its end it stays at nothing left")
        XCTAssertTrue(heard(0).contains("0"))
        XCTAssertTrue(heard(0).hasPrefix("Fund now, "))
    }

    func testTheCarouselIndicatorNamesTheSlideAndMovesWithoutSwiping() throws {
        let stage = stage()
        let request = try stage.request(stage.carouselContent(slides: 3), format: "inline_carousel", width: 358)
        let done = expectation(description: "prepared")
        let result = Locked<MsgPrepared?>(nil)
        stage.runtime.prepare(request) { result.value = $0; done.fulfill() }
        wait(for: [done], timeout: 15)
        let carousel = try XCTUnwrap(stage.runtime.makeCarousel(try XCTUnwrap(result.value)))
        carousel.frame = CGRect(x: 16, y: 80, width: 358, height: carousel.totalHeight)
        stage.root.view.addSubview(carousel)
        carousel.layoutIfNeeded()
        let indicator = MsgCarouselIndicator(style: .pill, carousel: carousel, active: MsgDesignFrameStyles.ink, inactive: MsgDesignFrameStyles.faint)
        XCTAssertEqual(indicator.accessibilityLabel, "Slide 1 of 3")
        XCTAssertTrue(indicator.accessibilityTraits.contains(.adjustable))
        indicator.accessibilityIncrement()
        XCTAssertEqual(carousel.currentPage, 1)
        XCTAssertEqual(indicator.accessibilityLabel, "Slide 2 of 3")
        indicator.accessibilityDecrement()
        XCTAssertEqual(carousel.currentPage, 0)
    }

    // MARK: Goldens

    /// One set per platform the tests run on: the system font is drawn a little differently on a Mac and in the
    /// simulator.
    private static var goldenFolder: URL {
        #if targetEnvironment(macCatalyst)
        let platform = "catalyst"
        #else
        let platform = "ios-simulator"
        #endif
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures").appendingPathComponent("goldens").appendingPathComponent(platform)
    }

    /// Draws `view` at 2x on white and compares it with the stored golden: at most 1.5 % of the pixels may differ
    /// by more than 48 in a channel (text anti-aliasing differs a little between Mac Catalyst and the simulator).
    private func assertGolden(_ name: String, _ view: UIView, file: StaticString = #filePath, line: UInt = #line) throws {
        let host = UIView(frame: CGRect(origin: .zero, size: view.bounds.size))
        host.backgroundColor = .white
        view.frame.origin = .zero
        host.addSubview(view)
        let drawn = host.bitmap(scale: 2)
        let url = Self.goldenFolder.appendingPathComponent(name + ".png")
        if ProcessInfo.processInfo.environment["CLIKGATE_RECORD_GOLDENS"] == "1" || !FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.createDirectory(at: Self.goldenFolder, withIntermediateDirectories: true)
            try Self.png(drawn).write(to: url)
            XCTFail("recorded \(name).png: review it, then run again", file: file, line: line)
            return
        }
        let golden = try XCTUnwrap(Self.decode(try Data(contentsOf: url)), "golden \(name)", file: file, line: line)
        XCTAssertEqual(golden.width, drawn.width, "\(name) width", file: file, line: line)
        XCTAssertEqual(golden.height, drawn.height, "\(name) height", file: file, line: line)
        guard golden.width == drawn.width, golden.height == drawn.height else { return }
        var differing = 0
        for index in Swift.stride(from: 0, to: drawn.pixels.count, by: 4) {
            for channel in 0..<3 where abs(Int(drawn.pixels[index + channel]) - Int(golden.pixels[index + channel])) > 48 {
                differing += 1
                break
            }
        }
        let share = Double(differing) / Double(drawn.width * drawn.height)
        // With `CLIKGATE_GOLDEN_OUT` set to a folder (xcodebuild passes `TEST_RUNNER_CLIKGATE_GOLDEN_OUT`), what was
        // drawn where it differs too much is written there, to be compared with the golden by a person
        if share > 0.015, let out = ProcessInfo.processInfo.environment["CLIKGATE_GOLDEN_OUT"], !out.isEmpty {
            let folder = URL(fileURLWithPath: out)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? Self.png(drawn).write(to: folder.appendingPathComponent(name + ".drawn.png"))
        }
        XCTAssertLessThanOrEqual(share, 0.015, "\(name): \(String(format: "%.2f", share * 100)) % of pixels differ", file: file, line: line)
    }

    private static func png(_ bitmap: (pixels: [UInt8], width: Int, height: Int)) -> Data {
        let out = NSMutableData()
        var pixels = bitmap.pixels
        guard let context = CGContext(data: &pixels, width: bitmap.width, height: bitmap.height, bitsPerComponent: 8, bytesPerRow: bitmap.width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage(),
              let destination = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return out as Data
    }

    private static func decode(_ data: Data) -> (pixels: [UInt8], width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        guard let context = CGContext(data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (pixels, image.width, image.height)
    }

    func testGoldenCustomDesignCard() throws {
        let stage = stage()
        try assertGolden("custom_card", try surface(stage, stage.cardContent()))
    }

    func testGoldenMatchMyAppCardLightAndDark() throws {
        let stage = stage()
        try assertGolden("match_card_light", try surface(stage, stage.cardContent(mode: "match_app", picture: false), width: 358))
        try assertGolden("match_card_dark", try surface(stage, stage.cardContent(mode: "match_app", picture: false), width: 358, dark: true))
    }

    func testGoldenEveryBlock() throws {
        let stage = stage()
        let icons = MsgLayout.icons.sorted()
        func row(_ id: String, _ names: ArraySlice<String>) -> [String: Any] {
            stage.block(id, "container", ["direction": "horizontal", "style": ["spacing": 8],
                                          "children": names.map { stage.block("i_" + $0, "icon", ["name": $0]) }])
        }
        try assertGolden("icons", try surface(stage, root([row("r1", icons[0..<8]), row("r2", icons[8..<16]), row("r3", icons[16...])])))
        try assertGolden("blocks", try surface(stage, root([
            stage.block("b", "badge", ["text": "t_no"]), stage.block("h", "heading", ["text": "t_title"]),
            stage.block("t", "text", ["text": "t_body"]), stage.block("d", "divider"), stage.block("s", "spacer", ["size": "small"]),
            stage.block("c", "countdown", ["to": "2026-01-02T03:04:05Z", "label": "t_no"]),
            stage.block("p", "progress", ["goal_keys": ["signed_up", "kyc_done", "funded"], "label": "t_go"]),
            stage.block("row", "container", ["direction": "horizontal", "children": [
                stage.block("go", "button", ["text": "t_go", "action": ["type": "close"]]),
                stage.block("no", "button", ["text": "t_no", "variant": "text", "action": ["type": "close"]]),
            ]]),
        ])))
    }

    func testGoldenRightToLeftLargeTextAndPidgin() throws {
        let stage = stage()
        try assertGolden("custom_card_rtl", try surface(stage, stage.cardContent(), rtl: true,
                                                         texts: ["t_title": "اشحن محفظتك", "t_body": "أضف المال اليوم"]))
        try assertGolden("custom_card_large_text", try surface(stage, stage.cardContent(picture: false), scale: 1.3))
        try assertGolden("custom_card_pidgin", try surface(stage, stage.cardContent(picture: false),
                                                           texts: ["t_title": "Put moni for wallet", "t_body": "Add moni today, send am give anybody."]))
    }

    /// The carousel's track as drawn: a centred slide, the gap, the neighbours (the wrapped one only with loop on) and
    /// each slide clipped to its corner radius, its own background included.
    func testACenteredPeekTrackIsDrawnWithItsNeighboursGapsAndCorners() throws {
        func drawn(_ settings: [String: Any]) throws -> (pixels: [UInt8], width: Int, height: Int) {
            let stage = stage()
            let slides: [[String: Any]] = (0..<3).map { index in
                ["id": "s\(index)", "design_mode": "custom", "background": "#0F3D3E", "root": stage.block("r\(index)", "container", [
                    "style": ["padding": 12], "children": [stage.block("t\(index)", "text", ["text": "t_no"])]])]
            }
            let content: [String: Any] = ["schema_version": 1, "slides": slides, "carousel": settings]
            let prepared = try XCTUnwrap(stage.prepare(self, content, format: "inline_carousel", width: 358))
            let place = MsgPlaceView(frame: CGRect(x: 16, y: 100, width: 358, height: 0))
            stage.root.view.addSubview(place)
            XCTAssertTrue(stage.runtime.show(prepared, in: place, animated: false))
            place.frame.size.height = place.currentHeight
            place.layoutIfNeeded()
            let carousel = try XCTUnwrap(place.content as? MsgCarouselView)
            carousel.layoutIfNeeded()
            return carousel.bitmap(scale: 2)
        }
        /// True where a slide is drawn at (`x`, `y`) points; `y` below 0 counts from the bottom.
        func slide(_ bitmap: (pixels: [UInt8], width: Int, height: Int), _ x: CGFloat, _ y: CGFloat) -> Bool {
            let row = y < 0 ? bitmap.height + Int(y * 2) : Int(y * 2)
            let index = (row * bitmap.width + Int(x * 2)) * 4
            return bitmap.pixels[index + 3] > 200 && bitmap.pixels[index] < 60
        }
        // 358 − 2 × (40 + 16): a 246-point slide from x = 56, a 16-point gap on each side, 40 points of each neighbour
        let settings: [String: Any] = ["slide_size": "centered_peek", "slide_gap": 16, "side_inset": 40, "slide_corner_radius": 12]
        let round = try drawn(settings)
        XCTAssertTrue(slide(round, 56 + 123, -4), "the current slide")
        XCTAssertFalse(slide(round, 48, -4), "the gap before it")
        XCTAssertFalse(slide(round, 310, -4), "the gap after it")
        XCTAssertTrue(slide(round, 20, -4), "looping: the last slide peeks on the left")
        XCTAssertTrue(slide(round, 338, -4), "the next slide on the right")
        XCTAssertFalse(slide(round, 56.5, 0.5), "the corner is clipped, background included")
        XCTAssertTrue(slide(round, 56 + 12, 0.5), "the top edge past the corner is drawn")
        var once = settings
        once["loop"] = false
        once["slide_corner_radius"] = 0
        let square = try drawn(once)
        XCTAssertFalse(slide(square, 20, -4), "no loop: nothing before the first slide")
        XCTAssertTrue(slide(square, 338, -4))
        XCTAssertTrue(slide(square, 56.5, 0.5), "no corner radius: a square corner")
    }

    func testGoldenImageBannerAndCarouselSlides() throws {
        let stage = stage()
        let banner: [String: Any] = ["schema_version": 1, "design_mode": "image_banner", "root": ["id": "root", "type": "container", "children": [
            stage.block("pic", "image", ["asset_id": stage.image, "alt": "t_alt"]),
            stage.block("go", "button", ["text": "t_go", "action": ["type": "close"]]),
        ]]]
        try assertGolden("image_banner", try surface(stage, banner, format: "inline_banner"))
        try assertGolden("carousel_slide_2", try surface(stage, stage.carouselContent(slides: 3), format: "inline_carousel", width: 358, index: 1))
    }
}
