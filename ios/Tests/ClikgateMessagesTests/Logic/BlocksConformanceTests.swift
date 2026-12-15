import XCTest
@testable import ClikgateEngageBlocks
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The add-on as a renderer that draws only some of the optional blocks (`names`) would be.
final class Partly: MsgBlockAddOn {
    let names: String

    init(_ names: String) {
        self.names = names
    }

    func read(_ json: [String: Any], _ reader: MsgBlockReading, depth: Int, mode: Int, layered: Bool) -> MsgBlock? {
        AddOn.shared.read(json, reader, depth: depth, mode: mode, layered: layered)
    }

    func check(_ layouts: [MsgLayout], format: Int, story: Bool) -> Bool { AddOn.shared.check(layouts, format: format, story: story) }

    func plan(_ layout: MsgLayout, _ one: (String) throws -> MsgSurfaceLayout) throws -> MsgSurfaceLayout? { try AddOn.shared.plan(layout, one) }

    func lay(_ block: MsgBlock, _ pass: MsgBlockLaying, _ style: MsgStyle, _ maxWidth: Double, _ fixedWidth: Double?, _ fixedHeight: Double?) throws -> MsgBox? {
        try AddOn.shared.lay(block, pass, style, maxWidth, fixedWidth, fixedHeight)
    }

    func taps(_ surface: MsgSurfaceLayout, _ candidates: ContiguousArray<MsgBox>) -> Bool { AddOn.shared.taps(surface, candidates) }

    func states(_ surface: MsgSurfaceLayout) -> [MsgSurfaceLayout] { AddOn.shared.states(surface) }
}

/// The shared layout conformance suite with the Question and Reveal blocks drawn: every case of it, the cases of
/// every state of a block among them, and the tables of the optional blocks.
final class BlocksConformanceTests: LayoutConformanceTests {
    override var blocks: Bool { true }

    override func setUp() {
        super.setUp()
        MsgBlockHost.installed = AddOn.shared
    }

    override func tearDown() {
        MsgBlockHost.installed = nil
        super.tearDown()
    }

    override func drawing<T>(_ names: [String]?, _ work: () throws -> T) rethrows -> T {
        guard let names = names else { return try work() }
        MsgBlockHost.installed = names.isEmpty ? nil : Partly(names.joined(separator: ","))
        defer { MsgBlockHost.installed = AddOn.shared }
        return try work()
    }

    override func type(_ box: MsgBox) -> String { (box.block.extra as? Piece)?.type ?? box.kind.name }

    override func dimmed(_ surface: MsgSurfaceLayout) -> [String] { AddOn.shared.frame(surface).dimmed }

    override func inState(_ layout: MsgLayout, _ state: String) { AddOn.shared.live(layout).state = state }

    /// A `tap` is read here with the label a screen reader says; the suite's rows of taps give none.
    private func labelled(_ node: Any?) -> Any? {
        if var object = node as? [String: Any] {
            for (key, value) in object { object[key] = labelled(value) }
            if var tap = object["tap"] as? [String: Any], tap["label"] == nil {
                tap["label"] = "title"
                object["tap"] = tap
            }
            return object
        }
        if let list = node as? [Any] { return list.map { labelled($0) as Any } }
        return node
    }

    /// In each state of the block: what answers to taps, what was left out and what waits.
    func testTheTapsAroundABlockAreTheOnesTheReferenceKeeps() throws {
        let rows = try XCTUnwrap(table("block_taps") as? [[String: Any]])
        XCTAssertEqual(rows.count, 4)
        let tolerance = try XCTUnwrap(suite()["tolerance"] as? [String: Any])
        let tally = Tally()
        for row in rows {
            let name = row["name"] as? String ?? "?"
            let frames = row["frames"] as? [[String: Any]] ?? []
            let layout = try MsgLayoutParser.parse(labelled(row["layout"]), format: row["format"] as? String ?? "")
            AddOn.shared.live(layout).state = row["state"] as? String
            var env = MsgLayoutEnvironment(width: number(frames.first?["width"]))
            env.texts = row["texts"] as? [String: String] ?? [:]
            compare(try engine.layout(layout, env: env, deadline: .none), frames, tolerance: tolerance, label: name, tally: tally)
        }
        XCTAssertGreaterThanOrEqual(tally.boxes + tally.hitAreas, 30)
    }

    /// Layout version 3 is read only where the blocks are drawn, and only for a layout with one of them; a newer one
    /// never is.
    func testLayoutVersionThreeIsReadOnlyWithTheBlocks() throws {
        let cases = try XCTUnwrap(suite()["cases"] as? [[String: Any]])
        var reveal = try XCTUnwrap(cases.first { $0["name"] as? String == "reveal_card_closed" }?["layout"] as? [String: Any])
        XCTAssertNoThrow(try MsgLayoutParser.parse(reveal, format: "inline_card"))
        let plain: [String: Any] = ["schema_version": 3, "design_mode": "custom",
                                    "root": ["id": "r", "type": "container", "children": [["id": "t", "type": "text", "text": "t"]]]]
        XCTAssertEqual(thrown { _ = try MsgLayoutParser.parse(plain, format: "inline_card") }, .invalidLayout)
        reveal["schema_version"] = 4
        XCTAssertEqual(thrown { _ = try MsgLayoutParser.parse(reveal, format: "inline_card") }, .schemaVersionUnsupported)
        reveal["schema_version"] = 3
        MsgBlockHost.installed = nil
        XCTAssertEqual(thrown { _ = try MsgLayoutParser.parse(plain, format: "inline_card") }, .schemaVersionUnsupported)
        XCTAssertEqual(thrown { _ = try MsgLayoutParser.parse(reveal, format: "inline_card") }, .blockNotDrawn)
    }

    func testTheNumbersOfTheBlocksAreTheSuites() throws {
        let t = try XCTUnwrap(table("blocks") as? [String: Any])
        XCTAssertEqual(AddOn.shared.names.components(separatedBy: ","), t["optional_blocks"] as? [String])
        let ms = try XCTUnwrap(t["animations_ms"] as? [String: Any])
        for (name, kind) in [("flip", Times.flip), ("open", Times.open), ("shine", Times.shine), ("burst", Times.burst)] {
            XCTAssertEqual(number(ms[name]), Times.lengths[kind] * 1000, accuracy: 1e-6, name)
        }
        XCTAssertEqual(number(t["reduced_motion_fade_ms"]), Times.lengths[Times.fade] * 1000, accuracy: 1e-6)
        XCTAssertEqual(number(t["step_fade_ms"]), Times.lengths[Times.step] * 1000, accuracy: 1e-6)
        XCTAssertEqual(number(t["buttons_fade_in_ms"]), Times.buttons * 1000, accuracy: 1e-6)
        XCTAssertEqual(number(t["confetti_max_ms"]), Times.confetti * 1000, accuracy: 1e-6)
        XCTAssertEqual(number(t["copied_shown_ms"]), Times.copied * 1000, accuracy: 1e-6)
        XCTAssertEqual(number(t["dimmed_opacity"]), Times.dimmed, accuracy: 1e-6)
        XCTAssertEqual(Piece(Piece.reveal).states(), t["reveal_states"] as? [String])
        let question = Piece(Piece.question)
        question.asks = (1...3).map { Ask(id: "q\($0)", kind: 2, textId: "t", required: true) }
        XCTAssertEqual(question.states(), t["question_states"] as? [String])
    }
}
