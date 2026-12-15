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
}
