import XCTest
@testable import ClikgateMessages

/// The version check: how often (180 seconds by default, 60 to 900, only longer by Clikgate's switch, 600 in Low Data
/// Mode), skipped after other traffic, never in the background, at most 60 an hour, growing waits after failures, a
/// random wait before the manifest, Clikgate's time, and a paired phone's preview wait.
final class VersionCheckTests: XCTestCase {
    /// Answers at once, from what the test queued per path (nil: offline).
    final class Server: MsgServer, @unchecked Sendable {
        var sent: [(path: String, headers: [String: String], body: Data?)] = []
        var answers: [String: [MsgHTTPResponse?]] = [:]
        var otherwise: [String: MsgHTTPResponse] = [:]
        func send(_ path: String, method: String, query: [String: String], headers: [String: String], body: Data?,
                  completion: @escaping @Sendable (MsgHTTPResponse?) -> Void) {
            sent.append((path, headers, body))
            if var list = answers[path], !list.isEmpty {
                let answer = list.removeFirst()
                answers[path] = list
                return completion(answer)
            }
            completion(otherwise[path])
        }
        func report(serverError code: String) {}
        func mode(completion: @escaping @Sendable (String?) -> Void) { completion("test-abc123") }
        func count(_ path: String) -> Int { sent.filter { $0.path == path }.count }
    }

    /// The waits asked for, run by hand.
    final class Timers: @unchecked Sendable {
        var waiting: [(seconds: Double, run: @Sendable () -> Void)] = []
        var delays: [Double] { waiting.map { $0.seconds } }
        func add(_ seconds: Double, _ run: @escaping @Sendable () -> Void) { waiting.append((seconds, run)) }
        /// Runs the waits there are now (not those they ask for).
        func runAll() {
            let now = waiting
            waiting = []
            for item in now { item.run() }
        }
    }

    final class Box: @unchecked Sendable { var changes = 0 }

    private let server = Server(), timers = Timers(), clock = ManualClock(), box = Box(), reports = SkipCollector()
    private lazy var guardian: MsgGuard = {
        let made = MsgGuard()
        made.setReporter(reports)
        return made
    }()

    override func setUp() {
        super.setUp()
        MsgFault.disarmAll()
    }

    override func tearDown() {
        MsgFault.disarmAll()
        super.tearDown()
    }
    private static let version = MsgVersionCheck.path, wait = MsgVersionCheck.waitPath

    private func make() -> MsgVersionCheck {
        let timers = self.timers, box = self.box
        let check = MsgVersionCheck(server, gate: MsgGate(host: FakeHost(), breaker: MsgBreaker()), guardian: guardian)
        check.clock = clock
        check.later = { timers.add($0, $1) }
        check.jitter = 15
        check.onChange = { box.changes += 1 }
        return check
    }

    private func answer(_ version: String, minimum: Int? = nil, time: String = "2030-01-01T00:00:00Z") -> MsgHTTPResponse {
        let body: [String: Any] = ["version": version, "min_interval_seconds": minimum.map { $0 as Any } ?? NSNull(), "server_time": time]
        return MsgHTTPResponse(status: 200, etag: "\"\(version)\"", body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
    }

    private func seconds(_ value: Double) { clock.advance(milliseconds: value * 1_000) }

    func testANothingChangedCheckIsAtMostHalfAKilobyteOnTheWire() throws {
        let check = make()
        server.answers[Self.version] = [answer("v1"), MsgHTTPResponse(status: 304, etag: "\"v1\"")]
        check.foreground(cold: true)
        seconds(180)
        timers.runAll()
        XCTAssertEqual(server.count(Self.version), 2)
        let headers = try XCTUnwrap(server.sent.last?.headers)
        XCTAssertEqual(headers["If-None-Match"], "\"v1\"")
        XCTAssertEqual(headers["X-Clikgate-Check-Interval"], "180")
        XCTAssertNil(server.sent.last?.body)
        // What goes on the wire: the request with the headers the core adds to every message call (a 64-character
        // SDK key, versions, a UUID installation id), and Clikgate's 304 with its ETag and caching headers
        var request = "GET /\(Self.version) HTTP/1.1\r\nHost: api.clikgate.com\r\n"
        let core = ["Clikgate-SDK-Key": "cg_sdk_live_" + String(repeating: "x", count: 52), "Clikgate-SDK-Version": "2.10.10",
                    "Clikgate-SDK-Native-Version": "2.10.10", "Clikgate-Installation-Id": UUID().uuidString,
                    "Accept-Encoding": "gzip, deflate, br"]
        for (name, value) in headers.merging(core, uniquingKeysWith: { a, _ in a }) { request += "\(name): \(value)\r\n" }
        let response = "HTTP/1.1 304 Not Modified\r\nETag: \"v1\"\r\nCache-Control: max-age=30\r\nDate: Wed, 02 Dec 2026 20:30:00 GMT\r\n\r\n"
        XCTAssertLessThanOrEqual(request.utf8.count + 2 + response.utf8.count, 512)
        XCTAssertEqual(box.changes, 0, "nothing changed: no manifest")
    }

    func testTheIntervalIs180ByDefaultAndClampedTo60To900WithOneLogLine() {
        let check = make()
        XCTAssertEqual(check.effective, 180)
        MsgDebugLog.isEnabled = true
        defer { MsgDebugLog.isEnabled = false; MsgDebugLog.clear() }
        MsgDebugLog.clear()
        check.setInterval(30)
        XCTAssertEqual(check.effective, 60)
        XCTAssertEqual(MsgDebugLog.recent.filter { $0.contains("checkInterval") }.count, 1)
        check.setInterval(5_000)
        XCTAssertEqual(check.effective, 900)
        XCTAssertEqual(MsgDebugLog.recent.filter { $0.contains("checkInterval") }.count, 2, "one line each time")
        check.setInterval(120)
        XCTAssertEqual(check.effective, 120)
        XCTAssertEqual(MsgDebugLog.recent.filter { $0.contains("checkInterval") }.count, 2, "nothing for a value inside")
        check.foreground(cold: true)
        XCTAssertEqual(server.sent.last?.headers["X-Clikgate-Check-Interval"], "120", "Check my setup is told")
    }

    func testTheRemoteSwitchCanOnlyLengthenTheInterval() {
        let check = make()
        check.setInterval(120)
        server.answers[Self.version] = [answer("v1", minimum: 600), answer("v1", minimum: 60), answer("v1")]
        check.foreground(cold: true)
        XCTAssertEqual(check.effective, 600)
        XCTAssertEqual(timers.delays, [600])
        seconds(600)
        timers.runAll()
        XCTAssertEqual(check.effective, 120, "a shorter one: the app's")
        seconds(120)
        timers.runAll()
        XCTAssertEqual(check.effective, 120, "none: the app's")
    }

    func testLowDataModeChecksEvery600SecondsOrTheAppsLongerSetting() {
        let check = make()
        check.setLowData(true)
        XCTAssertEqual(check.effective, 600)
        check.setInterval(900)
        XCTAssertEqual(check.effective, 900)
        check.setInterval(60)
        server.otherwise[Self.version] = answer("v1")
        check.foreground(cold: true)
        XCTAssertEqual(timers.delays, [600])
        check.setLowData(false)
        XCTAssertEqual(check.effective, 60)
    }

    func testATurnIsSkippedWhenClikgateAnsweredSomethingElseWithinTheInterval() {
        let check = make()
        server.otherwise[Self.version] = answer("v1")
        server.otherwise["v1/sdk/inapp/events"] = MsgHTTPResponse(status: 200)
        check.foreground(cold: true)
        XCTAssertEqual(server.count(Self.version), 1)
        seconds(100)
        check.send("v1/sdk/inapp/events", method: "POST", query: [:], headers: [:], body: nil) { _ in }
        seconds(80)
        timers.runAll()
        XCTAssertEqual(server.count(Self.version), 1, "events went 80 seconds ago: skipped")
        XCTAssertEqual(timers.delays, [100], "asked again 180 seconds after the events")
        seconds(100)
        timers.runAll()
        XCTAssertEqual(server.count(Self.version), 2)
        // A failed request is no answer
        server.otherwise["v1/sdk/inapp/events"] = MsgHTTPResponse(status: 503)
        seconds(100)
        check.send("v1/sdk/inapp/events", method: "POST", query: [:], headers: [:], body: nil) { _ in }
        seconds(80)
        timers.runAll()
        XCTAssertEqual(server.count(Self.version), 3)
    }

    func testSteadyTrafficStillGetsAVersionCheckAtLeastEverySecondInterval() {
        let check = make()
        server.otherwise[Self.version] = answer("v1")
        server.otherwise["v1/sdk/inapp/events"] = MsgHTTPResponse(status: 200)
        check.foreground(cold: true)
        // Events succeed every 60 seconds for an hour; the timer runs whenever its wait is over
        var at = 0.0, due = timers.delays.first ?? 0, versions: [Double] = [0]
        while at < 3_600 {
            let next = min(due, 60 - at.truncatingRemainder(dividingBy: 60))
            seconds(next)
            at += next
            due -= next
            if at.truncatingRemainder(dividingBy: 60) < 0.001 {
                check.send("v1/sdk/inapp/events", method: "POST", query: [:], headers: [:], body: nil) { _ in }
            }
            if due < 0.001 {
                let before = server.count(Self.version)
                timers.runAll()
                if server.count(Self.version) > before { versions.append(at) }
                due = timers.delays.first ?? 0
            }
        }
        XCTAssertGreaterThan(versions.count, 10)
        for (a, b) in zip(versions, versions.dropFirst()) {
            XCTAssertLessThanOrEqual(b - a, 2 * 180 + 1, "a turn is skipped at most once in a row")
        }
    }

    func testNothingIsAskedInTheBackgroundAndTheRandomWaitIsGivenUp() {
        let check = make()
        server.answers[Self.version] = [answer("v1"), answer("v2")]
        check.foreground(cold: true)
        seconds(180)
        timers.runAll()
        XCTAssertEqual(timers.delays.count, 2, "the next turn and the random wait before the manifest")
        check.background()
        seconds(3_600)
        timers.runAll()
        timers.runAll()
        XCTAssertEqual(server.count(Self.version), 2)
        XCTAssertEqual(box.changes, 0, "the manifest isn't asked for after leaving the front")
        XCTAssertTrue(timers.waiting.isEmpty, "nothing waits any more")
        check.reconnected()
        XCTAssertEqual(server.count(Self.version), 2, "a reconnect in the background asks nothing")
        // Back in front within the interval of a success: no check; after it, one
        server.otherwise[Self.version] = answer("v2")
        check.foreground(cold: false)
        XCTAssertEqual(server.count(Self.version), 3)
        seconds(10)
        check.foreground(cold: false)
        XCTAssertEqual(server.count(Self.version), 3, "one succeeded 10 seconds ago")
    }

    func testALoopingFaultHitsTheCapOf60AnHourNotTheNetwork() {
        let check = make()
        server.otherwise[Self.version] = answer("v1")
        for _ in 0..<500 {
            check.foreground(cold: true)
            check.reconnected()
            seconds(1)
        }
        XCTAssertEqual(server.count(Self.version), 60)
        seconds(3_600)
        check.foreground(cold: true)
        XCTAssertEqual(server.count(Self.version), 61, "a rolling hour")
    }

    func testARunawayTimerWithNoNetworkStopsAt60VersionCallsAnHour() {
        // A broken timer that fires at once, every time, while Clikgate can't be reached: 2,000 turns in no time
        let check = make()
        check.foreground(cold: true)
        for _ in 0..<2_000 { timers.runAll() }
        XCTAssertEqual(server.count(Self.version), 60, "the cap, not the network")
        XCTAssertFalse(timers.waiting.isEmpty, "and it keeps going, without the network")
        seconds(3_599)
        timers.runAll()
        XCTAssertEqual(server.count(Self.version), 60, "still within the hour")
        seconds(2)
        timers.runAll()
        XCTAssertEqual(server.count(Self.version), 61)
    }

    func testFailuresWaitLongerEachTimeUpTo15MinutesThenBackToNormal() {
        let check = make()
        check.foreground(cold: true)
        var waits: [Double] = []
        for _ in 0..<9 {
            waits.append(contentsOf: timers.delays)
            seconds(timers.delays.first ?? 0)
            timers.runAll()
        }
        XCTAssertEqual(waits, [60, 120, 240, 480, 900, 900, 900, 900, 900], "and stays at 900")
        XCTAssertEqual(server.count(Self.version), 10)
        XCTAssertEqual(box.changes, 0, "nothing for the person, the stored manifest stays")
        server.otherwise[Self.version] = answer("v1")
        seconds(900)
        timers.runAll()
        XCTAssertEqual(Set(timers.delays), [180, 15], "back to normal after a success (and the manifest, as the opening's check failed)")
        XCTAssertEqual(MsgVersionCheck.backoff(40), 900)
    }

    func testANewVersionHasTheManifestAskedForAfterARandomWaitOfUpTo30Seconds() {
        let check = make()
        server.answers[Self.version] = [answer("v1"), answer("v2"), answer("v3")]
        check.foreground(cold: true)
        XCTAssertEqual(timers.delays, [180], "the first version on opening: the manifest was asked for anyway")
        check.jitter = 15
        seconds(180)
        timers.runAll()
        XCTAssertEqual(Set(timers.delays), [180, 15])
        XCTAssertEqual(box.changes, 0, "not before the random wait")
        seconds(15)
        timers.runAll()
        XCTAssertEqual(box.changes, 1)
        check.jitter = 30
        seconds(180)
        timers.runAll()
        XCTAssertTrue(timers.delays.contains(30), "at most 30 seconds")
    }

    func testAFaultInTheTimerIsCaughtByTheGuardAndTheNextCheckStillComesOnTime() {
        let check = make()
        server.otherwise[Self.version] = answer("v1")
        check.foreground(cold: true)
        XCTAssertEqual(server.count(Self.version), 1)
        let hits = MsgFault.hitCount(MsgVersionCheck.site)
        MsgFault.arm(MsgVersionCheck.site, .error(nil), times: 1)
        seconds(180)
        timers.runAll()
        XCTAssertEqual(MsgFault.hitCount(MsgVersionCheck.site), hits + 1, "the fault was thrown in the timer's turn")
        XCTAssertEqual(server.count(Self.version), 1, "that turn did nothing")
        XCTAssertEqual(reports.reasons, [.faultInjected], "reported and counted by the guard")
        XCTAssertEqual(timers.delays, [180], "the next turn is still set, an interval on")
        seconds(180)
        timers.runAll()
        XCTAssertEqual(server.count(Self.version), 2, "and comes on time")
        XCTAssertEqual(timers.delays, [180])
        // A fault while a paired phone's wait is read: caught too, and it waits as after a failure
        MsgFault.arm(MsgVersionCheck.site, .error(nil), times: 1)
        server.answers[Self.wait] = [MsgHTTPResponse(status: 200, body: Data(#"{"session_open":true,"pending":true}"#.utf8))]
        check.pair("pvw_abc")
        XCTAssertEqual(server.count(Self.wait), 1)
        XCTAssertEqual(box.changes, 0, "the answer wasn't read")
        XCTAssertTrue(timers.delays.contains(60))
    }

    func testClikgatesTimeIsKeptFromItsLastAnswer() throws {
        let check = make()
        server.answers[Self.version] = [answer("v1", time: "2030-01-01T00:00:00Z")]
        check.foreground(cold: true)
        seconds(10)
        let expected = try XCTUnwrap(MsgJSON.date("2030-01-01T00:00:10Z"))
        XCTAssertEqual(check.now.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 0.01)
    }

    func testOnlyAPairedPhoneWaitsForPreviewsAndOnlyInFront() throws {
        let check = make()
        server.otherwise[Self.version] = answer("v1")
        check.foreground(cold: true)
        XCTAssertEqual(server.count(Self.wait), 0, "an ordinary phone never waits")
        let open: (Bool) -> MsgHTTPResponse = { pending in
            MsgHTTPResponse(status: 200, body: Data(#"{"session_open":true,"pending":\#(pending)}"#.utf8))
        }
        server.answers[Self.wait] = [open(true), MsgHTTPResponse(status: 200, body: Data(#"{"session_open":false,"retry_after_seconds":200}"#.utf8))]
        check.pair("pvw_abc")
        XCTAssertEqual(server.count(Self.wait), 2, "while the session is open: again at once")
        let sent = try XCTUnwrap(server.sent.first { $0.path == Self.wait }?.body)
        XCTAssertEqual(MsgFile.object(sent)?["preview_id"] as? String, "pvw_abc")
        XCTAssertEqual(box.changes, 1, "a preview is waiting: the manifest at once, with no random wait")
        XCTAssertTrue(timers.delays.contains(200), "no session: once per the time Clikgate names")
        check.pair(nil)
        timers.runAll()
        XCTAssertEqual(server.count(Self.wait), 2, "unpaired: no more")
        check.pair("pvw_abc")
        check.background()
        timers.runAll()
        let before = server.count(Self.wait)
        timers.runAll()
        XCTAssertEqual(server.count(Self.wait), before, "nothing in the background")
        // A session that answers at once forever hits its own cap of 240 an hour, apart from the version cap
        server.otherwise[Self.wait] = open(false)
        let versions = server.count(Self.version)
        check.foreground(cold: false)
        XCTAssertGreaterThan(server.count(Self.wait), before)
        XCTAssertEqual(server.count(Self.wait), 240, "all of this within the hour")
        XCTAssertEqual(server.count(Self.version), versions, "the waits don't use the version calls' cap")
    }
}
