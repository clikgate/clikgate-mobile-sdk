import XCTest
import ClikgateNotificationService

final class ClikgateNotificationServiceTests: XCTestCase {
    private func fixture(_ name: String) -> [String: Any] {
        // ios/Tests/ClikgateNotificationServiceTests/<file> -> repo root
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("shared/fixtures/\(name).json")
        return (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any] ?? [:]
    }

    func testImageOfAClikgatePushSentThroughApns() {
        XCTAssertEqual(ClikgateNotificationService.imageURL(fixture("push_apns_flow"))?.absoluteString,
                       "https://cdn.example.com/basket.png")
    }

    func testImageOfAClikgatePushSentThroughFirebase() {
        var info = fixture("push_fcm_flow")
        info["fcm_options"] = ["image": "https://cdn.example.com/basket.png"]
        XCTAssertEqual(ClikgateNotificationService.imageURL(info)?.absoluteString, "https://cdn.example.com/basket.png")
    }

    func testNoImageForOtherPushes() {
        XCTAssertNil(ClikgateNotificationService.imageURL(fixture("push_fcm_flow")), "no image in the push")
        XCTAssertNil(ClikgateNotificationService.imageURL(fixture("push_apns_uninstall_check")))
        XCTAssertNil(ClikgateNotificationService.imageURL(fixture("push_app_message")))
        XCTAssertNil(ClikgateNotificationService.imageURL(["fcm_options": ["image": "https://cdn.example.com/a.png"]]),
                     "another sender's Firebase push is left to its own helper")
        XCTAssertNil(ClikgateNotificationService.imageURL(["cg": ["t": "uc", "i": "https://cdn.example.com/a.png"]]))
    }

    func testOnlyHttpsImages() {
        for bad in ["http://cdn.example.com/a.png", "file:///etc/passwd", "data:image/png;base64,AA", "https://", "not a url"] {
            XCTAssertNil(ClikgateNotificationService.imageURL(["cg": ["t": "fp", "d": "pdl_x", "i": bad]]), bad)
        }
    }

    func testPushWithoutImageIsShownAsItCame() {
        let content = UNMutableNotificationContent()
        content.title = "Your basket"
        content.userInfo = fixture("push_fcm_flow")
        let request = UNNotificationRequest(identifier: "1", content: content, trigger: nil)
        var shown: UNNotificationContent?
        ClikgateNotificationService.attachImage(to: request) { shown = $0 }
        XCTAssertEqual(shown?.title, "Your basket")
        XCTAssertEqual(shown?.attachments.count, 0)
    }
}
