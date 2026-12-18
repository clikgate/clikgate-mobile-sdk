import XCTest
@testable import Clikgate

final class PasteboardTests: XCTestCase {
    let server = StubServer.shared
    let token = "cgdl_9Xk2abcdefghijklmnopqrstuv"   // install_request_ios fixture

    override func setUp() { super.setUp(); server.reset() }

    func testTokenExtraction() {
        XCTAssertEqual(PasteboardToken.extract(from: "https://inv.myapp.com/_cg/p/\(token)"), token)
        XCTAssertEqual(PasteboardToken.extract(from: "copied: \(token) thanks"), token)
        XCTAssertEqual(PasteboardToken.extract(from: "\(token)XYZ"), token, "first match of the pattern, as in the contract")
        XCTAssertNil(PasteboardToken.extract(from: "cgdl_short"))
        XCTAssertNil(PasteboardToken.extract(from: "https://example.com"))
        XCTAssertNil(PasteboardToken.extract(from: nil))
        XCTAssertNil(PasteboardToken.extract(from: "cgdl_9Xk2abcdefghijklmnopqrs-uv"))
    }

    func testFirstLaunchReadsPasteboardWhenWebURLDetected() async throws {
        let h = Harness(pasteboard: FakePasteboard(detect: true, text: "https://inv.myapp.com/_cg/p/\(token)"))
        defer { h.cleanUp() }
        stubHappyPath()
        let core = h.makeCore()
        await core.start(startTimers: false)
        XCTAssertEqual(h.pasteboard.reads, 1)
        XCTAssertEqual(server.requests("POST /v1/sdk/install").first?.json["pasteboard_token"] as? String, token)

        // Never read again after the first launch.
        server.reset(); stubHappyPath()
        let next = h.makeCore()
        await next.start(startTimers: false)
        XCTAssertEqual(h.pasteboard.reads, 1)
        XCTAssertEqual(h.pasteboard.detections, 1)
    }

    func testNoReadWhenDetectionSaysNoWebURL() async throws {
        let h = Harness(pasteboard: FakePasteboard(detect: false, text: token))
        defer { h.cleanUp() }
        stubHappyPath()
        let core = h.makeCore()
        await core.start(startTimers: false)
        XCTAssertEqual(h.pasteboard.detections, 1)
        XCTAssertEqual(h.pasteboard.reads, 0, "string is read only when a web URL is likely")
        XCTAssertNil(server.requests("POST /v1/sdk/install").first?.json["pasteboard_token"] as? String)
    }

    func testIOS13FallbackUsesHasStrings() async throws {
        let h = Harness(pasteboard: FakePasteboard(detect: nil, hasStrings: false, text: token))
        defer { h.cleanUp() }
        stubHappyPath()
        await h.makeCore().start(startTimers: false)
        XCTAssertEqual(h.pasteboard.reads, 0)
    }

    func testPasteControlOnlyAndOffNeverReadAutomatically() async throws {
        for mode in [ClikgateOptions.PasteboardMode.pasteControlOnly, .off] {
            server.reset()
            let h = Harness(pasteboard: FakePasteboard(detect: true, text: token))
            stubHappyPath()
            let core = h.makeCore(options: ClikgateOptions(logLevel: .none, pasteboardMode: mode))
            await core.start(startTimers: false)
            XCTAssertEqual(h.pasteboard.detections, 0)
            XCTAssertEqual(h.pasteboard.reads, 0)
            h.cleanUp()
        }
    }

    func testServerSwitchOffDisablesPasteboard() async throws {
        let h = Harness(pasteboard: FakePasteboard(detect: true, text: token))
        defer { h.cleanUp() }
        stubHappyPath()
        var config = Fixtures.json("config_response")
        var features = config["features"] as! [String: Any]
        features["pasteboard_matching"] = "off"
        config["features"] = features
        server.on("GET /v1/sdk/config", StubResponse(status: 200, body: try JSONSerialization.data(withJSONObject: config)))
        await h.makeCore().start(startTimers: false)
        XCTAssertEqual(h.pasteboard.reads, 0)
    }

    func testPasteControlTextReRunsInstallWithToken() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        stubHappyPath()
        let core = h.makeCore(options: ClikgateOptions(logLevel: .none, pasteboardMode: .pasteControlOnly))
        await core.start(startTimers: false)
        server.on("POST /v1/sdk/install", .fixture("install_response_referral"))
        let box = collect(h.dispatcher)
        let ok = await core.applyPastedText("https://inv.myapp.com/_cg/p/\(token)")
        XCTAssertTrue(ok)
        let installs = server.requests("POST /v1/sdk/install")
        XCTAssertEqual(installs.count, 2)
        XCTAssertEqual(installs[1].json["pasteboard_token"] as? String, token)
        await eventually { box.items.count == 1 }
        let none = await core.applyPastedText("no token here")
        XCTAssertFalse(none)
    }
}

/// `pasteboard_outcome` on /install (iOS only; omitted when the paste flow didn't run).
final class PasteboardOutcomeTests: XCTestCase {
    let server = StubServer.shared
    let token = "cgdl_9Xk2abcdefghijklmnopqrstuv"

    override func setUp() { super.setUp(); server.reset() }

    private func installBody(_ pasteboard: FakePasteboard, mode: ClikgateOptions.PasteboardMode = .automatic,
                             feature: String = "on_interstitial_tap", optOut: Bool = false) async throws -> [String: Any] {
        let h = Harness(pasteboard: pasteboard)
        defer { h.cleanUp() }
        stubHappyPath()
        var config = Fixtures.json("config_response")
        var features = config["features"] as! [String: Any]
        features["pasteboard_matching"] = feature
        config["features"] = features
        server.on("GET /v1/sdk/config", StubResponse(status: 200, body: try JSONSerialization.data(withJSONObject: config)))
        let core = h.makeCore(options: ClikgateOptions(linkDomains: ["inv.myapp.com"], logLevel: .none, pasteboardMode: mode))
        if optOut { await core.setTrackingEnabled(false) }
        await core.start(startTimers: false)
        return try XCTUnwrap(server.requests("POST /v1/sdk/install").first).json
    }

    func testEveryOutcome() async throws {
        let url = "https://inv.myapp.com/_cg/p/\(token)"
        let cases: [(FakePasteboard, ClikgateOptions.PasteboardMode, String)] = [
            (FakePasteboard(detect: true, text: url), .automatic, "token_found"),
            (FakePasteboard(detect: false, text: url), .automatic, "no_link"),
            (FakePasteboard(detect: nil, hasStrings: false, text: url), .automatic, "no_link"),
            (FakePasteboard(detect: true, text: "https://example.com/other"), .automatic, "no_token"),
            (FakePasteboard(detect: true, text: nil), .automatic, "denied"),
            (FakePasteboard(detect: true, text: url), .pasteControlOnly, "paste_control"),
        ]
        for (pasteboard, mode, expected) in cases {
            server.reset()
            let body = try await installBody(pasteboard, mode: mode)
            XCTAssertEqual(body["pasteboard_outcome"] as? String, expected)
            XCTAssertEqual(body["pasteboard_token"] as? String, expected == "token_found" ? token : nil, expected)
        }
    }

    func testNotSentWhenThePasteFlowDidNotRun() async throws {
        let url = "https://inv.myapp.com/_cg/p/\(token)"
        let off = try await installBody(FakePasteboard(detect: true, text: url), mode: .off)
        XCTAssertNil(off["pasteboard_outcome"], "mode off")
        for mode in [ClikgateOptions.PasteboardMode.automatic, .pasteControlOnly] {
            server.reset()
            var body = try await installBody(FakePasteboard(detect: true, text: url), mode: mode, feature: "off")
            XCTAssertNil(body["pasteboard_outcome"], "feature off")
            server.reset()
            body = try await installBody(FakePasteboard(detect: true, text: url), mode: mode, optOut: true)
            XCTAssertNil(body["pasteboard_outcome"], "opted out")
            XCTAssertNil(body["pasteboard_token"])
        }
    }

    func testRetriedInstallSendsTheSameOutcomeThenClearsIt() async throws {
        let pasteboard = FakePasteboard(detect: true, text: "https://example.com/other")
        let h = Harness(pasteboard: pasteboard)
        defer { h.cleanUp() }
        stubHappyPath()
        server.on("POST /v1/sdk/install", .offline(), .json("{}", status: 503), .fixture("install_response_organic"))
        let core = h.makeCore()
        await core.start(startTimers: false)
        let installs = server.requests("POST /v1/sdk/install")
        XCTAssertEqual(installs.count, 3)
        XCTAssertEqual(installs.map { $0.json["pasteboard_outcome"] as? String }, Array(repeating: "no_token", count: 3))
        XCTAssertEqual(pasteboard.reads, 1, "read once, the outcome is kept for retries")
        let st = await core.currentState()
        XCTAssertNil(st.pasteboardOutcome, "cleared after a successful install")
    }

    func testOutcomeIsPersisted() {
        let st = PersistedState(json: [:])
        st.pasteboardOutcome = "denied"
        XCTAssertEqual(PersistedState(json: st.json).pasteboardOutcome, "denied")
    }

    func testPasteButtonTokenBeforeFirstInstallIsSentAsFound() async throws {
        let h = Harness()
        defer { h.cleanUp() }
        stubHappyPath()
        server.on("GET /v1/sdk/config", .fixture("config_response_consent_required"))
        let core = h.makeCore(options: ClikgateOptions(linkDomains: ["inv.myapp.com"], logLevel: .none, pasteboardMode: .pasteControlOnly))
        await core.start(startTimers: false)
        var st = await core.currentState()
        XCTAssertEqual(st.pasteboardOutcome, "paste_control", "kept on the device while consent is unknown")
        let ok = await core.applyPastedText("https://inv.myapp.com/_cg/p/\(token)")
        XCTAssertTrue(ok)
        await core.setConsent(analytics: .granted, attribution: .granted, adUserData: nil, adPersonalization: nil)
        let body = try XCTUnwrap(server.requests("POST /v1/sdk/install").first).json
        XCTAssertEqual(body["pasteboard_outcome"] as? String, "token_found")
        XCTAssertEqual(body["pasteboard_token"] as? String, token)
        st = await core.currentState()
        XCTAssertNil(st.pasteboardOutcome)
    }

    func testConsentDenyDropsTheOutcome() async throws {
        let h = Harness(pasteboard: FakePasteboard(detect: false))
        defer { h.cleanUp() }
        stubHappyPath()
        server.on("GET /v1/sdk/config", .fixture("config_response_consent_required"))
        let core = h.makeCore()
        await core.start(startTimers: false)
        var st = await core.currentState()
        XCTAssertEqual(st.pasteboardOutcome, "no_link")
        await core.setConsent(analytics: .denied, attribution: .denied, adUserData: .denied, adPersonalization: .denied)
        st = await core.currentState()
        XCTAssertNil(st.pasteboardOutcome)
        XCTAssertTrue(server.requests("POST /v1/sdk/install").isEmpty)
    }
}

final class PushTests: XCTestCase {
    var h: Harness!
    let server = StubServer.shared

    override func setUp() { super.setUp(); server.reset(); h = Harness() }
    override func tearDown() { h.cleanUp(); super.tearDown() }

    func testDeviceTokenHex() {
        XCTAssertEqual(PushTokens.hex(Data([0xa1, 0xb2, 0xc3, 0xd4])), "a1b2c3d4")
        XCTAssertNotEqual(PushTokens.hash(provider: "apns", token: "t"), PushTokens.hash(provider: "fcm", token: "t"))
    }

    func testTokenBeforeInstallGoesInInstallBody() async throws {
        stubHappyPath()
        let core = h.makeCore()
        await core.setPushToken("a1b2c3d4", provider: "apns")
        await core.start(startTimers: false)
        let push = try XCTUnwrap(server.requests("POST /v1/sdk/install").first?.json["push"] as? [String: Any])
        XCTAssertEqual(push["provider"] as? String, "apns")
        XCTAssertEqual(push["token"] as? String, "a1b2c3d4")
        XCTAssertEqual(push["apns_environment"] as? String, "sandbox")
        XCTAssertTrue(server.requests("POST /v1/sdk/push-token").isEmpty)
    }

    func testTokenChangeDetection() async throws {
        stubHappyPath()
        let core = h.makeCore()
        await core.start(startTimers: false)
        await core.setPushToken("fcm-token-123", provider: "fcm")
        await core.setPushToken("fcm-token-123", provider: "fcm")
        var sent = server.requests("POST /v1/sdk/push-token")
        XCTAssertEqual(sent.count, 1, "unchanged token is not re-sent")
        XCTAssertEqual(sent[0].json["provider"] as? String, "fcm")
        XCTAssertTrue(sent[0].json.keys.contains("apns_environment"))
        XCTAssertTrue(sent[0].json["apns_environment"] is NSNull)

        await core.setPushToken("fcm-token-456", provider: "fcm")
        sent = server.requests("POST /v1/sdk/push-token")
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent[1].json["token"] as? String, "fcm-token-456")
    }

    func testUnsentTokenIsSentOnNextLaunchViaOpen() async throws {
        stubHappyPath()
        let core = h.makeCore()
        await core.start(startTimers: false)
        server.on("POST /v1/sdk/push-token", .json("{}", status: 500))
        await core.setPushToken("tok", provider: "apns")

        server.reset(); stubHappyPath()
        let next = h.makeCore()
        await next.start(startTimers: false)
        let open = try XCTUnwrap(server.requests("POST /v1/sdk/open").first)
        XCTAssertEqual((open.json["push"] as? [String: Any])?["token"] as? String, "tok")
        XCTAssertTrue(server.requests("POST /v1/sdk/push-token").isEmpty, "acknowledged through /open")

        server.reset(); stubHappyPath()
        await h.makeCore().start(startTimers: false)
        XCTAssertNil(server.requests("POST /v1/sdk/open").first?.json["push"])
    }

    private func stubConfig(_ features: [String: Any]) {
        var c = Fixtures.json("config_response")
        var f = c["features"] as! [String: Any]
        for (k, v) in features { f[k] = v }
        c["features"] = f
        server.on("GET /v1/sdk/config", StubResponse(status: 200, body: try! JSONSerialization.data(withJSONObject: c)))
    }

    func testPushTokensOffSendsNoTokenAndSendsItOnceBackOn() async throws {
        stubHappyPath(); stubConfig(["push_tokens": false, "uninstall_tracking": true])
        let core = h.makeCore()
        await core.setPushToken("a1b2c3d4", provider: "apns")
        await core.start(startTimers: false)
        XCTAssertNil(server.requests("POST /v1/sdk/install").first?.json["push"], "push_tokens wins over uninstall_tracking")
        await core.setPushToken("e5f6a7b8", provider: "apns")
        XCTAssertTrue(server.requests("POST /v1/sdk/push-token").isEmpty)

        stubConfig(["push_tokens": true, "uninstall_tracking": false])
        await core.refreshConfig(force: true)
        await core.flush()
        let sent = server.requests("POST /v1/sdk/push-token")
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent.first?.json["token"] as? String, "e5f6a7b8")
    }

    func testOlderServerWithoutPushTokensReadsUninstallTracking() async {
        stubHappyPath(); stubConfig(["uninstall_tracking": false])
        let core = h.makeCore()
        await core.start(startTimers: false)
        await core.setPushToken("fcm-token-123", provider: "fcm")
        XCTAssertTrue(server.requests("POST /v1/sdk/push-token").isEmpty)
    }

    func testPermissionAndOptOutGoWithTheTokenAndResendOnlyWhenChanged() async throws {
        stubHappyPath()
        h.remoteNotifications.permissionValue = "provisional"
        let core = h.makeCore()
        await core.setPushToken("a1b2c3d4", provider: "apns")
        await core.start(startTimers: false)
        let push = try XCTUnwrap(server.requests("POST /v1/sdk/install").first?.json["push"] as? [String: Any])
        XCTAssertEqual(push["notifications"] as? String, "provisional")
        XCTAssertNil(push["opt_out"], "left out until the app sets it")

        await core.setPushOptOut(true)
        await core.setPushOptOut(true)
        var sent = server.requests("POST /v1/sdk/push-token")
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent[0].json["opt_out"] as? Bool, true)
        XCTAssertEqual(sent[0].json["notifications"] as? String, "provisional")
        XCTAssertEqual(sent[0].json["token"] as? String, "a1b2c3d4")

        // The person turns notifications off in Settings and comes back: the next foreground sends it
        h.remoteNotifications.permissionValue = "denied"
        await core.appWillEnterForeground(startTimers: false)
        sent = server.requests("POST /v1/sdk/push-token")
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent[1].json["notifications"] as? String, "denied")
    }

    func testTokenAloneHashesAsBefore() {
        let p = PushPayload(provider: "apns", token: "a1b2c3d4", apnsEnvironment: "production")
        XCTAssertEqual(p.hash, PushTokens.hash(provider: "apns", token: "a1b2c3d4"), "an upgrade doesn't resend the token")
        XCTAssertNil(p.json["notifications"])
        XCTAssertNil(p.json["opt_out"])
    }

    func testFlowPushDeliveryId() {
        XCTAssertEqual(RemoteNotification.deliveryId(Fixtures.json("push_apns_flow")), "pdl_01JABCDEFGHJKMNPQRSTVWXYZ0")
        XCTAssertEqual(RemoteNotification.deliveryId(Fixtures.json("push_fcm_flow")), "pdl_01JABCDEFGHJKMNPQRSTVWXYZ0")
        XCTAssertNil(RemoteNotification.deliveryId(Fixtures.json("push_apns_uninstall_check")))
        XCTAssertNil(RemoteNotification.deliveryId(Fixtures.json("push_fcm_uninstall_check")))
        XCTAssertNil(RemoteNotification.deliveryId(Fixtures.json("push_app_message")))
        XCTAssertNil(RemoteNotification.deliveryId(["cg": ["t": "uc", "d": "pdl_x"]]))
        XCTAssertFalse(Clikgate.shared.handlePushOpened(Fixtures.json("push_app_message")))
        XCTAssertFalse(Clikgate.isClikgateMessage(Fixtures.json("push_apns_flow")), "a flow push is shown, not swallowed")
    }

    func testPushOpenedIsReported() async throws {
        stubHappyPath()
        server.on("POST /v1/sdk/push/opened", .ok)
        let core = h.makeCore()
        await core.start(startTimers: false)
        await core.pushOpened("pdl_01JABCDEFGHJKMNPQRSTVWXYZ0")
        let sent = server.requests("POST /v1/sdk/push/opened")
        XCTAssertEqual(sent.count, 1)
        XCTAssertEqual(sent[0].json as NSDictionary, Fixtures.json("push_opened_request") as NSDictionary)
    }

    func testPushOpenedBeforeInstallWaitsForIt() async throws {
        stubHappyPath()
        server.on("POST /v1/sdk/push/opened", .ok)
        let core = h.makeCore()
        await core.pushOpened("pdl_01JABCDEFGHJKMNPQRSTVWXYZ0")
        XCTAssertTrue(server.requests("POST /v1/sdk/push/opened").isEmpty)
        await core.start(startTimers: false)
        XCTAssertEqual(server.requests("POST /v1/sdk/push/opened").count, 1)
    }

    // MARK: Caps, one at a time, waits (Release 4 review)

    private let id = "pdl_01JABCDEFGHJKMNPQRSTVWXYZ0"
    private func delivery(_ n: Int) -> String { "pdl_01JABCDEFGHJKMNPQRSTVWX" + String(format: "%03d", n) }

    func testTheSameOpenedPushIsReportedOnceAcrossLaunches() async throws {
        stubHappyPath()
        server.on("POST /v1/sdk/push/opened", .ok)
        let core = h.makeCore()
        await core.start(startTimers: false)
        for _ in 0..<100 { await core.pushOpened(id) }
        let same = id
        await withTaskGroup(of: Void.self) { g in for _ in 0..<50 { g.addTask { await core.pushOpened(same) } } }
        XCTAssertEqual(server.requests("POST /v1/sdk/push/opened").count, 1)
        // The app reports it again after a relaunch (React Native's getInitialNotification, say)
        let next = h.makeCore()
        await next.start(startTimers: false)
        await next.pushOpened(id)
        XCTAssertEqual(server.requests("POST /v1/sdk/push/opened").count, 1, "remembered on the phone")
    }

    func testAnOpenedPushWithAMalformedDeliveryIdIsNotSent() async {
        stubHappyPath()
        server.on("POST /v1/sdk/push/opened", .ok)
        let core = h.makeCore()
        await core.start(startTimers: false)
        for bad in ["pdl_x", "pdl_01jabcdefghjkmnpqrstvwxyz0", "pdl_01JABCDEFGHJKMNPQRSTVWXYZ01", "abc_01JABCDEFGHJKMNPQRSTVWXYZ0", ""] {
            await core.pushOpened(bad)
        }
        XCTAssertTrue(server.requests("POST /v1/sdk/push/opened").isEmpty)
    }

    func testOpenedPushesStayWithinThirtyAnHour() async {
        stubHappyPath()
        server.on("POST /v1/sdk/push/opened", .ok)
        let core = h.makeCore()
        await core.start(startTimers: false)
        for n in 0..<40 { await core.pushOpened(delivery(n)) }
        XCTAssertEqual(server.requests("POST /v1/sdk/push/opened").count, 30)
        h.clock.advance(3_600)
        await core.pushOpened(delivery(40))
        XCTAssertEqual(server.requests("POST /v1/sdk/push/opened").count, 31, "an hour later")
    }

    func testAtMostFiveOpensWaitForTheInstall() async {
        stubHappyPath()
        server.on("POST /v1/sdk/push/opened", .ok)
        let core = h.makeCore()
        for n in 0..<8 { await core.pushOpened(delivery(n)) }
        await core.start(startTimers: false)
        XCTAssertEqual(server.requests("POST /v1/sdk/push/opened").count, 5)
    }

    func testAnOptOutSetBeforeConfigureIsAppliedByIt() async throws {
        stubHappyPath()
        let sdk = Clikgate()
        sdk.setPushOptOut(true)
        sdk.setPushOptOut(false)
        sdk.setPushOptOut(true)
        sdk.configure(sdkKey: "cg_sdk_test", options: ClikgateOptions(linkDomains: ["inv.myapp.com"], logLevel: .none),
                      deps: h.deps(), startTimers: false)
        let core = try XCTUnwrap(sdk.currentCore)
        for _ in 0..<200 {
            if await core.state.pushOptOut != nil { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let kept = await core.state.pushOptOut
        XCTAssertEqual(kept, true, "the last value")
    }

    func testOnePushTokenSendAtATimeAndTheNewestWhenItIsBack() async {
        stubHappyPath()
        let core = h.makeCore()
        await core.start(startTimers: false)
        var slow = StubResponse.ok
        slow.delay = 0.3
        server.on("POST /v1/sdk/push-token", slow)
        await withTaskGroup(of: Void.self) { g in for _ in 0..<20 { g.addTask { await core.setPushToken("a1b2c3d4", provider: "apns") } } }
        XCTAssertEqual(server.requests("POST /v1/sdk/push-token").count, 1, "the same token, asked for at once")
        await withTaskGroup(of: Void.self) { g in
            for i in 0..<100 { g.addTask { await core.setPushOptOut(i % 2 == 0) } }
        }
        let sent = server.requests("POST /v1/sdk/push-token")
        XCTAssertLessThanOrEqual(sent.count, 3, "one on its way, then the newest")
        let last = await core.state.pushOptOut
        XCTAssertEqual(sent.last?.json["opt_out"] as? Bool, last)
    }

    func testPushTokenSendsStayWithinTwentyAnHour() async {
        stubHappyPath()
        let core = h.makeCore()
        await core.start(startTimers: false)
        await core.setPushToken("a1b2c3d4", provider: "apns")
        for i in 0..<40 { await core.setPushOptOut(i % 2 == 0) }
        XCTAssertEqual(server.requests("POST /v1/sdk/push-token").count, 20)
        h.clock.advance(3_600)
        await core.flush()
        XCTAssertEqual(server.requests("POST /v1/sdk/push-token").count, 21, "the newest goes an hour later")
    }

    func testARefusedPushTokenIsNotSentAgainInTheLaunch() async {
        stubHappyPath()
        server.on("POST /v1/sdk/push-token", .json(#"{"error":{"code":"validation_error","message":"bad token"}}"#, status: 422))
        let core = h.makeCore()
        await core.start(startTimers: false)
        await core.setPushToken("a1b2c3d4", provider: "apns")
        for _ in 0..<3 { await core.flush() }
        await core.appWillEnterForeground(startTimers: false)
        XCTAssertEqual(server.requests("POST /v1/sdk/push-token").count, 1)
        await core.setPushToken("e5f6a7b8", provider: "apns")
        XCTAssertEqual(server.requests("POST /v1/sdk/push-token").count, 2, "a new token is sent")
    }

    func testAnOpenThatArrivesWhileAFlushSendsGoalsIsStillReported() async throws {
        stubHappyPath()
        server.on("POST /v1/sdk/push/opened", .ok)
        let core = h.makeCore()
        await core.start(startTimers: false)
        var slow = StubResponse.fixture("goals_response")
        slow.delay = 0.4
        server.on("POST /v1/sdk/goals", slow)
        await core.goal("purchase", value: nil, currency: nil, reference: "ORD-1", isFirst: nil)
        let flushing = Task { await core.flush() }
        try await Task.sleep(nanoseconds: 150_000_000)
        await core.pushOpened(id)
        await core.pushOpened(delivery(1))
        await flushing.value
        await eventually { self.server.requests("POST /v1/sdk/push/opened").count >= 2 }
        let opened = server.requests("POST /v1/sdk/push/opened").map { $0.json["delivery_id"] as? String }
        XCTAssertEqual(opened, [id, delivery(1)], "both, neither overwritten")
    }

    func testTwoOpensBeforeTheInstallAreBothReported() async {
        stubHappyPath()
        server.on("POST /v1/sdk/push/opened", .ok)
        let core = h.makeCore()
        await core.pushOpened(id)
        await core.pushOpened(delivery(1))
        await core.start(startTimers: false)
        XCTAssertEqual(server.requests("POST /v1/sdk/push/opened").count, 2)
    }

    func testALongRetryAfterDropsTheOpenAndGoalsGoFirst() async {
        stubHappyPath()
        let core = h.makeCore()
        await core.start(startTimers: false)
        server.on("POST /v1/sdk/push/opened", StubResponse(status: 429, body: Data(#"{"error":{"code":"rate_limited","message":"x"}}"#.utf8),
                                                         headers: ["Retry-After": "3600"]))
        await core.goal("purchase", value: nil, currency: nil, reference: "ORD-2", isFirst: nil)
        await core.pushOpened(id)
        XCTAssertEqual(server.requests("POST /v1/sdk/push/opened").count, 1, "dropped, not waited for")
        XCTAssertFalse(h.clock.sleeps.contains { $0 > 60 })
        let paths = server.requests.map { $0.path }
        XCTAssertLessThan(paths.firstIndex(of: "/v1/sdk/goals") ?? .max, paths.firstIndex(of: "/v1/sdk/push/opened") ?? -1)
        await core.flush()
        XCTAssertEqual(server.requests("POST /v1/sdk/push/opened").count, 1, "not sent again")
    }

    func testARetryAfterOfZeroWaitsTheUsualBackoffAndAFailingOpenStopsAtFiveAttempts() async {
        stubHappyPath()
        let core = h.makeCore()
        await core.start(startTimers: false)
        server.on("POST /v1/sdk/push/opened", StubResponse(status: 503, body: Data(#"{"error":{"code":"server_error","message":"x"}}"#.utf8),
                                                         headers: ["Retry-After": "0"]))
        let before = h.clock.sleeps.count
        await core.pushOpened(id)
        XCTAssertEqual(server.requests("POST /v1/sdk/push/opened").count, 5)
        let waits = h.clock.sleeps.dropFirst(before)
        XCTAssertEqual(Array(waits), [1, 2, 4, 8], "never shorter than the usual wait")
        await core.flush()
        XCTAssertEqual(server.requests("POST /v1/sdk/push/opened").count, 5, "dropped after its attempts")
    }

    func testAPermissionReadThatNeverAnswersCannotStallTheLaunch() async {
        let started = Date()
        let never = await SystemRemoteNotifications.answer(within: 0.2) { _ in }
        XCTAssertNil(never)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        let soon = await SystemRemoteNotifications.answer(within: 5) { $0("allowed") }
        XCTAssertEqual(soon, "allowed")
        // No answer keeps what was known: the token isn't sent again for it
        stubHappyPath()
        h.remoteNotifications.permissionValue = "allowed"
        let core = h.makeCore()
        await core.setPushToken("a1b2c3d4", provider: "apns")
        await core.start(startTimers: false)
        h.remoteNotifications.permissionValue = nil
        await core.appWillEnterForeground(startTimers: false)
        XCTAssertTrue(server.requests("POST /v1/sdk/push-token").isEmpty)
    }

    func testRemoteNotificationRecognition() {
        let apns = Fixtures.json("push_apns_uninstall_check")
        let fcm = Fixtures.json("push_fcm_uninstall_check")
        let app = Fixtures.json("push_app_message")
        XCTAssertTrue(Clikgate.shared.handleRemoteNotification(apns))
        XCTAssertTrue(Clikgate.isClikgateMessage(fcm))
        XCTAssertFalse(Clikgate.shared.handleRemoteNotification(app))
        XCTAssertFalse(Clikgate.isClikgateMessage(["cg": ["t": "other"]]))
        XCTAssertFalse(Clikgate.isClikgateMessage(["aps": ["content-available": 1]]))
    }
}
