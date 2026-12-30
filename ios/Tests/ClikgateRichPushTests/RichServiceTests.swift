import XCTest
@preconcurrency import UserNotifications
@testable @_spi(ClikgateRichPush) import ClikgateRichPushService

final class RichServiceTests: XCTestCase {
    private var store = Sample.store()
    private var registered: [UNNotificationCategory] = []
    private var contentExtension = false

    override func setUp() {
        super.setUp()
        NetStub.reset()
        store = Sample.store()
        registered = []
        contentExtension = false
    }

    private var host: RichHost {
        let store = self.store
        return RichHost(store: { store }, loader: NetStub.loader(), now: { Sample.now }, time: { _ in "Today at 18:00" },
                        hasContentExtension: { [unowned self] _ in self.contentExtension },
                        register: { [unowned self] category, _ in self.registered.append(category) })
    }

    private func request(_ userInfo: [AnyHashable: Any], category: String = "cg_rp_countdown") -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "Plain title"
        content.body = "Plain text"
        content.categoryIdentifier = category
        content.userInfo = userInfo
        return UNNotificationRequest(identifier: Sample.group, content: content, trigger: nil)
    }

    private func serve(_ message: [String: Any], _ change: [String: Any] = [:], key: String = "ed25519 live key 1") {
        NetStub.answers["/v1/sdk/rich-push/designs/" + Sample.design] = (200, Sample.answer(Sample.document(message, change), key: key), "application/json")
        NetStub.answers["/v1/sdk/rich-push/assets/" + Sample.pngSha] = (200, Sample.png, "image/png")
    }

    private func prepare(_ values: [String: Any] = ["ends_at": 1_798_003_600], category: String = "cg_rp_countdown") -> UNNotificationContent {
        ClikgateRichPushService.prepare(request(Sample.push(values), category: category), host: host, tasks: RichTasks())
    }

    private func fallbackReason() -> String? {
        Sample.events(store).first { $0["type"] as? String == "rich_push_fallback" }?["reason"] as? String
    }

    func testDrawsASignedCountdownAndKeepsItForTheNextPush() {
        serve(Sample.message())
        let shown = prepare(["ends_at": 1_798_003_600, "reward_amount": "₦25,000"])
        XCTAssertEqual(shown.title, "Repayment due")
        XCTAssertEqual(shown.body, "Pay ₦25,000 before 6pm")
        XCTAssertEqual(shown.subtitle, "Today at 18:00")
        XCTAssertEqual(Sample.events(store).map { $0["type"] as? String }, ["rich_push_shown"])
        XCTAssertNotNil(store.read(store.shown(Sample.group)))
        // The design call says which installation asks and carries no identity
        let asked = NetStub.requests.first
        XCTAssertEqual(asked?.value(forHTTPHeaderField: "Clikgate-SDK-Key"), "cg_sdk_live_abc")
        XCTAssertEqual(asked?.url?.query, "v=3")
        XCTAssertNil(asked?.value(forHTTPHeaderField: "Clikgate-Identity-Token"))
        // The next push of the design needs no network
        NetStub.reset()
        XCTAssertEqual(prepare().title, "Repayment due")
        XCTAssertEqual(NetStub.paths(), [])
    }

    func testACountdownThatIsOverSaysSo() {
        serve(Sample.message())
        let shown = prepare(["ends_at": 1_797_999_000])
        XCTAssertEqual(shown.body, "Offer ended")
        XCTAssertEqual(shown.subtitle, "")
    }

    func testEveryFailureShowsThePlainPushAndSaysWhy() {
        // No design to fetch
        XCTAssertEqual(prepare().title, "Plain title")
        XCTAssertEqual(fallbackReason(), "design_unavailable")
        // A design the organisation didn't sign
        store = Sample.store()
        serve(Sample.message(), key: "ed25519 live key 2")
        let shown = prepare()
        XCTAssertEqual(shown.title, "Plain title")
        XCTAssertEqual(shown.body, "Plain text")
        XCTAssertEqual(shown.attachments.count, 0)
        XCTAssertEqual(fallbackReason(), "signature_invalid")
        XCTAssertNil(store.read(store.shown(Sample.group)), "nothing is kept of it")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.design(Sample.design, 3, nil).path))
        // For another app, past its end, a value out of its range
        for (change, values, reason) in [(["apps": [["id": "app_1", "platform": "ios", "identifier": "com.other"]]], ["ends_at": 1_798_003_600], "wrong_app"),
                                         (["not_after": 1_797_000_000], ["ends_at": 1_798_003_600], "expired"),
                                         ([:], ["ends_at": 5], "value_invalid")] as [([String: Any], [String: Any], String)] {
            store = Sample.store()
            serve(Sample.message(), change)
            XCTAssertEqual(prepare(values).title, "Plain title", reason)
            XCTAssertEqual(fallbackReason(), reason)
        }
    }

    func testAPushPastItsOwnEndIsShownPlain() {
        serve(Sample.message())
        let shown = ClikgateRichPushService.prepare(request(Sample.push(["ends_at": 1_798_003_600], extra: ["e": 1_797_999_999])), host: host, tasks: RichTasks())
        XCTAssertEqual(shown.title, "Plain title")
        XCTAssertEqual(fallbackReason(), "expired")
    }

    func testAPictureThatIsNotTheSignedOneIsNotShown() {
        serve(Sample.message(template: "big_image"))
        NetStub.answers["/v1/sdk/rich-push/assets/" + Sample.pngSha] = (200, Sample.png + Data([0]), "image/png")
        XCTAssertEqual(prepare([:], category: "cg_rp_big_image").title, "Plain title")
        XCTAssertEqual(fallbackReason(), "asset_failed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.asset(Sample.pngSha).path))
    }

    func testBigImageIsAttachedOnceItsBytesMatch() {
        serve(Sample.message(template: "big_image"))
        let shown = prepare([:], category: "cg_rp_big_image")
        XCTAssertEqual(shown.title, "Repayment due")
        XCTAssertEqual(shown.attachments.map(\.identifier), ["clikgate-image"])
        XCTAssertEqual(try? Data(contentsOf: store.asset(Sample.pngSha)), Sample.png)
    }

    func testProgressDrawsItsBar() {
        serve(Sample.message(template: "progress"))
        let shown = prepare(["progress": 40], category: "cg_rp_progress")
        XCTAssertEqual(shown.subtitle, "Savings goal")
        XCTAssertEqual(shown.attachments.map(\.identifier), ["clikgate-bar"])
        XCTAssertNotNil(ClikgateRichPushService.bar(0))
        XCTAssertNotNil(ClikgateRichPushService.bar(1))
    }

    private let buttons: [[String: Any]] = [["id": "b1", "text": "t_b1", "kind": "open", "action": ["type": "deep_link", "path": "/repay"]],
                                            ["id": "b3", "text": "t_b3", "kind": "answer", "answer": "yes"]]

    func testButtonsGetACategoryOfTheirOwnWithoutAContentExtension() {
        serve(Sample.message(content: ["buttons": buttons]))
        let shown = prepare()
        XCTAssertTrue(shown.categoryIdentifier.hasPrefix("cg_rp_b_"))
        XCTAssertEqual(registered.first?.identifier, shown.categoryIdentifier)
        XCTAssertEqual(registered.first?.actions.map(\.identifier), ["cg.b1", "cg.b3"])
        XCTAssertEqual(registered.first?.actions.map(\.title), ["Pay now", "Yes, I received it"])
        XCTAssertEqual(registered.first?.actions.map { $0.options.contains(.foreground) }, [true, false])
        XCTAssertEqual(registered.first?.options.contains(.customDismissAction), true)
        XCTAssertEqual(store.read(store.shown(Sample.group))?["cat"] as? String, shown.categoryIdentifier)
    }

    func testWithAContentExtensionThePushKeepsItsCategory() {
        contentExtension = true
        serve(Sample.message(content: ["buttons": buttons]))
        XCTAssertEqual(prepare().categoryIdentifier, "cg_rp_countdown")
        XCTAssertTrue(registered.isEmpty)
    }

    func testFindsTheAppsContentExtensionByItsCategory() throws {
        let plugins = FileManager.default.temporaryDirectory.appendingPathComponent("cg-plugins-" + UUID().uuidString)
        let appex = plugins.appendingPathComponent("Content.appex")
        try FileManager.default.createDirectory(at: appex, withIntermediateDirectories: true)
        let info: [String: Any] = ["NSExtension": ["NSExtensionPointIdentifier": "com.apple.usernotifications.content-extension",
                                                   "NSExtensionAttributes": ["UNNotificationExtensionCategory": ["cg_rp_countdown", "cg_rp_carousel"]]]]
        XCTAssertTrue((info as NSDictionary).write(to: appex.appendingPathComponent("Info.plist"), atomically: true))
        XCTAssertTrue(RichHost.contentExtension(for: "cg_rp_carousel", plugins: plugins))
        XCTAssertFalse(RichHost.contentExtension(for: "cg_rp_progress", plugins: plugins))
        XCTAssertFalse(RichHost.contentExtension(for: "", plugins: plugins))
    }

    func testTheDoneCleanUpDrawsTheSignedDoneWords() {
        serve(Sample.message(content: ["buttons": buttons]))
        _ = prepare()
        let done = ClikgateRichPushService.prepare(request(Sample.push([:], type: "rpc", extra: ["c": "done"])), host: host, tasks: RichTasks())
        XCTAssertEqual(done.title, "Paid")
        XCTAssertEqual(done.body, "Thank you")
        XCTAssertEqual(done.categoryIdentifier, "", "no buttons any more")
        XCTAssertNil(store.read(store.shown(Sample.group)))
        let cleaned = Sample.events(store).first { $0["type"] as? String == "rich_push_cleaned" }
        XCTAssertEqual(cleaned?["reason"] as? String, "done")
    }

    func testWithoutTheAppsConfigurationNothingIsTouched() {
        store = Sample.store(config: nil)
        serve(Sample.message())
        XCTAssertEqual(prepare().title, "Plain title")
        XCTAssertEqual(NetStub.paths(), [], "nothing is asked for")
        XCTAssertEqual(Sample.events(store).count, 0)
    }

    func testOtherPushesAreShownAsTheyCame() {
        let other = ClikgateRichPushService.prepare(request(["aps": ["alert": "hi"]]), host: host, tasks: RichTasks())
        XCTAssertEqual(other.title, "Plain title")
        XCTAssertEqual(NetStub.paths(), [])
    }

    func testAFlowPushStillGetsItsImage() {
        NetStub.answers["/basket.png"] = (200, Sample.png, "image/png")
        let shown = ClikgateRichPushService.prepare(request(["cg": ["t": "fp", "d": "pdl_x", "i": "https://cdn.example.com/basket.png"]]), host: host, tasks: RichTasks())
        XCTAssertEqual(shown.attachments.count, 1)
        XCTAssertNil(ClikgateRichPushService.imageURL(["cg": ["t": "fp", "i": "http://cdn.example.com/a.png"]]))
    }

    func testWhenTheSystemsTimeRunsOutThePlainPushIsShownOnce() {
        let service = ClikgateRichPushService()
        let slow = RichHost(store: { [store] in store }, loader: NetStub.loader(), now: { Sample.now }, time: { _ in "" },
                            hasContentExtension: { _ in false }, register: { _, _ in })
        service.host = slow
        var shown: [UNNotificationContent] = []
        let lock = NSLock()
        let delivered = expectation(description: "shown")
        service.didReceive(request(Sample.push())) { content in
            lock.lock(); shown.append(content); lock.unlock()
            delivered.fulfill()
        }
        service.serviceExtensionTimeWillExpire()
        wait(for: [delivered], timeout: 10)
        // (The work that was under way ends without showing anything a second time)
        Thread.sleep(forTimeInterval: 0.5)
        lock.lock(); defer { lock.unlock() }
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(shown.first?.title, "Plain title")
    }

    func testEventsCarryIdsAndFixedWordsOnly() {
        serve(Sample.message())
        _ = prepare(["ends_at": 1_798_003_600, "reward_amount": "₦25,000"])
        let allowed: Set<String> = ["event_id", "type", "delivery_id", "design_id", "version", "variant", "at", "button_id", "slide_id", "answer", "reason"]
        for event in Sample.events(store) {
            XCTAssertTrue(Set(event.keys).isSubset(of: allowed), "\(event.keys)")
            XCTAssertFalse("\(event)".contains("25,000"))
        }
        XCTAssertEqual(Sample.events(store).first?["delivery_id"] as? String, Sample.delivery)
        XCTAssertEqual(Sample.events(store).first?["at"] as? String, "2026-12-23T04:26:40Z")
    }

    func testWaitingEventsAreSentOnceAndOldOnesLetGo() {
        serve(Sample.message())
        _ = prepare()
        NetStub.answers["/v1/sdk/rich-push/events"] = (500, Data(), "application/json")
        RichEvents.send(store, NetStub.loader(), now: Sample.now)
        XCTAssertEqual(Sample.events(store).count, 1, "kept until Clikgate has it")
        NetStub.answers["/v1/sdk/rich-push/events"] = (200, Data("{\"accepted\":1}".utf8), "application/json")
        RichEvents.send(store, NetStub.loader(), now: Date())
        XCTAssertEqual(Sample.events(store).count, 0)
        let sent = NetStub.requests.last { $0.url?.path == "/v1/sdk/rich-push/events" }
        XCTAssertEqual(sent?.httpMethod, "POST")
        XCTAssertEqual(sent?.value(forHTTPHeaderField: "Clikgate-Installation-Id"), "0b0e7a2c-1111-4222-8333-444455556666")
        // Older than seven days: dropped, never sent
        store.addEvent("rich_push_shown", ["d": Sample.delivery, "m": Sample.design, "v": 3], once: "x")
        NetStub.reset()
        RichEvents.send(store, NetStub.loader(), now: Date().addingTimeInterval(8 * 86_400))
        XCTAssertEqual(Sample.events(store).count, 0)
        XCTAssertEqual(NetStub.paths(), [])
    }

    func testAfterAFailedSendTheNextOneWaits() {
        serve(Sample.message())
        _ = prepare()
        NetStub.answers["/v1/sdk/rich-push/events"] = (503, Data(), "application/json")
        RichEvents.send(store, NetStub.loader(), now: Sample.now)
        RichEvents.send(store, NetStub.loader(), now: Sample.now.addingTimeInterval(59))
        XCTAssertEqual(NetStub.paths().filter { $0.hasSuffix("/events") }.count, 1, "a minute after the first failure")
        RichEvents.send(store, NetStub.loader(), now: Sample.now.addingTimeInterval(61))
        RichEvents.send(store, NetStub.loader(), now: Sample.now.addingTimeInterval(61 + 119))
        XCTAssertEqual(NetStub.paths().filter { $0.hasSuffix("/events") }.count, 2, "two minutes after the second")
        NetStub.answers["/v1/sdk/rich-push/events"] = (200, Data("{\"accepted\":1}".utf8), "application/json")
        RichEvents.send(store, NetStub.loader(), now: Sample.now.addingTimeInterval(61 + 121))
        XCTAssertEqual(Sample.events(store).count, 0)
        XCTAssertNil(store.read(store.file("", "net.json")), "and no wait is left")
    }
}
