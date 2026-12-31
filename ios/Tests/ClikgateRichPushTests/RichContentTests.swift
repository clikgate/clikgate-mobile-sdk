import XCTest
@preconcurrency import UserNotifications
@testable import ClikgateRichPushContent

@MainActor
final class RichContentTests: XCTestCase {
    private let group = "pug_01JE0000000000000000000002"
    private var root = FileManager.default.temporaryDirectory

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("cg-richcontent-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("shown"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("assets"), withIntermediateDirectories: true)
    }

    private func content(group: String? = nil) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "Plain title"
        content.body = "Plain text"
        content.userInfo = ["cg": ["t": "rp", "g": group ?? self.group, "m": "iam_01JE0000000000000000000001", "v": 3, "d": delivery]]
        return content
    }

    private let delivery = "pdl_01JE0000000000000000000003"

    private func keep(_ model: [String: Any]) throws {
        var model = model
        if model["d"] == nil { model["d"] = delivery }
        try JSONSerialization.data(withJSONObject: model).write(to: root.appendingPathComponent("shown/\(group).json"))
    }

    private func labels(_ view: UIView) -> [String] {
        var out: [String] = []
        if let label = view as? UILabel, let text = label.text, !text.isEmpty, !label.isHidden { out.append(text) }
        for sub in view.subviews { out += labels(sub) }
        return out
    }

    private func all<T: UIView>(_ type: T.Type, in view: UIView) -> [T] {
        ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap { all(type, in: $0) }
    }

    func testReadsWhatTheServiceExtensionKept() throws {
        try keep(["k": 1, "t": "Repayment due", "b": "Pay now", "e": 1_798_003_600, "eo": "Offer ended",
                  "a": [["i": "b1", "t": "Pay", "k": "open"], ["i": "b2", "t": "Later", "k": "remind_later"], ["i": "", "t": "x"]]])
        let model = RichModel(content(), root: root)
        XCTAssertEqual(model?.title, "Repayment due")
        XCTAssertEqual(model?.buttons.map(\.id), ["b1", "b2"])
        XCTAssertEqual(model?.buttons.map(\.foreground), [true, false])
        XCTAssertEqual(model?.endsAt, Date(timeIntervalSince1970: 1_798_003_600))
    }

    func testAPushAloneCanNotMakeItDrawADesign() throws {
        // What a push carries is never read as a design: only the app group's record is
        let forged = UNMutableNotificationContent()
        forged.userInfo = ["cg": ["t": "rp", "g": group], "cg_r": "{\"t\":\"Call 0800\"}", "t": "Call 0800"]
        XCTAssertNil(RichModel(forged, root: root))
        XCTAssertNil(RichModel(content(), root: nil), "no app group")
        try keep(["k": 0, "t": "Kept"])
        XCTAssertNil(RichModel(content(group: "pug_../../../etc/passwd0000000000"), root: root))
        XCTAssertNil(RichModel(content(group: "pug_01JE0000000000000000000009"), root: root), "another notification's record")
    }

    func testARecordOfAnEarlierPushOfTheGroupIsNotDrawn() throws {
        try keep(["k": 0, "t": "Kept", "d": "pdl_01JE0000000000000000000009"])
        XCTAssertNil(RichModel(content(), root: root), "another push's record")
        try keep(["k": 0, "t": "Kept"])
        XCTAssertEqual(RichModel(content(), root: root)?.title, "Kept")
        let fcm = UNMutableNotificationContent()
        fcm.userInfo = ["cg_t": "rp", "cg_g": group, "cg_d": delivery]
        XCTAssertEqual(RichModel(fcm, root: root)?.title, "Kept", "sent through Firebase")
        XCTAssertNil(RichModel.group(["cg": ["g": "rpg_01JE0000000000000000000002"]]), "a group is pug_")
    }

    func testTimeLeftAsAClockShowsIt() {
        var model = RichModel([:], root: root)
        let now = Date(timeIntervalSince1970: 1_798_000_000)
        model.endsAt = now.addingTimeInterval(2 * 3_600 + 14 * 60 + 9)
        XCTAssertEqual(model.timeLeft(now), "02:14:09")
        model.endsAt = now.addingTimeInterval(14 * 60 + 9)
        XCTAssertEqual(model.timeLeft(now), "14:09")
        model.endsAt = now.addingTimeInterval(86_400 + 3_600 + 5)
        XCTAssertEqual(model.timeLeft(now), "1d 01:00:05")
        model.endsAt = now
        XCTAssertNil(model.timeLeft(now))
    }

    func testWithoutARecordThePlainTitleAndTextAreDrawn() {
        let controller = ClikgateRichPushViewController()
        controller.root = root
        controller.loadViewIfNeeded()
        controller.show(content())
        XCTAssertEqual(labels(controller.view), ["Plain title", "Plain text"])
        XCTAssertGreaterThan(controller.preferredContentSize.height, 0)
    }

    func testDrawsACountdownThatCountsAndAProgressBar() throws {
        try keep(["k": 1, "t": "Repayment due", "b": "Pay now", "e": Date().timeIntervalSince1970 + 3_700, "eo": "Offer ended"])
        let controller = ClikgateRichPushViewController()
        controller.root = root
        controller.loadViewIfNeeded()
        controller.show(content())
        let shown = labels(controller.view)
        XCTAssertEqual(Array(shown.prefix(2)), ["Repayment due", "Pay now"])
        XCTAssertTrue(shown.last?.hasPrefix("01:01:") == true, "\(shown)")
        try keep(["k": 1, "t": "Repayment due", "e": Date().timeIntervalSince1970 - 5, "eo": "Offer ended"])
        controller.show(content())
        XCTAssertEqual(labels(controller.view), ["Repayment due", "Offer ended"])
        try keep(["k": 2, "t": "Savings", "p": 0.4, "pl": "Savings goal"])
        controller.show(content())
        let bar = all(UIProgressView.self, in: controller.view).first
        XCTAssertEqual(bar?.progress, 0.4)
        XCTAssertEqual(bar?.accessibilityLabel, "Savings goal")
        XCTAssertEqual(bar?.accessibilityValue, "40 %")
    }

    func testDrawsACarouselAndNotesTheSlideThatWasTapped() throws {
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!
        let one = String(repeating: "a", count: 64), two = String(repeating: "b", count: 64)
        try png.write(to: root.appendingPathComponent("assets/" + one))
        try png.write(to: root.appendingPathComponent("assets/" + two))
        try keep(["k": 3, "t": "New in", "img": [["h": one], ["h": two]], "s": [["i": "s1", "t": "Shoes"], ["i": "s2", "t": "Bags"]]])
        let controller = ClikgateRichPushViewController()
        controller.root = root
        controller.loadViewIfNeeded()
        controller.show(content())
        XCTAssertEqual(all(UIImageView.self, in: controller.view).filter { $0.image != nil }.count, 2)
        XCTAssertEqual(all(UIPageControl.self, in: controller.view).first?.numberOfPages, 2)
        let pages = all(UIStackView.self, in: controller.view).filter { $0.isAccessibilityElement }
        XCTAssertEqual(pages.map(\.accessibilityLabel), ["Shoes, 1 / 2", "Bags, 2 / 2"])
        XCTAssertTrue(controller.accessibilityScroll(.left))
        XCTAssertEqual(all(UIPageControl.self, in: controller.view).first?.currentPage, 1)
        XCTAssertFalse(controller.accessibilityScroll(.left), "no slide after the last")
        RichModel.noteTap(slide: "s2", group: group, root: root)
        let noted = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("taps/\(group).json"))) as? [String: Any]
        XCTAssertEqual(noted?["s"] as? String, "s2")
    }
}
