import XCTest
@preconcurrency import UserNotifications
@testable @_spi(ClikgateRichPush) import ClikgateRichPushService

final class RichServiceTests: XCTestCase {
    private var store = Sample.store()
    private var registered: [UNNotificationCategory] = []
    private var contentExtension = false
    private let end = Sample.t + 3_600
    private let designPath = "/v1/sdk/rich-push/designs/" + Sample.design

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

    /// The API's own answer for a fixture, and its pictures.
    private func serve(_ one: Fixtures.Case) {
        NetStub.answers[one.path] = (200, one.answer, "application/json")
        Fixtures.serve(assetsOf: one.message)
    }

    /// The countdown's document with a change, signed again with a vector key.
    private func serve(_ message: [String: Any], _ change: [String: Any] = [:], key: String = "ed25519 live key 1") {
        NetStub.answers[designPath] = (200, Sample.answer(Sample.document(message, change), key: key), "application/json")
        Fixtures.serve(assetsOf: message)
    }

    /// What the system is handed for a push, and what is kept once it took it.
    private func show(_ userInfo: [AnyHashable: Any], category: String = "cg_rp_countdown") -> UNNotificationContent {
        let made = ClikgateRichPushService.prepare(request(userInfo, category: category), host: host, tasks: RichTasks())
        made.kept?()
        return made.content
    }

    private func prepare(_ values: [String: Any]? = nil, category: String = "cg_rp_countdown") -> UNNotificationContent {
        show(Sample.push(values ?? ["ends_at": end]), category: category)
    }

    private func events(_ type: String) -> [[String: Any]] {
        Sample.events(store).filter { $0["type"] as? String == type }
    }

    private func fallbackReason() -> String? { events("rich_push_fallback").first?["reason"] as? String }

    // MARK: The fixtures, end to end

    func testEveryFixtureIsDrawnOrShownPlainAsTheApiMeansIt() {
        for one in Fixtures.all {
            for firebase in [false, true] {
                let name = one.name + (firebase ? " (Firebase)" : "")
                NetStub.reset()
                store = Sample.store(config: one.config)
                serve(one)
                let shown = show(one.userInfo(firebase: firebase), category: "cg_rp_" + one.template)
                for event in Sample.events(store) {
                    Sample.assertSendable(event)
                    XCTAssertEqual(event["design_id"] as? String, one.design, name)
                    XCTAssertEqual(event["delivery_id"] as? String, one.delivery, name)
                    XCTAssertEqual(event["group"] as? String, one.group, name)
                    XCTAssertEqual(event["variant"] as? String, one.variant, name)
                    XCTAssertEqual(event["version"] as? Int, one.version, name)
                }
                XCTAssertEqual(NetStub.asked(one.path).first?.url?.query, one.query, name)
                guard one.expected == "rich" else {
                    XCTAssertEqual(shown.title, "Plain title", name)
                    XCTAssertEqual(shown.attachments.count, 0, name)
                    XCTAssertEqual(Sample.events(store).map { $0["type"] as? String }, ["rich_push_fallback"], name)
                    XCTAssertEqual(fallbackReason(), one.expected, name)
                    XCTAssertNil(store.read(store.shown(one.group)), name)
                    continue
                }
                XCTAssertEqual(shown.title, one.variant == "b" ? "Your repayment is due today" : "Repayment due", name)
                XCTAssertEqual(shown.body, "Pay your balance before 6pm to keep your limit", name)
                XCTAssertEqual(Sample.events(store).map { $0["type"] as? String }, ["rich_push_shown"], name)
                let kept = store.read(store.shown(one.group))
                XCTAssertEqual(kept?["na"] as? Double, one.document["not_after"] as? Double, name)
                XCTAssertEqual(kept?["d"] as? String, one.delivery, name)
                let pictures = ((kept?["img"] as? [[String: Any]]) ?? []).count
                XCTAssertEqual(pictures, one.template == "carousel" ? 3 : (one.name.hasPrefix("big_image") || one.name == "progress" ? 1 : 0), name)
                let bar = one.template == "progress" && pictures == 0
                XCTAssertEqual(shown.attachments.map(\.identifier), pictures > 0 ? ["clikgate-image"] : (bar ? ["clikgate-bar"] : []), name)
                XCTAssertEqual(registered.last?.actions.map(\.identifier) ?? [], ((one.json["buttons"] as? [String]) ?? []).map { "cg." + $0 }, name)
                registered = []
            }
        }
    }

    func testTheIPhoneAppIsAnsweredNoSuchDesignForAnAndroidOnlyOne() {
        let one = Fixtures.load("big_image_android_only"), other = (one.json["other_app_answer"] as? [String: Any]) ?? [:]
        XCTAssertEqual(other["status"] as? Int, 404)
        NetStub.answers[one.path] = (404, Data(((other["body_text"] as? String) ?? "").utf8), "application/json")
        XCTAssertEqual(show(one.userInfo(), category: "cg_rp_big_image").title, "Plain title")
        XCTAssertEqual(fallbackReason(), "design_unavailable")
    }

    func testAPhoneThatReadTheRevocationShowsThePushPlain() throws {
        let alone = Fixtures.load("progress_key_revoked"), both = Fixtures.load("progress_key_revoked_backup_signed")
        // Drawn, and kept, before the organisation revoked its live key
        serve(alone)
        XCTAssertEqual(show(alone.userInfo(), category: "cg_rp_progress").title, "Repayment due")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.design(alone.design, alone.version, nil).path))
        // Afterwards: the notice comes with the next design the phone asks for
        let after = try XCTUnwrap(both.afterRevocation), gone = try XCTUnwrap(alone.afterRevocation)
        NetStub.answers[both.path] = (after.status, after.body, "application/json")
        NetStub.answers[alone.path] = (gone.status, gone.body, "application/json")
        XCTAssertEqual(show(both.userInfo(), category: "cg_rp_progress").title, "Repayment due", "the backup key signed it too")
        XCTAssertEqual(show(alone.userInfo(), category: "cg_rp_progress").title, "Plain title", "not from what was kept either")
        XCTAssertEqual(fallbackReason(), gone.status == 200 ? "signature_invalid" : "design_unavailable")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.design(alone.design, alone.version, nil).path))
        XCTAssertNil(store.read(store.shown(alone.group)))
    }

    func testTheDoneCleanUpOfEachSenderDrawsTheSignedDoneWords() {
        for firebase in [false, true] {
            NetStub.reset()
            store = Sample.store()
            serve(Sample.base)
            XCTAssertEqual(show(Sample.base.userInfo(firebase: firebase)).title, "Repayment due")
            let done = show(Sample.base.cleanUp(firebase: firebase) ?? [:])
            XCTAssertEqual(done.title, "Paid")
            XCTAssertEqual(done.body, "Thank you, your payment arrived")
            XCTAssertEqual(done.categoryIdentifier, "", "no buttons any more")
            XCTAssertNil(store.read(store.shown(Sample.group)))
            let cleaned = events("rich_push_cleaned").first
            XCTAssertEqual(cleaned?["reason"] as? String, "done")
            XCTAssertEqual(cleaned?["group"] as? String, Sample.group)
            cleaned.map { Sample.assertSendable($0) }
        }
        // A phone that drew nothing shows the clean-up as it came
        store = Sample.store()
        XCTAssertEqual(show(Sample.base.cleanUp() ?? [:]).title, "Plain title")
        XCTAssertEqual(Sample.events(store).count, 0)
    }

    // MARK: What is drawn

    func testDrawsASignedCountdownAndKeepsItForTheNextPush() {
        serve(Sample.message())
        let shown = prepare(["ends_at": end, "reward_amount": "₦25,000"])
        XCTAssertEqual(shown.title, "Repayment due")
        XCTAssertEqual(shown.body, "Pay ₦25,000 before 6pm to keep your limit")
        XCTAssertEqual(shown.subtitle, "Today at 18:00")
        XCTAssertEqual(Sample.events(store).map { $0["type"] as? String }, ["rich_push_shown"])
        XCTAssertNotNil(store.read(store.shown(Sample.group)))
        // The design call says which installation asks and carries no identity
        let asked = NetStub.requests.first
        XCTAssertEqual(asked?.value(forHTTPHeaderField: "Clikgate-SDK-Key"), "cg_sdk_live_abc")
        XCTAssertEqual(asked?.url?.query, "v=\(Sample.version)")
        XCTAssertNil(asked?.value(forHTTPHeaderField: "Clikgate-Identity-Token"))
        // The next push of the design needs no network
        NetStub.reset()
        XCTAssertEqual(prepare().title, "Repayment due")
        XCTAssertEqual(NetStub.paths(), [])
    }

    func testNothingIsKeptOrCountedUntilTheSystemTookIt() {
        serve(Sample.base)
        let made = ClikgateRichPushService.prepare(request(Sample.base.userInfo()), host: host, tasks: RichTasks())
        XCTAssertEqual(made.content.title, "Repayment due")
        XCTAssertEqual(Sample.events(store).count, 0)
        XCTAssertNil(store.read(store.shown(Sample.group)))
        made.kept?()
        XCTAssertEqual(Sample.events(store).map { $0["type"] as? String }, ["rich_push_shown"])
        XCTAssertNotNil(store.read(store.shown(Sample.group)))
    }

    func testACountdownThatIsOverSaysSo() {
        serve(Sample.message())
        let shown = prepare(["ends_at": Sample.t - 1_000])
        XCTAssertEqual(shown.body, "Payment is now due")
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
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.design(Sample.design, Sample.version, nil).path))
        // For another app, past its end, a value out of its range
        for (change, values, reason) in [(["apps": [["id": "app_1", "platform": "ios", "identifier": "com.other"]]], ["ends_at": end], "wrong_app"),
                                         (["not_after": Sample.t - 1_000_000], ["ends_at": end], "expired"),
                                         ([:], ["ends_at": 5], "value_invalid")] as [([String: Any], [String: Any], String)] {
            store = Sample.store()
            serve(Sample.message(), change)
            XCTAssertEqual(prepare(values).title, "Plain title", reason)
            XCTAssertEqual(fallbackReason(), reason)
            Sample.events(store).forEach { Sample.assertSendable($0) }
        }
    }

    func testAPlainPushThatReplacesADrawnOneForgetsWhatWasDrawn() {
        serve(Sample.base)
        XCTAssertEqual(show(Sample.base.userInfo()).title, "Repayment due")
        XCTAssertNotNil(store.read(store.shown(Sample.group)))
        // The next push of the group can't be drawn (its value is out of range): the plain one is what is on the phone
        XCTAssertEqual(prepare(["ends_at": 5]).title, "Plain title")
        XCTAssertNil(store.read(store.shown(Sample.group)), "no record of a design that is no longer shown")
        XCTAssertEqual(fallbackReason(), "value_invalid")
    }

    func testAPushPastItsOwnEndIsShownPlain() {
        serve(Sample.message())
        let shown = show(Sample.push(["ends_at": end], extra: ["e": Int(Sample.t) - 1]))
        XCTAssertEqual(shown.title, "Plain title")
        XCTAssertEqual(fallbackReason(), "expired")
    }

    // MARK: Pictures

    private var picture: (sha: String, bytes: Data) {
        let message = Sample.message(template: "big_image")
        let sha = (try? RichValues.asset(message["assets"] as? [String: Any], ((message["content"] as? [String: Any])?["image"] as? String) ?? "", max: 300_000))?["h"] as? String
        return (sha ?? "", Fixtures.asset(sha ?? ""))
    }

    func testAPictureThatIsNotTheSignedOneIsNotShown() {
        serve(Sample.message(template: "big_image"))
        NetStub.answers["/v1/sdk/rich-push/assets/" + picture.sha] = (200, picture.bytes + Data([0]), "image/png")
        XCTAssertEqual(prepare([:], category: "cg_rp_big_image").title, "Plain title")
        XCTAssertEqual(fallbackReason(), "asset_failed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.asset(picture.sha).path))
    }

    func testBigImageIsAttachedOnceItsBytesMatch() {
        serve(Sample.message(template: "big_image"))
        let shown = prepare([:], category: "cg_rp_big_image")
        XCTAssertEqual(shown.title, "Repayment due")
        XCTAssertEqual(shown.attachments.map(\.identifier), ["clikgate-image"])
        XCTAssertEqual(shown.attachments.first?.url.pathExtension, "png")
        XCTAssertFalse(picture.bytes.isEmpty)
        XCTAssertEqual(try? Data(contentsOf: store.asset(picture.sha)), picture.bytes)
    }

    func testAWebPPictureIsAttachedAsAPng() throws {
        let one = Fixtures.load("big_image")
        serve(one)
        let shown = show(one.userInfo(), category: "cg_rp_big_image")
        XCTAssertEqual(shown.title, "Repayment due")
        let attached = try XCTUnwrap(shown.attachments.first)
        XCTAssertEqual(attached.url.pathExtension, "png", "iOS attaches JPEG, PNG and GIF")
        let kept = (store.read(store.shown(one.group))?["img"] as? [[String: Any]])?.first
        XCTAssertEqual(kept?["x"] as? String, "webp", "the signed file is kept as it is")
    }

    func testAPictureThatCanNotBeAttachedShowsThePushPlainAndSaysSo() {
        // Bytes that match their checksum but are no picture: nothing to attach, so nothing is counted as rich
        let junk = Data("not a picture at all, only bytes that match the checksum".utf8)
        var message = Sample.message(template: "big_image")
        let id = ((message["content"] as? [String: Any])?["image"] as? String) ?? ""
        let sha = RichSigning.hex(RichSigning.sha256(junk))
        message["assets"] = [id: ["width": 10, "height": 10, "variants": ["1x": ["sha256": sha, "bytes": junk.count, "content_type": "image/webp",
                                                                                "width": 10, "height": 10]]]]
        serve(message)
        NetStub.answers["/v1/sdk/rich-push/assets/" + sha] = (200, junk, "image/webp")
        let shown = prepare([:], category: "cg_rp_big_image")
        XCTAssertEqual(shown.title, "Plain title")
        XCTAssertEqual(shown.attachments.count, 0)
        XCTAssertEqual(Sample.events(store).map { $0["type"] as? String }, ["rich_push_fallback"])
        XCTAssertEqual(fallbackReason(), "asset_failed")
        XCTAssertNil(store.read(store.shown(Sample.group)))
    }

    func testProgressDrawsItsBar() {
        serve(Sample.message(template: "progress", content: ["image": NSNull()]))
        let shown = prepare(["progress": 40], category: "cg_rp_progress")
        XCTAssertEqual(shown.subtitle, "Almost there")
        XCTAssertEqual(shown.attachments.map(\.identifier), ["clikgate-bar"])
        XCTAssertNotNil(ClikgateRichPushService.bar(0))
        XCTAssertNotNil(ClikgateRichPushService.bar(1))
    }

    // MARK: Buttons

    func testButtonsGetACategoryOfTheirOwnWithoutAContentExtension() {
        serve(Sample.base)
        let shown = prepare()
        XCTAssertTrue(shown.categoryIdentifier.hasPrefix("cg_rp_b_"))
        XCTAssertEqual(registered.first?.identifier, shown.categoryIdentifier)
        XCTAssertEqual(registered.first?.actions.map(\.identifier), ["cg.pay", "cg.later-1", "cg.got"])
        XCTAssertEqual(registered.first?.actions.map(\.title), ["Pay now", "Remind me", "I've paid"])
        XCTAssertEqual(registered.first?.actions.map { $0.options.contains(.foreground) }, [true, false, false])
        XCTAssertEqual(registered.first?.options.contains(.customDismissAction), true)
        XCTAssertEqual(store.read(store.shown(Sample.group))?["cat"] as? String, shown.categoryIdentifier)
    }

    func testWithAContentExtensionThePushKeepsItsCategory() {
        contentExtension = true
        serve(Sample.base)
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

    // MARK: Other pushes

    func testWithoutTheAppsConfigurationNothingIsTouched() {
        store = Sample.store(config: nil)
        serve(Sample.message())
        XCTAssertEqual(prepare().title, "Plain title")
        XCTAssertEqual(NetStub.paths(), [], "nothing is asked for")
        XCTAssertEqual(Sample.events(store).count, 0)
    }

    func testOtherPushesAreShownAsTheyCame() {
        XCTAssertEqual(show(["aps": ["alert": "hi"]]).title, "Plain title")
        XCTAssertEqual(NetStub.paths(), [])
    }

    func testAFlowPushStillGetsItsImage() {
        let flow = (((Fixtures.index["plain_flow_push"] as? [String: Any])?["apns"] as? [String: Any])?["payload"] as? [String: Any]) ?? [:]
        NetStub.answers["/sale.png"] = (200, Sample.png, "image/png")
        XCTAssertEqual(show(flow).attachments.count, 1)
        XCTAssertEqual(Sample.events(store).count, 0)
        XCTAssertNil(ClikgateRichPushService.imageURL(["cg": ["t": "fp", "i": "http://cdn.example.com/a.png"]]))
    }

    // MARK: The system's deadline

    func testWhenTheSystemsTimeRunsOutThePlainPushIsShownOnceAndCountedOnce() {
        serve(Sample.base)
        NetStub.delays[Sample.base.path] = 1
        let service = ClikgateRichPushService()
        service.host = RichHost(store: { [store] in store }, loader: NetStub.loader(), now: { Sample.now }, time: { _ in "" },
                                hasContentExtension: { _ in false }, register: { _, _ in })
        var shown: [UNNotificationContent] = []
        let lock = NSLock()
        let delivered = expectation(description: "shown")
        service.didReceive(request(Sample.base.userInfo())) { content in
            lock.lock(); shown.append(content); lock.unlock()
            delivered.fulfill()
        }
        Thread.sleep(forTimeInterval: 0.2)
        service.serviceExtensionTimeWillExpire()
        wait(for: [delivered], timeout: 10)
        // (The work that was under way ends without showing or counting anything a second time)
        Thread.sleep(forTimeInterval: 2)
        lock.lock(); defer { lock.unlock() }
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(shown.first?.title, "Plain title")
        XCTAssertEqual(Sample.events(store).map { $0["type"] as? String }, ["rich_push_fallback"], "never 'shown' too")
        XCTAssertEqual(fallbackReason(), "timeout")
        XCTAssertNil(store.read(store.shown(Sample.group)))
        XCTAssertNil(store.read(store.file("", "net.json")), "a call the deadline stopped is no failure of the network")
    }

    func testADesignThatIsReadyInTimeIsShownAndTheDeadlineChangesNothing() {
        serve(Sample.base)
        let service = ClikgateRichPushService()
        service.host = RichHost(store: { [store] in store }, loader: NetStub.loader(), now: { Sample.now }, time: { _ in "" },
                                hasContentExtension: { _ in false }, register: { _, _ in })
        var shown: [String] = []
        let lock = NSLock()
        let delivered = expectation(description: "shown")
        service.didReceive(request(Sample.base.userInfo())) { content in
            lock.lock(); shown.append(content.title); lock.unlock()
            delivered.fulfill()
        }
        wait(for: [delivered], timeout: 10)
        Thread.sleep(forTimeInterval: 0.5)
        service.serviceExtensionTimeWillExpire()
        lock.lock(); defer { lock.unlock() }
        XCTAssertEqual(shown, ["Repayment due"])
        XCTAssertEqual(events("rich_push_fallback").count, 0)
        XCTAssertNotNil(store.read(store.shown(Sample.group)))
    }

    // MARK: Events

    func testEventsCarryIdsAndFixedWordsOnly() {
        serve(Sample.message())
        _ = prepare(["ends_at": end, "reward_amount": "₦25,000"])
        XCTAssertEqual(Sample.events(store).count, 1)
        for event in Sample.events(store) {
            Sample.assertSendable(event)
            XCTAssertFalse("\(event)".contains("25,000"))
        }
        let example = (Fixtures.index["event_example"] as? [String: Any]) ?? [:]
        let made = Sample.events(store).first ?? [:]
        XCTAssertEqual(Set(made.keys).union(["variant"]), Set(example.keys), "the fields the API was sent when the fixtures were made")
        for key in ["type", "delivery_id", "design_id", "group", "version"] { XCTAssertEqual("\(made[key] ?? "")", "\(example[key] ?? "-")", key) }
        XCTAssertEqual(made["at"] as? String, RichStore.stamp(Sample.now))
        XCTAssertNotNil((made["at"] as? String)?.range(of: "^\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\dZ$", options: .regularExpression))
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
        store.addEvent("rich_push_shown", ["d": Sample.delivery, "m": Sample.design, "v": Sample.version], once: "x")
        NetStub.reset()
        RichEvents.send(store, NetStub.loader(), now: Date().addingTimeInterval(8 * 86_400))
        XCTAssertEqual(Sample.events(store).count, 0)
        XCTAssertEqual(NetStub.paths(), [])
    }

    func testEventsClikgateRefusesForGoodAreNotSentAgain() {
        for (status, kept) in [(404, 0), (409, 0), (413, 0), (422, 0), (408, 1)] {
            NetStub.reset()
            store.addEvent("rich_push_shown", ["d": Sample.delivery, "m": Sample.design, "v": Sample.version, "g": Sample.group], once: "s\(status)")
            NetStub.answers["/v1/sdk/rich-push/events"] = (status, Data("{}".utf8), "application/json")
            RichEvents.send(store, NetStub.loader(), now: Date())
            XCTAssertEqual(Sample.events(store).count, kept, "\(status)")
            store.files(store.file("events", "")).forEach { try? FileManager.default.removeItem(at: $0) }
            try? FileManager.default.removeItem(at: store.file("", "net.json"))
        }
    }

    func testADesignHeldBackByLowDataModeIsNotCountedAsAFailure() throws {
        // (A call that may not use a constrained network and got no answer: fetched ahead by the app in Low Data Mode)
        var request = try XCTUnwrap(RichConfig(store.config)?.request("v1/sdk/rich-push/designs/" + Sample.design))
        request.allowsConstrainedNetworkAccess = false
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NetStub.self]
        let loader = RichLoader(configuration, timeout: 0.5)
        NetStub.delays["/v1/sdk/rich-push/designs/" + Sample.design] = 6
        XCTAssertEqual(loader.call(request, max: 1_000, store, now: Sample.now).status, 0)
        XCTAssertNil(store.read(store.file("", "net.json")), "no wait for the extension's own calls")
        request.allowsConstrainedNetworkAccess = true
        XCTAssertEqual(loader.call(request, max: 1_000, store, now: Sample.now).status, 0)
        XCTAssertNotNil(store.read(store.file("", "net.json")), "a call that failed does wait")
    }

    func testTwoPushesAtOnceAreMadeReadyOneAfterTheOther() {
        var order: [Int] = []
        let lock = NSLock(), done = expectation(description: "both")
        done.expectedFulfillmentCount = 2
        for index in 0..<2 {
            ClikgateRichPushJob.queue.async {
                lock.lock(); order.append(index); lock.unlock()
                Thread.sleep(forTimeInterval: 0.05)
                lock.lock(); order.append(index); lock.unlock()
                done.fulfill()
            }
        }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(order, [0, 0, 1, 1])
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

    // MARK: Calls

    func testADesignIsAskedForWithinTheSharedWaits() {
        // Clikgate fails: the push is shown plain, and the next pushes don't ask again until the wait is over
        NetStub.answers[designPath] = (503, Data(), "application/json")
        XCTAssertEqual(prepare().title, "Plain title")
        XCTAssertEqual(prepare().title, "Plain title")
        XCTAssertEqual(NetStub.asked(designPath).count, 1)
        XCTAssertEqual(store.read(store.file("", "net.json"))?["failures"] as? Int, 1)
        // A key Clikgate refuses waits the hour
        store = Sample.store()
        NetStub.answers[designPath] = (401, Data("{\"error\":{\"code\":\"invalid_sdk_key\"}}".utf8), "application/json")
        _ = prepare()
        let gate = store.read(store.file("", "net.json"))
        XCTAssertEqual(gate?["next"] as? Double, Sample.t + 3_600)
    }

    func testADesignThatEndedOrIsNotThisAppsIsNotKept() throws {
        let config = try XCTUnwrap(RichConfig(store.config)), push = try XCTUnwrap(RichPush.read(Sample.base.userInfo()))
        let file = store.design(Sample.design, Sample.version, nil)
        for name in ["design_ended", "design_unknown"] {
            let answer = (Fixtures.index[name] as? [String: Any]) ?? [:]
            let status = try XCTUnwrap(answer["status"] as? Int)
            store.write(Sample.base.answer, file)
            NetStub.answers[designPath] = (status, Data(((answer["body_text"] as? String) ?? "").utf8), "application/json")
            XCTAssertThrowsError(try ClikgateRichPushService.design(push, config, store, NetStub.loader(), nil, Sample.now, again: true), name)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), name)
            XCTAssertNil(store.read(store.file("", "net.json")), "an answer, not a failure")
        }
    }

    func testAKeptDesignIsAskedAboutAfterFiveMinutes() throws {
        let config = try XCTUnwrap(RichConfig(store.config)), push = try XCTUnwrap(RichPush.read(Sample.base.userInfo()))
        let file = store.design(Sample.design, Sample.version, nil), loader = NetStub.loader()
        func age(_ seconds: Double) { try? FileManager.default.setAttributes([.modificationDate: Sample.now.addingTimeInterval(-seconds)], ofItemAtPath: file.path) }
        // First: from Clikgate, kept with its ETag
        NetStub.answers[designPath] = (200, Sample.base.answer, "application/json")
        NetStub.headers[designPath] = ["ETag": "\"d1\""]
        try ClikgateRichPushService.design(push, config, store, loader, nil, Sample.now)
        XCTAssertEqual(NetStub.asked(designPath).count, 1)
        // Within five minutes: no call
        age(200)
        try ClikgateRichPushService.design(push, config, store, loader, nil, Sample.now)
        XCTAssertEqual(NetStub.asked(designPath).count, 1)
        // Older: "has it changed?"
        age(400)
        NetStub.answers[designPath] = (304, Data(), "application/json")
        try ClikgateRichPushService.design(push, config, store, loader, nil, Sample.now)
        XCTAssertEqual(NetStub.asked(designPath).count, 2)
        XCTAssertEqual(NetStub.asked(designPath).last?.value(forHTTPHeaderField: "If-None-Match"), "\"d1\"")
        // A failure: what is kept holds
        age(400)
        NetStub.answers[designPath] = (503, Data(), "application/json")
        XCTAssertNoThrow(try ClikgateRichPushService.design(push, config, store, loader, nil, Sample.now))
        try? FileManager.default.removeItem(at: store.file("", "net.json"))
        // Ended since: shown as plain, and not kept
        age(400)
        let ended = (Fixtures.index["design_ended"] as? [String: Any]) ?? [:]
        NetStub.answers[designPath] = (try XCTUnwrap(ended["status"] as? Int), Data(((ended["body_text"] as? String) ?? "").utf8), "application/json")
        XCTAssertThrowsError(try ClikgateRichPushService.design(push, config, store, loader, nil, Sample.now))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testEachDownloadGetsItsOwnAnswerOnBothSessions() {
        // (The two sessions number their tasks alike: an answer must never reach the other session's call)
        let loader = NetStub.loader()
        for index in 0..<12 { NetStub.answers["/p\(index)"] = (200, Data("body \(index)".utf8), index % 2 == 0 ? "image/png" : "application/json") }
        let results = NSMutableDictionary(), lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: 12) { index in
            let got = loader.fetch(URLRequest(url: URL(string: "https://sdk.example.test/p\(index)")!), max: 1_000, image: index % 2 == 0)
            lock.lock()
            results[index] = String(decoding: got.data ?? Data(), as: UTF8.self)
            lock.unlock()
        }
        for index in 0..<12 { XCTAssertEqual(results[index] as? String, "body \(index)") }
    }

    func testACallIsNeverWaitedForWithoutAnEnd() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NetStub.self]
        let loader = RichLoader(configuration, timeout: 0.5)
        NetStub.delays["/slow"] = 6
        let started = Date()
        let got = loader.fetch(URLRequest(url: URL(string: "https://sdk.example.test/slow")!), max: 1_000)
        XCTAssertEqual(got.status, 0)
        XCTAssertNil(got.data)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4.5, "within the loader's own limit, whatever the network does")
    }
}
