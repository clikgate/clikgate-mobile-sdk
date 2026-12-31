import XCTest
@testable @_spi(ClikgateRichPush) import ClikgateRichPushService

final class RichDesignTests: XCTestCase {
    private var store = Sample.store()
    private var config: RichConfig { RichConfig(store.config)! }
    private let end = Sample.t + 3_600

    override func setUp() { super.setUp(); store = Sample.store() }

    private func push(_ values: [String: Any]? = nil) -> [String: Any] {
        RichPush.read(Sample.push(values ?? ["ends_at": end]))!
    }

    private func reason(_ work: () throws -> Any) -> String? {
        do { _ = try work(); return nil } catch { return (error as? RichFailure)?.reason ?? "other" }
    }

    private func check(_ document: [String: Any], key: String = "ed25519 live key 1", revocations: [[String: Any]] = []) -> String? {
        reason { try RichDesign.check(Sample.answer(document, key: key, revocations: revocations), push: push(), config: config, store: store, now: Sample.now) }
    }

    /// The check of a fixture's own answer (or `answer`) for its own push.
    private func check(_ one: Fixtures.Case, _ answer: Data? = nil) -> String? {
        reason { try RichDesign.check(answer ?? one.answer, push: RichPush.read(one.userInfo()) ?? [:], config: config, store: store, now: Sample.now) }
    }

    // MARK: The push's keys

    func testReadsEveryPushTheSendersBuildInBothForms() {
        XCTAssertEqual(Fixtures.all.count, 13)
        for one in Fixtures.all {
            let apns = RichPush.read(one.userInfo()), fcm = RichPush.read(one.userInfo(firebase: true))
            XCTAssertNotNil(apns, one.name)
            XCTAssertEqual(apns as NSDictionary?, fcm as NSDictionary?, one.name + ": the same keys either way")
            XCTAssertEqual(apns?["t"] as? String, "rp")
            XCTAssertEqual(apns?["m"] as? String, one.design, one.name)
            XCTAssertEqual(apns?["g"] as? String, one.group, one.name)
            XCTAssertEqual(apns?["d"] as? String, one.delivery, one.name)
            XCTAssertEqual(apns?["v"] as? Int, one.version, one.name)
            XCTAssertEqual(apns?["a"] as? String, one.variant, one.name)
            XCTAssertEqual(apns?["l"] as? String, "/repay", one.name)
            guard let cleanUp = one.cleanUp() else { continue }
            let read = RichPush.read(cleanUp)
            XCTAssertEqual(read as NSDictionary?, RichPush.read(one.cleanUp(firebase: true) ?? [:]) as NSDictionary?, one.name)
            XCTAssertEqual(read?["t"] as? String, "rpc")
            XCTAssertEqual(read?["g"] as? String, one.group)
            XCTAssertEqual(read?["c"] as? String, one.json["cleanup"] as? String)
        }
        let countdown = RichPush.read(Sample.base.userInfo())
        XCTAssertEqual((countdown?["x"] as? [String: Any])?["ends_at"] as? Double, Sample.t + 21_600)
        XCTAssertEqual(countdown?["e"] as? Int, Int(Sample.t) + 43_200)
    }

    func testOtherPushesAndBadIdsAreNotRichPushes() {
        let flow = (Fixtures.index["plain_flow_push"] as? [String: Any])?["apns"] as? [String: Any]
        XCTAssertNotNil(flow?["payload"])
        XCTAssertNil(RichPush.read((flow?["payload"] as? [String: Any]) ?? [:]))
        XCTAssertNil(RichPush.read(["aps": ["alert": "hi"]]))
        func read(_ change: [String: Any]) -> [String: Any]? { RichPush.read(Sample.push(extra: change)) }
        XCTAssertNotNil(read([:]))
        XCTAssertNil(read(["m": "iam_../../etc/passwd00000000000000"]))
        XCTAssertNil(read(["m": "rpd_" + String(Sample.design.dropFirst(4))]), "a design is a message: iam_")
        XCTAssertNil(read(["g": "rpg_" + String(Sample.group.dropFirst(4))]), "a group is pug_")
        XCTAssertNil(read(["g": "pug_short"]))
        XCTAssertNil(read(["g": "pug_" + String(repeating: "_", count: 26)]))
        XCTAssertNil(read(["v": 0]))
        XCTAssertNil(read(["v": 1_000_001]))
        XCTAssertNil(read(["a": "f"]))
        XCTAssertNil(read(["a": "ab"]))
        XCTAssertNil(read(["d": "pdl_x"])?["d"], "a delivery that isn't one is left out")
        XCTAssertNil(read(["l": "//evil.example/x"])?["l"])
    }

    func testValuesOverTheSizeAreAllIgnored() {
        let long = String(repeating: "9", count: 600)
        XCTAssertEqual((RichPush.read(Sample.push(["reward_amount": long]))?["x"] as? [String: Any])?.count, 0)
        var fcm = Sample.base.userInfo(firebase: true)
        fcm["cg_x"] = "{\"reward_amount\":\"\(long)\"}"
        XCTAssertNotNil(RichPush.read(fcm))
        XCTAssertEqual((RichPush.read(fcm)?["x"] as? [String: Any])?.count, 0)
    }

    // MARK: The check

    func testEveryDesignTheApiSignedPassesAndTheOthersAreRefused() {
        for one in Fixtures.all {
            store = Sample.store(config: one.config)
            // (An iPhone handed the Android app's design refuses it)
            XCTAssertEqual(check(one), one.expected == "rich" ? nil : one.expected, one.name)
        }
    }

    func testASignedDesignForThisAppPasses() {
        XCTAssertNil(check(Sample.document(Sample.message())))
        let apps: [[String: Any]] = [["id": "app_1", "platform": "android", "identifier": "com.other"],
                                     ["id": "app_2", "platform": "ios", "identifier": Sample.app]]
        XCTAssertNil(check(Sample.document(Sample.message(), ["apps": apps])))
    }

    func testEveryWayADesignIsNotTheOrganisationsOwnIsRefused() {
        let message = Sample.message()
        // Signed by a key the app doesn't have, by a test key for Live, by a backup key (accepted: it signs Live too)
        XCTAssertEqual(check(Sample.document(message), key: "ed25519 live key 2"), "signature_invalid")
        XCTAssertEqual(check(Sample.document(message), key: "ed25519 test key 1"), "signature_invalid")
        XCTAssertNil(check(Sample.document(message), key: "ed25519 backup key 1"))
        // An in-app message can't be drawn as a push; nor another design, version, variant or mode; nor a preview
        XCTAssertEqual(check(Sample.document(Sample.message(format: "dialog"))), "signature_invalid")
        XCTAssertEqual(check(Sample.document(message, ["message_id": "iam_" + String(repeating: "0", count: 26)])), "signature_invalid")
        XCTAssertEqual(check(Sample.document(message, ["version": Sample.version + 1])), "signature_invalid")
        XCTAssertEqual(check(Sample.document(message, ["variant": "b"])), "signature_invalid")
        XCTAssertEqual(check(Sample.document(message, ["mode": "test"])), "signature_invalid")
        XCTAssertEqual(check(Sample.document(message, ["preview": true])), "signature_invalid")
        XCTAssertEqual(check(Sample.document(message, ["v": 2])), "signature_invalid")
        var extra = Sample.document(message)
        extra["thirteenth"] = 1
        XCTAssertEqual(check(extra), "signature_invalid")
    }

    func testATextChangedAfterSigningIsRefused() {
        XCTAssertNil(check(Sample.base))
        XCTAssertEqual(check(Fixtures.load("countdown_tampered")), "signature_invalid")
    }

    func testADesignForAnotherAppBeforeItsStartOrPastItsEnd() {
        XCTAssertEqual(check(Fixtures.load("big_image_android_only")), "wrong_app")
        let other: [[String: Any]] = [["id": "app_2", "platform": "ios", "identifier": "com.other.app"],
                                      ["id": "app_1", "platform": "android", "identifier": Sample.app]]
        XCTAssertEqual(check(Sample.document(Sample.message(), ["apps": other])), "wrong_app")
        XCTAssertEqual(check(Sample.document(Sample.message(), ["not_after": Sample.t - 1])), "expired")
        XCTAssertEqual(check(Sample.document(Sample.message(), ["not_after": Sample.t])), "expired")
        XCTAssertNil(check(Sample.document(Sample.message(), ["not_after": Sample.t + 1])))
        XCTAssertEqual(check(Sample.document(Sample.message(), ["not_before": Sample.t + 10])), "design_unavailable")
        XCTAssertNil(check(Sample.document(Sample.message(), ["not_before": Sample.t])))
    }

    func testATestKeysAppTakesTestDesignsOnly() {
        let test = Fixtures.load("countdown_test_mode")
        XCTAssertEqual(check(test), "signature_invalid", "a Live app")
        store = Sample.store(config: Sample.config(sdkKey: "cg_sdk_test_abc"))
        XCTAssertNil(check(test))
        XCTAssertEqual(check(Sample.base), "signature_invalid")
        XCTAssertEqual(check(Sample.document(Sample.message())), "signature_invalid")
    }

    func testAKeyTheOrganisationRevokedNeverCountsAgain() throws {
        let alone = Fixtures.load("progress_key_revoked"), both = Fixtures.load("progress_key_revoked_backup_signed")
        XCTAssertNil(check(alone), "until the phone sees the notice")
        XCTAssertNil(check(both))
        XCTAssertFalse(store.isRevoked(Vectors.id("ed25519 live key 1")))
        // The notice comes with a design's answer
        let after = try XCTUnwrap(both.afterRevocation)
        XCTAssertEqual(after.status, 200)
        XCTAssertNil(check(both, after.body), "the backup key signed it too: its signature still counts")
        XCTAssertTrue(store.isRevoked(Vectors.id("ed25519 live key 1")))
        XCTAssertEqual(check(alone), "signature_invalid", "what the phone kept from before, signed by the revoked key alone")
        if let gone = alone.afterRevocation, gone.status == 200 { XCTAssertEqual(check(alone, gone.body), "signature_invalid") }
        XCTAssertNil(check(both), "remembered without the notice")
        XCTAssertEqual(alone.json["expect_after_revocation"] as? String, "signature_invalid")
        XCTAssertEqual(both.json["expect_after_revocation"] as? String, "rich")
    }

    func testOnlyABackupKeyRevokes() {
        let notice: [String: Any] = ["issued_at": Sample.t - 100, "org": Sample.base.document["org"] ?? "",
                                     "revoked_kid": Vectors.id("ed25519 live key 1"), "type": "revocation", "v": 1]
        // A notice signed by the live key itself changes nothing
        XCTAssertNil(check(Sample.document(Sample.message()), revocations: [Vectors.envelope(notice, key: "ed25519 live key 1", purpose: "revocation")]))
        XCTAssertEqual(check(Sample.document(Sample.message()), revocations: [Vectors.envelope(notice, key: "ed25519 backup key 1", purpose: "revocation")]),
                       "signature_invalid")
        XCTAssertEqual(check(Sample.document(Sample.message())), "signature_invalid", "remembered without the notice")
        XCTAssertNil(check(Sample.document(Sample.message()), key: "ed25519 backup key 1"), "the backup key still signs")
    }

    // MARK: What is drawn

    private func model(_ message: [String: Any], _ values: [String: Any]? = nil, languages: [String] = ["en-NG", "en"]) throws -> [String: Any] {
        try RichDesign.model(message, push: push(values), languages: languages, now: Sample.now)
    }

    /// `message` with the words of `id` in `language` changed (nil: taken out).
    private func words(_ message: [String: Any], _ id: String, _ text: String?, language: String = "en") -> [String: Any] {
        var message = message
        var all = (message["translations"] as? [String: Any]) ?? [:]
        var own = (all[language] as? [String: Any]) ?? [:]
        own[id] = text
        all[language] = own
        message["translations"] = all
        return message
    }

    func testEveryFixtureIsDrawnWithItsOwnTemplate() throws {
        for one in Fixtures.all where one.expected == "rich" {
            let drawn = try RichDesign.model(one.message, push: RichPush.read(one.userInfo()) ?? [:], languages: ["en"], now: Sample.now)
            let content = (one.message["content"] as? [String: Any]) ?? [:]
            XCTAssertEqual(drawn["k"] as? Int, RichDesign.templates.firstIndex(of: one.template), one.name)
            XCTAssertEqual(drawn["t"] as? String, one.variant == "b" ? "Your repayment is due today" : "Repayment due", one.name)
            XCTAssertEqual(drawn["b"] as? String, "Pay your balance before 6pm to keep your limit", one.name)
            XCTAssertEqual((drawn["a"] as? [[String: Any]])?.compactMap { $0["i"] as? String }, one.json["buttons"] as? [String], one.name)
            XCTAssertEqual(drawn["cl"] as? String, (content["cleanup"] as? [String: Any])?["on_done"] as? String, one.name)
            XCTAssertEqual(drawn["va"] as? String, one.variant, one.name)
        }
    }

    func testCountdownWithAnAmountFromThePush() throws {
        let drawn = try model(Sample.message(), ["ends_at": end, "reward_amount": "₦25,000"])
        XCTAssertEqual(drawn["k"] as? Int, 1)
        XCTAssertEqual(drawn["t"] as? String, "Repayment due")
        XCTAssertEqual(drawn["b"] as? String, "Pay ₦25,000 before 6pm to keep your limit")
        XCTAssertEqual(drawn["e"] as? Double, end)
        XCTAssertEqual(drawn["eo"] as? String, "Payment is now due")
        XCTAssertEqual(drawn["dt"] as? String, "Paid")
        XCTAssertEqual(drawn["db"] as? String, "Thank you, your payment arrived")
        XCTAssertEqual(drawn["d"] as? String, Sample.delivery)
        XCTAssertEqual(drawn["g"] as? String, Sample.group)
    }

    func testAValueThatIsNotAnAmountGetsTheSignedWords() throws {
        for bad in ["Call 0800 123 4567", "evil.example/gt", "08031234567", String(repeating: "1", count: 30)] {
            XCTAssertEqual(try model(Sample.message(), ["ends_at": end, "reward_amount": bad])["b"] as? String,
                           "Pay your balance before 6pm to keep your limit", bad)
        }
        XCTAssertEqual(try model(Sample.message())["b"] as? String, "Pay your balance before 6pm to keep your limit")
    }

    func testANamesValueIsNeverLetIn() throws {
        var message = words(Sample.message(), "t_body", "From {first_name_of_referrer}")
        message["placeholder_fallbacks"] = ["first_name_of_referrer": ["en": "a friend"]]
        XCTAssertEqual(try model(message, ["ends_at": end, "first_name_of_referrer": "Ngozi"])["b"] as? String, "From a friend")
    }

    func testAPlaceholderWithNoValueAndNoSignedWordsStopsTheDesign() {
        var message = Sample.message()
        message["placeholder_fallbacks"] = [String: Any]()
        XCTAssertEqual(reason { try model(message) }, "value_invalid")
    }

    func testNumbersFromThePushAreHeldToTheirRanges() throws {
        XCTAssertEqual(reason { try model(Sample.message(), [:]) }, "value_invalid")
        XCTAssertEqual(reason { try model(Sample.message(), ["ends_at": Sample.t - 86_400]) }, "value_invalid")
        XCTAssertEqual(reason { try model(Sample.message(), ["ends_at": Sample.t + 366 * 86_400]) }, "value_invalid")
        XCTAssertEqual(reason { try model(Sample.message(), ["ends_at": "soon"]) }, "value_invalid")
        XCTAssertEqual(try model(Sample.message(template: "progress"), ["progress": 40])["p"] as? Double, 0.4)
        XCTAssertEqual(reason { try model(Sample.message(template: "progress"), ["progress": 101]) }, "value_invalid")
        XCTAssertEqual(reason { try model(Sample.message(template: "progress"), ["progress": 40.5]) }, "value_invalid")
        XCTAssertEqual(try model(Fixtures.load("progress_fixed").message, [:])["p"] as? Double, 0.4)
        let fixed = try XCTUnwrap(try model(Fixtures.load("countdown_fixed").message, [:])["e"] as? Double)
        XCTAssertEqual(fixed, Sample.t + 30 * 86_400, accuracy: 60)
    }

    func testTheAppsLanguageThenTheDesignsOwn() throws {
        XCTAssertEqual(try model(Sample.message(), languages: ["fr-FR"])["t"] as? String, "Remboursement dû")
        XCTAssertEqual(try model(Sample.message(), languages: ["fr-FR"])["b"] as? String, "Payez votre solde avant 18 h pour garder votre plafond")
        let partly = words(Sample.message(), "t_body", nil, language: "fr")
        XCTAssertEqual(try model(partly, languages: ["fr-FR"])["b"] as? String, "Pay votre solde before 6pm to keep your limit", "a text French lacks")
        XCTAssertEqual(try model(Sample.message(), languages: ["yo"])["t"] as? String, "Repayment due")
        XCTAssertEqual(RichDesign.pick(["en"], ["en-NG", "fr"]), "en-NG")
    }

    func testCarouselSlidesButtonsAndWhatTheyOpen() throws {
        let drawn = try model(Sample.message(template: "carousel"))
        let slides = drawn["s"] as? [[String: Any]]
        XCTAssertEqual(slides?.map { $0["i"] as? String }, ["s1", "s-2", "s3"])
        XCTAssertEqual(slides?.map { $0["t"] as? String }, ["New arrivals", "Back in stock", "Last chance"])
        XCTAssertEqual((slides?[0]["x"] as? [String: Any])?["p"] as? String, "/shop/new")
        XCTAssertEqual((slides?[1]["x"] as? [String: Any])?["u"] as? String, "https://example.com/stock")
        XCTAssertNil(slides?[2]["x"])
        XCTAssertEqual((drawn["img"] as? [[String: Any]])?.count, 3)
        XCTAssertEqual((drawn["x"] as? [String: Any])?["p"] as? String, "/shop")
        let made = drawn["a"] as? [[String: Any]]
        XCTAssertEqual(made?.map { $0["k"] as? String }, ["open", "remind_later"])
        XCTAssertEqual(made?[1]["i"] as? String, "later-1")
        XCTAssertEqual(made?[1]["h"] as? Int, 24)
        let answer = (try model(Sample.message())["a"] as? [[String: Any]])?.last
        XCTAssertEqual(answer?["k"] as? String, "answer")
        XCTAssertEqual(answer?["w"] as? String, "received")
    }

    func testAClikgateLinkOpensWhatTheDesignSignedForIt() throws {
        var message = Sample.message(content: ["tap_action": ["type": "clikgate_link", "link_id": "lnk_1"]])
        message["links"] = ["lnk_1": ["deep_link": NSNull(), "web_url": "https://shop.example.com/bags"]]
        XCTAssertEqual((try model(message)["x"] as? [String: Any])?["u"] as? String, "https://shop.example.com/bags")
        let other = Sample.message(content: ["tap_action": ["type": "message", "message_id": "iam_01JE0000000000000000000007"]])
        XCTAssertEqual((try model(other)["x"] as? [String: Any])?["m"] as? String, "iam_01JE0000000000000000000007")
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
                              ["ends_at": end, "reward_amount": "₦25,000"])
        XCTAssertEqual((drawn["x"] as? [String: Any])?["p"] as? String, "/repay?amount=%E2%82%A625%2C000")
    }

    func testAPictureIsOnlyWhatTheDesignSigned() throws {
        for name in ["big_image", "big_image_png"] {
            let message = Fixtures.load(name).message
            let assets = message["assets"] as? [String: Any], id = ((message["content"] as? [String: Any])?["image"] as? String) ?? ""
            let picture = try RichValues.asset(assets, id, max: 300_000)
            let bytes = Fixtures.asset((picture["h"] as? String) ?? "")
            XCTAssertEqual(picture["n"] as? Int, bytes.count, name)
            XCTAssertEqual(RichSigning.hex(RichSigning.sha256(bytes)), picture["h"] as? String, name)
            // (The API keeps every picture as WebP, also one uploaded as PNG)
            XCTAssertEqual(picture["x"] as? String, "webp", name)
            XCTAssertEqual(reason { try RichValues.asset(assets, id, max: 10) }, "asset_failed")
            XCTAssertEqual(reason { try RichValues.asset(assets, "ias_" + String(repeating: "9", count: 26), max: 300_000) }, "asset_failed")
        }
        XCTAssertEqual(reason { try self.model(Sample.message(template: "big_image", content: ["image": NSNull()])) }, "render_failed")
    }

    func testIdsOfButtonsAndSlidesMayHaveADash() throws {
        let buttons: [[String: Any]] = [["id": "pay-now_1", "kind": "open", "text": "t_pay", "action": ["type": "close"]]]
        XCTAssertEqual((try model(Sample.message(content: ["buttons": buttons]))["a"] as? [[String: Any]])?.first?["i"] as? String, "pay-now_1")
        let bad: [[String: Any]] = [["id": "pay/../x", "kind": "open", "text": "t_pay", "action": ["type": "close"]]]
        XCTAssertEqual(reason { try model(Sample.message(content: ["buttons": bad])) }, "render_failed")
    }
}
