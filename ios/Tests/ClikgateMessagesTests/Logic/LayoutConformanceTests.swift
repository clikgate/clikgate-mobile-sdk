import CryptoKit
import XCTest
@testable import ClikgateMessages

/// The engine against the shared conformance suite every Clikgate renderer passes (`Fixtures/layout_conformance.json`,
/// an unchanged copy of the reference engine's suite): the same layouts, the same text measure (half an em per
/// character), every case in every variant (width, text setting and cap, direction, appearance), every frame and
/// every box field compared within the suite's own tolerances; every layout the suite refuses refused; every row
/// of its tables; its limits at their edges; and the rotating places.
final class LayoutConformanceTests: XCTestCase {
    private let engine = MsgLayoutEngine(measurer: HalfEmMeasurer(), styles: ReferenceStyles())
    private static let sha256 = "6408a446c80a9724ed382d57c62d335f42aab84e580c554006211c4c79dfa205"

    private func suite() throws -> [String: Any] {
        try XCTUnwrap(TestFiles.json("layout_conformance.json") as? [String: Any])
    }

    private func number(_ any: Any?) -> Double { (any as? NSNumber)?.doubleValue ?? .nan }

    private func thrown(_ work: () throws -> Void) -> MsgSkipReason? {
        do { try work(); return nil } catch { return error as? MsgSkipReason ?? .internalError }
    }

    func testTheFixtureIsTheSuiteUnchanged() throws {
        let data = try TestFiles.fixture("layout_conformance.json")
        XCTAssertEqual(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(), Self.sha256)
        let suite = try suite()
        XCTAssertEqual(suite["engine"] as? String, "1.4.0")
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
    private final class Tally {
        var cases = 0, variants = 0, frames = 0, boxes = 0, rotations = 0
        var largest = 0.0, largestAt = ""

        func note(_ difference: Double, _ label: String) {
            if difference > largest {
                largest = difference
                largestAt = label
            }
        }
    }

    private func env(_ item: [String: Any], _ variant: [String: Any], width: Double) throws -> MsgLayoutEnvironment {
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
    private func shown(_ layout: MsgLayout, _ env: MsgLayoutEnvironment) -> MsgLayout? {
        MsgRules.slides(of: layout, now: env.now, goalsDone: env.goalsDone, ready: layout.assetIds)
    }

    private func compare(_ surfaces: MsgSurfaces, _ frames: [[String: Any]], tolerance: [String: Any], label: String, tally: Tally) {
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
                XCTAssertEqual(ours.kind.name, theirs[1] as? String, here)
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
        }
    }

    func testEveryCaseInEveryVariantMatchesTheSuite() throws {
        let suite = try suite()
        let tolerance = try XCTUnwrap(suite["tolerance"] as? [String: Any])
        let tally = Tally()
        for item in try XCTUnwrap(suite["cases"] as? [[String: Any]]) {
            tally.cases += 1
            let name = item["name"] as? String ?? "?"
            let width = number(item["frame_width"])
            let parsed = try MsgLayoutParser.parse(item["layout"], format: item["format"] as? String ?? "")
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
        // The suite's own numbers: 44 layouts at their widths in 247 cases, 2 rotation cases, 2,246 boxes
        XCTAssertEqual(tally.cases, 44)
        XCTAssertEqual(tally.variants, 247)
        XCTAssertEqual(tally.rotations, 2)
        XCTAssertEqual(tally.frames, 369)
        XCTAssertEqual(tally.boxes, 2_246)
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
    private func refusal(_ item: [String: Any], width: Double = 360, setting: Double = 1, direction: String = "ltr") -> (parsing: Bool, reason: MsgSkipReason)? {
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
            guard let found = refusal(item, width: number(item["frame_width"]), setting: number(item["text_setting"]),
                                      direction: item["direction"] as? String ?? "ltr") else {
                XCTFail("\(name) was laid out; the suite refuses it (\(reason))")
                continue
            }
            compared += 1
            print("refused: \(name) \(reason) -> \(found.parsing ? "read" : "layout") \(found.reason.code)")
            if let wanted = Self.reasons[reason] {
                XCTAssertFalse(found.parsing, name)
                XCTAssertEqual(found.reason, wanted, name)
            } else {
                XCTAssertEqual(reason, "invalid_layout", name)
                XCTAssertTrue(found.parsing, "\(name) is refused when it is read (\(found.reason.code))")
            }
        }
        XCTAssertEqual(compared, 37)
        // Right to left only: the same layout left to right is laid out
        let rtl = try XCTUnwrap(refused.first { $0["name"] as? String == "box_out_of_bounds_rtl" })
        XCTAssertNil(refusal(rtl, direction: "ltr")?.reason)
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

    private func table(_ name: String) throws -> Any {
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
}
