import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// Taps on any block (layout version 2): how a `tap` is read, that it never hides a message, and what a tap whose
/// action isn't allowed costs.
final class TapLayoutTests: XCTestCase {
    private let engine = MsgLayoutEngine(measurer: HalfEmMeasurer(), styles: ReferenceStyles())

    private func content(_ children: [[String: Any]], version: Int = 2, extra: [String: Any] = [:]) -> [String: Any] {
        var out: [String: Any] = ["schema_version": version, "design_mode": "custom",
                                  "root": ["id": "root", "type": "container", "style": ["padding": 16, "spacing": 12], "children": children]]
        for (key, value) in extra { out[key] = value }
        return out
    }

    private func icon(_ id: String, _ tap: Any?) -> [String: Any] {
        var out: [String: Any] = ["id": id, "type": "icon", "name": "info"]
        if let tap = tap { out["tap"] = tap }
        return out
    }

    private let help: [String: Any] = ["action": ["type": "custom", "key": "open_help"], "label": "l_help"]

    func testATapIsReadWithItsActionLabelAndPressEffect() throws {
        let layout = try MsgLayoutParser.parse(content([
            icon("a", help),
            icon("b", ["action": ["type": "deep_link", "path": "/offers"], "label": "l_offer", "press_effect": "none"]),
            ["id": "t", "type": "text", "text": "t_body"],
        ]), format: "inline_card")
        let blocks = try XCTUnwrap(layout.root?.children)
        XCTAssertEqual(blocks[0].tap?.type, "custom")
        XCTAssertEqual(blocks[0].tapLabelId, "l_help")
        XCTAssertFalse(blocks[0].plainPress)
        XCTAssertEqual(blocks[1].tap?.path, "/offers")
        XCTAssertTrue(blocks[1].plainPress)
        XCTAssertNil(blocks[2].tap)
        XCTAssertEqual(layout.taps.count, 2)
        XCTAssertTrue(layout.actions.isEmpty, "a tap's action is never one that hides the message")
        XCTAssertEqual(layout.altTextIds, ["l_help", "l_offer"], "its label is fetched with the words")
    }

    func testATapThatCantBeReadWholeLeavesTheBlockWithoutOneAndTheMessageShows() throws {
        let broken: [Any] = [
            "yes", 7, [:] as [String: Any], ["label": "l_help"], ["action": "close", "label": "l_help"],
            ["action": ["type": "teleport"], "label": "l_help"],                                   // an action this version doesn't know
            ["action": ["type": "close", "speed": 2], "label": "l_help"],                          // a field of it this version doesn't know
            ["action": ["type": "close"]],                                                         // no label
            ["action": ["type": "close"], "label": "Not An Id"],
            ["action": ["type": "close"], "label": "l_help", "press_effect": "bounce"],
            ["action": ["type": "close"], "label": "l_help", "haptic": true],                      // a field of a newer editor
        ]
        for tap in broken {
            let layout = try MsgLayoutParser.parse(content([icon("a", tap), ["id": "t", "type": "text", "text": "t_body"]]), format: "inline_card")
            XCTAssertNil(layout.root?.children.first?.tap, "\(tap)")
            XCTAssertTrue(layout.taps.isEmpty, "\(tap)")
            var env = MsgLayoutEnvironment(width: 360)
            env.texts = ["t_body": "Hello"]
            let surface = try XCTUnwrap(engine.layout(layout, env: env, deadline: .none).first)
            XCTAssertEqual(surface.boxes.map { $0.id }, ["root", "a", "t"], "drawn all the same: \(tap)")
            XCTAssertTrue(surface.hits.isEmpty, "\(tap)")
        }
    }

    func testAButtonASpacerAndADividerHaveNoTapField() {
        for block in [["id": "b", "type": "button", "text": "t_go", "action": ["type": "close"], "tap": help] as [String: Any],
                      ["id": "s", "type": "spacer", "tap": help], ["id": "d", "type": "divider", "tap": help]] {
            XCTAssertThrowsError(try MsgLayoutParser.parse(content([block]), format: "inline_card"), "\(block["type"] ?? "")") {
                XCTAssertEqual($0 as? MsgSkipReason, .unknownField)
            }
        }
    }

    func testEveryOtherKindOfBlockCanTakeATap() throws {
        let blocks: [[String: Any]] = [
            ["id": "c", "type": "container", "children": [["id": "ct", "type": "text", "text": "t_body"]]],
            ["id": "h", "type": "heading", "text": "t_body"], ["id": "t", "type": "text", "text": "t_body"],
            ["id": "g", "type": "badge", "text": "t_body"],
            ["id": "i", "type": "image", "asset_id": "ias_01JFIXTUREWIDE000000000000", "alt": "t_alt"],
            ["id": "n", "type": "icon", "name": "star"],
            ["id": "k", "type": "countdown", "to": "2030-01-01T00:00:00Z"], ["id": "p", "type": "progress", "goal_keys": ["kyc"]],
        ]
        for var block in blocks {
            block["tap"] = help
            let layout = try MsgLayoutParser.parse(content([block]), format: "inline_card")
            XCTAssertNotNil(layout.root?.children.first?.tap, "\(block["type"] ?? "")")
        }
    }

    func testTheWholeMessagesTapKeepsItsLabel() throws {
        let layout = try MsgLayoutParser.parse(content([["id": "t", "type": "text", "text": "t_body"]],
                                                       extra: ["tap_action": ["type": "deep_link", "path": "/a"], "tap_label": "l_all"]), format: "inline_banner")
        XCTAssertEqual(layout.tapLabelId, "l_all")
        XCTAssertNotNil(layout.tapAction)
        // A label without a tap is not a layout
        XCTAssertThrowsError(try MsgLayoutParser.parse(content([["id": "t", "type": "text", "text": "t_body"]], extra: ["tap_label": "l_all"]),
                                                       format: "inline_banner"))
    }

    func testVersionsOneAndTwoAreReadAndThreeIsNot() throws {
        let children: [[String: Any]] = [["id": "t", "type": "text", "text": "t_body"]]
        XCTAssertNoThrow(try MsgLayoutParser.parse(content(children, version: 1), format: "dialog"))
        XCTAssertNoThrow(try MsgLayoutParser.parse(content(children, version: 2), format: "dialog"))
        for version in [0, 3, 4] {
            XCTAssertThrowsError(try MsgLayoutParser.parse(content(children, version: version), format: "dialog")) {
                XCTAssertEqual($0 as? MsgSkipReason, .schemaVersionUnsupported, "\(version)")
            }
        }
    }

    func testATapWhoseActionIsntAllowedCostsOnlyItsOwnBlockItsTap() throws {
        let layout = try MsgLayoutParser.parse(content([
            icon("a", help),
            icon("b", ["action": ["type": "deep_link", "path": "/offers"], "label": "l_offer"]),
            icon("c", ["action": ["type": "web", "url": "https://evil.example/x"], "label": "l_help"]),
            ["id": "go", "type": "button", "text": "t_go", "action": ["type": "close"]],
        ]), format: "inline_card")
        var policy = MsgActionPolicy(appSchemes: ["app"])
        policy.customKeys = []                       // the app registered no custom action
        policy.allowedWebDomains = ["good.example"]
        XCTAssertEqual(layout.untappable(policy: policy, values: [:]), ["a", "c"])
        policy.customKeys = ["open_help"]
        XCTAssertEqual(layout.untappable(policy: policy, values: [:]), ["c"])
        var env = MsgLayoutEnvironment(width: 360)
        env.texts = ["t_go": "Go"]
        env.untappable = ["c"]
        let surface = try XCTUnwrap(engine.layout(layout, env: env, deadline: .none).first)
        XCTAssertEqual(surface.boxes.map { $0.id }, ["root", "a", "b", "c", "go"], "every block is drawn")
        XCTAssertEqual(surface.hits.map { $0.box.id }, ["a", "b", "go"])
        XCTAssertEqual(surface.tapDropped, [])
        // The areas of the two icons, 24 units across, are 44 points each and share nothing
        let a = try XCTUnwrap(surface.hits.first), b = surface.hits[1]
        XCTAssertEqual(a.w, 44, accuracy: 0.01)
        XCTAssertEqual(a.h + b.h, 24 + 12 + 24 + 20, accuracy: 0.01, "the space between the two boxes is split down the middle")
        XCTAssertEqual(a.y + a.h, b.y, accuracy: 0.01)
        XCTAssertTrue(surface.hit(a.x + 1, a.y + 1) === a.box)
        XCTAssertNil(surface.hit(300, 5))
    }
}
