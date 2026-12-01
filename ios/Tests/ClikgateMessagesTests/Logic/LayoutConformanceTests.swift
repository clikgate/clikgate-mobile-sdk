import XCTest
@testable import ClikgateMessages

/// The engine against the reference renderer every platform is checked with: the same layouts, the same text measure (half an
/// em per character), every box compared. `Fixtures/layout_conformance.json` holds the reference's answers for
/// its own conformance fixtures and a few harder layouts, at normal and large text, left-to-right and
/// right-to-left, light and dark.
final class LayoutConformanceTests: XCTestCase {
    private let engine = MsgLayoutEngine(measurer: HalfEmMeasurer(), styles: ReferenceStyles())

    func testEveryBoxMatchesTheReferenceRenderer() throws {
        let cases = try XCTUnwrap(TestFiles.json("layout_conformance.json") as? [[String: Any]])
        XCTAssertGreaterThanOrEqual(cases.count, 14)
        var compared = 0
        for item in cases {
            let name = item["name"] as? String ?? "?"
            let layout = try MsgLayoutParser.parse(item["layout"], format: item["format"] as? String ?? "")
            var env = MsgLayoutEnvironment(width: 360)
            env.texts = item["texts"] as? [String: String] ?? [:]
            env.now = try XCTUnwrap(MsgJSON.date(item["clock"] as? String ?? ""))
            env.goalsDone = item["goals_done"] as? [String] ?? []
            for (asset, size) in item["images"] as? [String: [Int]] ?? [:] {
                env.imageSizes[asset] = MsgPixelSize(width: size[0], height: size[1])
            }
            for variant in item["variants"] as? [[String: Any]] ?? [] {
                env.textScale = variant["text_scale"] as? Double ?? 1
                env.isRTL = variant["direction"] as? String == "rtl"
                env.isDark = variant["appearance"] as? String == "dark"
                let label = "\(name) scale \(env.textScale) rtl \(env.isRTL) dark \(env.isDark)"
                let surfaces = try engine.layout(layout, env: env, deadline: .none)
                let frames = variant["frames"] as? [[String: Any]] ?? []
                XCTAssertEqual(surfaces.count, frames.count, label)
                for (surface, frame) in zip(surfaces, frames) {
                    XCTAssertEqual(surface.slideId, frame["slide_id"] as? String, label)
                    XCTAssertEqual(surface.mode.name, frame["mode"] as? String, label)
                    XCTAssertEqual(surface.height, frame["height"] as? Double ?? -1, accuracy: 0.002, "\(label) height")
                    let boxes = frame["boxes"] as? [[Any]] ?? []
                    XCTAssertEqual(surface.boxes.count, boxes.count, "\(label) box count")
                    for (box, want) in zip(surface.boxes, boxes) {
                        compared += 1
                        let where_ = "\(label) box \(box.id)"
                        XCTAssertEqual(box.id, want[0] as? String, where_)
                        XCTAssertEqual(box.kind.name, want[1] as? String, where_)
                        XCTAssertEqual(box.x, number(want[2]), accuracy: 0.002, "\(where_) x")
                        XCTAssertEqual(box.y, number(want[3]), accuracy: 0.002, "\(where_) y")
                        XCTAssertEqual(box.w, number(want[4]), accuracy: 0.002, "\(where_) w")
                        XCTAssertEqual(box.h, number(want[5]), accuracy: 0.002, "\(where_) h")
                        XCTAssertEqual(box.z, want[6] as? Int, "\(where_) z")
                        XCTAssertEqual(box.opacity, number(want[7]), accuracy: 0.0002, "\(where_) opacity")
                        if let lines = want[8] as? [String] {
                            XCTAssertEqual(box.text?.lines ?? [], lines, "\(where_) lines")
                        } else {
                            XCTAssertNil(box.text, "\(where_) has no text")
                        }
                        if let size = want[9] as? Double {
                            XCTAssertEqual(box.fontSize ?? -1, size, accuracy: 0.002, "\(where_) font size")
                        }
                        XCTAssertEqual(["start", "center", "end"][box.textAlign.rawValue], want[10] as? String, "\(where_) text align")
                        XCTAssertEqual(box.shrink, number(want[11]), accuracy: 0.0001, "\(where_) shrink")
                        XCTAssertEqual(box.digits, want[12] as? String, "\(where_) digits")
                        XCTAssertEqual(box.caption?.text.lines, want[13] as? [String], "\(where_) caption")
                        if let total = want[15] as? Int {
                            XCTAssertEqual(box.progressTotal, total, where_)
                            XCTAssertEqual(box.progressDone, want[14] as? Int, where_)
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThanOrEqual(compared, 712)
    }

    private func number(_ any: Any) -> Double { (any as? NSNumber)?.doubleValue ?? .nan }
}
