import CryptoKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The engine against the shared conformance suite every Clikgate renderer passes (`Fixtures/layout_conformance.json`,
/// an unchanged copy of the reference engine's suite): the same layouts, the same text measure (half an em per
/// character), every case in every variant (width, text setting and cap, direction, appearance), every frame and
/// every box field compared within the suite's own tolerances; every layout the suite refuses refused; every row
/// of its tables; its limits at their edges; and the rotating places.
///
/// Clikgate Engage by itself draws none of the suite's optional blocks (a Question, a Reveal): it passes by refusing
/// every layout that holds one, with `block_not_drawn`. The add-on that draws them runs the same tests with them drawn.
class LayoutConformanceTests: XCTestCase {
    let engine = MsgLayoutEngine(measurer: HalfEmMeasurer(), styles: ReferenceStyles())
    private static let sha256 = "50ad49075921113c9b58c7a50ecaaa50417d5bc1fb28654847eb50e64f023dcb"

    /// True where the optional blocks are drawn.
    var blocks: Bool { false }

    /// Runs `work` as the renderer of a case that draws only the optional blocks `names` (nil: what is drawn here).
    func drawing<T>(_ names: [String]?, _ work: () throws -> T) rethrows -> T { try work() }

    /// The type of a box as the suite names it.
    func type(_ box: MsgBox) -> String { box.kind.name }

    /// What waits on a surface (only a block's buttons ever do).
    func dimmed(_ surface: MsgSurfaceLayout) -> [String] { [] }

    /// Puts the block of a layout into a state before it is laid out (a design with a block is in the suite once for
    /// each state of it).
    func inState(_ layout: MsgLayout, _ state: String) {}

    override func setUp() {
        super.setUp()
        MsgBlockHost.installed = nil
    }

    func suite() throws -> [String: Any] {
        try XCTUnwrap(TestFiles.json("layout_conformance.json") as? [String: Any])
    }

    func number(_ any: Any?) -> Double { (any as? NSNumber)?.doubleValue ?? .nan }

    func thrown(_ work: () throws -> Void) -> MsgSkipReason? {
        do { try work(); return nil } catch { return error as? MsgSkipReason ?? .internalError }
    }

    func testTheFixtureIsTheSuiteUnchanged() throws {
        let data = try TestFiles.fixture("layout_conformance.json")
        XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), Self.sha256)
        let suite = try suite()
        XCTAssertEqual(suite["engine"] as? String, "1.6.0")
        XCTAssertEqual(suite["measure"] as? String, "half_em")
        let limits = try XCTUnwrap(suite["limits"] as? [String: Any])
        XCTAssertEqual(number(limits["frame_height"]), MsgLimits.maxSurfaceHeight)
        XCTAssertEqual(limits["lines_per_block"] as? Int, MsgLimits.maxLines)
        XCTAssertEqual(limits["text_per_block"] as? Int, MsgLimits.maxBlockText)
        XCTAssertEqual((limits["box_edges"] as? [Double]) ?? [], [-360, 4_360])
        let tolerance = try XCTUnwrap(suite["tolerance"] as? [String: Any])
        XCTAssertEqual(number(tolerance["epsilon"]), MsgLayoutEngine.epsilon)
    }

    // MARK: Cases

    /// What the comparisons found: counts, and the largest difference of a number from the suite's.
    final class Tally {
        var cases = 0, variants = 0, frames = 0, boxes = 0, rotations = 0, hitAreas = 0
        var largest = 0.0, largestAt = ""

        func note(_ difference: Double, _ label: String) {
            if difference > largest {
                largest = difference
                largestAt = label
            }
        }
    }

    func env(_ item: [String: Any], _ variant: [String: Any], width: Double) throws -> MsgLayoutEnvironment {
        var env = MsgLayoutEnvironment(width: width)
        env.now = try XCTUnwrap(MsgJSON.date(item["clock"] as? String ?? ""))
        env.goalsDone = item["goals_done"] as? [String] ?? []
        for (asset, size) in item["images"] as? [String: [Int]] ?? [:] { env.imageSizes[asset] = MsgPixelSize(width: size[0], height: size[1]) }
        env.textScale = number(variant["text_setting"])
        env.textScaleCap = number(variant["text_cap"])
        env.isRTL = variant["direction"] as? String == "rtl"
        env.isDark = variant["appearance"] as? String == "dark"
        return env
    }

    /// The slides shown now (dates and goals), every picture ready; nil when none is left.
    func shown(_ layout: MsgLayout, _ env: MsgLayoutEnvironment) -> MsgLayout? {
        MsgRules.slides(of: layout, now: env.now, goalsDone: env.goalsDone, ready: layout.assetIds)
    }

    func compare(_ surfaces: MsgSurfaces, _ frames: [[String: Any]], tolerance: [String: Any], label: String, tally: Tally) {
        let box = number(tolerance["box"]), opacity = number(tolerance["opacity"]), shrink = number(tolerance["shrink"])
        XCTAssertEqual(surfaces.count, frames.count, "\(label) frames")
        for (surface, frame) in zip(surfaces, frames) {
            tally.frames += 1
            let at = "\(label) frame \(frame["slide_id"] as? String ?? "-")"
            XCTAssertEqual(surface.slideId, frame["slide_id"] as? String, at)
            XCTAssertEqual(surface.mode.name, frame["mode"] as? String, at)
            let numbers = [("width", surface.width, number(frame["width"]), box), ("scale", surface.scale, number(frame["scale"]), 1e-6),
                           ("text_scale", surface.textScale, number(frame["text_scale"]), 1e-9), ("height", surface.height, number(frame["height"]), box)]
            for (name, ours, theirs, within) in numbers {
                XCTAssertEqual(ours, theirs, accuracy: within, "\(at) \(name)")
                tally.note(abs(ours - theirs), "\(at) \(name)")
            }
            let wanted = frame["boxes"] as? [[Any]] ?? []
            XCTAssertEqual(surface.boxes.count, wanted.count, "\(at) boxes")
            for (ours, theirs) in zip(surface.boxes, wanted) {
                tally.boxes += 1
                let here = "\(at) box \(ours.id)"
                XCTAssertEqual(ours.id, theirs[0] as? String, here)
                XCTAssertEqual(type(ours), theirs[1] as? String, here)
                for (index, value) in [(2, ours.x), (3, ours.y), (4, ours.w), (5, ours.h)] {
                    XCTAssertEqual(value, number(theirs[index]), accuracy: box, "\(here) [\(index)]")
                    tally.note(abs(value - number(theirs[index])), "\(here) [\(index)]")
                }
                XCTAssertEqual(ours.z, theirs[6] as? Int, "\(here) z")
                XCTAssertEqual(ours.opacity, number(theirs[7]), accuracy: opacity, "\(here) opacity")
                XCTAssertEqual(ours.text?.lines, theirs[8] as? [String], "\(here) lines")
                if theirs[9] is NSNull {
                    XCTAssertNil(ours.fontSize, "\(here) font size")
                } else {
                    XCTAssertEqual(ours.fontSize ?? .nan, number(theirs[9]), accuracy: box, "\(here) font size")
                    tally.note(abs((ours.fontSize ?? .nan) - number(theirs[9])), "\(here) font size")
                }
                XCTAssertEqual(["start", "center", "end"][ours.textAlign.rawValue], theirs[10] as? String, "\(here) text align")
                XCTAssertEqual(ours.shrink, number(theirs[11]), accuracy: shrink, "\(here) shrink")
                XCTAssertEqual(ours.digits, theirs[12] as? String, "\(here) digits")
                XCTAssertEqual(ours.caption?.text.lines, theirs[13] as? [String], "\(here) caption")
                let progress = ours.kind == .progress
                XCTAssertEqual(progress ? ours.progressDone : nil, theirs[14] as? Int, "\(here) done")
                XCTAssertEqual(progress ? ours.progressTotal : nil, theirs[15] as? Int, "\(here) total")
            }
            // What takes a tap, and where each answers to touches
            let areas = frame["hit_areas"] as? [[Any]] ?? []
            XCTAssertEqual(surface.hits.map { $0.box.id }, areas.map { $0[0] as? String ?? "?" }, "\(at) tappable")
            for (ours, theirs) in zip(surface.hits, areas) {
                tally.hitAreas += 1
                for (index, value) in [(1, ours.x), (2, ours.y), (3, ours.w), (4, ours.h)] {
                    XCTAssertEqual(value, number(theirs[index]), accuracy: box, "\(at) hit area \(ours.box.id) [\(index)]")
                    tally.note(abs(value - number(theirs[index])), "\(at) hit area \(ours.box.id) [\(index)]")
                }
            }
            XCTAssertEqual(surface.tapDropped, frame["tap_dropped"] as? [String] ?? [], "\(at) taps dropped")
            XCTAssertEqual(dimmed(surface), frame["dimmed"] as? [String] ?? [], "\(at) waiting")
        }
    }

    func testEveryCaseInEveryVariantMatchesTheSuite() throws {
        let suite = try suite()
        let tolerance = try XCTUnwrap(suite["tolerance"] as? [String: Any])
        let tally = Tally()
        var notDrawn = 0
        for item in try XCTUnwrap(suite["cases"] as? [[String: Any]]) {
            let name = item["name"] as? String ?? "?"
            let width = number(item["frame_width"])
            if let state = item["state"] as? String, !blocks {
                // A design with a block that isn't drawn here is refused whole, in every state of it
                for _ in item["variants"] as? [[String: Any]] ?? [] {
                    notDrawn += 1
                    XCTAssertEqual(thrown { _ = try MsgLayoutParser.parse(item["layout"], format: item["format"] as? String ?? "") }, .blockNotDrawn,
                                   "\(name) \(state)")
                }
                continue
            }
            tally.cases += 1
            let parsed = try MsgLayoutParser.parse(item["layout"], format: item["format"] as? String ?? "")
            if let state = item["state"] as? String { inState(parsed, state) }
            for variant in item["variants"] as? [[String: Any]] ?? [] {
                tally.variants += 1
                var env = try env(item, variant, width: width)
                env.texts = item["texts"] as? [String: String] ?? [:]
                let label = "\(name) \(width) \(variant["text_setting"] ?? "") \(variant["direction"] ?? "") \(variant["appearance"] ?? "")"
                let surfaces = try shown(parsed, env).map { try engine.layout($0, env: env, deadline: .none) } ?? []
                compare(surfaces, variant["frames"] as? [[String: Any]] ?? [], tolerance: tolerance, label: label, tally: tally)
            }
        }
        // A rotating place: each message is a slide, with its own words, mode and text overflow
        for item in try XCTUnwrap(suite["rotations"] as? [[String: Any]]) {
            tally.rotations += 1
            let width = number(item["frame_width"])
            let layout = MsgLayout(format: .inlineCarousel)
            layout.carousel = MsgCarouselSettings()
            var texts: [String: String] = [:]
            for (index, message) in (item["messages"] as? [[String: Any]] ?? []).enumerated() {
                let own = try MsgLayoutParser.parse(message["layout"], format: message["format"] as? String ?? "")
                let slide = MsgSlide(id: "m\(index + 1)", mode: own.mode, root: try XCTUnwrap(own.root))
                slide.prefix = "m\(index + 1)_"
                slide.darkRoot = own.darkRoot
                slide.shrinks = own.shrinksText
                layout.slides.append(slide)
                for (id, words) in message["texts"] as? [String: String] ?? [:] { texts[slide.prefix + id] = words }
            }
            for variant in item["variants"] as? [[String: Any]] ?? [] {
                var env = try env(item, variant, width: width)
                env.texts = texts
                let label = "rotation \(item["name"] ?? "") \(width) \(variant["text_setting"] ?? "") \(variant["direction"] ?? "")"
                compare(try engine.layout(layout, env: env, deadline: .none), variant["frames"] as? [[String: Any]] ?? [],
                        tolerance: tolerance, label: label, tally: tally)
            }
        }
        // The suite's own numbers: 76 layouts at their widths in 414 cases, 2 rotation cases, 3,384 boxes, 541 hit areas;
        // and 28 more of a Question or a Reveal in one of its states, in 163 cases, which are refused unless drawn
        XCTAssertEqual(tally.cases, blocks ? 104 : 76)
        XCTAssertEqual(tally.variants, blocks ? 577 : 414)
        XCTAssertEqual(notDrawn, blocks ? 0 : 163)
        XCTAssertEqual(tally.rotations, 2)
        XCTAssertEqual(tally.frames, blocks ? 717 : 554)
        XCTAssertEqual(tally.boxes, blocks ? 4_831 : 3_384)
        XCTAssertEqual(tally.hitAreas, blocks ? 1_001 : 541)
        XCTAssertLessThanOrEqual(tally.largest, number(tolerance["box"]))
        print("conformance: \(tally.cases) layouts, \(tally.variants) cases, \(tally.rotations) rotations, \(tally.frames) frames, "
              + "\(tally.boxes) boxes; largest difference \(tally.largest) at \(tally.largestAt)")
    }

    func testARotatingPlaceLeavesOutAMessageRefusedOnItsOwn() throws {
        let layout = MsgLayout(format: .inlineCarousel)
        layout.carousel = MsgCarouselSettings()
        var env = MsgLayoutEnvironment(width: 360)
        for index in 1...3 {
            let own = try MsgLayoutParser.parse(["schema_version": 1, "design_mode": "custom", "root": [
                "id": "root", "type": "container", "children": [["id": "t", "type": "text", "text": "t"]]]], format: "inline_card")
            let slide = MsgSlide(id: "m\(index)", mode: own.mode, root: try XCTUnwrap(own.root))
            slide.prefix = "m\(index)_"
            layout.slides.append(slide)
            env.texts[slide.prefix + "t"] = index == 2 ? String(repeating: "a", count: 2_001) : "Hello"
        }
        XCTAssertEqual(try engine.layout(layout, env: env, deadline: .none).map { $0.slideId }, ["m1", "m3"])
        // In a carousel of one message, one slide over a limit refuses the whole message, shown or not
        let slides: [[String: Any]] = (1...2).map { index in
            var slide: [String: Any] = ["id": "s\(index)", "design_mode": "custom",
                                        "root": ["id": "r\(index)", "type": "container", "children": [["id": "t\(index)", "type": "text", "text": "t\(index)"]]]]
            if index == 2 { slide["ends_at"] = "2020-01-01T00:00:00Z" }
            return slide
        }
        let carousel = try MsgLayoutParser.parse(["schema_version": 1, "slides": slides], format: "inline_carousel")
        env.texts = ["t1": "Hello", "t2": String(repeating: "a", count: 2_001)]
        let kept = try XCTUnwrap(shown(carousel, env))
        XCTAssertEqual(kept.slides.count, 1)
        XCTAssertEqual(thrown { _ = try engine.layout(kept, env: env, deadline: .none) }, .limitExceeded)
    }

    // MARK: Refused layouts and limits

    /// Where the suite's reason is decided on this phone: the parser refuses every invalid layout; the engine refuses
    /// missing words, a picture without pixels and the shared limits.
    private static let reasons: [String: MsgSkipReason] = [
        "text_missing": .textMissing, "image_size": .invalidLayout, "text_too_long": .limitExceeded, "too_many_lines": .limitExceeded,
        "frame_too_tall": .limitExceeded, "box_out_of_bounds": .limitExceeded,
    ]

    /// Nil when laid out; else whether it was refused while it was read, and the reason.
    func refusal(_ item: [String: Any], width: Double = 360, setting: Double = 1, direction: String = "ltr") -> (parsing: Bool, reason: MsgSkipReason)? {
        var env = MsgLayoutEnvironment(width: width)
        env.texts = item["texts"] as? [String: String] ?? [:]
        env.textScale = setting
        env.isRTL = direction == "rtl"
        env.now = MsgJSON.date("2026-01-01T00:00:00Z") ?? Date()
        for (asset, size) in item["images"] as? [String: [Int]] ?? [:] { env.imageSizes[asset] = MsgPixelSize(width: size[0], height: size[1]) }
        let layout: MsgLayout
        do {
            layout = try MsgLayoutParser.parse(item["layout"], format: item["format"] as? String ?? "dialog")
        } catch {
            return (true, error as? MsgSkipReason ?? .internalError)
        }
        guard let kept = shown(layout, env) else { return nil }
        return thrown { _ = try engine.layout(kept, env: env, deadline: .none) }.map { (false, $0) }
    }

    func testEveryRefusedLayoutIsRefusedInItsCase() throws {
        let refused = try XCTUnwrap(suite()["refused"] as? [[String: Any]])
        var compared = 0
        for item in refused {
            let name = item["name"] as? String ?? "?", reason = item["reason"] as? String ?? "?"
            // The optional blocks the renderer of the case draws (not given: what is drawn here)
            guard let found = drawing(item["blocks"] as? [String], { refusal(item, width: number(item["frame_width"]), setting: number(item["text_setting"]),
                                                                            direction: item["direction"] as? String ?? "ltr") }) else {
                XCTFail("\(name) was laid out; the suite refuses it (\(reason))")
                continue
            }
            compared += 1
            print("refused: \(name) \(reason) -> \(found.parsing ? "read" : "layout") \(found.reason.code)")
            if !blocks, Self.holdsBlock(item["layout"]) {
                // One that holds a block that isn't drawn here is refused for that before anything else
                XCTAssertTrue(found.parsing, name)
                XCTAssertEqual(found.reason, .blockNotDrawn, name)
            } else if reason == "block_not_drawn" {
                XCTAssertTrue(found.parsing, name)
                XCTAssertEqual(found.reason, .blockNotDrawn, name)
            } else if let wanted = Self.reasons[reason] {
                XCTAssertFalse(found.parsing, name)
                XCTAssertEqual(found.reason, wanted, name)
            } else {
                XCTAssertEqual(reason, "invalid_layout", name)
                XCTAssertTrue(found.parsing, "\(name) is refused when it is read (\(found.reason.code))")
            }
        }
        XCTAssertEqual(compared, 87)
        // Right to left only: the same layout left to right is laid out
        let rtl = try XCTUnwrap(refused.first { $0["name"] as? String == "box_out_of_bounds_rtl" })
        XCTAssertNil(refusal(rtl, direction: "ltr")?.reason)
    }

    /// Any object anywhere in `node` whose type is `question` or `reveal`.
    static func holdsBlock(_ node: Any?) -> Bool {
        if let object = node as? [String: Any] {
            return ["question", "reveal"].contains(object["type"] as? String ?? "") || object.values.contains { holdsBlock($0) }
        }
        return (node as? [Any])?.contains { holdsBlock($0) } ?? false
    }

    /// `block_not_drawn` comes before every other reason, whatever else is wrong with the layout.
    func testALayoutWithABlockThatIsNotDrawnIsRefusedForThatFirst() throws {
        let rows = try XCTUnwrap(table("blocks_not_drawn") as? [[String: Any]])
        XCTAssertEqual(rows.count, 4)
        var checked = 0
        for row in rows {
            let drawn = row["blocks"] as? [String] ?? []
            // A renderer that draws none of them is this one as it is; one that draws some is the add-on's to show
            if !blocks, !drawn.isEmpty { continue }
            checked += 1
            let found = drawing(drawn) { refusal(["layout": row["layout"] as Any, "texts": row["texts"] as Any, "format": row["format"] as Any]) }
            let want = row["reason"] as? String ?? "?"
            if want == "invalid_layout" {
                XCTAssertEqual(found?.parsing, true, "drawing \(drawn)")
                XCTAssertNotEqual(found?.reason, .blockNotDrawn, "drawing \(drawn)")
            } else {
                XCTAssertEqual(found?.reason.code, want, "drawing \(drawn)")
            }
        }
        XCTAssertGreaterThanOrEqual(checked, 1)
    }

    func testTheLimitsAtTheirEdges() throws {
        let rows = try XCTUnwrap((suite()["tables"] as? [String: Any])?["limits"] as? [[String: Any]])
        for row in rows {
            let name = row["name"] as? String ?? "?"
            let found = refusal(["layout": row["layout"] as Any, "texts": row["texts"] as Any, "format": "dialog",
                                 "images": ["ias_01JFIXTUREWIDE000000000000": [1_080, 540]]])
            if let reason = row["refused"] as? String {
                XCTAssertEqual(found?.reason, Self.reasons[reason], name)
                XCTAssertEqual(found?.parsing, false, name)
            } else {
                XCTAssertNil(found?.reason, name)
            }
        }
        XCTAssertEqual(rows.count, 6)
    }

    // MARK: Tables

    func table(_ name: String) throws -> Any {
        try XCTUnwrap((suite()["tables"] as? [String: Any])?[name])
    }

    func testDirections() throws {
        let rows = try XCTUnwrap(table("directions") as? [[String]])
        for row in rows { XCTAssertEqual(MsgLanguages.isRTL(row[0]), row[1] == "rtl", row[0]) }
        XCTAssertEqual(rows.count, 20)
    }

    func testTextScales() throws {
        let rows = try XCTUnwrap(table("text_scales") as? [[Any]])
        for row in rows {
            let mode = row[0] as? String ?? ""
            let layout = try MsgLayoutParser.parse(["schema_version": 1, "design_mode": mode, "root": ["id": "r", "type": "container", "children": [
                ["id": "i", "type": "image", "asset_id": "ias_01JFIXTUREWIDE000000000000", "alt": "t"]]]], format: "inline_card")
            var env = MsgLayoutEnvironment(width: 360)
            env.textScale = row[1] is NSNull ? .nan : number(row[1])
            env.textScaleCap = number(row[2])
            let surface = try XCTUnwrap(engine.layout(layout, env: env, deadline: .none).first)
            XCTAssertEqual(surface.textScale, number(row[3]), accuracy: 1e-9, "\(row)")
        }
        XCTAssertEqual(rows.count, 45)
    }

    func testPlaceholdersAreFilledInOnePass() throws {
        let table = try XCTUnwrap(table("placeholders") as? [String: Any])
        let values = try XCTUnwrap(table["values"] as? [String: String])
        let rows = try XCTUnwrap(table["rows"] as? [[String]])
        for row in rows { XCTAssertEqual(try MsgActionSafety.fill(row[0], values: values, encode: false), row[1]) }
        XCTAssertEqual(rows.count, 4)
    }

    func testCountdownDigitsAndTheStoredDateForm() throws {
        let rows = try XCTUnwrap(table("countdown_digits") as? [[String: Any]])
        let target = try XCTUnwrap(MsgJSON.date("2026-06-01T12:00:00Z"))
        for row in rows {
            func countdown(_ to: String) throws -> MsgLayout {
                try MsgLayoutParser.parse(["schema_version": 1, "design_mode": "custom", "root": ["id": "r", "type": "container", "children": [
                    ["id": "t", "type": "text", "text": "t"], ["id": "c", "type": "countdown", "to": to, "on_end": row["on_end"] as? String ?? "hide"]]]],
                    format: "dialog")
            }
            if let to = row["to"] as? String {
                XCTAssertEqual((try? countdown(to)) != nil, row["stored_form"] as? Bool, to)
                continue
            }
            let left = number(row["seconds_left"])
            let layout = try countdown("2026-06-01T12:00:00Z")
            var env = MsgLayoutEnvironment(width: 360)
            env.texts = ["t": "x"]
            env.now = target.addingTimeInterval(-left)
            let surface = try XCTUnwrap(engine.layout(layout, env: env, deadline: .none).first)
            let box = surface.boxes.first { $0.id == "c" }
            XCTAssertEqual(box != nil, row["visible"] as? Bool, "\(row)")
            XCTAssertEqual(box?.digits, row["digits"] as? String, "\(row)")
        }
        XCTAssertEqual(rows.count, 20)
    }

    /// The design frame's scale at each available width (the widths of pop-ups and carousel slides are checked
    /// with the views; an inline place is as wide as the app makes it).
    func testTheDesignScaleAtEveryAvailableWidth() throws {
        let rows = try XCTUnwrap(table("available_widths") as? [[String: Any]])
        let layout = try MsgLayoutParser.parse(["schema_version": 1, "design_mode": "custom", "root": ["id": "r", "type": "container", "children": [
            ["id": "s", "type": "spacer"]]]], format: "inline_card")
        for row in rows {
            let surface = try XCTUnwrap(engine.layout(layout, env: MsgLayoutEnvironment(width: number(row["available_width"])), deadline: .none).first)
            XCTAssertEqual(surface.scale, number(row["design_scale"]), accuracy: 1e-6, "\(row)")
        }
        XCTAssertEqual(rows.count, 90)
    }

    /// Each row's carousel settings as this phone reads them (never refused), and the track they give: the slide
    /// width, the gap, the inset, the current slide's edge and the pitch.
    func testSlideWidths() throws {
        let rows = try XCTUnwrap(table("slide_widths") as? [[String: Any]])
        let sizes: [MsgCarouselSettings.SlideSize: String] = [.full: "full", .peek: "peek", .centeredPeek: "centered_peek"]
        let slides: [[String: Any]] = ["a", "b"].map { id in
            ["id": id, "design_mode": "custom", "root": ["id": "r" + id, "type": "container", "children": [["id": "t" + id, "type": "text", "text": "t"]]]]
        }
        for row in rows {
            let label = "\(row)"
            let layout = try MsgLayoutParser.parse(["schema_version": 1, "carousel": row["carousel"] as Any, "slides": slides], format: "inline_carousel")
            let settings = try XCTUnwrap(layout.carousel, label)
            XCTAssertEqual(sizes[settings.slideSize], row["slide_size"] as? String, label)
            XCTAssertEqual(settings.slideGap, row["slide_gap"] as? Int, label)
            XCTAssertEqual(settings.sideInset, row["side_inset"] as? Int, label)
            XCTAssertEqual(settings.slideCornerRadius, row["slide_corner_radius"] as? Int, label)
            let track = settings.track(width: number(row["place_width"]), slides: row["slides"] as? Int ?? 0)
            for (ours, key) in [(track.slideWidth, "slide_width"), (track.gap, "gap"), (track.inset, "inset"), (track.x, "x"), (track.pitch, "pitch")] {
                XCTAssertEqual(ours, number(row[key]), accuracy: 1e-6, "\(label) \(key)")
            }
        }
        XCTAssertEqual(rows.count, 41)
        // The carousel rows of the available widths, for each slide size (defaults, more than one slide)
        let widths = try XCTUnwrap(table("available_widths") as? [[String: Any]])
        var compared = 0
        for row in widths {
            guard let wanted = row["slide_width"] as? [String: Any] else { continue }
            for (size, name) in sizes {
                var settings = MsgCarouselSettings()
                settings.slideSize = size
                if size == .centeredPeek { settings.sideInset = 24 }
                XCTAssertEqual(settings.track(width: number(row["available_width"]), slides: 2).slideWidth, number(wanted[name]), accuracy: 1e-6, "\(row) \(name)")
                compared += 1
            }
        }
        XCTAssertEqual(compared, 75)
    }

    /// The track on places wider than a phone: a slide is never wider than 600, a full slide then sits at the start
    /// with the next one beside it, and one slide alone is centred.
    func testSlideWidthsOnWidePlaces() throws {
        let rows = try XCTUnwrap(table("wide_slides") as? [[String: Any]])
        let slides: [[String: Any]] = ["a", "b"].map { id in
            ["id": id, "design_mode": "custom", "root": ["id": "r" + id, "type": "container", "children": [["id": "t" + id, "type": "text", "text": "t"]]]]
        }
        for row in rows {
            let label = "\(row)"
            let layout = try MsgLayoutParser.parse(["schema_version": 2, "carousel": row["carousel"] as Any, "slides": slides], format: "inline_carousel")
            let track = try XCTUnwrap(layout.carousel, label).track(width: number(row["place_width"]), slides: row["slides"] as? Int ?? 0)
            for (ours, key) in [(track.slideWidth, "slide_width"), (track.gap, "gap"), (track.inset, "inset"), (track.x, "x"), (track.pitch, "pitch")] {
                XCTAssertEqual(ours, number(row[key]), accuracy: 1e-6, "\(label) \(key)")
            }
        }
        XCTAssertEqual(rows.count, 21)
    }

    /// Which boxes take a tap and the area each answers to, row by row: growing to 44 points, staying inside the
    /// frame, never overlapping, the innermost and the topmost first, four at most.
    func testHitAreas() throws {
        let rows = try XCTUnwrap(table("hit_areas") as? [[String: Any]])
        for row in rows {
            let name = row["name"] as? String ?? "?"
            var candidates = ContiguousArray<MsgBox>()
            for item in row["boxes"] as? [[Any]] ?? [] {
                let box = MsgBox(MsgBlock(id: item[0] as? String ?? "?", kind: .button), MsgStyle(), w: number(item[3]), h: number(item[4]))
                box.x = number(item[1])
                box.y = number(item[2])
                candidates.append(box)
            }
            let resolved = MsgTapAreas.resolve(candidates)
            XCTAssertEqual(resolved.kept.map { $0.id }, row["tappable"] as? [String], name)
            XCTAssertEqual(resolved.dropped, row["dropped"] as? [String], name)
            let frame = row["frame"] as? [Double] ?? []
            let areas = MsgTapAreas.areas(resolved.kept, width: frame[0], height: frame[1], scale: number(row["scale"]))
            let wanted = row["areas"] as? [[Any]] ?? []
            XCTAssertEqual(areas.count, wanted.count, name)
            for (ours, theirs) in zip(areas, wanted) {
                XCTAssertEqual(ours.box.id, theirs[0] as? String, name)
                for (index, value) in [(1, ours.x), (2, ours.y), (3, ours.w), (4, ours.h)] {
                    XCTAssertEqual(value, number(theirs[index]), accuracy: 1e-4, "\(name) \(ours.box.id) [\(index)]")
                }
            }
            // Two areas never share more than a hair on both sides
            for (index, one) in areas.enumerated() {
                for two in areas.dropFirst(index + 1) {
                    XCTAssertFalse(min(one.x + one.w, two.x + two.w) - max(one.x, two.x) > 0.01 && min(one.y + one.h, two.y + two.h) - max(one.y, two.y) > 0.01, name)
                }
            }
        }
        XCTAssertEqual(rows.count, 22)
    }

    /// Where a message sits in windows of every size (tablets, landscape, split windows): its surface, its column,
    /// the frame's scale and place, how much shows at once, whether it scrolls, and the colour around the frame in
    /// light and dark.
    func testScreens() throws {
        let rows = try XCTUnwrap(table("screens") as? [[String: Any]])
        let cases = try XCTUnwrap(suite()["cases"] as? [[String: Any]])
        for row in rows {
            let name = row["case"] as? String ?? "?", formatName = row["format"] as? String ?? "?"
            let label = "\(name) \(row["window_width"] ?? "") x \(row["window_height"] ?? "")"
            // A story part is drawn as a full-screen message of its own
            let format = try XCTUnwrap(MsgFormat(name: formatName == "story_part" ? "full_screen" : formatName), label)
            let mode = try XCTUnwrap(MsgWords.index(of: row["mode"] as? String ?? "", in: MsgDesignMode.words).flatMap(MsgDesignMode.init), label)
            let surface = row["surface"] as? [Double] ?? []
            let at = MsgScreen.place(format, mode: mode, space: format.isInline ? surface[2] : number(row["window_width"]),
                                     height: number(row["window_height"]), frameHeight: number(row["frame_height"]))
            let numbers: [(String, Double, Double)] = [
                ("surface x", at.surfaceX, surface[0]), ("surface y", at.surfaceY, surface[1]), ("surface width", at.surfaceWidth, surface[2]),
                ("surface height", at.surfaceHeight, surface[3]), ("column x", at.columnX, number(row["column_x"])),
                ("column width", at.columnWidth, number(row["column_width"])), ("frame x", at.frameX, number(row["frame_x"])),
                ("frame width", at.frameWidth, number(row["frame_width"])), ("content height", at.contentHeight, number(row["content_height"])),
                ("viewport height", at.viewportHeight, number(row["viewport_height"])),
            ]
            for (what, ours, theirs) in numbers { XCTAssertEqual(ours, theirs, accuracy: 1e-3, "\(label) \(what)") }
            XCTAssertEqual(at.scale, number(row["scale"]), accuracy: 1e-6, label)
            XCTAssertEqual(at.scrolls, row["scrolls"] as? Bool, label)
            // The colour around the frame, from the case's own layout laid out for this column
            let item = try XCTUnwrap(cases.first { $0["name"] as? String == name }, label)
            let parsed = try MsgLayoutParser.parse(item["layout"], format: item["format"] as? String ?? "")
            for (dark, key) in [(false, "fill"), (true, "fill_dark")] {
                var env = try env(item, ["text_setting": 1, "text_cap": 1.3, "direction": "ltr", "appearance": dark ? "dark" : "light"], width: at.columnWidth)
                env.texts = item["texts"] as? [String: String] ?? [:]
                let laid = try XCTUnwrap(engine.layout(parsed, env: env, deadline: .none).first, label)
                XCTAssertEqual(laid.scale, at.scale, accuracy: 1e-6, label)
                let theme = MsgColor(hex: (dark ? ReferenceStyles.dark : ReferenceStyles.light)["surface"] ?? "")
                XCTAssertEqual(laid.fill(else: format.isInline ? nil : theme)?.hex, row[key] as? String, "\(label) \(key)")
            }
        }
        XCTAssertEqual(rows.count, 49)
    }
}
