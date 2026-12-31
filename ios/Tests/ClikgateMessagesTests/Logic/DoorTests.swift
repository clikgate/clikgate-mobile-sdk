import XCTest
@testable @_spi(ClikgateGuidance) @_spi(ClikgateBlocks) import ClikgateMessages

/// The entry an add-on has beside the manifest's reader: its own entries are read after the manifest's, and a
/// checked document is read as the add-on turns it. An app without the add-on is unchanged.
final class DoorTests: XCTestCase {
    override func tearDown() {
        MsgBlockHost.lock.lock()
        MsgDoor.listed = []
        MsgDoor.turn = nil
        MsgBlockHost.lock.unlock()
        super.tearDown()
    }

    func testWithoutAnAddOnNothingIsAddedOrChanged() {
        XCTAssertEqual(MsgDoor.entries().count, 0)
        let signed: [String: Any] = ["message_id": "iam_1", "message": ["format": "dialog"]]
        XCTAssertEqual(MsgDoor.turned(signed) as NSDictionary, signed as NSDictionary)
    }

    func testAnAddOnsEntriesAreListedAndItsDocumentsTurned() {
        MsgBlockHost.lock.lock()
        MsgDoor.listed = [["id": "iam_2"]]
        MsgDoor.turn = { signed in
            guard signed["message_id"] as? String == "iam_2" else { return nil }
            var out = signed
            out["message"] = ["format": "inline_card", "place_key": "cg_g_iam_2"]
            return out
        }
        MsgBlockHost.lock.unlock()
        XCTAssertEqual((MsgDoor.entries().first as? [String: Any])?["id"] as? String, "iam_2")
        let turned = MsgDoor.turned(["message_id": "iam_2", "message": ["format": "tooltip"]])
        XCTAssertEqual((turned["message"] as? [String: Any])?["place_key"] as? String, "cg_g_iam_2")
        let other: [String: Any] = ["message_id": "iam_3", "message": ["format": "dialog"]]
        XCTAssertEqual(MsgDoor.turned(other) as NSDictionary, other as NSDictionary, "any other document stays as it is")
    }
}
