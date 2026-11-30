import XCTest
@testable import ClikgateMessages

final class LayoutEngineTests: XCTestCase {
    private let engine = MsgLayoutEngine(measurer: HalfEmMeasurer(), styles: ReferenceStyles())

    override func setUp() {
        super.setUp()
        MsgFault.disarmAll()
    }

    override func tearDown() {
        MsgFault.disarmAll()
        super.tearDown()
    }

    private func block(_ id: String, _ type: String, _ extra: [String: Any] = [:]) -> [String: Any] {
        var out: [String: Any] = ["id": id, "type": type]
        for (key, value) in extra { out[key] = value }
        return out
    }

    private func layout(_ children: [[String: Any]], mode: String = "custom", format: String = "inline_card", extra: [String: Any] = [:],
                        rootStyle: [String: Any] = [:]) throws -> MsgLayout {
        var content: [String: Any] = ["schema_version": 1, "design_mode": mode,
                                      "root": block("root", "container", ["children": children, "style": rootStyle])]
        for (key, value) in extra { content[key] = value }
        return try MsgLayoutParser.parse(content, format: format)
    }

    private func env(width: Double = 360, texts: [String: String] = [:]) -> MsgLayoutEnvironment {
        var env = MsgLayoutEnvironment(width: width)
        env.texts = texts
        return env
    }

    private func thrown(_ work: () throws -> Void) -> MsgSkipReason? {
        do { try work(); return nil } catch { return error as? MsgSkipReason }
    }

    // MARK: The design frame

    func testACustomDesignIsLaidOutOnTheFrameAndScaledEvenly() throws {
        let layout = try layout([block("t", "text", ["text": "t_a"])], rootStyle: ["padding": 20])
        let texts = ["t_a": "Fund your wallet today and get a bonus on your first transfer of the month"]
        let narrow = try XCTUnwrap(engine.layout(layout, env: env(width: 320, texts: texts), deadline: .none).first)
        let wide = try XCTUnwrap(engine.layout(layout, env: env(width: 430, texts: texts), deadline: .none).first)
        // The same boxes and the same line breaks on every screen; only the scale differs
        XCTAssertEqual(narrow.width, 360)
        XCTAssertEqual(wide.width, 360)
        XCTAssertEqual(narrow.boxes.map { $0.text?.lines }, wide.boxes.map { $0.text?.lines })
        XCTAssertEqual(narrow.boxes.map { $0.y }, wide.boxes.map { $0.y })
        XCTAssertEqual(narrow.height, wide.height)
        XCTAssertEqual(narrow.scale, 320.0 / 360, accuracy: 1e-9)
        XCTAssertEqual(wide.scale, 430.0 / 360, accuracy: 1e-9)
        XCTAssertEqual(narrow.pointWidth, 320, accuracy: 1e-9)
        XCTAssertEqual(wide.pointHeight, wide.height * 430 / 360, accuracy: 1e-9)
    }

    func testMatchMyAppIsLaidOutAtTheWidthItGets() throws {
        let layout = try layout([block("t", "text", ["text": "t_a"])], mode: "match_app")
        let texts = ["t_a": String(repeating: "word ", count: 30)]
        let narrow = try XCTUnwrap(engine.layout(layout, env: env(width: 320, texts: texts), deadline: .none).first)
        let wide = try XCTUnwrap(engine.layout(layout, env: env(width: 430, texts: texts), deadline: .none).first)
        XCTAssertEqual(narrow.scale, 1)
        XCTAssertEqual(narrow.width, 320)
        XCTAssertEqual(wide.width, 430)
        XCTAssertGreaterThan(narrow.boxes[1].text?.count ?? 0, wide.boxes[1].text?.count ?? 0)
        XCTAssertGreaterThan(narrow.height, wide.height)
    }

    func testLargeTextGrowsFontsButNotSpacing() throws {
        let layout = try layout([block("t", "text", ["text": "t_a", "style": ["font_size": 20]])], rootStyle: ["padding": 10])
        var large = env(texts: ["t_a": "Hello"])
        large.textScale = 1.3
        let normal = try XCTUnwrap(engine.layout(layout, env: env(texts: ["t_a": "Hello"]), deadline: .none).first)
        let grown = try XCTUnwrap(engine.layout(layout, env: large, deadline: .none).first)
        XCTAssertEqual(grown.boxes[1].fontSize ?? 0, 26, accuracy: 1e-9)
        XCTAssertEqual(grown.boxes[1].x, normal.boxes[1].x)
        XCTAssertEqual(grown.boxes[1].y, 10)
        XCTAssertEqual(grown.height - normal.height, (26 - 20) * 1.4, accuracy: 1e-9)
    }

    func testTheReportHasEveryBlockInDeviceUnitsWithItsColours() throws {
        let layout = try layout([
            block("h", "heading", ["text": "t_a", "style": ["color": "#FFFFFF"]]),
            block("go", "button", ["text": "t_go", "variant": "secondary", "action": ["type": "close"]]),
        ], rootStyle: ["background": "#0F3D3E", "corner_radius": 14, "padding": 18, "opacity": 0.5])
        let surface = try XCTUnwrap(engine.layout(layout, env: env(width: 328, texts: ["t_a": "Title", "t_go": "Go"]), deadline: .none).first)
        let boxes = surface.reportedBoxes(originX: 16, originY: 112)
        XCTAssertEqual(boxes.map { $0.id }, ["root", "h", "go"])
        let scale = 328.0 / 360
        XCTAssertEqual(boxes[0].x, 16)
        XCTAssertEqual(boxes[0].y, 112)
        XCTAssertEqual(boxes[0].w, 328, accuracy: 1e-9)
        XCTAssertEqual(boxes[0].background, "#0F3D3E")
        XCTAssertEqual(boxes[0].cornerRadius, 14 * scale, accuracy: 1e-9)
        XCTAssertNil(boxes[0].textColor)
        XCTAssertEqual(boxes[1].x, 16 + 18 * scale, accuracy: 1e-9)
        XCTAssertEqual(boxes[1].textColor, "#FFFFFF")
        XCTAssertEqual(boxes[1].lines, 1)
        XCTAssertEqual(boxes[1].fontSize ?? 0, 22 * scale, accuracy: 1e-9)
        XCTAssertEqual(boxes[1].fontWeight, 700)
        // Each block's own opacity: the container's 0.5 isn't repeated on what is inside it
        XCTAssertEqual(boxes[0].opacity, 0.5, accuracy: 1e-9)
        XCTAssertEqual(boxes[1].opacity, 1, accuracy: 1e-9)
        XCTAssertEqual(surface.boxes[1].opacity, 0.5, accuracy: 1e-9, "drawn at its container's opacity")
        XCTAssertEqual(boxes[2].borderColor, "#1A1A1A")
        XCTAssertEqual(boxes[2].borderWidth, scale, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(boxes[2].h, 44 * scale - 1e-9)
        XCTAssertFalse(boxes[2].truncated)
        let json = boxes[1].json
        XCTAssertEqual(Set(json.keys), ["id", "type", "x", "y", "w", "h", "z", "background", "border_color", "border_width", "corner_radius",
                                        "opacity", "text_color", "lines", "text_width", "font_size", "font_weight", "truncated"])
        XCTAssertTrue(json["background"] is NSNull)
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: boxes.map { $0.json }))
        XCTAssertNil(boxes[0].gradient)
        XCTAssertNil(boxes[0].shadow)
        let chrome = MsgReportedBox(chrome: "close", x: 300, y: 120, w: 32, h: 32)
        XCTAssertEqual(chrome.id, "$close")
        XCTAssertEqual(chrome.type, "chrome")
    }

    func testTheReportHasGradientsAndShadows() throws {
        let layout = try layout([block("t", "text", ["text": "t_a", "style": ["opacity": 0.8]])], rootStyle: [
            "background": ["gradient": ["angle": 135, "stops": [["color": "#0F3D3E", "at": 0], ["color": "#1A1A1AB3", "at": 1]]]],
            "shadow": ["x": 0, "y": 4, "blur": 12, "spread": -3, "color": "#00000040"], "padding": 12,
        ])
        let surface = try XCTUnwrap(engine.layout(layout, env: env(width: 180, texts: ["t_a": "Hi"]), deadline: .none).first)
        let boxes = surface.reportedBoxes()
        XCTAssertEqual(boxes[0].background, "gradient")
        XCTAssertEqual(boxes[0].gradient?.angle, 135)
        XCTAssertEqual(boxes[0].gradient?.stops.map { $0.color.hex }, ["#0F3D3E", "#1A1A1AB3"])
        XCTAssertEqual(boxes[0].gradient?.stops.map { $0.at }, [0, 1])
        // The shadow in device units: half the design's numbers on a 180-unit-wide surface
        XCTAssertEqual(boxes[0].shadow?.y ?? 0, 2, accuracy: 1e-9)
        XCTAssertEqual(boxes[0].shadow?.blur ?? 0, 6, accuracy: 1e-9)
        XCTAssertEqual(boxes[0].shadow?.spread ?? 0, -1.5, accuracy: 1e-9)
        XCTAssertEqual(boxes[0].shadow?.color?.hex, "#00000040")
        XCTAssertEqual(boxes[1].opacity, 0.8, accuracy: 1e-9)
        XCTAssertNil(boxes[1].gradient)
        XCTAssertNil(boxes[1].shadow)

        let json = boxes[0].json
        let gradient = try XCTUnwrap(json["gradient"] as? [String: Any])
        XCTAssertEqual(gradient["type"] as? String, "linear")
        XCTAssertEqual(gradient["angle"] as? Double, 135)
        let stops = try XCTUnwrap(gradient["stops"] as? [[String: Any]])
        XCTAssertEqual(stops.map { $0["color"] as? String }, ["#0F3D3E", "#1A1A1AB3"])
        XCTAssertEqual(stops.map { $0["offset"] as? Double }, [0, 1])
        let shadow = try XCTUnwrap(json["shadow"] as? [String: Any])
        XCTAssertEqual(shadow["color"] as? String, "#00000040")
        XCTAssertEqual(shadow["x"] as? Double, 0)
        XCTAssertEqual(shadow["y"] as? Double, 2)
        XCTAssertEqual(shadow["blur"] as? Double, 6)
        XCTAssertEqual(shadow["spread"] as? Double, -1.5)
        XCTAssertNil(boxes[1].json["gradient"])
        XCTAssertNil(boxes[1].json["shadow"])
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: boxes.map { $0.json }))
    }

    func testTheDarkDesignIsUsedInDarkModeOnly() throws {
        let layout = try layout([block("t", "text", ["text": "t_a"])], extra: ["dark": ["mode": "custom", "root":
            block("droot", "container", ["children": [block("dt", "text", ["text": "t_a"])], "style": ["background": "#000000"]])]])
        var dark = env(texts: ["t_a": "Hi"])
        dark.isDark = true
        XCTAssertEqual(try engine.layout(layout, env: env(texts: ["t_a": "Hi"]), deadline: .none).first?.rootId, "root")
        XCTAssertEqual(try engine.layout(layout, env: dark, deadline: .none).first?.rootId, "droot")
    }

    // MARK: Limits and failures

    func testAMissingTextSkipsTheMessage() throws {
        let layout = try layout([block("t", "text", ["text": "t_a"])])
        XCTAssertEqual(thrown { _ = try engine.layout(layout, env: env(), deadline: .none) }, .textMissing)
    }

    func testFarTooMuchTextIsRefused() throws {
        let layout = try layout([block("a", "text", ["text": "t_a"]), block("b", "text", ["text": "t_b"])])
        let long = String(repeating: "word ", count: 150)   // 750 characters each
        XCTAssertEqual(thrown { _ = try engine.layout(layout, env: env(texts: ["t_a": long, "t_b": long]), deadline: .none) }, .limitExceeded)
        XCTAssertNoThrow(try engine.layout(layout, env: env(texts: ["t_a": long, "t_b": "short"]), deadline: .none))
    }

    func testALayoutThatRunsOutOfTimeStops() throws {
        let layout = try layout((0..<20).map { block("t\($0)", "text", ["text": "t_a"]) })
        let clock = ManualClock()
        let deadline = MsgDeadline(milliseconds: 5, clock: clock)
        clock.advance(milliseconds: 6)
        XCTAssertEqual(thrown { _ = try engine.layout(layout, env: env(texts: ["t_a": "x"]), deadline: deadline) }, .layoutTimeout)
    }

    func testASlowTextMeasureIsStoppedByTheDeadlineInTheMiddleOfAText() throws {
        struct Slow: MsgTextMeasuring {
            let clock: ManualClock
            func width(_ text: String, font: MsgFontSpec, letterSpacing: Double) -> Double {
                clock.advance(milliseconds: 1)
                return Double(text.count) * 5
            }
        }
        let clock = ManualClock()
        let slow = MsgLayoutEngine(measurer: Slow(clock: clock), styles: ReferenceStyles())
        let layout = try layout([block("t", "text", ["text": "t_a"])])
        let texts = ["t_a": String(repeating: "word ", count: 190)]
        XCTAssertEqual(thrown { _ = try slow.layout(layout, env: env(texts: texts), deadline: MsgDeadline(milliseconds: 60, clock: clock)) }, .layoutTimeout)
    }

    func testNumbersThatAreNotFiniteNeverLeaveTheEngine() throws {
        struct Broken: MsgTextMeasuring {
            let value: Double
            func width(_ text: String, font: MsgFontSpec, letterSpacing: Double) -> Double { value }
        }
        let layout = try layout([block("b", "badge", ["text": "t_a"]), block("t", "text", ["text": "t_a"])])
        for value in [Double.nan, .infinity, -.infinity, -5] {
            let broken = MsgLayoutEngine(measurer: Broken(value: value), styles: ReferenceStyles())
            XCTAssertEqual(thrown { _ = try broken.layout(layout, env: env(texts: ["t_a": "Hello there"]), deadline: .none) }, .layoutFailed, "\(value)")
        }
        // A width that isn't a width
        for width in [Double.nan, .infinity, 0, -10, 1e9] {
            XCTAssertEqual(thrown { _ = try engine.layout(layout, env: env(width: width, texts: ["t_a": "x"]), deadline: .none) }, .layoutFailed, "\(width)")
        }
        var odd = env(texts: ["t_a": "x"])
        odd.textScale = .nan
        XCTAssertEqual(thrown { _ = try engine.layout(layout, env: odd, deadline: .none) }, .layoutFailed)
    }

    func testAStyleResolverThatFailsSkipsTheMessage() throws {
        struct Failing: MsgStyleResolving {
            func style(for block: MsgBlock, mode: MsgDesignMode, isRoot: Bool, isDark: Bool) throws -> MsgStyle {
                if block.kind == .text { throw MsgSkipReason.unknownStyle }
                return MsgStyle()
            }
        }
        let failing = MsgLayoutEngine(measurer: HalfEmMeasurer(), styles: Failing())
        let layout = try layout([block("t", "text", ["text": "t_a"])])
        XCTAssertEqual(thrown { _ = try failing.layout(layout, env: env(texts: ["t_a": "x"]), deadline: .none) }, .unknownStyle)
    }

    func testAStyleWithHugeNumbersIsCaughtByTheFinalCheck() throws {
        struct Huge: MsgStyleResolving {
            func style(for block: MsgBlock, mode: MsgDesignMode, isRoot: Bool, isDark: Bool) throws -> MsgStyle {
                let style = MsgStyle()
                if block.kind == .text { style.padding = MsgEdges(all: 1e12) }
                return style
            }
        }
        let huge = MsgLayoutEngine(measurer: HalfEmMeasurer(), styles: Huge())
        let layout = try layout([block("t", "text", ["text": "t_a"])])
        XCTAssertEqual(thrown { _ = try huge.layout(layout, env: env(texts: ["t_a": "x"]), deadline: .none) }, .layoutFailed)
    }

    func testFaultsAtEveryStepOfTheLayout() throws {
        let layout = try layout([block("b", "badge", ["text": "t_a"]), block("t", "text", ["text": "t_a"])])
        let texts = ["t_a": "Hello there"]
        for site in [MsgSite.layout, .style, .textMeasure] {
            MsgFault.arm(site, .error(nil), times: 1)
            XCTAssertEqual(thrown { _ = try engine.layout(layout, env: env(texts: texts), deadline: .none) }, .faultInjected, site.rawValue)
            XCTAssertNoThrow(try engine.layout(layout, env: env(texts: texts), deadline: .none))
        }
        MsgFault.arm(.textMeasure, .corrupt, times: 1)
        XCTAssertEqual(thrown { _ = try engine.layout(layout, env: env(texts: texts), deadline: .none) }, .layoutFailed)
    }

    func testAWorstCaseMessageIsLaidOutWellInsideTheTimeLimit() throws {
        // 30 blocks, 1,000 characters, large text, shrink to fit: the most a message may hold
        var children: [[String: Any]] = (0..<24).map { block("t\($0)", "text", ["text": "t_\($0)", "style": ["height": 30]]) }
        children += (0..<3).map { block("b\($0)", "badge", ["text": "t_b"]) }
        children += [block("go", "button", ["text": "t_b", "action": ["type": "close"]]), block("go2", "button", ["text": "t_b", "action": ["type": "close"]])]
        let layout = try layout(children, extra: ["text_overflow": "shrink"])
        var texts = ["t_b": "Label"]
        for index in 0..<24 { texts["t_\(index)"] = String(repeating: "word ", count: 8) }
        var env = env(texts: texts)
        env.textScale = 1.3
        let real = MsgLayoutEngine(measurer: MsgCoreTextMeasurer(), styles: MsgDesignFrameStyles())
        _ = try real.layout(layout, env: env, deadline: .none)   // the first run wakes the system's font machinery
        let clock = MsgSystemClock()
        // The best of five runs, with no deadline, so a busy machine can't make this fail: it measures the work
        var best = Double.infinity
        for _ in 0..<5 {
            let start = clock.nowNanos()
            let surface = try XCTUnwrap(real.layout(layout, env: env, deadline: .none).first)
            best = min(best, clock.millisecondsSince(start))
            XCTAssertEqual(surface.boxes.count, 30)
        }
        XCTAssertLessThan(best, 60, "the worst case took \(best) ms; the limit is \(MsgLimits.layoutMilliseconds) ms")
    }

    // MARK: Text

    func testLinesBreakOnWordsAndLongWordsBetweenLetters() throws {
        let measure: (String) -> Double = { Double($0.count) * 10 }
        let lines = try MsgTextBreaker.lines("one two three four", width: 80, deadline: .none, measure: measure)
        XCTAssertEqual(lines.lines, ["one two", "three", "four"])
        XCTAssertEqual(lines.widths, [70, 50, 40])
        XCTAssertEqual(lines.widest, 70)
        XCTAssertEqual(try MsgTextBreaker.lines("abcdefghij kl", width: 40, deadline: .none, measure: measure).lines, ["abcd", "efgh", "ij", "kl"])
        XCTAssertEqual(try MsgTextBreaker.lines("a\n\nb  \r\nc", width: 100, deadline: .none, measure: measure).lines, ["a", "", "b", "c"])
        XCTAssertEqual(try MsgTextBreaker.lines("   \n ", width: 100, deadline: .none, measure: measure).count, 0)
        XCTAssertEqual(try MsgTextBreaker.lines("", width: 100, deadline: .none, measure: measure).count, 0)
        // A width of nothing still ends: one letter a line, up to the line limit
        XCTAssertEqual(try MsgTextBreaker.lines("abc", width: 0, deadline: .none, measure: measure).lines, ["a", "b", "c"])
        XCTAssertThrowsError(try MsgTextBreaker.lines(String(repeating: "a", count: 500), width: 0, deadline: .none, measure: measure))
    }

    func testLetterSpacingCountsLettersNotCombiningMarks() {
        XCTAssertEqual(MsgTextBreaker.letters("abc"), 3)
        XCTAssertEqual(MsgTextBreaker.letters("e\u{0301}"), 1)   // e + combining acute
        XCTAssertEqual(MsgTextBreaker.letters("\u{1ECD}\u{0301}"), 1)   // o with a dot below (one letter) + combining acute
        XCTAssertEqual(MsgTextBreaker.letters("ab\u{0301}c"), 3)
    }

    func testCoreTextMeasuresWiderForMoreTextBolderAndLarger() {
        let measurer = MsgCoreTextMeasurer()
        let regular = MsgFontSpec(family: nil, weight: 400, size: 16)
        let short = measurer.width("Hello", font: regular, letterSpacing: 0)
        XCTAssertGreaterThan(short, 20)
        XCTAssertLessThan(short, 60)
        XCTAssertGreaterThan(measurer.width("Hello there", font: regular, letterSpacing: 0), short)
        XCTAssertGreaterThan(measurer.width("Hello", font: MsgFontSpec(family: nil, weight: 800, size: 16), letterSpacing: 0), short)
        // About twice as wide at twice the size (the system font is spaced a little tighter when it is large)
        XCTAssertEqual(measurer.width("Hello", font: MsgFontSpec(family: nil, weight: 400, size: 32), letterSpacing: 0), short * 2, accuracy: short * 0.4)
        XCTAssertEqual(measurer.width("Hello", font: regular, letterSpacing: 2), short + 10, accuracy: 1e-6)
        XCTAssertEqual(measurer.width("", font: regular, letterSpacing: 5), 0)
        // Yoruba, Hausa and Igbo letters, and right-to-left text, measure without trouble
        for text in ["Ẹ kú àbọ̀ sí àpò owó rẹ", "Ƙara kuɗi a walat ɗinka", "Tinye ego n'akpa gị ọhụrụ", "مرحبا بك في المحفظة", "你好，欢迎回来"] {
            XCTAssertGreaterThan(measurer.width(text, font: regular, letterSpacing: 0), 30, text)
        }
    }

    func testAFontTheAppDoesNotHaveFallsBackAndIsNoted() {
        let fonts = MsgFontBook()
        _ = fonts.font(MsgFontSpec(family: nil, weight: 400, size: 14))
        XCTAssertFalse(fonts.missedFamily)
        _ = fonts.font(MsgFontSpec(family: "No Such Font Family 123", weight: 700, size: 14))
        XCTAssertTrue(fonts.missedFamily)
        XCTAssertEqual(MsgFontBook.weightTrait(400), 0)
        XCTAssertLessThan(MsgFontBook.weightTrait(100), MsgFontBook.weightTrait(300))
        XCTAssertGreaterThan(MsgFontBook.weightTrait(900), MsgFontBook.weightTrait(700))
    }

    func testCountdownText() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(MsgLayoutEngine.countdownText(to: now.addingTimeInterval(93_784), from: now), "1d 02:03:04")
        XCTAssertEqual(MsgLayoutEngine.countdownText(to: now.addingTimeInterval(59), from: now), "0d 00:00:59")
        XCTAssertEqual(MsgLayoutEngine.countdownText(to: now.addingTimeInterval(-500), from: now), "0d 00:00:00")
        XCTAssertEqual(MsgLayoutEngine.countdownText(to: .distantFuture, from: now), "99999d 00:00:00")
    }
}
