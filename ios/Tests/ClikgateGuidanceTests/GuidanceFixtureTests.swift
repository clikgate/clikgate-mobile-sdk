import XCTest
@testable import ClikgateGuidance
@testable @_spi(ClikgateGuidance) import ClikgateMessages

/// The add-on's own reader on the guidance messages the Clikgate API made and signed (`shared/guidance-fixtures`):
/// what it points at, its steps, its controls and how it goes away, and that Clikgate Engage reads the document
/// the add-on hands it for each.
@MainActor
final class GuidanceFixtureTests: XCTestCase {
    private var index: [String: Any] = [:]
    /// The list's entries by message id, as the API listed them.
    private var listed: [String: [String: Any]] = [:]

    override func setUp() async throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("shared/guidance-fixtures/index.json")
        index = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let text = try XCTUnwrap((index["manifest"] as? [String: Any])?["body_text"] as? String)
        let list = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        for raw in (list["messages"] as? [Any]) ?? [] {
            if let entry = raw as? [String: Any], let id = entry["id"] as? String { listed[id] = entry }
        }
    }

    override func tearDown() async throws {
        MsgDoor.set([]) { _ in nil }
    }

    /// What the fixtures' index says of the message `kind`, its listed entry, and the document its key signed.
    private func fixture(_ kind: String) throws -> (about: [String: Any], entry: [String: Any], signed: [String: Any]) {
        let about = try XCTUnwrap((index["messages"] as? [String: Any])?[kind] as? [String: Any], kind)
        let entry = try XCTUnwrap(listed[(about["id"] as? String) ?? ""], kind)
        let signed = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(((entry["signed"] as? String) ?? "").utf8)) as? [String: Any], kind)
        return (about, entry, signed)
    }

    private func content(_ kind: String) throws -> GuidanceContent {
        let one = try fixture(kind)
        let content = try XCTUnwrap(GuidanceContent((one.signed["message"] as? [String: Any]) ?? [:]), kind)
        XCTAssertEqual(GuidanceContent.formats[content.format], one.about["format"] as? String, kind)
        XCTAssertEqual(content.screen, one.about["screen"] as? String, kind)
        XCTAssertEqual(content.steps.map(\.anchor), one.about["anchors"] as? [String], kind)
        XCTAssertEqual(content.defaultLanguage, "en", kind)
        XCTAssertFalse(content.swipe, kind)
        return content
    }

    func testTheListHoldsTheFourMessages() throws {
        XCTAssertEqual(listed.count, 4)
        for kind in ["tooltip", "tooltip_auto", "spotlight", "coach_marks"] { _ = try fixture(kind) }
    }

    func testATooltipIsReadAsTheApiSignedIt() throws {
        let tooltip = try content("tooltip")
        XCTAssertEqual(tooltip.steps.map(\.placement), [2], "below")
        XCTAssertEqual(tooltip.steps.first?.root["id"] as? String, "root")
        XCTAssertTrue(tooltip.closeButton)
        XCTAssertTrue(tooltip.tapOutside)
        XCTAssertNil(tooltip.autoDismiss)
        XCTAssertNil(tooltip.next, "no tour controls")
        // One that leaves by itself, without a close button
        let auto = try content("tooltip_auto")
        XCTAssertEqual(auto.steps.map(\.placement), [0], "auto")
        XCTAssertFalse(auto.closeButton)
        XCTAssertTrue(auto.tapOutside)
        XCTAssertEqual(auto.autoDismiss, 5)
    }

    func testASpotlightIsReadAsTheApiSignedIt() throws {
        let spotlight = try content("spotlight")
        XCTAssertEqual(spotlight.steps.map(\.placement), [1], "above")
        XCTAssertTrue(spotlight.closeButton)
        XCTAssertFalse(spotlight.tapOutside)
        XCTAssertNil(spotlight.autoDismiss)
    }

    func testCoachMarksAreReadAsTheApiSignedThem() throws {
        let tour = try content("coach_marks")
        XCTAssertEqual(tour.steps.map(\.id), ["s1", "s2", "s3"])
        XCTAssertEqual(tour.steps.map(\.placement), [2, 0, 1], "below, auto, above")
        XCTAssertEqual(tour.steps.map { $0.root["id"] as? String }, ["s1root", "s2root", "s3root"])
        XCTAssertEqual([tour.next, tour.back, tour.skip, tour.done], ["t_next", "t_back", "t_skip", "t_done"] as [String?])
        XCTAssertTrue(tour.counter)
        XCTAssertTrue(tour.closeButton)
        XCTAssertFalse(tour.tapOutside)
        // The controls' words, in the message's languages
        XCTAssertEqual(tour.word(tour.back, ["en"]), "Back")
        for id in [tour.next, tour.back, tour.skip, tour.done] {
            let english = try XCTUnwrap(tour.word(id, ["en-GB"])), french = try XCTUnwrap(tour.word(id, ["fr-FR"]))
            XCTAssertFalse(english.isEmpty)
            XCTAssertNotEqual(english, french, id ?? "")
            XCTAssertEqual(tour.word(id, ["sw"]), english, "its default language for one it doesn't have")
        }
    }

    func testEngageReadsWhatTheAddOnHandsItForEachMessage() throws {
        let docs = GuidanceDocs()
        MsgDoor.set([]) { docs.turn($0) }
        for kind in ["tooltip", "tooltip_auto", "spotlight", "coach_marks"] {
            let one = try fixture(kind), id = try XCTUnwrap(one.about["id"] as? String)
            // The add-on's own turn of the signed document: a message for a place of its own, the blocks untouched
            let turned = try XCTUnwrap(docs.turn(one.signed), kind)
            let message = try XCTUnwrap(turned["message"] as? [String: Any], kind)
            XCTAssertEqual(message["format"] as? String, "inline_card", kind)
            XCTAssertEqual(message["place_key"] as? String, "cg_g_" + id.lowercased(), kind)
            XCTAssertEqual(turned["message_id"] as? String, id, kind)
            XCTAssertNotNil(docs.content(id), kind)
            // Engage's own reader (the one a manifest's entries go through) takes it
            let entry = try MsgManifest.entry(one.signed, one.entry)
            XCTAssertEqual(entry.id, id, kind)
            XCTAssertEqual(entry.version, one.about["version"] as? Int, kind)
            XCTAssertEqual(entry.placeKey, "cg_g_" + id.lowercased(), kind)
            XCTAssertTrue(entry.format.isInline, kind)
        }
        // Each step of the tour, too
        let tour = try fixture("coach_marks"), id = try XCTUnwrap(tour.about["id"] as? String)
        for (step, root) in ["s1root", "s2root", "s3root"].enumerated() {
            docs.setStep(id, step)
            let message = docs.turn(tour.signed)?["message"] as? [String: Any]
            XCTAssertEqual(((message?["content"] as? [String: Any])?["root"] as? [String: Any])?["id"] as? String, root)
            XCTAssertEqual(try MsgManifest.entry(tour.signed, tour.entry).id, id, root)
        }
    }
}
