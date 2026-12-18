import XCTest
@_spi(ClikgateEngage) @testable import Clikgate
@testable import ClikgatePush

/// Everything outside the module: the core's context, the network, the clock and the permission.
private final class World: @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = [], _sleeps: [Double] = [], _reported: [String] = []
    private var _changes = 0, _now = Date(timeIntervalSince1970: 1_760_954_400)
    private var _gate: ClikgateError?, _permission: String?, _status = 200, _headers: [String: String] = [:]
    private var _body = #"{"ok": true}"#, _delay = 0.0, _installs: ClikgateError?? = .none, _active: (@Sendable () -> Void)?
    private var _inFlight = 0, _most = 0

    let file = FileManager.default.temporaryDirectory.appendingPathComponent("push-\(UUID().uuidString)/push.json")

    private func sync<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    var opened: [String] {
        sync { _requests }.compactMap {
            ($0.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])?["delivery_id"] as? String
        }
    }
    var requests: [URLRequest] { sync { _requests } }
    var sleeps: [Double] { sync { _sleeps } }
    var reported: [String] { sync { _reported } }
    var changes: Int { sync { _changes } }
    var mostAtOnce: Int { sync { _most } }
    /// Why the core isn't ready; nil when it is.
    var gate: ClikgateError? { get { sync { _gate } } set { sync { _gate = newValue } } }
    var permission: String? { get { sync { _permission } } set { sync { _permission = newValue } } }

    func advance(_ s: Double) { sync { _now = _now.addingTimeInterval(s) } }
    func answer(_ status: Int, _ body: String = "{}", headers: [String: String] = [:], delay: Double = 0) {
        sync { _status = status; _body = body; _headers = headers; _delay = delay }
    }
    /// The app is active again.
    func activate() { sync { _active }?() }

    static func error(_ code: String) -> ClikgateError { ClikgateError(code: code, message: "x") }

    private func began(_ r: URLRequest) -> (Int, String, [String: String], Double) {
        sync {
            _requests.append(r); _inFlight += 1; _most = max(_most, _inFlight)
            return (_status, _body, _headers, _delay)
        }
    }
    private func ended() { sync { _inFlight -= 1 } }

    /// A launch of the app: a module that reads what the last one kept.
    func launch(installed: @escaping @Sendable () async -> Void = {}) -> PushModule {
        PushModule(file: file, host: PushModule.Host(
            context: { [self] in
                if let e = gate { throw e }
                return ClikgateRequestContext(installationId: "11111111-1111-4111-8111-111111111111", sdkKey: "cg_sdk_test",
                                              environment: "sandbox", apiBaseUrl: URL(string: "https://sdk.example.com")!,
                                              identityToken: nil, customerUserId: nil, sdkVersion: "ios/0.0.0", nativeSdkVersion: nil)
            },
            transport: { [self] r in
                let (status, body, headers, delay) = began(r)
                defer { ended() }
                if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
                if status == 0 { throw URLError(.notConnectedToInternet) }
                return (Data(body.utf8), HTTPURLResponse(url: r.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
            },
            report: { [self] c in sync { _reported.append(c) } },
            changed: { [self] in sync { _changes += 1 } },
            installed: installed,
            permission: { [self] in permission },
            sleep: { [self] s in sync { _sleeps.append(s); _now = _now.addingTimeInterval(s) } },
            now: { [self] in sync { _now } },
            jitter: { 0 },
            observe: { [self] f in sync { _active = f } }))
    }
}

final class ClikgatePushTests: XCTestCase {
    private var world: World!
    private let id = "pdl_01JABCDEFGHJKMNPQRSTVWXYZ0"
    private func delivery(_ n: Int) -> String { "pdl_01JABCDEFGHJKMNPQRSTVWX" + String(format: "%03d", n) }

    override func setUp() { super.setUp(); world = World() }
    override func tearDown() {
        try? FileManager.default.removeItem(at: world.file.deletingLastPathComponent())
        super.tearDown()
    }

    private func eventually(_ what: String = "", timeout: Double = 5, file: StaticString = #filePath, line: UInt = #line,
                            _ ok: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !ok() {
            if Date() > end { return XCTFail("not in time \(what)", file: file, line: line) }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }
    /// Long enough for a send that must not happen.
    private func settle() async { try? await Task.sleep(nanoseconds: 150_000_000) }

    private func fixture(_ name: String) -> [String: Any] {
        let root = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }
        let data = try? Data(contentsOf: root.appendingPathComponent("shared/fixtures/\(name).json"))
        return (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
    }

    // MARK: Opens

    func testFlowPushDeliveryId() {
        XCTAssertEqual(PushModule.deliveryId(fixture("push_apns_flow")), id)
        XCTAssertEqual(PushModule.deliveryId(fixture("push_fcm_flow")), id)
        XCTAssertNil(PushModule.deliveryId(fixture("push_apns_uninstall_check")))
        XCTAssertNil(PushModule.deliveryId(fixture("push_fcm_uninstall_check")))
        XCTAssertNil(PushModule.deliveryId(fixture("push_app_message")))
        XCTAssertNil(PushModule.deliveryId(["cg": ["t": "uc", "d": "pdl_x"]]))
        XCTAssertFalse(Clikgate.shared.handlePushOpened(fixture("push_app_message")))
    }

    func testPushOpenedIsReported() async throws {
        world.launch().opened(id)
        await eventually { world.requests.count == 1 }
        let r = try XCTUnwrap(world.requests.first)
        XCTAssertEqual(r.url?.absoluteString, "https://sdk.example.com/v1/sdk/push/opened")
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Clikgate-SDK-Key"), "cg_sdk_test")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Clikgate-Installation-Id"), "11111111-1111-4111-8111-111111111111")
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(r.httpBody)) as? NSDictionary
        XCTAssertEqual(body, fixture("push_opened_request") as NSDictionary)
    }

    func testTwoOpensBeforeTheInstallWaitForItAndAreBothReported() async {
        world.gate = World.error(ClikgateError.installPending)
        let w = world!
        let m = world.launch(installed: {
            while w.gate != nil { try? await Task.sleep(nanoseconds: 5_000_000) }
        })
        m.opened(id)
        m.opened(delivery(1))
        await settle()
        XCTAssertTrue(world.requests.isEmpty)
        world.gate = nil
        await eventually { world.opened.count == 2 }
        XCTAssertEqual(world.opened, [id, delivery(1)])
    }

    func testAnOpenBeforeConfigureGoesWhenTheCoreStartsOrTheAppIsActiveAgain() async {
        world.gate = World.error(ClikgateError.notConfigured)
        let m = world.launch()
        m.opened(id)
        await settle()
        world.gate = nil
        _ = m.extras()   // the core asks when it sends the install or an open
        await eventually { world.opened == [id] }
        world.gate = World.error(ClikgateError.notConfigured)
        m.opened(delivery(1))
        await settle()
        world.gate = nil
        world.activate()
        await eventually { world.opened == [id, delivery(1)] }
    }

    func testTheSameOpenedPushIsReportedOnceAcrossLaunches() async {
        let m = world.launch()
        for _ in 0..<100 { m.opened(id) }
        let same = id
        await withTaskGroup(of: Void.self) { g in for _ in 0..<50 { g.addTask { m.opened(same) } } }
        await eventually { !world.requests.isEmpty }
        // The app reports it again after a relaunch (React Native's getInitialNotification, say)
        world.launch().opened(id)
        await settle()
        XCTAssertEqual(world.requests.count, 1, "remembered on the phone")
    }

    func testAnOpenedPushWithAMalformedDeliveryIdIsNotSent() async {
        let m = world.launch()
        for bad in ["pdl_x", "pdl_01jabcdefghjkmnpqrstvwxyz0", "pdl_01JABCDEFGHJKMNPQRSTVWXYZ01", "abc_01JABCDEFGHJKMNPQRSTVWXYZ0", ""] {
            m.opened(bad)
        }
        await settle()
        XCTAssertTrue(world.requests.isEmpty)
    }

    func testOpenedPushesStayWithinThirtyAnHour() async {
        let m = world.launch()
        for n in 0..<40 {
            m.opened(delivery(n))
            if n < 30 { await eventually("\(n)") { world.requests.count == n + 1 } } else { await m.send() }
        }
        await settle()
        XCTAssertEqual(world.requests.count, 30)
        world.advance(3_600)
        m.opened(delivery(40))
        await eventually("an hour later") { world.requests.count == 31 }
    }

    func testAtMostFiveOpensWaitForTheInstall() async {
        world.gate = World.error(ClikgateError.notConfigured)
        let m = world.launch()
        for n in 0..<8 { m.opened(delivery(n)) }
        await settle()
        world.gate = nil
        await m.send()
        await eventually { world.requests.count == 5 }
        await settle()
        XCTAssertEqual(world.opened, (0..<5).map(delivery))
    }

    func testAnOpenThatArrivesWhileAnotherIsOnItsWayIsReportedAfterIt() async {
        world.answer(200, delay: 0.2)
        let m = world.launch()
        m.opened(id)
        await eventually { world.requests.count == 1 }
        m.opened(delivery(1))
        await eventually { world.requests.count == 2 }
        XCTAssertEqual(world.opened, [id, delivery(1)], "both, neither overwritten")
        XCTAssertEqual(world.mostAtOnce, 1, "one at a time")
    }

    func testALongRetryAfterDropsTheOpen() async {
        world.answer(429, headers: ["Retry-After": "3600"])
        let m = world.launch()
        m.opened(id)
        await eventually { world.requests.count == 1 }
        await settle()
        world.activate()
        await settle()
        XCTAssertEqual(world.requests.count, 1, "dropped, not waited for, not sent again")
        XCTAssertTrue(world.sleeps.isEmpty)
    }

    func testARetryAfterOfZeroWaitsTheUsualBackoffAndAFailingOpenStopsAtFiveAttempts() async {
        world.answer(503, headers: ["Retry-After": "0"])
        let m = world.launch()
        m.opened(id)
        await eventually { world.requests.count == 5 }
        await settle()
        XCTAssertEqual(world.sleeps, [1, 2, 4, 8], "never shorter than the usual wait")
        await m.send()
        XCTAssertEqual(world.requests.count, 5, "dropped after its attempts")
    }

    func testOfflineIsTriedAgainAndARefusalIsNotButTheCoreHearsOfIt() async {
        world.answer(0)
        world.launch().opened(id)
        await eventually { world.requests.count == 5 }
        world.answer(401, #"{"error":{"code":"invalid_sdk_key","message":"x"}}"#)
        world.launch().opened(delivery(1))
        await eventually { world.reported == ["invalid_sdk_key"] }
        XCTAssertEqual(world.requests.count, 6)
    }

    // MARK: Opt-out and permission

    func testNothingKnownLeavesTheTokenAlone() {
        XCTAssertNil(world.launch().extras(), "the token alone goes as before")
    }

    func testAnOptOutSetBeforeConfigureIsKeptAcrossLaunchesAndSaidOnce() throws {
        let m = world.launch()
        for v in [true, false, true, true, true] { m.setOptOut(v) }
        XCTAssertEqual(world.changes, 3, "an unchanged value says nothing")
        XCTAssertEqual(m.extras()?["opt_out"] as? Bool, true, "the last value")
        let next = try XCTUnwrap(world.launch().extras())
        XCTAssertEqual(next["opt_out"] as? Bool, true)
        XCTAssertNil(next["notifications"])
    }

    func testAToggleInALoopSaysSoAtMostTwentyTimesAnHour() {
        let m = world.launch()
        for i in 0..<100 { m.setOptOut(i % 2 == 0) }
        XCTAssertEqual(world.changes, 20)
        XCTAssertEqual(m.extras()?["opt_out"] as? Bool, false, "the newest is what the core's next send carries")
        world.advance(3_600)
        m.setOptOut(true)
        XCTAssertEqual(world.changes, 21)
    }

    func testThePermissionIsReadAtLaunchAndWhenTheAppIsActiveAgain() async {
        world.permission = "provisional"
        let m = world.launch()
        _ = m.extras()
        await eventually { world.changes == 1 }
        XCTAssertEqual(m.extras()?["notifications"] as? String, "provisional")
        let tag = m.extras()?["tag"] as? String
        world.permission = "denied"
        world.activate()
        await eventually { world.changes == 2 }
        XCTAssertEqual(m.extras()?["notifications"] as? String, "denied")
        XCTAssertNotEqual(m.extras()?["tag"] as? String, tag, "the core sends the token again")
        // No answer keeps what was known
        world.permission = nil
        await m.refreshPermission()
        XCTAssertEqual(world.changes, 2)
        XCTAssertEqual(m.extras()?["notifications"] as? String, "denied")
    }

    func testAPermissionReadThatNeverAnswersEnds() async {
        let started = Date()
        let never = await PushModule.answer(within: 0.2) { _ in }
        XCTAssertNil(never)
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        let soon = await PushModule.answer(within: 5) { $0("allowed") }
        XCTAssertEqual(soon, "allowed")
    }

    // MARK: With the core

    func testTheCoreFindsTheModuleAndSendsWhatItKnowsWithTheToken() {
        Clikgate.shared.setPushOptOut(true)
        let on = PushPayload(provider: "apns", token: "a1b2c3d4", apnsEnvironment: "production")
        XCTAssertEqual(on.json["opt_out"] as? Bool, true)
        let hash = on.hash
        Clikgate.shared.setPushOptOut(false)
        XCTAssertEqual(on.json["opt_out"] as? Bool, false)
        XCTAssertNotEqual(on.hash, hash, "a change sends the token again")
    }

    func testTheModulesFileIsKeptOutOfBackups() throws {
        world.launch().setOptOut(true)
        let dir = world.file.deletingLastPathComponent()
        XCTAssertEqual(try dir.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }
}
