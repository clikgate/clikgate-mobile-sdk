import XCTest
@preconcurrency import UserNotifications
@_spi(ClikgateEngage) import Clikgate
@testable import ClikgateRichPush
@testable @_spi(ClikgateRichPush) import ClikgateRichPushService

/// What the tests' Clikgate answers (through `NetStub`) and what the app's side did to the phone's notifications.
final class AppWorld: @unchecked Sendable {
    let lock = NSLock()
    var error: ClikgateError?
    var now = Sample.now
    var appVersion = "3.4.1"
    var delivered: [(String, [AnyHashable: Any])] = []
    var removed: [String] = []
    var removedPending: [String] = []
    var added: [UNNotificationRequest] = []
    var categories: [UNNotificationCategory] = []
    var opened: [URL] = []
    var plugins: [[String: Any]] = []
    var reported: [String] = []
    let loader = NetStub.loader()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("cg-richapp-" + UUID().uuidString)

    func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    func answer(_ path: String, _ status: Int, _ body: String, _ headers: [String: String] = [:]) {
        NetStub.lock.lock()
        NetStub.answers[path] = (status, Data(body.utf8), "application/json")
        NetStub.headers[path] = headers
        NetStub.lock.unlock()
    }

    var context: ClikgateRequestContext {
        ClikgateRequestContext(installationId: "0b0e7a2c-1111-4222-8333-444455556666", sdkKey: "cg_sdk_live_abc", environment: "production",
                               apiBaseUrl: URL(string: "https://sdk.example.test")!, identityToken: "secret-token", customerUserId: "user_8841",
                               sdkVersion: "ios/2.3.0", nativeSdkVersion: nil)
    }

    var reportHost: AddOnReport.Host {
        AddOnReport.Host(report: { [self] code in locked { reported.append(code) } }, now: { [self] in locked { now } },
                         appVersion: { [self] in locked { appVersion } })
    }

    var host: RichApp.Host {
        let report = reportHost
        return RichApp.Host(
            root: { [root] _ in root },
            context: { [self] done in
                if let error = locked({ self.error }) { done(nil, error.code) } else { done(context, nil) }
            },
            installed: { [self] done in
                // The first install is done: the SDK may call now
                locked { error = nil }
                done()
            },
            loader: loader, now: report.now,
            plugins: { [self] in locked { plugins } }, appId: { Sample.app }, languages: { ["en-NG", "en"] },
            delivered: { [self] in locked { delivered } }, remove: { [self] ids in locked { removed += ids } },
            removePending: { [self] ids in locked { removedPending += ids } },
            add: { [self] request in locked { added.append(request) } }, register: { [self] all in locked { categories += all } },
            open: { [self] url in locked { opened.append(url) } }, observe: { _ in }, report: report)
    }

    static let service: [String: Any] = ["ClikgateAppGroup": "group.x", "NSExtension": ["NSExtensionPointIdentifier": "com.apple.usernotifications.service"]]
    static let content: [String: Any] = ["ClikgateAppGroup": "group.x", "NSExtension": [
        "NSExtensionPointIdentifier": "com.apple.usernotifications.content-extension",
        "NSExtensionAttributes": ["UNNotificationExtensionCategory": RichApp.categories]]]
}

@MainActor
final class RichAppTests: XCTestCase {
    private var world = AppWorld()
    private var app: RichApp!
    private var store: RichStore { RichStore(root: world.root) }
    private let group = Sample.group, design = Sample.design, delivery = Sample.delivery

    override func setUp() async throws {
        NetStub.reset()
        world = AppWorld()
        world.plugins = [AppWorld.service, AppWorld.content]
        world.answer("/v1/sdk/addons", 200, "{\"ok\":true,\"recorded\":true,\"report_again_after_seconds\":2592000}")
        world.answer("/v1/sdk/rich-push/cleanups", 200, "{\"cleanups\":[]}")
        world.answer("/v1/sdk/rich-push/events", 200, "{\"accepted\":1}")
        world.answer("/v1/sdk/rich-push/designs", 200, "{\"designs\":[]}")
        app = RichApp(host: world.host)
    }

    /// The fixtures' countdown push, as the phone was handed it.
    private var userInfo: [AnyHashable: Any] { Sample.push(extra: ["l": "/wallet"]) }

    private func content(_ info: [AnyHashable: Any]? = nil) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "Repayment due"
        content.userInfo = info ?? userInfo
        return content
    }

    /// What the service extension keeps for a drawn notification.
    private func drawn(_ extra: [String: Any] = [:]) {
        var model: [String: Any] = ["m": design, "v": Sample.version, "d": delivery, "g": group, "k": 3, "t": "Repayment due", "dt": "Paid", "db": "Thank you",
                                    "x": ["k": "deep_link", "p": "/repay", "q": ["amount": "5000"]],
                                    "s": [["i": "s1", "t": "Shoes", "x": ["k": "web", "u": "https://shop.example.com/shoes"]]],
                                    "a": [["i": "b1", "t": "Pay now", "k": "open", "x": ["k": "web", "u": "https://pay.example.com/x"]],
                                          ["i": "b2", "t": "Tomorrow", "k": "remind_later", "h": 24],
                                          ["i": "b3", "t": "Yes", "k": "answer", "w": "yes"]]]
        for (key, value) in extra { model[key] = value }
        store.write(model, store.shown(group))
    }

    private func events() -> [[String: Any]] { Sample.events(store) }

    /// Waits for what the app's side was asked to do (its work runs on a queue of its own).
    private func settle() async {
        app.queue.sync {}
    }

    private func refresh() {
        app.refresh()
        app.queue.sync {}
    }

    // MARK: Start

    func testInstallLeavesTheExtensionsWhatTheyNeedAndNothingAboutThePerson() async {
        XCTAssertTrue(app.install(keys: ["cgpk_live_x"], group: nil))
        await settle()
        let config = store.read(store.file("", "config.json"))
        XCTAssertEqual(config?["key"] as? String, "cg_sdk_live_abc")
        XCTAssertEqual(config?["inst"] as? String, "0b0e7a2c-1111-4222-8333-444455556666")
        XCTAssertEqual(config?["keys"] as? [String], ["cgpk_live_x"])
        XCTAssertEqual(config?["app"] as? String, Sample.app)
        XCTAssertFalse("\(config ?? [:])".contains("secret-token"))
        XCTAssertFalse("\(config ?? [:])".contains("user_8841"))
        XCTAssertEqual(Set(world.categories.map(\.identifier)), Set(RichApp.categories))
        XCTAssertTrue(world.categories.allSatisfy { $0.options.contains(.customDismissAction) })
        XCTAssertFalse(NetStub.asked("/v1/sdk/addons").isEmpty)
        for request in NetStub.requests { XCTAssertNil(request.value(forHTTPHeaderField: "Clikgate-Identity-Token")) }
    }

    func testAfterAnOptOutTheExtensionsAreLeftNothing() async {
        app.install(keys: [], group: nil)
        await settle()
        XCTAssertNotNil(store.read(store.file("", "config.json")))
        world.locked { world.error = ClikgateError(code: ClikgateError.optedOut, message: "") }
        let before = NetStub.paths().count
        refresh()
        XCTAssertNil(store.read(store.file("", "config.json")))
        XCTAssertEqual(NetStub.paths().count, before, "and nothing is asked of Clikgate")
    }

    func testWheneverTheSdkMayNotCallTheExtensionsAreLeftNothing() async {
        app.install(keys: [], group: nil)
        await settle()
        let file = store.file("", "config.json")
        for code in [ClikgateError.consentRequired, ClikgateError.sdkDisabled, ClikgateError.invalidSdkKey, ClikgateError.sdkVersionBlocked] {
            world.locked { world.error = nil; world.now = world.now.addingTimeInterval(61) }
            refresh()
            XCTAssertNotNil(store.read(file), code)
            world.locked { world.error = ClikgateError(code: code, message: "") }
            refresh()
            XCTAssertNil(store.read(file), code)
        }
        // Only not ready yet, or no answer: what the extensions have stays
        for code in [ClikgateError.installPending, ClikgateError.installInProgress, ClikgateError.timeout, ClikgateError.networkError] {
            world.locked { world.error = nil; world.now = world.now.addingTimeInterval(61) }
            refresh()
            world.locked { world.error = ClikgateError(code: code, message: "") }
            app.refresh(afterInstall: true)
            app.queue.sync {}
            XCTAssertNotNil(store.read(file), code)
        }
    }

    func testNothingIsSentWhenTheSdkMayNotCall() async {
        world.locked { world.error = ClikgateError(code: ClikgateError.optedOut, message: "") }
        app.install(keys: [], group: nil)
        await settle()
        XCTAssertEqual(NetStub.paths(), [])
        XCTAssertNil(store.read(store.file("", "config.json")))
    }

    func testBeforeTheFirstInstallItWaitsForItOnce() async {
        world.locked { world.error = ClikgateError(code: ClikgateError.installPending, message: "") }
        app.install(keys: [], group: nil)
        await settle()
        await settle()
        XCTAssertNotNil(store.read(store.file("", "config.json")))
        XCTAssertEqual(NetStub.asked("/v1/sdk/rich-push/cleanups").count, 1)
    }

    func testReportsWhatTheBuildCanDraw() async {
        XCTAssertEqual(app.capabilities(), ["big_image", "countdown", "progress", "buttons", "cleanup", "carousel"])
        world.plugins = [AppWorld.service]
        XCTAssertEqual(app.capabilities(), ["big_image", "countdown", "progress", "buttons", "cleanup"])
        world.plugins = [AppWorld.content]
        XCTAssertEqual(app.capabilities(), [], "nothing without the service extension")
        world.plugins = [["NSExtension": ["NSExtensionPointIdentifier": "com.apple.usernotifications.service"]]]
        XCTAssertEqual(app.capabilities(), [], "an extension without the app group isn't set up")
        world.plugins = [AppWorld.service, AppWorld.content]
        app.install(keys: [], group: nil)
        await settle()
        let body = NetStub.bodies("/v1/sdk/addons").first
        XCTAssertEqual(body?["addon"] as? String, "rich_push")
        XCTAssertEqual(body?["version"] as? String, ClikgateRichPush.version)
        XCTAssertEqual(body?["app_version"] as? String, "3.4.1")
        XCTAssertEqual(body?["capabilities"] as? [String], ["big_image", "buttons", "carousel", "cleanup", "countdown", "progress"])
        XCTAssertEqual(Set(body?.keys.map { $0 } ?? []), ["addon", "version", "app_version", "capabilities"])
    }

    // MARK: Taps

    func testATapOnTheNotificationIsReportedAndOpensWhatTheDesignSays() async {
        app.install(keys: [], group: nil)
        drawn()
        var asked: [ClikgateRichPushAction] = []
        app.setHandler { asked.append($0); return true }
        XCTAssertTrue(app.handle(content(), action: UNNotificationDefaultActionIdentifier))
        XCTAssertEqual(asked.first?.kind, .deepLink)
        XCTAssertEqual(asked.first?.path, "/repay")
        XCTAssertEqual(asked.first?.data, ["amount": "5000"])
        await settle()
        let sent = (NetStub.bodies("/v1/sdk/rich-push/events").last?["events"] as? [[String: Any]]) ?? []
        XCTAssertEqual(sent.map { $0["type"] as? String }, ["rich_push_opened"])
        XCTAssertEqual(sent.first?["delivery_id"] as? String, delivery)
        XCTAssertEqual(events().count, 0, "sent and let go")
    }

    func testATapOnASlideNamesTheSlide() async {
        app.install(keys: [], group: nil)
        world.answer("/v1/sdk/rich-push/events", 500, "{}")
        drawn()
        store.write(["s": "s1", "at": world.now.timeIntervalSince1970 - 2], store.file("taps", group + ".json"))
        XCTAssertTrue(app.handle(content(), action: UNNotificationDefaultActionIdentifier))
        XCTAssertEqual(world.opened.map(\.absoluteString), ["https://shop.example.com/shoes"], "no handler: a web page is opened")
        XCTAssertEqual(events().first?["slide_id"] as? String, "s1")
        XCTAssertNil(store.read(store.file("taps", group + ".json")))
    }

    func testButtons() async {
        app.install(keys: [], group: nil)
        world.answer("/v1/sdk/rich-push/events", 500, "{}")
        drawn()
        var asked: [ClikgateRichPushAction] = []
        app.setHandler { asked.append($0); return false }
        XCTAssertTrue(app.handle(content(), action: "cg.b3"))
        XCTAssertTrue(app.handle(content(), action: "cg.b1"))
        XCTAssertTrue(app.handle(content(), action: "cg.b2"))
        let sent = events()
        XCTAssertEqual(Set(sent.compactMap { $0["button_id"] as? String }), ["b1", "b2", "b3"])
        XCTAssertEqual(sent.first { $0["button_id"] as? String == "b3" }?["answer"] as? String, "yes")
        XCTAssertEqual(asked.first?.answer, "yes")
        XCTAssertEqual(asked.first?.kind, .close)
        XCTAssertEqual(world.opened.map(\.absoluteString), ["https://pay.example.com/x"])
        // "Remind me later": the same notification again in a day, made on the phone
        XCTAssertEqual(world.added.count, 1)
        XCTAssertEqual(world.added.first?.identifier, group)
        XCTAssertEqual((world.added.first?.trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval, 86_400)
        XCTAssertEqual(world.added.first?.content.title, "Repayment due")
        // A button the design doesn't have does nothing
        XCTAssertTrue(app.handle(content(), action: "cg.b9"))
        XCTAssertEqual(events().count, 3)
    }

    func testSwipedAwayAndAPlainFallbacksOpen() async {
        app.install(keys: [], group: nil)
        world.answer("/v1/sdk/rich-push/events", 500, "{}")
        XCTAssertTrue(app.handle(content(), action: UNNotificationDismissActionIdentifier))
        var asked: [ClikgateRichPushAction] = []
        app.setHandler { asked.append($0); return true }
        XCTAssertTrue(app.handle(content(), action: UNNotificationDefaultActionIdentifier))
        XCTAssertEqual(Set(events().compactMap { $0["type"] as? String }), ["rich_push_dismissed", "rich_push_opened"])
        XCTAssertEqual(asked.first?.path, "/wallet", "the push's own link when no design was drawn")
        for event in events() {
            Sample.assertSendable(event)
            XCTAssertEqual(event["group"] as? String, group)
        }
    }

    func testOtherNotificationsAreNotOurs() {
        app.install(keys: [], group: nil)
        XCTAssertFalse(app.handle(content(["cg": ["t": "fp", "d": "pdl_x"]]), action: UNNotificationDefaultActionIdentifier))
        XCTAssertFalse(app.handle(content(["aps": ["alert": "hi"]]), action: UNNotificationDefaultActionIdentifier))
        XCTAssertFalse(app.cleanUp(["aps": ["content-available": 1]]) {})
    }

    // MARK: With what the service extension really drew

    /// Draws `one` as the service extension does, into the store the app reads.
    private func draw(_ one: Fixtures.Case) -> UNNotificationContent {
        let config = RichConfig(Sample.config(sdkKey: one.isTest ? "cg_sdk_test_abc" : "cg_sdk_live_abc"))!
        let push = RichPush.read(one.userInfo())!
        let message = try! RichDesign.check(one.answer, push: push, config: config, store: store, now: world.now)
        let model = try! RichDesign.model(message, push: push, languages: ["en"], now: world.now)
        store.write(model, store.shown(one.group))
        let content = UNMutableNotificationContent()
        content.title = (model["t"] as? String) ?? ""
        content.subtitle = "Today at 18:00"
        content.userInfo = one.userInfo()
        return content
    }

    func testTheButtonsOfARealDesignAreReportedWithItsIdsAndItsAbVersion() async {
        app.install(keys: [], group: nil)
        world.answer("/v1/sdk/rich-push/events", 500, "{}")
        let one = Fixtures.load("countdown_ab_b_own_server")
        let content = draw(one)
        var asked: [ClikgateRichPushAction] = []
        app.setHandler { asked.append($0); return true }
        for action in ["cg.pay", "cg.later-1", "cg.got", UNNotificationDefaultActionIdentifier, UNNotificationDismissActionIdentifier] {
            XCTAssertTrue(app.handle(content, action: action), action)
        }
        XCTAssertEqual(asked.map(\.kind), [.deepLink, .close, .close, .deepLink])
        XCTAssertEqual(asked.first?.path, "/repay")
        XCTAssertEqual(asked.map(\.buttonId), ["pay", "later-1", "got", nil])
        XCTAssertEqual(asked[2].answer, "received")
        let sent = events()
        XCTAssertEqual(sent.count, 5)
        for event in sent {
            Sample.assertSendable(event)
            XCTAssertEqual(event["design_id"] as? String, one.design)
            XCTAssertEqual(event["delivery_id"] as? String, one.delivery)
            XCTAssertEqual(event["group"] as? String, one.group)
            XCTAssertEqual(event["variant"] as? String, "b")
        }
        XCTAssertEqual(Set(sent.compactMap { $0["button_id"] as? String }), ["pay", "later-1", "got"])
        XCTAssertEqual(sent.first { $0["button_id"] as? String == "got" }?["answer"] as? String, "received")
        XCTAssertEqual(sent.filter { $0["answer"] != nil }.count, 1, "an answer only from an answer button")
    }

    func testRemindMeLaterIsHeldToThePushsEndTheCountdownsEndAndTheDesignsEnd() async throws {
        app.install(keys: [], group: nil)
        world.answer("/v1/sdk/rich-push/events", 500, "{}")
        // The fixtures' countdown ends in 6 hours and its push in 12: a reminder in 24 hours would come too late
        let countdown = draw(Sample.base)
        XCTAssertTrue(app.handle(countdown, action: "cg.later-1"))
        XCTAssertEqual(world.added.count, 0)
        XCTAssertEqual(events().compactMap { $0["button_id"] as? String }, ["later-1"], "the tap is still reported")
        // The carousel has no end but its design's own, 90 days on
        let carousel = Fixtures.load("carousel")
        XCTAssertTrue(app.handle(draw(carousel), action: "cg.later-1"))
        XCTAssertEqual(world.added.map(\.identifier), [carousel.group])
        XCTAssertEqual((world.added.first?.trigger as? UNTimeIntervalNotificationTrigger)?.timeInterval, 86_400)
        // Each end by itself
        let record = try XCTUnwrap(store.read(store.shown(carousel.group)))
        let content = UNMutableNotificationContent()
        content.subtitle = "Today at 18:00"
        let fire = world.now.timeIntervalSince1970 + 3_600
        for (key, value, added) in [("xe", fire, 1), ("na", fire - 1, 1), ("xe", fire + 1, 2), ("na", fire + 1, 3)] {
            var model = record
            model["xe"] = nil
            model["na"] = nil
            model[key] = value
            app.remind(content, model, hours: 1, store, world.now)
            XCTAssertEqual(world.added.count, added, "\(key) \(value - fire)")
        }
        var model = try XCTUnwrap(store.read(store.shown(Sample.group)))
        model["xe"] = nil
        model["e"] = fire
        app.remind(content, model, hours: 1, store, world.now)
        XCTAssertEqual(world.added.count, 3, "not at the countdown's end or after it")
        model["e"] = fire + 60
        app.remind(content, model, hours: 1, store, world.now)
        XCTAssertEqual(world.added.count, 4)
        XCTAssertEqual(world.added.last?.content.subtitle, "", "'Today at 18:00' isn't said again on another day")
    }

    func testARecordOfAnEarlierPushOfTheGroupIsNotThisNotifications() async {
        app.install(keys: [], group: nil)
        world.answer("/v1/sdk/rich-push/events", 500, "{}")
        drawn(["d": "pdl_" + String(repeating: "0", count: 26)])
        var asked: [ClikgateRichPushAction] = []
        app.setHandler { asked.append($0); return true }
        XCTAssertTrue(app.handle(content(), action: UNNotificationDefaultActionIdentifier))
        XCTAssertEqual(asked.first?.path, "/wallet", "the push's own link: nothing was drawn for this push")
        XCTAssertEqual(events().first?["delivery_id"] as? String, delivery)
        XCTAssertTrue(app.handle(content(), action: "cg.b1"))
        XCTAssertEqual(events().count, 1, "no button of another notification's design")
    }

    func testWithoutTheAppGroupATapIsTheAppsOwn() {
        let alone = RichApp(host: world.host)
        XCTAssertFalse(alone.handle(content(), action: UNNotificationDefaultActionIdentifier))
    }

    func testAPlainPushsAddressIsHandedToTheAppAndNeverOpened() async {
        app.install(keys: [], group: nil)
        world.answer("/v1/sdk/rich-push/events", 500, "{}")
        var asked: [ClikgateRichPushAction] = []
        app.setHandler { asked.append($0); return false }
        XCTAssertTrue(app.handle(content(Sample.push(extra: ["l": "myapp://wallet/7"])), action: UNNotificationDefaultActionIdentifier))
        XCTAssertEqual(asked.first?.kind, .deepLink)
        XCTAssertNil(asked.first?.path)
        XCTAssertEqual(asked.first?.url?.absoluteString, "myapp://wallet/7")
        XCTAssertEqual(world.opened, [])
    }

    // MARK: Clean-ups

    func testABackgroundCleanUpTakesTheNotificationDown() async {
        app.install(keys: [], group: nil)
        await settle()
        drawn()
        world.delivered = [(group, userInfo), ("other", ["aps": [:]])]
        let done = expectation(description: "done")
        XCTAssertTrue(app.cleanUp(["cg": ["t": "rpc", "g": group, "c": "dismiss", "m": design, "v": Sample.version]]) { done.fulfill() })
        await fulfillment(of: [done], timeout: 5)
        await settle()
        XCTAssertEqual(world.removed, [group])
        XCTAssertEqual(world.removedPending, [group], "a reminder that waits for its time is taken back too")
        XCTAssertNil(store.read(store.file("shown", group + ".json")))
        let sent = NetStub.bodies("/v1/sdk/rich-push/events").flatMap { ($0["events"] as? [[String: Any]]) ?? [] }
        XCTAssertEqual(sent.first { $0["type"] as? String == "rich_push_cleaned" }?["reason"] as? String, "dismiss")
    }

    func testTheCheckOnOpenAppliesEachCleanUpOnce() async {
        drawn()
        world.delivered = [(group, userInfo)]
        world.answer("/v1/sdk/rich-push/cleanups", 200, "{\"cleanups\":[{\"g\":\"\(group)\",\"c\":\"done\",\"m\":\"\(design)\",\"v\":1,\"a\":null}]}", ["ETag": "\"e1\""])
        app.install(keys: [], group: nil)
        await settle()
        XCTAssertEqual(world.removed, [group])
        XCTAssertEqual(world.added.map(\.content.title), ["Paid"], "set to its signed done words")
        XCTAssertEqual(world.added.first?.content.body, "Thank you")
        world.locked { world.now = world.now.addingTimeInterval(61) }
        refresh()
        XCTAssertEqual(world.added.count, 1, "not a second time")
        let asked = NetStub.asked("/v1/sdk/rich-push/cleanups")
        XCTAssertEqual(asked.last?.value(forHTTPHeaderField: "If-None-Match"), "\"e1\"")
    }

    func testTheApisOwnListOfCleanUpsIsApplied() async throws {
        let list = try XCTUnwrap(Fixtures.index["cleanups_list"] as? [String: Any])
        let done = Sample.base, down = Fixtures.load("big_image")
        _ = draw(done)
        _ = draw(down)
        world.delivered = [("a", done.userInfo()), ("b", down.userInfo(firebase: true))]
        world.answer(try XCTUnwrap(list["path"] as? String), 200, try XCTUnwrap(list["body_text"] as? String), ["ETag": (list["etag"] as? String) ?? ""])
        world.answer("/v1/sdk/rich-push/events", 500, "{}")
        app.install(keys: [], group: nil)
        await settle()
        XCTAssertEqual(Set(world.removed), ["a", "b"])
        XCTAssertEqual(Set(world.removedPending), [done.group, down.group])
        XCTAssertEqual(world.added.map(\.content.title), ["Paid"])
        XCTAssertEqual(world.added.first?.content.body, "Thank you, your payment arrived")
        let cleaned = events().filter { $0["type"] as? String == "rich_push_cleaned" }
        XCTAssertEqual(Set(cleaned.compactMap { $0["reason"] as? String }), ["done", "dismiss"])
        XCTAssertEqual(Set(cleaned.compactMap { $0["group"] as? String }), [done.group, down.group])
        cleaned.forEach { Sample.assertSendable($0) }
        world.locked { world.now = world.now.addingTimeInterval(61) }
        refresh()
        XCTAssertEqual(NetStub.asked("/v1/sdk/rich-push/cleanups").last?.value(forHTTPHeaderField: "If-None-Match"), list["etag"] as? String)
    }

    func testABackgroundCleanUpOfEachSenderTakesTheNotificationDown() async {
        let one = Fixtures.load("big_image")
        app.install(keys: [], group: nil)
        await settle()
        for firebase in [false, true] {
            world.locked { world.removed = [] }
            _ = draw(one)
            world.delivered = [("shown", one.userInfo(firebase: firebase))]
            let done = expectation(description: "done")
            XCTAssertTrue(app.cleanUp(one.cleanUp(firebase: firebase) ?? [:]) {
                XCTAssertTrue(Thread.isMainThread)
                done.fulfill()
            })
            await fulfillment(of: [done], timeout: 5)
            XCTAssertEqual(world.removed, ["shown"])
            XCTAssertNil(store.read(store.shown(one.group)))
        }
    }

    // MARK: Calls

    private func count(_ path: String) -> Int { NetStub.asked(path).count }

    func testARoundOfCallsAMinuteAtMost() async {
        app.install(keys: [], group: nil)
        await settle()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 1)
        refresh()
        refresh()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 1, "the app came to the front again at once")
        world.locked { world.now = world.now.addingTimeInterval(61) }
        refresh()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 2)
    }

    func testAfterAFailedCallItWaitsLongerEachTime() async {
        world.answer("/v1/sdk/rich-push/cleanups", 500, "{}")
        app.install(keys: [], group: nil)
        await settle()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 1)
        XCTAssertEqual(count("/v1/sdk/rich-push/designs"), 0, "nothing more in a round that failed")
        // 60 s after the first failure, 120 s after the second, 240 s after the third
        for (wait, calls) in [(59.0, 1), (2, 2), (119, 2), (2, 3), (239, 3), (2, 4)] {
            world.locked { world.now = world.now.addingTimeInterval(wait) }
            refresh()
            XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), calls, "after \(wait) s more")
        }
        // A tap's event waits too: nothing is sent while the wait runs
        drawn()
        let content = UNMutableNotificationContent()
        content.userInfo = userInfo
        XCTAssertTrue(app.handle(content, action: UNNotificationDefaultActionIdentifier))
        await settle()
        XCTAssertEqual(count("/v1/sdk/rich-push/events"), 0)
        XCTAssertEqual(events().count, 1, "kept for later")
        // It works again: the next round is a minute later, as before
        world.locked {
            world.answer("/v1/sdk/rich-push/cleanups", 200, "{\"cleanups\":[]}")
            world.now = world.now.addingTimeInterval(481)
        }
        refresh()
        XCTAssertEqual(count("/v1/sdk/rich-push/events"), 1)
        XCTAssertEqual(events().count, 0)
        world.locked { world.now = world.now.addingTimeInterval(61) }
        refresh()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 6)
    }

    func testRetryAfterIsKeptToAQuarterOfAnHourAndSwitchedOffWaitsAnHour() async {
        world.answer("/v1/sdk/rich-push/cleanups", 429, "{}", ["Retry-After": "86400"])
        app.install(keys: [], group: nil)
        await settle()
        world.locked { world.now = world.now.addingTimeInterval(899) }
        refresh()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 1)
        world.locked { world.now = world.now.addingTimeInterval(2); world.answer("/v1/sdk/rich-push/cleanups", 403, "{\"error\":{\"code\":\"rich_push_unavailable\"}}") }
        refresh()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 2)
        world.locked { world.now = world.now.addingTimeInterval(3_599) }
        refresh()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 2)
        world.locked { world.now = world.now.addingTimeInterval(2) }
        refresh()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 3)
    }

    private let other = "iam_" + String(repeating: "9", count: 26), unsigned = "iam_" + String(repeating: "8", count: 26)

    func testDesignsThePhoneDoesNotHoldAreFetchedCheckedAndKeptOnOpen() async {
        // (A design was asked for again a moment ago: this open only fetches what the phone doesn't hold)
        store.write(["at": world.now.timeIntervalSince1970 - 10], store.file("", "designs.json"))
        store.write(["kept": true], store.design(design, 1, nil))
        store.write(["kept": true], store.design("iam_" + String(repeating: "7", count: 26), 1, nil))
        world.answer("/v1/sdk/rich-push/designs", 200, "{\"designs\":[{\"id\":\"\(design)\",\"version\":1,\"variants\":[]},{\"id\":\"\(other)\",\"version\":2,\"variants\":[\"a\"]},{\"id\":\"\(unsigned)\",\"version\":1},{\"id\":\"../x\",\"version\":1}]}", ["ETag": "\"d1\""])
        let signed = Sample.answer(Sample.document(Sample.message(), ["message_id": other, "version": 2, "variant": "a"]))
        world.answer("/v1/sdk/rich-push/designs/" + other, 200, String(decoding: signed, as: UTF8.self))
        world.answer("/v1/sdk/rich-push/designs/" + unsigned, 200, "{\"id\":\"\(unsigned)\",\"signed\":\"{}\",\"signatures\":[]}")
        app.install(keys: Fixtures.keys, group: nil)
        await settle()
        let asked = NetStub.asked("/v1/sdk/rich-push/designs/" + other)
        XCTAssertEqual(asked.compactMap { $0.url?.query }, ["v=2&a=a"])
        XCTAssertTrue(asked.allSatisfy { !$0.allowsConstrainedNetworkAccess }, "not in Low Data Mode")
        XCTAssertEqual(count("/v1/sdk/rich-push/designs/" + design), 0, "held already")
        XCTAssertNotNil(store.read(store.design(other, 2, "a")), "checked and kept")
        XCTAssertEqual(count("/v1/sdk/rich-push/designs/" + unsigned), 1)
        XCTAssertNil(store.read(store.design(unsigned, 1, nil)), "one that doesn't pass its check isn't kept")
        XCTAssertEqual(store.read(store.design(design, 1, nil))?["kept"] as? Bool, true)
        XCTAssertEqual(store.files(store.file("designs", "")).count, 2, "one Clikgate no longer lists isn't kept")
        world.locked { world.now = world.now.addingTimeInterval(61) }
        refresh()
        XCTAssertEqual(NetStub.asked("/v1/sdk/rich-push/designs").last?.value(forHTTPHeaderField: "If-None-Match"), "\"d1\"")
        XCTAssertEqual(count("/v1/sdk/rich-push/designs/" + other), 1, "held now")
    }

    func testTheApisOwnListOfDesignsIsFetchedWhole() async throws {
        let list = try XCTUnwrap(Fixtures.index["designs_list"] as? [String: Any])
        world.answer(try XCTUnwrap(list["path"] as? String), 200, try XCTUnwrap(list["body_text"] as? String), ["ETag": (list["etag"] as? String) ?? ""])
        let live = Fixtures.all.filter { ((list["body_text"] as? String) ?? "").contains($0.design) && $0.expected == "rich" }
        for one in live { world.answer(one.path, 200, String(decoding: one.answer, as: UTF8.self)) }
        app.install(keys: Fixtures.keys, group: nil)
        await settle()
        XCTAssertEqual(live.count, 8)
        for one in live {
            XCTAssertTrue(NetStub.asked(one.path).contains { $0.url?.query == one.query }, one.name)
            XCTAssertEqual(try? Data(contentsOf: store.design(one.design, one.version, one.variant)), one.answer, one.name + ": kept as it was answered")
        }
        // (The A/B design's other version is asked for too; the fixtures hold only version b's answer)
        XCTAssertEqual(store.files(store.file("designs", "")).count, 8)
        XCTAssertEqual(store.read(store.file("", "designs.json"))?["etag"] as? String, list["etag"] as? String)
    }

    func testOneDesignAnHourIsAskedForAgainSoTheRevokedKeysAreHeard() async throws {
        let one = Fixtures.load("progress_key_revoked_backup_signed"), after = try XCTUnwrap(one.afterRevocation)
        store.write(one.answer, store.design(one.design, one.version, nil))
        world.answer("/v1/sdk/rich-push/designs", 200, "{\"designs\":[{\"id\":\"\(one.design)\",\"version\":\(one.version),\"variants\":[]}]}", ["ETag": "\"d1\""])
        world.answer(one.path, after.status, String(decoding: after.body, as: UTF8.self))
        app.install(keys: Fixtures.keys, group: nil)
        await settle()
        XCTAssertEqual(count(one.path), 1, "asked for although it is kept")
        XCTAssertNil(NetStub.asked("/v1/sdk/rich-push/designs").first?.value(forHTTPHeaderField: "If-None-Match"))
        XCTAssertTrue(store.isRevoked(Vectors.id("ed25519 live key 1")), "the phone heard of the revoked key")
        // Not again within the hour, and the list is asked for "if it changed" again
        world.locked { world.now = world.now.addingTimeInterval(61) }
        refresh()
        XCTAssertEqual(count(one.path), 1)
        XCTAssertEqual(NetStub.asked("/v1/sdk/rich-push/designs").last?.value(forHTTPHeaderField: "If-None-Match"), "\"d1\"")
        world.locked { world.now = world.now.addingTimeInterval(3_600) }
        refresh()
        XCTAssertEqual(count(one.path), 2)
    }

    func testACleanUpOfANotificationThatIsNotShownDoesNothing() async {
        drawn()
        app.apply(group, done: true, store)
        XCTAssertEqual(world.added.count, 0)
        XCTAssertEqual(world.removed, [])
        XCTAssertEqual(events().count, 0)
    }
}

final class AddOnReportTests: XCTestCase {
    private var world = AppWorld()
    private var store: RichStore { RichStore(root: world.root) }
    private let config = RichConfig(Sample.config())!

    private func report(_ capabilities: [String], version: String = "1.0.0") {
        AddOnReport(addon: "rich_push", version: version, file: store.file("", "addon.json"), store: store, host: world.reportHost)
            .reportIfDue(capabilities, config, world.loader)
    }

    override func setUp() {
        super.setUp()
        NetStub.reset()
        world = AppWorld()
        world.answer("/v1/sdk/addons", 200, "{\"ok\":true,\"recorded\":true,\"report_again_after_seconds\":2592000}")
    }

    private var calls: Int { NetStub.paths().count }

    func testReportsOncePerAppAndAddOnVersion() {
        report(["countdown", "big_image"])
        report(["big_image", "countdown"])
        XCTAssertEqual(calls, 1)
        let request = NetStub.requests[0]
        XCTAssertEqual(request.value(forHTTPHeaderField: "Clikgate-Installation-Id"), "0b0e7a2c-1111-4222-8333-444455556666")
        XCTAssertNil(request.value(forHTTPHeaderField: "Clikgate-Identity-Token"))
        world.locked { world.appVersion = "3.5.0" }
        report(["big_image", "countdown"])
        XCTAssertEqual(calls, 2, "the app was updated")
        report(["big_image", "countdown", "carousel"])
        XCTAssertEqual(calls, 3, "it can draw something more")
        report(["big_image", "countdown", "carousel"], version: "1.1.0")
        XCTAssertEqual(calls, 4, "the add-on was updated")
        world.locked { world.now = world.now.addingTimeInterval(2_592_000 - 10) }
        report(["big_image", "countdown", "carousel"], version: "1.1.0")
        XCTAssertEqual(calls, 4)
        world.locked { world.now = world.now.addingTimeInterval(20) }
        report(["big_image", "countdown", "carousel"], version: "1.1.0")
        XCTAssertEqual(calls, 5, "again after the time the server named")
    }

    func testAKeyClikgateRefusesWaitsAnHourBeforeTheNextReport() {
        world.answer("/v1/sdk/addons", 401, "{\"error\":{\"code\":\"invalid_sdk_key\"}}")
        report(["countdown"])
        XCTAssertEqual(world.reported, ["invalid_sdk_key"])
        world.locked { world.now = world.now.addingTimeInterval(3_590) }
        report(["countdown"])
        XCTAssertEqual(calls, 1, "not after a minute: an hour")
        world.locked { world.now = world.now.addingTimeInterval(20) }
        report(["countdown"])
        XCTAssertEqual(calls, 2)
    }

    func testAnUnknownInstallationOrAFailureIsNotRememberedAndWaits() {
        world.answer("/v1/sdk/addons", 404, "{\"error\":{\"code\":\"installation_unknown\"}}")
        report(["countdown"])
        report(["countdown"])
        XCTAssertEqual(calls, 1, "no second attempt straight away")
        XCTAssertEqual(world.reported, ["installation_unknown"], "the SDK is told, as for its own calls")
        world.locked { world.now = world.now.addingTimeInterval(61) }
        world.answer("/v1/sdk/addons", 503, "{}", ["Retry-After": "600"])
        report(["countdown"])
        XCTAssertEqual(calls, 2)
        world.locked { world.now = world.now.addingTimeInterval(300) }
        report(["countdown"])
        XCTAssertEqual(calls, 2, "as long as the server asked")
        world.locked { world.now = world.now.addingTimeInterval(301) }
        world.answer("/v1/sdk/addons", 200, "{\"ok\":true,\"recorded\":false}")
        report(["countdown"])
        report(["countdown"])
        XCTAssertEqual(calls, 3, "recorded or not, a 200 is remembered")
    }
}
