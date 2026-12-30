import XCTest
@testable import ClikgateMessages
@testable @_spi(ClikgateRichPush) import ClikgateRichPushService

/// The service extension checks a design with the same keys, the same signing input and the same shapes as in-app
/// messages: the shared vectors decide.
final class RichSigningTests: XCTestCase {
    func testPublicKeysOfTheVectorsAreReadWithTheirIds() {
        XCTAssertFalse(Vectors.keys.isEmpty)
        for key in Vectors.keys {
            let read = RichKey((key["public"] as? String) ?? "")
            XCTAssertEqual(read?.id, key["key_id"] as? String, (key["name"] as? String) ?? "")
            XCTAssertEqual(read?.role, ["live", "backup", "test"].firstIndex(of: (key["role"] as? String) ?? ""))
        }
    }

    func testTextsThatAreNotPublicKeysAreRefused() {
        let invalid = (Vectors.json("keys")["invalid_public"] as? [[String: Any]]) ?? []
        XCTAssertFalse(invalid.isEmpty)
        for one in invalid {
            let text = ((one["text_parts"] as? [String]) ?? []).joined()
            XCTAssertNil(RichKey(text), (one["name"] as? String) ?? "")
        }
    }

    func testSignaturesOfTheVectorsVerifyOrNotAsTheySay() {
        let cases = (Vectors.json("signatures")["verify"] as? [[String: Any]]) ?? []
        XCTAssertGreaterThan(cases.count, 10)
        for one in cases {
            let keys = RichSigning.keys([(one["public_key"] as? String) ?? ""])
            let entry: [String: Any] = ["signed": one["document"] ?? "", "signatures": [one["signature"] ?? [:]]]
            let found = RichSigning.verified(entry, keys: keys, purpose: (one["purpose"] as? String) ?? "")
            XCTAssertEqual(found != nil, one["valid"] as? Bool, (one["name"] as? String) ?? "")
        }
    }

    func testAtMostEightKeysEachOnce() {
        let live = Vectors.publicKey("ed25519 live key 1")
        XCTAssertEqual(RichSigning.keys([live, live, "nonsense", " " + live + "\n"]).count, 1)
        XCTAssertEqual(RichSigning.keys(Vectors.keys.compactMap { $0["public"] as? String }).count, 8)
    }

    func testAmountTablesAreTheOnesInAppMessagesDecideWith() {
        XCTAssertEqual(RichValues.amount, MsgValueTables.amount)
        XCTAssertEqual(RichValues.money, MsgValueTables.money)
    }

    func testAmountsOfTheVectorsAreAcceptedOrNotAsTheySay() {
        let cases = ((Vectors.json("verification")["placeholder_values"] as? [[String: Any]]) ?? []).filter { $0["name"] as? String == "reward_amount" }
        XCTAssertGreaterThan(cases.count, 30)
        for one in cases {
            let value = (one["value"] as? String) ?? ""
            XCTAssertEqual(RichValues.isAmount(value), one["accepted"] as? Bool, value)
        }
    }
}
