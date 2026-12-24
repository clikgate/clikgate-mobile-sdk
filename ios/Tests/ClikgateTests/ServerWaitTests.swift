import XCTest
@testable import Clikgate

/// A wait the server asks for (`Retry-After`, `retry_after_ms`) is a number from outside: it is never waited for
/// longer than 15 minutes, a value that isn't a number of seconds is no wait at all, and none of them stops the app.
final class ServerWaitTests: XCTestCase {
    var h: Harness!
    let server = StubServer.shared

    override func setUp() {
        super.setUp()
        server.reset()
        h = Harness()
    }

    override func tearDown() {
        h.cleanUp()
        super.tearDown()
    }

    private func unavailable(_ retryAfter: String) -> StubResponse {
        StubResponse(status: 503, body: Data(#"{"error":{"code":"unavailable","message":"x"}}"#.utf8), headers: ["Retry-After": retryAfter])
    }

    /// The first wait of an install whose first answer is a 503 with this `Retry-After`.
    private func firstWait(_ retryAfter: String) async -> Double? {
        server.reset()
        h.cleanUp()
        h = Harness()
        stubHappyPath()
        server.on("POST /v1/sdk/install", unavailable(retryAfter), .fixture("install_response_organic"))
        let core = h.makeCore()
        await core.start(startTimers: false)
        let done = await core.currentState().installDone
        XCTAssertTrue(done, "the install is sent again after Retry-After: \(retryAfter)")
        return h.clock.sleeps.first
    }

    func testAWaitThatIsNotANumberOfSecondsIsTheUsualWait() async {
        // (The usual first wait is 1 s; the tests' jitter is 0)
        for header in ["inf", "+inf", "-inf", "infinity", "nan", "NaN", "-nan", "soon", ""] {
            let wait = await firstWait(header)
            XCTAssertEqual(wait, 1, "Retry-After: \(header)")
        }
    }

    func testANegativeWaitIsTheUsualWait() async {
        for header in ["-5", "-1e30", "-0"] {
            let wait = await firstWait(header)
            XCTAssertEqual(wait, 1, "Retry-After: \(header)")
        }
    }

    func testAHugeWaitIsCutTo15Minutes() async {
        for header in ["901", "86400", "99999999999", "1e30", "1.7976931348623157e308", "9223372036854775807"] {
            let wait = await firstWait(header)
            XCTAssertEqual(wait, 900, "Retry-After: \(header)")
        }
    }

    func testAWaitWithinTheLimitIsKept() async {
        var wait = await firstWait("7")
        XCTAssertEqual(wait, 7)
        wait = await firstWait("900")
        XCTAssertEqual(wait, 900)
        wait = await firstWait("0.5")
        XCTAssertEqual(wait, 1, "never shorter than the usual wait")
    }

    func testAHugeWaitInTheBodyIsCutTo15Minutes() async {
        for ms in ["9223372036854775807", "1000000000000", "900001"] {
            server.reset()
            h.cleanUp()
            h = Harness()
            stubHappyPath()
            server.on("POST /v1/sdk/install",
                      .json(#"{"error":{"code":"rate_limited","message":"x","retry_after_ms":\#(ms)}}"#, status: 429),
                      .fixture("install_response_organic"))
            let core = h.makeCore()
            await core.start(startTimers: false)
            XCTAssertEqual(h.clock.sleeps.first, 900, "retry_after_ms: \(ms)")
        }
    }

    func testANegativeWaitInTheBodyIsTheUsualWait() async {
        stubHappyPath()
        server.on("POST /v1/sdk/install",
                  .json(#"{"error":{"code":"rate_limited","message":"x","retry_after_ms":-9223372036854775808}}"#, status: 429),
                  .fixture("install_response_organic"))
        let core = h.makeCore()
        await core.start(startTimers: false)
        XCTAssertEqual(h.clock.sleeps.first, 1)
    }

    func testTheWaitIsCutAfterItsRandomExtra() async {
        // 25 % extra on 800 s would be 1,000 s
        let wait = APIClient(baseURL: ClikgateOptions.defaultApiBaseUrl, sdkKey: "cg_sdk_test",
                             transport: URLSessionTransport(session: StubURLProtocol.session()), clock: h.clock,
                             jitter: { 1 }, wrapper: nil, logger: h.logger)
        server.on("GET /x", unavailable("800"), .ok)
        let request = wait.makeRequest(method: "GET", path: "x", body: nil, installationId: nil, identityToken: nil, idempotencyKey: nil)
        _ = await wait.send({ .success(request) }, retry: .attempts(2))
        XCTAssertEqual(h.clock.sleeps, [900])
    }

    func testAnInteractiveCallStillGivesUpOnALongWait() async {
        // (`maxRetryDelay`: a wait longer than the call allows returns the failure; the cut doesn't turn it into a retry)
        let api = APIClient(baseURL: ClikgateOptions.defaultApiBaseUrl, sdkKey: "cg_sdk_test",
                            transport: URLSessionTransport(session: StubURLProtocol.session()), clock: h.clock,
                            jitter: { 0 }, wrapper: nil, logger: h.logger)
        server.on("GET /x", unavailable("1e30"), .ok)
        let request = api.makeRequest(method: "GET", path: "x", body: nil, installationId: nil, identityToken: nil, idempotencyKey: nil)
        let result = await api.send({ .success(request) }, retry: .attempts(5), maxRetryDelay: 300)
        guard case .failure = result else { return XCTFail("not retried") }
        XCTAssertTrue(h.clock.sleeps.isEmpty)
        XCTAssertEqual(server.requests("GET /x").count, 1)
    }

    func testTheDebugLogOfARetryTakesAnyWait() async {
        // (With debug logging on, the wait used to be printed as a whole number: a trap for a wait no Int holds)
        let lines = LogLines()
        let logger = ClikgateLogger(level: .debug)
        logger.testSink = { lines.add($0) }
        let api = APIClient(baseURL: ClikgateOptions.defaultApiBaseUrl, sdkKey: "cg_sdk_test",
                            transport: URLSessionTransport(session: StubURLProtocol.session()), clock: h.clock,
                            jitter: { 0 }, wrapper: nil, logger: logger)
        server.on("GET /x", unavailable("1e30"), unavailable("inf"), unavailable("nan"), .ok)
        let request = api.makeRequest(method: "GET", path: "x", body: nil, installationId: nil, identityToken: nil, idempotencyKey: nil)
        let result = await api.send({ .success(request) }, retry: .forever)
        guard case .success = result else { return XCTFail("the call went through in the end") }
        XCTAssertEqual(h.clock.sleeps, [900, 2, 4])
        XCTAssertEqual(lines.all.filter { $0.contains("retrying") }.count, 3)
    }

    func testAPendingInstallNeverWaitsLongerThan15Minutes() async {
        stubHappyPath()
        var pending = Fixtures.json("install_response_pending")
        pending["retry_after_ms"] = 9_223_372_036_854_775_807
        let body = String(data: try! JSONSerialization.data(withJSONObject: pending), encoding: .utf8)!
        server.on("POST /v1/sdk/install", .json(body), .fixture("install_response_organic"))
        let core = h.makeCore()
        await core.start(startTimers: false)
        await eventually { self.server.requests("POST /v1/sdk/install").count == 2 }
        XCTAssertEqual(h.clock.sleeps.max(), 900)
    }

    func testANegativePendingWaitIsNoWait() async {
        stubHappyPath()
        var pending = Fixtures.json("install_response_pending")
        pending["retry_after_ms"] = -5000
        let body = String(data: try! JSONSerialization.data(withJSONObject: pending), encoding: .utf8)!
        server.on("POST /v1/sdk/install", .json(body), .fixture("install_response_organic"))
        let core = h.makeCore()
        await core.start(startTimers: false)
        await eventually { self.server.requests("POST /v1/sdk/install").count == 2 }
        XCTAssertFalse(h.clock.sleeps.contains { $0 < 0 || $0 > 900 })
    }

    // MARK: The real clock

    func testTheClockTakesAnyNumberWithoutStopping() async {
        let clock = SystemClock()
        // No wait at all
        for seconds in [Double.nan, -Double.nan, -1, -Double.infinity, 0, -1e30] {
            let started = Date()
            await clock.sleep(seconds: seconds)
            XCTAssertLessThan(Date().timeIntervalSince(started), 1, "\(seconds)")
        }
        // A wait no nanosecond count holds: it waits (until cancelled) instead of stopping the app
        for seconds in [Double.infinity, 1e30, 1.9e10, Double.greatestFiniteMagnitude, Double(Int.max)] {
            let task = Task { await clock.sleep(seconds: seconds) }
            try? await Task.sleep(nanoseconds: 20_000_000)
            task.cancel()
            await task.value
        }
        let started = Date()
        await clock.sleep(seconds: 0.05)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.04)
    }
}

final class LogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return lines }
}
