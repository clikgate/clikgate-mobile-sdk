import XCTest
@preconcurrency import UserNotifications
@_spi(ClikgateEngage) import Clikgate
@testable import ClikgateRichPush

/// What the tests' Clikgate answers and what the app's side did to the phone's notifications.
final class AppWorld: @unchecked Sendable {
    let lock = NSLock()
    var answers: [String: (Int, String, [String: String])] = [:]
    var requests: [URLRequest] = []
    var error: ClikgateError?
    var now = Date(timeIntervalSince1970: 1_798_000_000)
    var appVersion = "3.4.1"
    var delivered: [(String, [AnyHashable: Any])] = []
    var removed: [String] = []
    var added: [UNNotificationRequest] = []
    var categories: [UNNotificationCategory] = []
    var opened: [URL] = []
    var plugins: [[String: Any]] = []
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("cg-richapp-" + UUID().uuidString)

    func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    var context: ClikgateRequestContext {
        ClikgateRequestContext(installationId: "0b0e7a2c-1111-4222-8333-444455556666", sdkKey: "cg_sdk_live_abc", environment: "production",
                               apiBaseUrl: URL(string: "https://sdk.example.test")!, identityToken: "secret-token", customerUserId: "user_8841",
                               sdkVersion: "ios/2.3.0", nativeSdkVersion: nil)
    }

    var reportHost: AddOnReport.Host {
        AddOnReport.Host(
            context: { [self] in
                if let error = locked({ self.error }) { throw error }
                return context
            },
            transport: { [self] req in
                locked {
                    requests.append(req)
                    let (status, body, headers) = answers[req.url?.path ?? ""] ?? (500, "{}", [:])
                    return (Data(body.utf8), HTTPURLResponse(url: req.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
                }
            },
            report: { _ in }, installed: {}, now: { [self] in locked { now } }, appVersion: { [self] in locked { appVersion } })
    }

    var host: RichApp.Host {
        let report = reportHost
        return RichApp.Host(
            root: { [root] _ in root }, context: report.context, installed: {}, transport: report.transport, now: report.now,
            plugins: { [self] in locked { plugins } }, appId: { "com.payease.app" }, languages: { ["en-NG", "en"] },
            delivered: { [self] in locked { delivered } }, remove: { [self] ids in locked { removed += ids } },
            add: { [self] request in locked { added.append(request) } }, register: { [self] all in locked { categories += all } },
            open: { [self] url in locked { opened.append(url) } }, observe: { _ in }, report: report)
    }

    func bodies(_ path: String) -> [[String: Any]] {
        locked { requests.filter { $0.url?.path == path }.compactMap { ($0.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] } }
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
    private var store: Store { Store(root: world.root) }
    private let group = "rpg_01JE0000000000000000000002", design = "rpd_01JE0000000000000000000001", delivery = "pdl_01JE0000000000000000000003"

    override func setUp() async throws {
        world = AppWorld()
        world.plugins = [AppWorld.service, AppWorld.content]
        world.answers["/v1/sdk/addons"] = (200, "{\"ok\":true,\"recorded\":true,\"report_again_after_seconds\":2592000}", [:])
        world.answers["/v1/sdk/rich-push/cleanups"] = (200, "{\"cleanups\":[]}", [:])
        world.answers["/v1/sdk/rich-push/events"] = (200, "{\"accepted\":1}", [:])
        world.answers["/v1/sdk/rich-push/designs"] = (200, "{\"designs\":[]}", [:])
        app = RichApp(host: world.host)
    }

    private var userInfo: [AnyHashable: Any] {
        ["cg": ["t": "rp", "d": delivery, "m": design, "v": 3, "g": group, "l": "/wallet"]]
    }

    private func content(_ info: [AnyHashable: Any]? = nil) -> UNNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = "Repayment due"
        content.userInfo = info ?? userInfo
        return content
    }

    /// What the service extension keeps for a drawn notification.
    private func drawn(_ extra: [String: Any] = [:]) {
        var model: [String: Any] = ["m": design, "v": 3, "d": delivery, "g": group, "k": 3, "t": "Repayment due", "dt": "Paid", "db": "Thank you",
                                    "x": ["k": "deep_link", "p": "/repay", "q": ["amount": "5000"]],
                                    "s": [["i": "s1", "t": "Shoes", "x": ["k": "web", "u": "https://shop.example.com/shoes"]]],
                                    "a": [["i": "b1", "t": "Pay now", "k": "open", "x": ["k": "web", "u": "https://pay.example.com/x"]],
                                          ["i": "b2", "t": "Tomorrow", "k": "remind_later", "h": 24],
                                          ["i": "b3", "t": "Yes", "k": "answer", "w": "yes"]]]
        for (key, value) in extra { model[key] = value }
        store.write(model, store.file("shown", group + ".json"))
    }

    private func events() -> [[String: Any]] { store.files("events").compactMap { store.read($0) } }

    private func settle() async {
        for _ in 0..<20 { await Task.yield(); try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    // MARK: Start

    func testInstallLeavesTheExtensionsWhatTheyNeedAndNothingAboutThePerson() async {
        XCTAssertTrue(app.install(keys: ["cgpk_live_x"], group: nil))
        await settle()
        let config = store.read(store.file("", "config.json"))
        XCTAssertEqual(config?["key"] as? String, "cg_sdk_live_abc")
        XCTAssertEqual(config?["inst"] as? String, "0b0e7a2c-1111-4222-8333-444455556666")
        XCTAssertEqual(config?["keys"] as? [String], ["cgpk_live_x"])
        XCTAssertEqual(config?["app"] as? String, "com.payease.app")
        XCTAssertFalse("\(config ?? [:])".contains("secret-token"))
        XCTAssertFalse("\(config ?? [:])".contains("user_8841"))
        XCTAssertEqual(Set(world.categories.map(\.identifier)), Set(RichApp.categories))
        XCTAssertTrue(world.categories.allSatisfy { $0.options.contains(.customDismissAction) })
        for request in world.requests { XCTAssertNil(request.value(forHTTPHeaderField: "Clikgate-Identity-Token")) }
    }

    func testAfterAnOptOutTheExtensionsAreLeftNothing() async {
        app.install(keys: [], group: nil)
        await settle()
        XCTAssertNotNil(store.read(store.file("", "config.json")))
        world.locked { world.error = ClikgateError(code: ClikgateError.optedOut, message: "") }
        await app.refresh()
        XCTAssertNil(store.read(store.file("", "config.json")))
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
        let body = world.bodies("/v1/sdk/addons").first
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
        let sent = (world.bodies("/v1/sdk/rich-push/events").last?["events"] as? [[String: Any]]) ?? []
        XCTAssertEqual(sent.map { $0["type"] as? String }, ["rich_push_opened"])
        XCTAssertEqual(sent.first?["delivery_id"] as? String, delivery)
        XCTAssertEqual(events().count, 0, "sent and let go")
    }

    func testATapOnASlideNamesTheSlide() async {
        app.install(keys: [], group: nil)
        world.answers["/v1/sdk/rich-push/events"] = (500, "{}", [:])
        drawn()
        store.write(["s": "s1", "at": world.now.timeIntervalSince1970 - 2], store.file("taps", group + ".json"))
        XCTAssertTrue(app.handle(content(), action: UNNotificationDefaultActionIdentifier))
        XCTAssertEqual(world.opened.map(\.absoluteString), ["https://shop.example.com/shoes"], "no handler: a web page is opened")
        XCTAssertEqual(events().first?["slide_id"] as? String, "s1")
        XCTAssertNil(store.read(store.file("taps", group + ".json")))
    }

    func testButtons() async {
        app.install(keys: [], group: nil)
        world.answers["/v1/sdk/rich-push/events"] = (500, "{}", [:])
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
        world.answers["/v1/sdk/rich-push/events"] = (500, "{}", [:])
        XCTAssertTrue(app.handle(content(), action: UNNotificationDismissActionIdentifier))
        var asked: [ClikgateRichPushAction] = []
        app.setHandler { asked.append($0); return true }
        XCTAssertTrue(app.handle(content(), action: UNNotificationDefaultActionIdentifier))
        XCTAssertEqual(Set(events().compactMap { $0["type"] as? String }), ["rich_push_dismissed", "rich_push_opened"])
        XCTAssertEqual(asked.first?.path, "/wallet", "the push's own link when no design was drawn")
        let allowed: Set<String> = ["event_id", "type", "delivery_id", "design_id", "version", "variant", "at", "button_id", "slide_id", "answer", "reason"]
        for event in events() { XCTAssertTrue(Set(event.keys).isSubset(of: allowed)) }
    }

    func testOtherNotificationsAreNotOurs() {
        app.install(keys: [], group: nil)
        XCTAssertFalse(app.handle(content(["cg": ["t": "fp", "d": "pdl_x"]]), action: UNNotificationDefaultActionIdentifier))
        XCTAssertFalse(app.handle(content(["aps": ["alert": "hi"]]), action: UNNotificationDefaultActionIdentifier))
        XCTAssertFalse(app.cleanUp(["aps": ["content-available": 1]]) {})
    }

    // MARK: Clean-ups

    func testABackgroundCleanUpTakesTheNotificationDown() async {
        app.install(keys: [], group: nil)
        await settle()
        drawn()
        world.delivered = [(group, userInfo), ("other", ["aps": [:]])]
        let done = expectation(description: "done")
        XCTAssertTrue(app.cleanUp(["cg": ["t": "rpc", "g": group, "c": "dismiss", "m": design, "v": 3]]) { done.fulfill() })
        await fulfillment(of: [done], timeout: 5)
        XCTAssertEqual(world.removed, [group])
        XCTAssertNil(store.read(store.file("shown", group + ".json")))
        let sent = world.bodies("/v1/sdk/rich-push/events").flatMap { ($0["events"] as? [[String: Any]]) ?? [] }
        XCTAssertEqual(sent.first { $0["type"] as? String == "rich_push_cleaned" }?["reason"] as? String, "dismiss")
    }

    func testTheCheckOnOpenAppliesEachCleanUpOnce() async {
        drawn()
        world.delivered = [(group, userInfo)]
        world.answers["/v1/sdk/rich-push/cleanups"] = (200, "{\"cleanups\":[{\"g\":\"\(group)\",\"c\":\"done\",\"m\":\"\(design)\",\"v\":3,\"a\":null}]}", ["ETag": "\"e1\""])
        app.install(keys: [], group: nil)
        await settle()
        XCTAssertEqual(world.removed, [group])
        XCTAssertEqual(world.added.map(\.content.title), ["Paid"], "set to its signed done words")
        XCTAssertEqual(world.added.first?.content.body, "Thank you")
        world.locked { world.now = world.now.addingTimeInterval(61) }
        await app.refresh()
        XCTAssertEqual(world.added.count, 1, "not a second time")
        let asked = world.locked { world.requests.filter { $0.url?.path == "/v1/sdk/rich-push/cleanups" } }
        XCTAssertEqual(asked.last?.value(forHTTPHeaderField: "If-None-Match"), "\"e1\"")
    }

    // MARK: Calls

    private func count(_ path: String) -> Int { world.locked { world.requests.filter { $0.url?.path == path }.count } }

    func testARoundOfCallsAMinuteAtMost() async {
        app.install(keys: [], group: nil)
        await settle()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 1)
        await app.refresh()
        await app.refresh()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 1, "the app came to the front again at once")
        world.locked { world.now = world.now.addingTimeInterval(61) }
        await app.refresh()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 2)
    }

    func testAfterAFailedCallItWaitsLongerEachTime() async {
        world.answers["/v1/sdk/rich-push/cleanups"] = (500, "{}", [:])
        app.install(keys: [], group: nil)
        await settle()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 1)
        XCTAssertEqual(count("/v1/sdk/rich-push/designs"), 0, "nothing more in a round that failed")
        // 60 s after the first failure, 120 s after the second, 240 s after the third
        for (wait, calls) in [(59.0, 1), (2, 2), (119, 2), (2, 3), (239, 3), (2, 4)] {
            world.locked { world.now = world.now.addingTimeInterval(wait) }
            await app.refresh()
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
            world.answers["/v1/sdk/rich-push/cleanups"] = (200, "{\"cleanups\":[]}", [:])
            world.now = world.now.addingTimeInterval(481)
        }
        await app.refresh()
        XCTAssertEqual(count("/v1/sdk/rich-push/events"), 1)
        XCTAssertEqual(events().count, 0)
        world.locked { world.now = world.now.addingTimeInterval(61) }
        await app.refresh()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 6)
    }

    func testRetryAfterIsKeptToAQuarterOfAnHourAndSwitchedOffWaitsAnHour() async {
        world.answers["/v1/sdk/rich-push/cleanups"] = (429, "{}", ["Retry-After": "86400"])
        app.install(keys: [], group: nil)
        await settle()
        world.locked { world.now = world.now.addingTimeInterval(899) }
        await app.refresh()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 1)
        world.locked { world.now = world.now.addingTimeInterval(2); world.answers["/v1/sdk/rich-push/cleanups"] = (403, "{\"error\":{\"code\":\"rich_push_unavailable\"}}", [:]) }
        await app.refresh()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 2)
        world.locked { world.now = world.now.addingTimeInterval(3_599) }
        await app.refresh()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 2)
        world.locked { world.now = world.now.addingTimeInterval(2) }
        await app.refresh()
        XCTAssertEqual(count("/v1/sdk/rich-push/cleanups"), 3)
    }

    func testDesignsThePhoneDoesNotHoldAreFetchedOnOpen() async {
        let other = "rpd_01JE0000000000000000000009"
        store.write(["kept": true], store.file("designs", "\(design).3.-.json"))
        world.answers["/v1/sdk/rich-push/designs"] = (200, "{\"designs\":[{\"id\":\"\(design)\",\"version\":3,\"variants\":[]},{\"id\":\"\(other)\",\"version\":2,\"variants\":[\"a\",\"b\"]},{\"id\":\"../x\",\"version\":1}]}", ["ETag": "\"d1\""])
        world.answers["/v1/sdk/rich-push/designs/" + other] = (200, "{\"id\":\"\(other)\",\"signed\":\"{}\"}", [:])
        app.install(keys: [], group: nil)
        await settle()
        let asked = world.locked { world.requests.filter { $0.url?.path == "/v1/sdk/rich-push/designs/" + other } }
        XCTAssertEqual(asked.compactMap { $0.url?.query }.sorted(), ["v=2&a=a", "v=2&a=b"])
        XCTAssertTrue(asked.allSatisfy { !$0.allowsConstrainedNetworkAccess }, "not in Low Data Mode")
        XCTAssertEqual(count("/v1/sdk/rich-push/designs/" + design), 0, "held already")
        XCTAssertNotNil(store.read(store.file("designs", "\(other).2.a.json")))
        XCTAssertNotNil(store.read(store.file("designs", "\(other).2.b.json")))
        XCTAssertEqual(store.read(store.file("designs", "\(design).3.-.json"))?["kept"] as? Bool, true)
        world.locked { world.now = world.now.addingTimeInterval(61) }
        await app.refresh()
        let lists = world.locked { world.requests.filter { $0.url?.path == "/v1/sdk/rich-push/designs" } }
        XCTAssertEqual(lists.last?.value(forHTTPHeaderField: "If-None-Match"), "\"d1\"")
        XCTAssertEqual(count("/v1/sdk/rich-push/designs/" + other), 2, "held now")
    }

    func testACleanUpOfANotificationThatIsNotShownDoesNothing() async {
        drawn()
        await app.apply(group, done: true, store)
        XCTAssertEqual(world.added.count, 0)
        XCTAssertEqual(world.removed, [])
        XCTAssertEqual(events().count, 0)
    }
}

final class AddOnReportTests: XCTestCase {
    private var world = AppWorld()
    private var file: URL { world.root.appendingPathComponent("addon.json") }
    private var report: AddOnReport { AddOnReport(addon: "rich_push", version: "1.0.0", file: file, host: world.reportHost) }

    override func setUp() {
        super.setUp()
        world = AppWorld()
        world.answers["/v1/sdk/addons"] = (200, "{\"ok\":true,\"recorded\":true,\"report_again_after_seconds\":2592000}", [:])
    }

    private var calls: Int { world.locked { world.requests.count } }

    func testReportsOncePerAppAndAddOnVersion() async {
        await report.reportIfDue(["countdown", "big_image"])
        await report.reportIfDue(["big_image", "countdown"])
        XCTAssertEqual(calls, 1)
        let request = world.requests[0]
        XCTAssertEqual(request.value(forHTTPHeaderField: "Clikgate-Installation-Id"), "0b0e7a2c-1111-4222-8333-444455556666")
        XCTAssertNil(request.value(forHTTPHeaderField: "Clikgate-Identity-Token"))
        world.locked { world.appVersion = "3.5.0" }
        await report.reportIfDue(["big_image", "countdown"])
        XCTAssertEqual(calls, 2, "the app was updated")
        await report.reportIfDue(["big_image", "countdown", "carousel"])
        XCTAssertEqual(calls, 3, "it can draw something more")
        await AddOnReport(addon: "rich_push", version: "1.1.0", file: file, host: world.reportHost).reportIfDue(["big_image", "countdown", "carousel"])
        XCTAssertEqual(calls, 4, "the add-on was updated")
        world.locked { world.now = world.now.addingTimeInterval(2_592_000 - 10) }
        await AddOnReport(addon: "rich_push", version: "1.1.0", file: file, host: world.reportHost).reportIfDue(["big_image", "countdown", "carousel"])
        XCTAssertEqual(calls, 4)
        world.locked { world.now = world.now.addingTimeInterval(20) }
        await AddOnReport(addon: "rich_push", version: "1.1.0", file: file, host: world.reportHost).reportIfDue(["big_image", "countdown", "carousel"])
        XCTAssertEqual(calls, 5, "again after the time the server named")
    }

    func testAnUnknownInstallationOrAFailureIsNotRememberedAndWaits() async {
        world.answers["/v1/sdk/addons"] = (404, "{\"error\":{\"code\":\"installation_unknown\"}}", [:])
        await report.reportIfDue(["countdown"])
        await report.reportIfDue(["countdown"])
        XCTAssertEqual(calls, 1, "no second attempt straight away")
        world.locked { world.now = world.now.addingTimeInterval(61) }
        world.answers["/v1/sdk/addons"] = (503, "{}", ["Retry-After": "600"])
        await report.reportIfDue(["countdown"])
        XCTAssertEqual(calls, 2)
        world.locked { world.now = world.now.addingTimeInterval(300) }
        await report.reportIfDue(["countdown"])
        XCTAssertEqual(calls, 2, "as long as the server asked")
        world.locked { world.now = world.now.addingTimeInterval(301) }
        world.answers["/v1/sdk/addons"] = (200, "{\"ok\":true,\"recorded\":false}", [:])
        await report.reportIfDue(["countdown"])
        await report.reportIfDue(["countdown"])
        XCTAssertEqual(calls, 3, "recorded or not, a 200 is remembered")
    }

    func testNothingIsSentWhenTheSdkMayNotCall() async {
        world.error = ClikgateError(code: ClikgateError.optedOut, message: "")
        await report.reportIfDue(["countdown"])
        XCTAssertEqual(calls, 0)
    }
}
