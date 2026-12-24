import XCTest
@_spi(ClikgateEngage) @testable import Clikgate
@testable import ClikgatePush

/// Everything outside the module: the core's context, the network, the clock and the permission.
private final class World: @unchecked Sendable {
    private let lock = NSLock()
    private var _requests: [URLRequest] = [], _sleeps: [Double] = [], _reported: [String] = []
    private var _changes = 0, _now = Date(timeIntervalSince1970: 1_760_954_400)
    private var _gate: ClikgateError?, _identity: String?, _permission: String?, _status = 200, _headers: [String: String] = [:]
    private var _body = #"{"ok": true}"#, _delay = 0.0, _installs: ClikgateError?? = .none, _active: (@Sendable () -> Void)?
    private var _inFlight = 0, _most = 0, _running = 0, _held = 0, _onSleep: (@Sendable () -> Void)?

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
    /// The signed-in customer's identity token.
    var identity: String? { get { sync { _identity } } set { sync { _identity = newValue } } }
    /// The installation the core answers with.
    var installation: String { get { sync { _installation } } set { sync { _installation = newValue } } }
    private var _installation = "11111111-1111-4111-8111-111111111111"
    var permission: String? { get { sync { _permission } } set { sync { _permission = newValue } } }

    func advance(_ s: Double) { sync { _now = _now.addingTimeInterval(s) } }
    func answer(_ status: Int, _ body: String = "{}", headers: [String: String] = [:], delay: Double = 0) {
        sync { _status = status; _body = body; _headers = headers; _delay = delay }
    }
    /// All the work the module started is done, or waits for the install: without a new call nothing more happens.
    var idle: Bool { sync { _running == _held } }
    /// Runs while the module waits before another attempt.
    var onSleep: (@Sendable () -> Void)? { get { sync { _onSleep } } set { sync { _onSleep = newValue } } }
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
                return ClikgateRequestContext(installationId: installation, sdkKey: "cg_sdk_test",
                                              environment: "sandbox", apiBaseUrl: URL(string: "https://sdk.example.com")!,
                                              identityToken: identity, customerUserId: nil, sdkVersion: "ios/0.0.0", nativeSdkVersion: nil)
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
            installed: { [self] in
                sync { _held += 1 }
                await installed()
                sync { _held -= 1 }
            },
            permission: { [self] in permission },
            sleep: { [self] s in
                sync { _sleeps.append(s); _now = _now.addingTimeInterval(s) }
                onSleep?()
            },
            now: { [self] in sync { _now } },
            jitter: { 0 },
            observe: { [self] f in sync { _active = f } },
            run: { [self] work in
                sync { _running += 1 }
                Task {
                    await work()
                    sync { _running -= 1 }
                }
            }))
    }
}

/// Clikgate's server for the live module and core: answers everything and keeps what it was sent.
private final class LiveServer: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var got: [(String, [String: Any])] = []

    static func bodies(_ path: String) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return got.filter { $0.0 == path }.map { $0.1 }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        // URLSession hands the body over as a stream
        var body = request.httpBody ?? Data()
        if let s = request.httpBodyStream {
            s.open()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while case let n = s.read(&buffer, maxLength: buffer.count), n > 0 { body.append(contentsOf: buffer[0..<n]) }
            s.close()
        }
        Self.lock.lock()
        Self.got.append((url.path, (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]))
        Self.lock.unlock()
        let fixture = ["/v1/sdk/config": "config_response", "/v1/sdk/install": "install_response_organic"][url.path]
        let root = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }
        let answer = fixture.flatMap { try? Data(contentsOf: root.appendingPathComponent("shared/fixtures/\($0).json")) }
        let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                                   headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer ?? Data(#"{"ok": true}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class MemoryKeychain: KeychainStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var id: String?, marker: String?
    func readInstallationId() -> String? { lock.lock(); defer { lock.unlock() }; return id }
    func writeInstallationId(_ id: String) { lock.lock(); self.id = id; lock.unlock() }
    func readDeviceMarker() -> String? { lock.lock(); defer { lock.unlock() }; return marker }
    func writeDeviceMarker(_ id: String) { lock.lock(); marker = id; lock.unlock() }
}

final class ClikgatePushTests: XCTestCase {
    private var world: World!
    private let id = "pdl_01JABCDEFGHJKMNPQRSTVWXYZ0"
    private func delivery(_ n: Int) -> String { "pdl_01JABCDEFGHJKMNPQRSTVWX" + String(format: "%03d", n) }

    /// The tests of the live module write its real file in the test host's container: not left for the next run.
    override class func tearDown() {
        try? FileManager.default.removeItem(at: PushModule.defaultFile())
        super.tearDown()
    }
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
    /// Waits for all the work the module started: a send that must not happen would have been made by then.
    private func settle(file: StaticString = #filePath, line: UInt = #line) async {
        await eventually("(work still running)", timeout: 30, file: file, line: line) { world.idle }
    }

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

    func testARetryStopsWhenTrackingWasTurnedOffOrTheKeyRefused() async {
        world.answer(503)
        let w = world!
        for (n, code) in [ClikgateError.optedOut, ClikgateError.invalidSdkKey, ClikgateError.sdkDisabled].enumerated() {
            world.gate = nil
            // While the module waits before its second attempt
            world.onSleep = { w.gate = World.error(code) }
            world.launch().opened(delivery(n))
            await eventually { world.sleeps.count == n + 1 }
            await settle()
            XCTAssertEqual(world.requests.count, n + 1, "\(code): nothing sent after it")
        }
    }

    func testARetryCarriesTheContextOfItsOwnMoment() async {
        world.answer(503)
        let w = world!, other = "22222222-2222-4222-8222-222222222222"
        world.onSleep = { w.installation = other }
        world.launch().opened(id)
        await eventually { world.requests.count == 5 }
        XCTAssertEqual(world.requests.map { $0.value(forHTTPHeaderField: "Clikgate-Installation-Id") },
                       ["11111111-1111-4111-8111-111111111111", other, other, other, other], "a new installation meanwhile")
    }

    func testAnOpenCarriesTheKeyTheVersionAndTheInstallationAndNeverWhoIsSignedIn() async {
        world.identity = "token-1"
        world.launch().opened(id)
        await eventually { world.requests.count == 1 }
        let headers = world.requests[0].allHTTPHeaderFields ?? [:]
        XCTAssertEqual(headers["Clikgate-SDK-Key"], "cg_sdk_test")
        XCTAssertEqual(headers["Clikgate-SDK-Version"], "ios/0.0.0")
        XCTAssertEqual(headers["Clikgate-Installation-Id"], "11111111-1111-4111-8111-111111111111")
        XCTAssertNil(headers["Clikgate-Identity-Token"])
        XCTAssertEqual(Set(headers.keys), ["Clikgate-SDK-Key", "Clikgate-SDK-Version", "Clikgate-Installation-Id", "Accept", "Content-Type"])
    }

    func testTheSessionOfAnOpenFollowsNoRedirect() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PushRedirects.self]
        PushRedirects.seen = []
        let delegate = try XCTUnwrap(PushModule.session.delegate, "the session has the SDK's answer to redirects")
        XCTAssertTrue(delegate is URLSessionTaskDelegate, "the answer is a declared task delegate, on every system version")
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        var request = URLRequest(url: URL(string: "https://sdk.example.com/v1/sdk/push/opened")!)
        request.httpMethod = "POST"
        request.setValue("cg_sdk_test", forHTTPHeaderField: "Clikgate-SDK-Key")
        let status: Int = await withCheckedContinuation { c in
            session.dataTask(with: request) { _, response, _ in c.resume(returning: (response as? HTTPURLResponse)?.statusCode ?? 0) }.resume()
        }
        XCTAssertEqual(status, 307, "the redirect is the answer")
        XCTAssertEqual(PushRedirects.seen, ["sdk.example.com"], "nothing was sent to the address of the redirect")
    }

    // MARK: Opt-out and permission

    func testAValueSetBackNeverHasAnEarlierTagAlsoAfterARelaunch() throws {
        var tags: [String] = []
        for _ in 0..<3 {
            let m = world.launch()
            for v in [true, false, true, false] {
                m.setOptOut(v)
                tags.append(try XCTUnwrap(m.extras()?["tag"] as? String))
            }
            XCTAssertEqual(world.launch().extras()?["tag"] as? String, tags.last, "no change, no other tag")
        }
        XCTAssertEqual(Set(tags).count, tags.count, "\(tags)")
    }

    func testAPermissionSetBackHasAnotherTag() async {
        let m = world.launch()
        var tags: Set<String> = []
        for p in ["allowed", "denied", "allowed"] {
            world.permission = p
            await m.refreshPermission()
            tags.insert(m.extras()?["tag"] as? String ?? "")
        }
        XCTAssertEqual(tags.count, 3)
    }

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

    func testAnOptOutFlippedAndFlippedBackAroundARequestIsNotTakenForTheOneSent() {
        let p = PushPayload(provider: "apns", token: "a1b2c3d4", apnsEnvironment: "production")
        Clikgate.shared.setPushOptOut(true)
        let sent = p.hash                       // the core reads the hash of "opted out" …
        Clikgate.shared.setPushOptOut(false)
        XCTAssertEqual(p.json["opt_out"] as? Bool, false)   // … the body already says "not opted out" …
        Clikgate.shared.setPushOptOut(true)     // … and the person is opted out again before the answer
        XCTAssertNotEqual(p.hash, sent, "the server holds the other value: the core sends again")
    }

    /// The module as an app runs it (`Host.live`) with a configured core: only the network is a stand-in.
    func testTheLiveModuleTellsTheCoreOfAChangeAndReportsAnOpen() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clikgate-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        var deps = ClikgateDependencies.live()
        let network = URLSessionConfiguration.ephemeral
        network.protocolClasses = [LiveServer.self]
        deps.transport = URLSessionTransport(session: URLSession(configuration: network))
        deps.keychain = MemoryKeychain()
        deps.storageDirectory = dir
        deps.apnsEnvironment = { "sandbox" }
        PushModule.configuration.protocolClasses = [LiveServer.self]   // before the module's first request
        Clikgate.shared.configure(sdkKey: "cg_sdk_test", options: ClikgateOptions(logLevel: .none, automaticPushToken: false),
                                  deps: deps, startTimers: false)
        await eventually("install") { LiveServer.bodies("/v1/sdk/install").count == 1 }
        // The server has it; the core has the answer a moment later
        let latest = Date().addingTimeInterval(30)
        while (try? await Clikgate.shared.requestContext()) == nil, Date() < latest { try? await Task.sleep(nanoseconds: 5_000_000) }

        // Awaited: when it returns the core has nothing left to send, so only the module's signal can make it send
        let core = try XCTUnwrap(Clikgate.shared.currentCore)
        _ = try await Clikgate.shared.requestContext()
        await core.setPushToken("a1b2c3d4", provider: "apns")
        let before = LiveServer.bodies("/v1/sdk/push-token").count
        let optOut = !(Clikgate.pushExtras()?["opt_out"] as? Bool ?? false)
        Clikgate.shared.setPushOptOut(optOut)
        await eventually("the opt-out, at once") { LiveServer.bodies("/v1/sdk/push-token").count == before + 1 }
        let sent = try XCTUnwrap(LiveServer.bodies("/v1/sdk/push-token").last)
        XCTAssertEqual(sent["opt_out"] as? Bool, optOut)
        XCTAssertEqual(sent["token"] as? String, "a1b2c3d4")

        let delivery = "pdl_" + String(UUID().uuidString.filter { $0 != "-" }.prefix(26))
        XCTAssertTrue(Clikgate.shared.handlePushOpened(["cg": ["t": "fp", "d": delivery]]))
        await eventually("the open") { !LiveServer.bodies("/v1/sdk/push/opened").isEmpty }
        XCTAssertEqual(LiveServer.bodies("/v1/sdk/push/opened").compactMap { $0["delivery_id"] as? String }, [delivery])
        let redirect = #selector(URLSessionTaskDelegate.urlSession(_:task:willPerformHTTPRedirection:newRequest:completionHandler:))
        XCTAssertTrue((PushModule.session.delegate as? NSObject)?.responds(to: redirect) == true, "the session of an open follows no redirect")
    }

    func testTheModulesFileIsKeptOutOfBackups() throws {
        world.launch().setOptOut(true)
        let dir = world.file.deletingLastPathComponent()
        XCTAssertEqual(try dir.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    }
}

/// Answers every request with a redirect to another host, and notes which hosts were asked.
final class PushRedirects: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var hosts: [String] = []
    static var seen: [String] {
        get { lock.lock(); defer { lock.unlock() }; return hosts }
        set { lock.lock(); hosts = newValue; lock.unlock() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        PushRedirects.lock.lock()
        PushRedirects.hosts.append(request.url?.host ?? "")
        PushRedirects.lock.unlock()
        let target = URL(string: "https://elsewhere.example.com/collect")!
        let response = HTTPURLResponse(url: request.url!, statusCode: 307, httpVersion: nil, headerFields: ["Location": target.absoluteString])!
        var next = request
        next.url = target
        client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        // When the session refuses to follow, the redirect itself is the answer
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
