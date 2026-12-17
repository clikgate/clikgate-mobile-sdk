import XCTest
@testable import ClikgateEngageBlocks
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The real-font report with the Question and Reveal blocks drawn: every case of the suite, each block in the state
/// its case names.
final class BlocksRealFontReportTests: RealFontReportTests {
    override var blocks: Bool { true }

    override func setUp() async throws {
        try await super.setUp()
        MsgBlockHost.installed = AddOn.shared
    }

    override func tearDown() async throws {
        MsgBlockHost.installed = nil
        try await super.tearDown()
    }

    override func inState(_ layout: MsgLayout, _ state: String) { AddOn.shared.live(layout).state = state }

    /// A code's copy control also reports the width of its other word.
    override func more(_ box: MsgBox, _ item: inout [String: Any]) {
        if let piece = box.block.extra as? Piece, piece.type == "copy" { item["copied_width"] = piece.wide }
    }

    /// The texts of the block in each state it isn't showing: what isn't on screen now, and the block's own parts.
    override func otherStates(_ surface: MsgSurfaceLayout) -> [String: Any]? {
        guard let block = surface.boxes.first(where: { box in
            (box.block.extra as? Piece).map { $0.of == nil && $0.type != Piece.code } ?? false
        }) else { return nil }
        let frame = AddOn.shared.frame(surface)
        let shown = surface.boxes.map(\.id)
        let parts = block.id + "$"
        var out: [String: Any] = [:]
        for (name, other) in zip(frame.names, frame.states) where other !== surface {
            var list: [[String: Any]] = []
            for box in other.boxes where box.text != nil && (!shown.contains(box.id) || box.id.hasPrefix(parts)) {
                list.append(facts(box))
            }
            out[name] = list
        }
        return out
    }
}
