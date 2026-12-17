import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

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

    func testAHeadingTextBadgeOrButtonWithoutWordsIsRefusedAndACaptionWithoutWordsIsEmpty() throws {
        let countdown = block("c", "countdown", ["to": "2099-01-01T00:00:00Z", "label": "t_caption"])
        for kind in ["heading", "text", "badge", "button"] {
            var words = block("w", kind, ["text": "t_a", "style": ["padding": 4]])
            if kind == "button" { words["action"] = ["type": "close"] }
            let layout = try layout([words, countdown])
            XCTAssertEqual(thrown { _ = try engine.layout(layout, env: env(), deadline: .none) }, .textMissing, kind)
            // Words that are an empty string are an empty text: no lines, its place and padding kept
            let surface = try XCTUnwrap(engine.layout(layout, env: env(texts: ["t_a": ""]), deadline: .none).first)
            XCTAssertEqual(surface.boxes[1].text?.count, 0, kind)
            XCTAssertEqual(surface.boxes[2].caption?.text.count, 0, "a caption without words is empty")
        }
        // In a root that isn't shown too: the dark design in light mode
        let dark = try layout([block("a", "text", ["text": "t_a"])], extra: ["dark": ["mode": "custom", "root":
            block("droot", "container", ["children": [block("db", "text", ["text": "t_b"])]])]])
        XCTAssertEqual(thrown { _ = try engine.layout(dark, env: env(texts: ["t_a": "Hi"]), deadline: .none) }, .textMissing)
    }

    func testMoreThan2000CharactersInABlockAreRefused() throws {
        let layout = try layout([block("a", "text", ["text": "t_a", "style": ["font_size": 8]]), block("b", "text", ["text": "t_b"])])
        // Per block, once cleaned (the dropped control character doesn't count), in code points (an emoji is one)
        let long = String(repeating: "word ", count: 399) + "\u{1F600}\u{7}"   // 1,995 + 1
        XCTAssertNoThrow(try engine.layout(layout, env: env(texts: ["t_a": long + "abcd", "t_b": long]), deadline: .none))
        XCTAssertEqual(thrown { _ = try engine.layout(layout, env: env(texts: ["t_a": long + "abcde", "t_b": "short"]), deadline: .none) },
                       .limitExceeded)
        // A root that isn't shown counts too: the dark design in light mode
        let dark = try self.layout([block("a", "text", ["text": "t_a"])], extra: ["dark": ["mode": "custom", "root":
            block("droot", "container", ["children": [block("db", "text", ["text": "t_b"])]])]])
        XCTAssertEqual(thrown { _ = try engine.layout(dark, env: env(texts: ["t_a": "Hi", "t_b": long + "abcde"]), deadline: .none) }, .limitExceeded)
    }

    func testMoreThan200LinesTallerThan4000UnitsOrOutsideTheEdgesIsRefused() throws {
        let narrow = try layout([block("t", "text", ["text": "t_a", "style": ["width": 1, "font_size": 8]])])
        XCTAssertNoThrow(try engine.layout(narrow, env: env(texts: ["t_a": Array(repeating: "a", count: 200).joined(separator: " ")]), deadline: .none))
        XCTAssertEqual(thrown { _ = try engine.layout(narrow, env: env(texts: ["t_a": Array(repeating: "a", count: 201).joined(separator: " ")]),
                                                      deadline: .none) }, .limitExceeded)
        let tall = try layout([block("i", "image", ["asset_id": "ias_01JFIXTUREWIDE000000000000", "alt": "t_a", "style": ["height": 2_000]]),
                               block("j", "image", ["asset_id": "ias_01JFIXTUREWIDE000000000000", "alt": "t_a", "style": ["height": 2_000]])])
        XCTAssertEqual(try engine.layout(tall, env: env(texts: ["t_a": "x"]), deadline: .none).first?.height, 4_000)
        let taller = try layout([block("i", "image", ["asset_id": "ias_01JFIXTUREWIDE000000000000", "alt": "t_a", "style": ["height": 2_000]]),
                                 block("j", "image", ["asset_id": "ias_01JFIXTUREWIDE000000000000", "alt": "t_a", "style": ["height": 2_000]])],
                                rootStyle: ["padding": [0.5, 0, 0, 0]])
        XCTAssertEqual(thrown { _ = try engine.layout(taller, env: env(texts: ["t_a": "x"]), deadline: .none) }, .limitExceeded)
        // A picture without pixels
        var empty = env(texts: ["t_a": "x"])
        empty.imageSizes["ias_01JFIXTUREWIDE000000000000"] = MsgPixelSize(width: 0, height: 10)
        XCTAssertEqual(thrown { _ = try engine.layout(tall, env: empty, deadline: .none) }, .invalidLayout)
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
        for value in [Double.nan, .infinity, -.infinity] {
            let broken = MsgLayoutEngine(measurer: Broken(value: value), styles: ReferenceStyles())
            XCTAssertEqual(thrown { _ = try broken.layout(layout, env: env(texts: ["t_a": "Hello there"]), deadline: .none) }, .layoutFailed, "\(value)")
        }
        // A measure is never below 0: a negative one is 0
        let negative = MsgLayoutEngine(measurer: Broken(value: -5), styles: ReferenceStyles())
        let measured = try XCTUnwrap(negative.layout(layout, env: env(texts: ["t_a": "Hello there"]), deadline: .none).first)
        XCTAssertEqual(measured.boxes[1].w, 8 + 8, "a badge as wide as its padding")
        XCTAssertEqual(measured.boxes[2].text?.lines, ["Hello there"])
        // A width that isn't a width
        for width in [Double.nan, .infinity, 0, -10, 1e9] {
            XCTAssertEqual(thrown { _ = try engine.layout(layout, env: env(width: width, texts: ["t_a": "x"]), deadline: .none) }, .layoutFailed, "\(width)")
        }
        // A text size setting that isn't a number is 1.0
        var odd = env(texts: ["t_a": "x"])
        odd.textScale = .nan
        XCTAssertEqual(try engine.layout(layout, env: odd, deadline: .none).first?.textScale, 1)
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
        // Far past the frame's 4,000 units and the box edges' 4,360
        XCTAssertEqual(thrown { _ = try huge.layout(layout, env: env(texts: ["t_a": "x"]), deadline: .none) }, .limitExceeded)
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
        // (Cleaned first: the engine cleans every text once before layout)
        XCTAssertEqual(try MsgTextBreaker.lines(MsgTextBreaker.clean("a\n\nb  \r\nc"), width: 100, deadline: .none, measure: measure).lines,
                       ["a", "", "b", "c"])
        XCTAssertEqual(try MsgTextBreaker.lines("   \n ", width: 100, deadline: .none, measure: measure).count, 0)
        XCTAssertEqual(try MsgTextBreaker.lines("", width: 100, deadline: .none, measure: measure).count, 0)
        // A width of nothing still ends: one letter a line (the 200-line limit is the engine's, on the finished layout)
        XCTAssertEqual(try MsgTextBreaker.lines("abc", width: 0, deadline: .none, measure: measure).lines, ["a", "b", "c"])
        XCTAssertEqual(try MsgTextBreaker.lines(String(repeating: "a", count: 500), width: 0, deadline: .none, measure: measure).count, 500)
    }

    func testTheWrittenListsOfBreakSpacesClustersAndCleaning() throws {
        let measure: (String) -> Double = { Double($0.unicodeScalars.count) * 10 }
        func lines(_ text: String, _ width: Double) throws -> [String] {
            try MsgTextBreaker.lines(text, width: width, deadline: .none, measure: measure).lines
        }
        // Break spaces: these and no other
        for space in [0x20, 0x1680, 0x2000, 0x2006, 0x2008, 0x200A, 0x205F, 0x3000] {
            let text = "ab" + String(UnicodeScalar(UInt32(space))!) + "cd"
            XCTAssertEqual(try lines(text, 30), ["ab", "cd"], String(space, radix: 16))
        }
        // No-break spaces, a figure space, a word joiner, hyphens and slashes are letters
        for letter in [0xA0, 0x2007, 0x202F, 0x2060, 0x2D, 0x2F, 0x2013] {
            let text = "ab" + String(UnicodeScalar(UInt32(letter))!) + "cd"
            XCTAssertEqual(try lines(text, 30), ["abc", "cd"].map { $0 == "abc" ? "ab" + String(UnicodeScalar(UInt32(letter))!) : $0 },
                           String(letter, radix: 16))
        }
        // A long word breaks between clusters: never before a mark, next to a joiner, inside a flag or a tag sequence
        XCTAssertEqual(MsgTextBreaker.pieces("e\u{301}a"), ["e\u{301}", "a"])
        XCTAssertEqual(MsgTextBreaker.pieces("\u{1F469}\u{200D}\u{1F4BB}x"), ["\u{1F469}\u{200D}\u{1F4BB}", "x"])
        XCTAssertEqual(MsgTextBreaker.pieces("\u{1F1F3}\u{1F1EC}\u{1F1EC}\u{1F1ED}\u{1F1F3}"), ["\u{1F1F3}\u{1F1EC}", "\u{1F1EC}\u{1F1ED}", "\u{1F1F3}"])
        let scotland = "\u{1F3F4}\u{E0067}\u{E0062}\u{E0073}\u{E0063}\u{E0074}\u{E007F}"
        XCTAssertEqual(MsgTextBreaker.pieces(scotland + "a"), [scotland, "a"])
        XCTAssertEqual(MsgTextBreaker.pieces("\u{1F44D}\u{1F3FD}\u{E31}"), ["\u{1F44D}\u{1F3FD}\u{E31}"])
        XCTAssertEqual(try lines("ab\u{301}cd", 30), ["ab\u{301}", "cd"])
        XCTAssertEqual(MsgTextBreaker.letters(scotland), 1)
        // Cleaning: line separators start a line, a tab is a space, other control characters go
        XCTAssertEqual(MsgTextBreaker.clean("a\r\nb\rc\u{2028}d\u{2029}e\u{85}f\tg\u{7}h\u{0}\u{9F}i"), "a\nb\nc\nd\ne\nf gh" + "i")
        // Direction marks (a placeholder's value is drawn between U+2068 and U+2069): no width, no letter, no cut point;
        // openers join the cluster after them, the others the one before
        XCTAssertEqual(MsgTextBreaker.pieces("a\u{2068}bc\u{2069}d"), ["a", "\u{2068}b", "c\u{2069}", "d"])
        XCTAssertEqual(MsgTextBreaker.pieces("\u{200E}ab\u{200F}"), ["\u{200E}a", "b\u{200F}"])
        XCTAssertEqual(MsgTextBreaker.pieces("x\u{200D}\u{2069}y"), ["x\u{200D}\u{2069}", "y"], "a closer after a joiner ends the joining")
        XCTAssertEqual(MsgTextBreaker.pieces("\u{2068}\u{2069}"), ["\u{2068}\u{2069}"])
        XCTAssertEqual(MsgTextBreaker.letters("\u{2066}x\u{2069} \u{2068}\u{2069}"), 2)
        XCTAssertEqual(try lines("\u{2068}\u{2069}\n\u{200E}", 100), [], "marks only is blank")
        XCTAssertEqual(try lines("ab \u{2068}cd\u{2069}", 40), ["ab", "\u{2068}cd\u{2069}"])
        // A label's natural width is its widest paragraph without break spaces at either end
        XCTAssertEqual(try MsgTextBreaker.lines("  NEW  \nLonger line ", width: .infinity, deadline: .none, measure: measure).widths, [30, 110])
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
        // Direction marks around a value measure nothing, letter spacing included
        XCTAssertEqual(measurer.width("\u{2068}Hello\u{2069}", font: regular, letterSpacing: 2), measurer.width("Hello", font: regular, letterSpacing: 2),
                       accuracy: 1e-9)
        XCTAssertEqual(measurer.width("\u{200E}\u{2066}\u{2069}\u{200F}", font: regular, letterSpacing: 2), 0, accuracy: 1e-9)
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
        // Whole seconds, rounded down, and no ceiling on the days
        XCTAssertEqual(MsgLayoutEngine.countdownText(to: now.addingTimeInterval(59.9), from: now), "0d 00:00:59")
        XCTAssertEqual(MsgLayoutEngine.countdownText(to: now.addingTimeInterval(86_400 * 123_456), from: now), "123456d 00:00:00")
    }
}
