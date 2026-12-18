import XCTest
@testable import ClikgateEngageBlocks
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The add-on is installed from any thread (React Native's JavaScript thread, say) while the work queue and the main
/// thread read it. Run under the thread sanitizer, this shows the race the lock closes. (Simulator only: it installs
/// through the drawing code.)
final class BlockHostTests: XCTestCase {
    override func tearDown() {
        MsgBlockHost.installed = nil
        super.tearDown()
    }

    func testTheAddOnIsInstalledFromAnyThreadWhileOthersReadIt() {
        let addOn = Partly("question,reveal")
        let torn = Locked(0)
        MsgBlockHost.installed = nil
        DispatchQueue.concurrentPerform(iterations: 20_000) { i in
            if i % 10 == 0 {
                MsgBlockHost.installed = i % 20 == 0 ? addOn : nil
            } else if let names = MsgBlockHost.installed?.names, names != "question,reveal" {
                torn.value += 1
            }
        }
        XCTAssertEqual(torn.value, 0)
        MsgBlockHost.installed = nil
        let refused = Locked(0)
        DispatchQueue.concurrentPerform(iterations: 64) { _ in
            if !MsgBlockHost.install(AddOn.shared, builtFor: MsgAddOn.version) { refused.value += 1 }
            _ = MsgBlockHost.installed?.names
        }
        XCTAssertEqual(refused.value, 0)
        XCTAssertTrue(MsgBlockHost.installed === AddOn.shared)
    }
}
