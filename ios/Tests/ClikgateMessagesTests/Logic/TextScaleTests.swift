import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// Text grows with the phone's text size setting: a Match my app message up to 2.0, a message on the design frame up
/// to the organisation's cap (held to 1.15 to 1.3), slide by slide in a carousel; never below 1.0.
final class TextScaleTests: XCTestCase {
    private let engine = MsgLayoutEngine(measurer: HalfEmMeasurer(), styles: ReferenceStyles())

    private func root(_ suffix: String) -> [String: Any] {
        ["id": "root" + suffix, "type": "container", "children": [["id": "t" + suffix, "type": "text", "text": "t_a"]]]
    }

    private func env(scale: Double, cap: Double) -> MsgLayoutEnvironment {
        var env = MsgLayoutEnvironment(width: 360)
        env.texts = ["t_a": "Hello"]
        env.textScale = scale
        env.textScaleCap = cap
        return env
    }

    /// The font size of the text block of each surface.
    private func sizes(_ layout: MsgLayout, scale: Double, cap: Double) throws -> [Double] {
        try engine.layout(layout, env: env(scale: scale, cap: cap), deadline: .none).map { surface in
            surface.boxes.first { $0.kind == .text }?.fontSize ?? 0
        }
    }

    func testMatchMyAppStopsAt2AndTheDesignFrameAtTheCap() throws {
        for (mode, wanted) in [("match_app", 2.0), ("custom", 1.15)] {
            let layout = try MsgLayoutParser.parse(["schema_version": 1, "design_mode": mode, "root": root("")], format: "inline_card")
            let normal = try XCTUnwrap(sizes(layout, scale: 1, cap: 1.15).first)
            XCTAssertGreaterThan(normal, 0)
            XCTAssertEqual(try XCTUnwrap(sizes(layout, scale: 2.5, cap: 1.15).first), normal * wanted, accuracy: 1e-9, mode)
            // Under the cap, both follow the setting
            XCTAssertEqual(try XCTUnwrap(sizes(layout, scale: 1.1, cap: 1.3).first), normal * 1.1, accuracy: 1e-9, mode)
            // Below 1.0, both stay at 1.0; a cap outside 1.15 to 1.3 is held to it
            XCTAssertEqual(try XCTUnwrap(sizes(layout, scale: 0.8, cap: 1.3).first), normal, accuracy: 1e-9, mode)
            XCTAssertEqual(try XCTUnwrap(sizes(layout, scale: 1.5, cap: 3).first), normal * (mode == "custom" ? 1.3 : 1.5), accuracy: 1e-9, mode)
            XCTAssertEqual(try XCTUnwrap(sizes(layout, scale: 1.5, cap: 1).first), normal * (mode == "custom" ? 1.15 : 1.5), accuracy: 1e-9, mode)
        }
    }

    func testACarouselCapsEachSlideOnTheDesignFrameAndNoOther() throws {
        let content: [String: Any] = ["schema_version": 1, "carousel": [:], "slides": [
            ["id": "s0", "design_mode": "custom", "root": root("0")],
            ["id": "s1", "design_mode": "match_app", "root": root("1")],
        ]]
        let layout = try MsgLayoutParser.parse(content, format: "inline_carousel")
        let normal = try sizes(layout, scale: 1, cap: 1.3)
        let found = try sizes(layout, scale: 2, cap: 1.3)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[0], normal[0] * 1.3, accuracy: 1e-9, "the slide on the design frame")
        XCTAssertEqual(found[1], normal[1] * 2, accuracy: 1e-9, "the Match my app slide")
    }
}
