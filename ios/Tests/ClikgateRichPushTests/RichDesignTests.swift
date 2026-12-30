import XCTest
@testable @_spi(ClikgateRichPush) import ClikgateRichPushService

final class RichDesignTests: XCTestCase {
    private var store = Sample.store()
    private var config: RichConfig { RichConfig(store.config)! }

    override func setUp() { super.setUp(); store = Sample.store() }

    private func push(_ values: [String: Any] = ["ends_at": 1_798_003_600]) -> [String: Any] {
        RichPush.read(Sample.push(values))!
    }

    private func reason(_ work: () throws -> Any) -> String? {
        do { _ = try work(); return nil } catch { return (error as? RichFailure)?.reason ?? "other" }
    }

    private func check(_ document: [String: Any], key: String = "ed25519 live key 1", revocations: [[String: Any]] = []) -> String? {
        reason { try RichDesign.check(Sample.answer(document, key: key, revocations: revocations), push: push(), config: config, store: store, now: Sample.now) }
    }

    // MARK: The push's keys

    func testReadsBothFormsOfAPush() {
        let apns = RichPush.read(Sample.push(["progress": 40], extra: ["a": "b", "e": 1_798_761_600]))
        XCTAssertEqual(apns?["m"] as? String, Sample.design)
        XCTAssertEqual(apns?["v"] as? Int, 3)
        XCTAssertEqual(apns?["a"] as? String, "b")
        XCTAssertEqual(apns?["e"] as? Int, 1_798_761_600)
        let fcm = RichPush.read(["cg_t": "rp", "cg_d": Sample.delivery, "cg_m": Sample.design, "cg_v": "3", "cg_g": Sample.group,
                                 "cg_x": "{\"progress\":40}"])
        XCTAssertEqual(fcm?["v"] as? Int, 3)
        XCTAssertEqual((fcm?["x"] as? [String: Any])?["progress"] as? Int, 40)
    }

    func testOtherPushesAndBadIdsAreNotRichPushes() {
        XCTAssertNil(RichPush.read(["cg": ["t": "fp", "d": "pdl_x"]]))
        XCTAssertNil(RichPush.read(["aps": ["alert": "hi"]]))
        XCTAssertNil(RichPush.read(["cg": ["t": "rp", "m": "rpd_../../etc", "v": 3, "g": Sample.group]]))
        XCTAssertNil(RichPush.read(["cg": ["t": "rp", "m": Sample.design, "v": 0, "g": Sample.group]]))
        XCTAssertNil(RichPush.read(["cg": ["t": "rp", "m": Sample.design, "v": 3, "g": "rpg_short"]]))
    }

    func testValuesOverTheSizeAreAllIgnored() {
        let long = String(repeating: "9", count: 600)
        XCTAssertEqual((RichPush.read(Sample.push(["reward_amount": long]))?["x"] as? [String: Any])?.count, 0)
        let fcm = RichPush.read(["cg_t": "rp", "cg_m": Sample.design, "cg_v": "3", "cg_g": Sample.group, "cg_x": "{\"reward_amount\":\"\(long)\"}"])
        XCTAssertEqual((fcm?["x"] as? [String: Any])?.count, 0)
    }

    // MARK: The check

    func testASignedDesignForThisAppPasses() {
        XCTAssertNil(check(Sample.document(Sample.message())))
        XCTAssertNil(check(Sample.document(Sample.message(), ["apps": "all"])))
    }

    func testEveryWayADesignIsNotTheOrganisationsOwnIsRefused() {
        let message = Sample.message()
        // Signed by a key the app doesn't have, by a test key for Live, by a backup key (accepted: it signs Live too)
        XCTAssertEqual(check(Sample.document(message), key: "ed25519 live key 2"), "signature_invalid")
        XCTAssertEqual(check(Sample.document(message), key: "ed25519 test key 1"), "signature_invalid")
        XCTAssertNil(check(Sample.document(message), key: "ed25519 backup key 1"))
        // An in-app message can't be drawn as a push; nor another design, version, variant or mode; nor a preview
        XCTAssertEqual(check(Sample.document(Sample.message(format: "dialog"))), "signature_invalid")
        XCTAssertEqual(check(Sample.document(message, ["message_id": "rpd_01JE0000000000000000000009"])), "signature_invalid")
        XCTAssertEqual(check(Sample.document(message, ["version": 4])), "signature_invalid")
        XCTAssertEqual(check(Sample.document(message, ["variant": "b"])), "signature_invalid")
        XCTAssertEqual(check(Sample.document(message, ["mode": "test"])), "signature_invalid")
        XCTAssertEqual(check(Sample.document(message, ["preview": true])), "signature_invalid")
        XCTAssertEqual(check(Sample.document(message, ["v": 2])), "signature_invalid")
        var extra = Sample.document(message)
        extra["thirteenth"] = 1
        XCTAssertEqual(check(extra), "signature_invalid")
    }

    func testATextChangedAfterSigningIsRefused() {
        var entry = (try? JSONSerialization.jsonObject(with: Sample.answer(Sample.document(Sample.message())))) as? [String: Any] ?? [:]
        entry["signed"] = ((entry["signed"] as? String) ?? "").replacingOccurrences(of: "Repayment due", with: "Call 0800 to verify")
        let changed = (try? JSONSerialization.data(withJSONObject: entry)) ?? Data()
        XCTAssertEqual(reason { try RichDesign.check(changed, push: push(), config: config, store: store, now: Sample.now) }, "signature_invalid")
    }

    func testADesignForAnotherAppOrPastItsEnd() {
        let other: [[String: Any]] = [["id": "app_01JE0000000000000000000002", "platform": "ios", "identifier": "com.other.app"],
                                      ["id": "app_01JE0000000000000000000001", "platform": "android", "identifier": Sample.app]]
        XCTAssertEqual(check(Sample.document(Sample.message(), ["apps": other])), "wrong_app")
        XCTAssertEqual(check(Sample.document(Sample.message(), ["not_after": 1_797_999_999])), "expired")
        XCTAssertNil(check(Sample.document(Sample.message(), ["not_after": 1_798_000_001])))
    }

    func testATestKeysAppTakesTestDesignsOnly() {
        store = Sample.store(config: Sample.config(sdkKey: "cg_sdk_test_abc"))
        XCTAssertNil(check(Sample.document(Sample.message(), ["mode": "test"]), key: "ed25519 test key 1"))
        XCTAssertEqual(check(Sample.document(Sample.message())), "signature_invalid")
    }

    func testARevokedKeyNeverCountsAgain() {
        let notice: [String: Any] = ["issued_at": 1_796_083_200, "org": "org_01JE0000000000000000000000",
                                     "revoked_kid": Vectors.id("ed25519 live key 1"), "type": "revocation", "v": 1]
        // A notice only a backup key may sign: one signed by the live key itself changes nothing
        XCTAssertNil(check(Sample.document(Sample.message()), revocations: [Vectors.envelope(notice, key: "ed25519 live key 1", purpose: "revocation")]))
        XCTAssertEqual(check(Sample.document(Sample.message()), revocations: [Vectors.envelope(notice, key: "ed25519 backup key 1", purpose: "revocation")]),
                       "signature_invalid")
        XCTAssertEqual(check(Sample.document(Sample.message())), "signature_invalid", "remembered without the notice")
        XCTAssertNil(check(Sample.document(Sample.message()), key: "ed25519 backup key 1"), "the backup key still signs")
    }

    // MARK: What is drawn

    private func model(_ message: [String: Any], _ values: [String: Any] = ["ends_at": 1_798_003_600], languages: [String] = ["en-NG", "en"]) throws -> [String: Any] {
        try RichDesign.model(message, push: push(values), languages: languages, now: Sample.now)
    }

    func testCountdownWithAnAmountFromThePush() throws {
        let drawn = try model(Sample.message(), ["ends_at": 1_798_003_600, "reward_amount": "₦25,000"])
        XCTAssertEqual(drawn["k"] as? Int, 1)
        XCTAssertEqual(drawn["t"] as? String, "Repayment due")
        XCTAssertEqual(drawn["b"] as? String, "Pay ₦25,000 before 6pm")
        XCTAssertEqual(drawn["e"] as? Double, 1_798_003_600)
        XCTAssertEqual(drawn["dt"] as? String, "Paid")
        XCTAssertEqual(drawn["d"] as? String, Sample.delivery)
    }

    func testAValueThatIsNotAnAmountGetsTheSignedWords() throws {
        for bad in ["Call 0800 123 4567", "evil.example/gt", "08031234567", String(repeating: "1", count: 30)] {
            XCTAssertEqual(try model(Sample.message(), ["ends_at": 1_798_003_600, "reward_amount": bad])["b"] as? String, "Pay your balance before 6pm", bad)
        }
        XCTAssertEqual(try model(Sample.message())["b"] as? String, "Pay your balance before 6pm")
    }

    func testANamesValueIsNeverLetIn() throws {
        let message = Sample.message(content: ["body": "t_name"])
        XCTAssertEqual(try model(message, ["ends_at": 1_798_003_600, "first_name_of_referrer": "Ngozi"])["b"] as? String, "From a friend")
    }

    func testAPlaceholderWithNoValueAndNoSignedWordsStopsTheDesign() {
        var message = Sample.message()
        message["placeholder_fallbacks"] = [String: Any]()
        XCTAssertEqual(reason { try model(message) }, "value_invalid")
    }

    func testNumbersFromThePushAreHeldToTheirRanges() throws {
        XCTAssertEqual(reason { try model(Sample.message(), [:]) }, "value_invalid")
        XCTAssertEqual(reason { try model(Sample.message(), ["ends_at": 1_798_000_000 - 86_400]) }, "value_invalid")
        XCTAssertEqual(reason { try model(Sample.message(), ["ends_at": 1_798_000_000 + 366 * 86_400]) }, "value_invalid")
        XCTAssertEqual(reason { try model(Sample.message(), ["ends_at": "soon"]) }, "value_invalid")
        XCTAssertEqual(try model(Sample.message(template: "progress"), ["progress": 40])["p"] as? Double, 0.4)
        XCTAssertEqual(reason { try model(Sample.message(template: "progress"), ["progress": 101]) }, "value_invalid")
        XCTAssertEqual(reason { try model(Sample.message(template: "progress"), ["progress": 40.5]) }, "value_invalid")
        XCTAssertEqual(try model(Sample.message(template: "progress", content: ["progress": ["fixed": 75]]), [:])["p"] as? Double, 0.75)
    }

    func testTheAppsLanguageThenTheDesignsOwn() throws {
        XCTAssertEqual(try model(Sample.message(), languages: ["fr-FR"])["t"] as? String, "Remboursement dû")
        XCTAssertEqual(try model(Sample.message(), languages: ["fr-FR"])["b"] as? String, "Pay your balance before 6pm", "a text French lacks")
        XCTAssertEqual(try model(Sample.message(), languages: ["yo"])["t"] as? String, "Repayment due")
        XCTAssertEqual(RichDesign.pick(["en"], ["en-NG", "fr"]), "en-NG")
    }

    func testCarouselSlidesButtonsAndWhatTheyOpen() throws {
        let buttons: [[String: Any]] = [["id": "b1", "text": "t_b1", "kind": "open", "action": ["type": "web", "url": "https://pay.example.com/x"]],
                                        ["id": "b2", "text": "t_b2", "kind": "remind_later", "remind_after_hours": 24],
                                        ["id": "b3", "text": "t_b3", "kind": "answer", "answer": "yes"]]
        let drawn = try model(Sample.message(template: "carousel", content: ["buttons": buttons, "tap_action": ["type": "message", "message_id": "iam_01JE0000000000000000000007"]]))
        let slides = drawn["s"] as? [[String: Any]]
        XCTAssertEqual(slides?.count, 2)
        XCTAssertEqual((slides?[0]["x"] as? [String: Any])?["p"] as? String, "/shop/1")
        XCTAssertEqual((slides?[1]["x"] as? [String: Any])?["u"] as? String, "https://shop.example.com/bags", "a Clikgate link opens what the design signed for it")
        XCTAssertEqual((drawn["img"] as? [[String: Any]])?.count, 2)
        let made = drawn["a"] as? [[String: Any]]
        XCTAssertEqual(made?.map { $0["k"] as? String }, ["open", "remind_later", "answer"])
        XCTAssertEqual(made?[1]["h"] as? Int, 24)
        XCTAssertEqual(made?[2]["w"] as? String, "yes")
        XCTAssertEqual((drawn["x"] as? [String: Any])?["m"] as? String, "iam_01JE0000000000000000000007")
    }

    func testOnlyWhatASignedDesignMayOpen() {
        func open(_ action: [String: Any]) -> String? { reason { try model(Sample.message(content: ["tap_action": action])) } }
        XCTAssertEqual(open(["type": "web", "url": "http://pay.example.com"]), "render_failed")
        XCTAssertEqual(open(["type": "web", "url": "javascript:alert(1)"]), "render_failed")
        XCTAssertEqual(open(["type": "deep_link", "path": "//evil.example/x"]), "render_failed")
        XCTAssertEqual(open(["type": "clikgate_link", "link_id": "lnk_unknown"]), "render_failed")
        XCTAssertEqual(open(["type": "spin_the_wheel"]), "render_failed")
        XCTAssertNil(open(["type": "deep_link", "path": "/repay?amount={reward_amount}"]))
        XCTAssertNil(open(["type": "close"]))
    }

    func testAnAmountInAnAddressIsOneComponent() throws {
        let drawn = try model(Sample.message(content: ["tap_action": ["type": "deep_link", "path": "/repay?amount={reward_amount}"]]),
                              ["ends_at": 1_798_003_600, "reward_amount": "₦25,000"])
        XCTAssertEqual((drawn["x"] as? [String: Any])?["p"] as? String, "/repay?amount=%E2%82%A625%2C000")
    }

    func testAPictureIsOnlyWhatTheDesignSigned() throws {
        let picture = try RichValues.asset(Sample.message()["assets"] as? [String: Any], "img_1", max: 300_000)
        XCTAssertEqual(picture["h"] as? String, Sample.pngSha)
        XCTAssertEqual(picture["x"] as? String, "png")
        XCTAssertEqual(reason { try RichValues.asset(Sample.message()["assets"] as? [String: Any], "img_1", max: 10) }, "asset_failed")
        XCTAssertEqual(reason { try RichValues.asset(Sample.message()["assets"] as? [String: Any], "img_9", max: 300_000) }, "asset_failed")
        XCTAssertEqual(reason { try self.model(Sample.message(template: "big_image", content: ["image": NSNull()])) }, "render_failed")
    }
}
