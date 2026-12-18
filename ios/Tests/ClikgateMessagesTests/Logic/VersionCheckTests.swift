import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The version check: how often (180 seconds by default, 60 to 900, only longer by Clikgate's switch, 600 in Low Data
/// Mode), skipped after other traffic, never in the background, at most 60 an hour, growing waits after failures, a
/// random wait before the manifest, the manifest owed until it is kept, Clikgate's time, and a paired phone's
/// preview wait.
final class VersionCheckTests: XCTestCase {
    /// Answers at once, from what the test queued per path (nil: offline).
    final class Server: MsgServer, @unchecked Sendable {
        var sent: [(path: String, headers: [String: String], body: Data?)] = []
        var answers: [String: [MsgHTTPResponse?]] = [:]
        var otherwise: [String: MsgHTTPResponse] = [:]
        /// While true, an answer waits here until the test lets it arrive.
        var holds = false
        var held: [@Sendable () -> Void] = []
        func arrive() {
            let now = held
            held = []
            for item in now { item() }
        }
        func send(_ path: String, method: String, query: [String: String], headers: [String: String], body: Data?,
                  completion: @escaping @Sendable (MsgHTTPResponse?) -> Void) {
            sent.append((path, headers, body))
            if holds {
                let answer = otherwise[path]
                return held.append { completion(answer) }
            }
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
        /// Runs only the waits of `seconds` there are now.
        func run(_ seconds: Double) {
            let now = waiting.filter { $0.seconds == seconds }
            waiting = waiting.filter { $0.seconds != seconds }
            for item in now { item.run() }
        }
        /// Runs the waits there are now (not those they ask for).
        func runAll() {
            let now = waiting
            waiting = []
            for item in now { item.run() }
        }
    }

    /// The manifest asked for, whether the (pretend) loader keeps it, and the phone's date: 2030-01-01T00:00:00Z.
    final class Box: @unchecked Sendable { var changes = 0; var keeps = true; var wall = 1_893_456_000.0 }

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
        check.date = { box.wall }
        // The loader: the request goes out, and its answer is kept (or not)
        check.onChange = { [weak check] in
            box.changes += 1
            check?.fetched(nil)
            check?.fetched(box.keeps)
        }
        return check
    }

    /// The app opens: its manifest is asked for and kept, and the version is checked.
    private func opened(_ check: MsgVersionCheck) {
        check.fetched(nil)
        check.fetched(true)
        check.foreground(cold: true)
    }

    private func answer(_ version: String, minimum: Int? = nil, time: String = "2030-01-01T00:00:00Z") -> MsgHTTPResponse {
        let body: [String: Any] = ["version": version, "min_interval_seconds": minimum.map { $0 as Any } ?? NSNull(), "server_time": time]
        return MsgHTTPResponse(status: 200, etag: "\"\(version)\"", body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
    }

    /// Time passes awake: the clock and the date move together.
    private func seconds(_ value: Double) {
        clock.advance(milliseconds: value * 1_000)
        box.wall += value
    }

    func testANothingChangedCheckIsAtMostHalfAKilobyteOnTheWire() throws {
        let check = make()
        server.otherwise[Self.version] = answer("v1", minimum: 180)
        opened(check)
        seconds(180)
        timers.runAll()
        XCTAssertEqual(server.count(Self.version), 2)
        let headers = try XCTUnwrap(server.sent.last?.headers)
        XCTAssertNil(headers["If-None-Match"], "every answer is whole: it carries Clikgate's minimum and time")
        XCTAssertEqual(headers["X-Clikgate-Check-Interval"], "180")
        XCTAssertNil(server.sent.last?.body)
        // What goes on the wire: the request with the headers the core adds to every message call (a 64-character
        // SDK key, versions, a UUID installation id) and URLSession's own, and Clikgate's answer with its headers
        var request = "GET /\(Self.version) HTTP/1.1\r\nHost: api.clikgate.com\r\n"
        let core = ["Clikgate-SDK-Key": "cg_sdk_live_" + String(repeating: "x", count: 52), "Clikgate-SDK-Version": "2.10.10",
                    "Clikgate-SDK-Native-Version": "2.10.10", "Clikgate-Installation-Id": UUID().uuidString,
                    "Accept-Encoding": "gzip, deflate, br", "Accept": "*/*", "Accept-Language": "en-GB,en;q=0.9",
                    "User-Agent": "PayEase/1234 CFNetwork/3826.500.111 Darwin/24.4.0"]
        for (name, value) in headers.merging(core, uniquingKeysWith: { a, _ in a }) { request += "\(name): \(value)\r\n" }
        let body = answer("v1abcdefghij", minimum: 180).body
        let response = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nETag: \"v1abcdefghij\"\r\n"
            + "Cache-Control: max-age=30\r\nDate: Wed, 02 Dec 2026 20:30:00 GMT\r\n\r\n"
        XCTAssertLessThanOrEqual(response.utf8.count + body.count, 512, "the answer")
        XCTAssertLessThanOrEqual(request.utf8.count + 2, 512, "the question")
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
        opened(check)
        XCTAssertEqual(server.sent.last?.headers["X-Clikgate-Check-Interval"], "120", "Check my setup is told")
    }

    func testTheRemoteSwitchCanOnlyLengthenTheInterval() {
        let check = make()
        check.setInterval(120)
        server.answers[Self.version] = [answer("v1", minimum: 600), answer("v1", minimum: 60), answer("v1")]
        opened(check)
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
        opened(check)
        XCTAssertEqual(timers.delays, [600])
        check.setLowData(false)
        XCTAssertEqual(check.effective, 60)
    }

    func testATurnIsSkippedWhenClikgateAnsweredSomethingElseWithinTheInterval() {
        let check = make()
        server.otherwise[Self.version] = answer("v1")
        server.otherwise["v1/sdk/inapp/events"] = MsgHTTPResponse(status: 200)
        opened(check)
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
        opened(check)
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
        opened(check)
        seconds(180)
        timers.runAll()
        XCTAssertEqual(timers.delays.count, 2, "the next turn and the random wait before the manifest")
        check.background()
        seconds(3_600)
        timers.runAll()
        timers.runAll()
        XCTAssertEqual(server.count(Self.version), 2)
        XCTAssertEqual(box.changes, 0, "the manifest isn't asked for while away")
        XCTAssertTrue(timers.waiting.isEmpty, "nothing waits any more")
        check.reconnected()
        XCTAssertEqual(server.count(Self.version), 2, "a reconnect in the background asks nothing")
        // Back in front after the interval: a check, and the manifest of v2, still owed, after its random wait
        server.otherwise[Self.version] = answer("v2")
        check.foreground(cold: false)
        XCTAssertEqual(server.count(Self.version), 3)
        XCTAssertTrue(timers.delays.contains(15))
        timers.runAll()
        XCTAssertEqual(box.changes, 1, "the manifest given up while away is asked for once back")
        seconds(10)
        check.foreground(cold: false)
        XCTAssertEqual(server.count(Self.version), 3, "one succeeded 10 seconds ago")
    }

    func testALoopingFaultHitsTheCapOf60AnHourNotTheNetwork() {
        let check = make()
        server.otherwise[Self.version] = answer("v1")
        opened(check)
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
        opened(check)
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
        opened(check)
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
        XCTAssertEqual(timers.delays, [180], "back to normal after a success (the opening's manifest was kept)")
        XCTAssertEqual(MsgVersionCheck.backoff(40), 900)
    }

    func testANewVersionHasTheManifestAskedForAfterARandomWaitOfUpTo30Seconds() {
        let check = make()
        server.answers[Self.version] = [answer("v1"), answer("v2"), answer("v3")]
        opened(check)
        XCTAssertEqual(timers.delays, [180], "the first version on opening: its manifest was the opening's")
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
        opened(check)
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
        box.wall -= 3_600   // the phone's clock is an hour slow
        server.answers[Self.version] = [answer("v1", time: "2030-01-01T00:00:00Z")]
        opened(check)
        seconds(10)
        let expected = try XCTUnwrap(MsgJSON.date("2030-01-01T00:00:10Z"))
        XCTAssertEqual(check.now.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 0.01)
    }

    func testOnlyAPairedPhoneWaitsForPreviewsAndOnlyInFront() throws {
        let check = make()
        server.otherwise[Self.version] = answer("v1")
        opened(check)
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

    // MARK: The review's findings

    func testAfterANightAsleepTheReturnChecksAndClikgatesTimeIsNotANightBehind() throws {
        let check = make()
        server.answers[Self.version] = [answer("v1", time: "2030-01-01T00:00:00Z"), answer("v1", time: "2030-01-01T08:01:02Z")]
        opened(check)
        seconds(60)
        check.background()
        // Eight hours with the phone locked: the date moves on, the clock that stops in sleep only 2 seconds
        clock.advance(milliseconds: 2_000)
        box.wall += 28_800
        let expected = try XCTUnwrap(MsgJSON.date("2030-01-01T08:01:00Z"))
        XCTAssertEqual(check.now.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 5, "Clikgate's time counts the night")
        check.foreground(cold: false)
        XCTAssertEqual(server.count(Self.version), 2, "back after a night: one check")
    }

    func testAScheduleShowsOnlyWhenBothClocksAllowItAndItsEndComesByTheEarlierClock() throws {
        let check = make()
        server.otherwise[Self.version] = answer("v1", time: "2030-01-01T01:00:00Z")   // Clikgate an hour ahead
        opened(check)
        let schedule = MsgSchedule()
        schedule.startsAt = Date(timeIntervalSince1970: box.wall - 60)
        schedule.endsAt = Date(timeIntervalSince1970: box.wall + 1_800)
        XCTAssertFalse(check.allows(schedule), "past its end by Clikgate's time: held back")
        XCTAssertEqual(check.until(Date(timeIntervalSince1970: box.wall + 7_200)), 3_600, accuracy: 0.01, "the end comes by Clikgate's time first")
        schedule.endsAt = Date(timeIntervalSince1970: box.wall + 7_200)
        XCTAssertTrue(check.allows(schedule))
        schedule.startsAt = Date(timeIntervalSince1970: box.wall + 60)
        XCTAssertFalse(check.allows(schedule), "not started by the phone's clock: held back")
        // A Clikgate time more than a day away is left out
        server.otherwise[Self.version] = answer("v1", time: "2030-01-03T00:00:00Z")
        check.reconnected()
        XCTAssertEqual(check.now.timeIntervalSince1970, box.wall + 3_600, accuracy: 0.01, "the last time that was believable stays")
        XCTAssertEqual(check.until(Date(timeIntervalSince1970: box.wall + 100)), 100 - 3_600, accuracy: 0.01)
    }

    func testAManifestWhoseRandomWaitWasGivenUpIsStillAskedFor() {
        let check = make()
        server.answers[Self.version] = [answer("v1"), answer("v2")]
        server.otherwise[Self.version] = answer("v2")
        opened(check)
        seconds(180)
        timers.runAll()
        XCTAssertEqual(Set(timers.delays), [180, 15])
        // Control Center for five seconds, within the random wait
        check.background()
        seconds(5)
        check.foreground(cold: false)
        XCTAssertEqual(server.count(Self.version), 2, "back within the interval: no check")
        timers.runAll()
        XCTAssertEqual(box.changes, 1, "the manifest of v2 is still owed, and asked for")
        for _ in 0..<5 {
            seconds(180)
            timers.runAll()
        }
        XCTAssertEqual(box.changes, 1, "once kept, not again")
    }

    func testAManifestThatFailsIsAskedForAgainWithItsOwnWaits() {
        let check = make()
        server.answers[Self.version] = [answer("v1")]
        server.otherwise[Self.version] = answer("v2")
        opened(check)
        box.keeps = false
        seconds(180)
        timers.runAll()
        XCTAssertEqual(Set(timers.delays), [180, 15], "v2 seen: the next turn, and the manifest after the random wait")
        seconds(15)
        timers.run(15)
        XCTAssertEqual(box.changes, 1)
        // The manifest's own waits (the version's turn at 180 s is left alone meanwhile)
        var waits: [Double] = []
        for _ in 0..<6 {
            let wait = timers.delays.filter { $0 != 180 }.max() ?? 0
            waits.append(wait)
            seconds(wait)
            timers.run(wait)
            timers.run(0)
        }
        XCTAssertEqual(waits, [60, 120, 240, 480, 900, 900])
        XCTAssertEqual(box.changes, 7, "asked for again after each wait")
        box.keeps = true
        seconds(900)
        timers.run(900)
        timers.run(0)
        XCTAssertEqual(box.changes, 8, "kept at last")
        for _ in 0..<5 {
            seconds(180)
            timers.runAll()
        }
        XCTAssertEqual(box.changes, 8, "and not asked for again")
    }

    func testTheOwedManifestIsAskedForAtMost30TimesAnHour() {
        let check = make()
        var number = 0
        server.otherwise[Self.version] = answer("v0")
        opened(check)
        for _ in 0..<100 {
            number += 1
            server.answers[Self.version] = [answer("v\(number)")]
            check.reconnected()
            timers.runAll()
            seconds(20)
        }
        XCTAssertEqual(server.count(Self.version), 60)
        XCTAssertEqual(box.changes, 30)
    }

    /// Not only the owed manifest: whoever asks for it (a language switch, the blocks add-on, a request kept while one
    /// was on its way), it is asked for at most 30 times an hour. A paired phone's follow its preview waits.
    func testTheManifestIsAskedForAtMost30TimesAnHourWhoeverAsks() {
        let check = make()
        let manifest = MsgVersionCheck.manifestPath
        func ask() { check.send(manifest, method: "GET", query: [:], headers: [:], body: nil) { _ in } }
        for _ in 0..<100 { ask() }
        XCTAssertEqual(server.count(manifest), 30)
        seconds(3_600)
        ask()
        XCTAssertEqual(server.count(manifest), 31, "an hour later")
        // The owed manifest's own count is not taken twice
        server.otherwise[Self.version] = answer("v0")
        opened(check)
        server.answers[Self.version] = [answer("v1")]
        seconds(200)
        timers.runAll()
        timers.runAll()
        XCTAssertEqual(box.changes, 1)
        for _ in 0..<30 { ask() }
        XCTAssertEqual(server.count(manifest), 31 + 29, "the owed manifest's request counted once, not twice")
        check.pair("pv_1")
        for _ in 0..<40 { ask() }
        XCTAssertEqual(server.count(manifest), 60 + 40, "a paired phone: bounded by its preview waits")
    }

    /// Installing the blocks add-on asks for the manifest again: at once unless one failed and is waiting, when it is
    /// owed and asked for after that wait.
    func testTheBlocksAddOnsAskWaitsAfterAFailedManifest() {
        let check = make()
        server.otherwise[Self.version] = answer("v1")
        opened(check)
        XCTAssertTrue(check.askAgain(), "nothing failed")
        check.fetched(nil)
        XCTAssertTrue(check.askAgain(), "one on its way keeps it")
        check.fetched(false)
        XCTAssertFalse(check.askAgain(), "waits after a failure")
        let before = box.changes
        timers.runAll()
        XCTAssertEqual(box.changes, before, "not before the wait")
        seconds(60)
        timers.runAll()
        timers.runAll()
        XCTAssertEqual(box.changes, before + 1, "owed, and asked for once the wait is over")
    }

    func testInLowDataModeAFailureOrAReconnectNeverChecksSoonerThan600Seconds() {
        let check = make()
        check.setLowData(true)
        opened(check)
        var waits: [Double] = []
        for _ in 0..<5 {
            waits.append(contentsOf: timers.delays)
            seconds(timers.delays.first ?? 0)
            timers.runAll()
        }
        XCTAssertEqual(waits, [600, 600, 600, 600, 900])
        server.otherwise[Self.version] = answer("v1")
        seconds(900)
        timers.runAll()
        let asked = server.count(Self.version)
        seconds(100)
        check.reconnected()
        XCTAssertEqual(server.count(Self.version), asked, "a reconnect 100 s after a success waits for the floor")
        seconds(500)
        check.reconnected()
        XCTAssertEqual(server.count(Self.version), asked + 1)
    }

    func testClikgatesMinimumIsAWholeNumberOfSecondsUpToAnHour() {
        let check = make()
        server.answers[Self.version] = [answer("v1", minimum: 600), answer("v1", minimum: 1_000_000_000), answer("v1", minimum: -5),
                                        answer("v1", minimum: 3_600), answer("v1")]
        opened(check)
        XCTAssertEqual(check.effective, 600)
        for expected in [600.0, 600, 3_600, 180] {
            seconds(3_600)
            check.reconnected()
            XCTAssertEqual(check.effective, expected)
        }
        // Not whole: left out
        let half = MsgHTTPResponse(status: 200, body: Data(#"{"version":"v1","min_interval_seconds":600.5,"server_time":"2030-01-01T00:00:00Z"}"#.utf8))
        server.answers[Self.version] = [half]
        seconds(3_600)
        check.reconnected()
        XCTAssertEqual(check.effective, 180)
    }

    func testClikgatesMinimumReachesThePhoneWhileTheVersionStaysTheSame() {
        let check = make()
        server.answers[Self.version] = [answer("v1"), answer("v1", minimum: 900)]
        opened(check)
        XCTAssertEqual(check.effective, 180)
        seconds(180)
        timers.runAll()
        XCTAssertEqual(check.effective, 900)
        XCTAssertNil(server.sent.last?.headers["If-None-Match"])
    }

    func testAnAppWithoutASigningKeyForItsModeMakesNoCalls() {
        let signing = MsgSigning(identifier: TestSigner.bundleId)
        signing.setKeys([TestKey(role: "test", name: "ed25519 test key 1").text])
        let gate = MsgGate(host: FakeHost(), breaker: MsgBreaker(), signing: signing)
        XCTAssertTrue(gate.mayUseNetwork, "before the mode is known: any key")
        signing.use(file: TestFiles.folder(self).appendingPathComponent("s.json"), test: false)
        XCTAssertFalse(gate.mayUseNetwork, "a Live key mode and only a test key")
        let check = MsgVersionCheck(server, gate: gate, guardian: guardian)
        check.later = { [timers] in timers.add($0, $1) }
        check.foreground(cold: true)
        check.reconnected()
        XCTAssertEqual(server.count(Self.version), 0)
        signing.use(file: TestFiles.folder(self).appendingPathComponent("t.json"), test: true)
        XCTAssertTrue(gate.mayUseNetwork, "a Test key mode with its test key")
    }

    // MARK: The re-check's findings

    func testAKeptManifestClearsTheWaitOfTheFailuresBeforeIt() {
        let check = make()
        server.answers[Self.version] = [answer("v1")]
        server.otherwise[Self.version] = answer("v2")
        opened(check)
        box.keeps = false
        seconds(180)
        timers.runAll()
        seconds(15)
        timers.run(15)
        for _ in 0..<4 {
            let wait = timers.delays.filter { $0 != 180 && $0 != 165 }.max() ?? 0
            seconds(wait)
            timers.run(wait)
            timers.run(0)
        }
        XCTAssertTrue(timers.delays.contains(900), "five failures: the next ask in 900 s")
        // A request from elsewhere (a goal screen) is kept; then v3 is seen
        check.fetched(nil)
        check.fetched(true)
        server.otherwise[Self.version] = answer("v3")
        seconds(60)
        check.reconnected()
        XCTAssertTrue(timers.delays.contains(15), "v3's manifest after its random wait, not when the old wait ends")
    }

    func testAnAskArmedBeforeARequestWentOutOrFailedIsLetGo() {
        let check = make()
        server.answers[Self.version] = [answer("v1")]
        server.otherwise[Self.version] = answer("v2")
        opened(check)
        seconds(180)
        timers.runAll()
        XCTAssertTrue(timers.delays.contains(15), "v2 seen: an ask armed")
        // Meanwhile a request from elsewhere goes out, and a version answer lands while it is on its way
        check.fetched(nil)
        seconds(5)
        check.reconnected()
        XCTAssertEqual(timers.delays.filter { $0 == 15 }.count, 1, "none armed while a request is on its way")
        check.fetched(false)
        seconds(10)
        timers.run(15)
        XCTAssertEqual(box.changes, 0, "the ask armed before the request is let go")
        XCTAssertTrue(timers.delays.contains(60), "the next ask waits out the failure's 60 s")
        seconds(60)
        timers.run(60)
        timers.run(0)
        XCTAssertEqual(box.changes, 1)
    }

    func testAShowingsEndIsWaitedForAgainWhenALaterAnswerMovesClikgatesTimeBack() {
        let check = make()
        box.wall += 0.1
        server.answers[Self.version] = [answer("v1", time: "2030-01-01T00:00:03Z")]   // the phone 2.9 s slow
        opened(check)
        let end = Date(timeIntervalSince1970: 1_893_456_000 + 3_600)
        let schedule = MsgSchedule()
        schedule.endsAt = end
        let wait = check.until(end) + 0.05   // as the showing's wait is armed
        XCTAssertNil(check.endAgain(end), "not yet: far ahead")
        seconds(wait)
        // The next answer: Clikgate's time a second back (whole seconds)
        server.answers[Self.version] = [answer("v1", time: "2030-01-01T00:59:59Z")]
        check.reconnected()
        XCTAssertTrue(check.allows(schedule), "Clikgate's time is short of the end")
        let again = check.endAgain(end)
        XCTAssertNotNil(again, "so the end is waited for again")
        seconds((again ?? 0) + 0.05)
        XCTAssertFalse(check.allows(schedule), "and then the message leaves")
        XCTAssertNil(check.endAgain(end))
    }

    // MARK: Asleep: the launch's one check

    /// A checker whose gate is asleep: the core's switch says nothing is published.
    private func asleep(_ gate: MsgGate = MsgGate(host: FakeHost(activated: false), breaker: MsgBreaker())) -> MsgVersionCheck {
        let check = MsgVersionCheck(server, gate: gate, guardian: guardian)
        let timers = self.timers, box = self.box
        check.clock = clock
        check.later = { timers.add($0, $1) }
        check.jitter = 15
        check.onChange = { box.changes += 1 }
        return check
    }

    private func active(_ on: Bool) -> MsgHTTPResponse {
        MsgHTTPResponse(status: 200, body: Data(#"{"version":"v1","active":\#(on),"min_interval_seconds":null,"server_time":"2030-01-01T00:00:00Z"}"#.utf8))
    }

    func testAsleepTheLaunchMakesOneCheckAndActiveWakesTheModule() {
        let check = asleep()
        server.otherwise[Self.version] = active(true)
        check.foreground(cold: true)
        XCTAssertEqual(server.count(Self.version), 1, "one call, past the core's switch")
        XCTAssertEqual(box.changes, 1, "active: the module wakes and asks for the manifest")
        seconds(3_600)
        for _ in 0..<5 { timers.runAll() }
        XCTAssertEqual(server.count(Self.version), 1, "the launch's check is spent: the module, now awake, asks from here")
    }

    func testAsleepAnInactiveAnswerOrAFailureLeavesItAsleepWithNoMoreCalls() {
        for answer in [active(false), nil, MsgHTTPResponse(status: 503)] {
            let before = server.count(Self.version)
            let check = asleep()
            server.answers[Self.version] = [answer]
            check.foreground(cold: true)
            XCTAssertEqual(server.count(Self.version), before + 1)
            for _ in 0..<5 {
                seconds(900)
                timers.runAll()
            }
            check.foreground(cold: false)   // back in front: the gate is shut, and the launch's check is spent
            check.reconnected()
            XCTAssertEqual(server.count(Self.version), before + 1, "no retry until the next launch")
            XCTAssertEqual(box.changes, 0, "still asleep")
        }
    }

    func testAsleepNoCheckWithTheKillSwitchOrWithoutAKeyForTheMode() {
        let off = MsgGate(host: FakeHost(activated: false), breaker: MsgBreaker())
        off.setEnabledInApp(false)
        asleep(off).foreground(cold: true)
        let signing = MsgSigning(identifier: TestSigner.bundleId)
        signing.setKeys([TestKey(role: "test", name: "ed25519 test key 1").text])
        signing.use(file: TestFiles.folder(self).appendingPathComponent("s.json"), test: false)
        asleep(MsgGate(host: FakeHost(activated: false), breaker: MsgBreaker(), signing: signing)).foreground(cold: true)
        XCTAssertEqual(server.count(Self.version), 0)
        XCTAssertEqual(box.changes, 0)
    }

    func testAsleepAnActiveAnswerThatComesAfterTheAppLeftTheFrontStillWakesTheModule() {
        let gate = MsgGate(host: FakeHost(activated: false), breaker: MsgBreaker())
        let check = asleep(gate)
        server.otherwise[Self.version] = active(true)
        server.holds = true
        check.foreground(cold: true)
        XCTAssertEqual(server.count(Self.version), 1)
        // A Face ID or permission question right at the launch: the app is no longer active when the answer comes
        check.background()
        server.arrive()
        XCTAssertTrue(gate.mayUseNetwork, "the answer wasn't lost")
        XCTAssertEqual(box.changes, 1)
        check.background()
        check.foreground(cold: true)
        XCTAssertEqual(box.changes, 1, "taken up once")
    }

    func testAsleepAnActiveAnswerThatComesAfterTheAppIsBackWakesTheModuleThen() {
        let gate = MsgGate(host: FakeHost(activated: false), breaker: MsgBreaker())
        let check = asleep(gate)
        server.otherwise[Self.version] = active(true)
        server.holds = true
        check.foreground(cold: true)
        check.background()
        check.foreground(cold: true)
        XCTAssertEqual(server.count(Self.version), 1, "the launch's one check is on its way: none beside it")
        XCTAssertFalse(gate.mayUseNetwork)
        server.arrive()
        XCTAssertTrue(gate.mayUseNetwork)
        XCTAssertEqual(box.changes, 1)
    }

    func testAsleepAnInactiveAnswerThatComesWhileTheAppIsAwayLeavesItAsleepWithNoMoreCalls() {
        let gate = MsgGate(host: FakeHost(activated: false), breaker: MsgBreaker())
        let check = asleep(gate)
        server.otherwise[Self.version] = active(false)
        server.holds = true
        check.foreground(cold: true)
        check.background()
        server.arrive()
        server.holds = false
        for _ in 0..<3 {
            check.foreground(cold: true)
            check.background()
        }
        XCTAssertFalse(gate.mayUseNetwork)
        XCTAssertEqual(box.changes, 0)
        XCTAssertEqual(server.count(Self.version), 1, "one call for the launch")
    }

    func testAModuleWokenByClikgateStaysAwakeWhenThePhoneIsUnpaired() {
        let gate = MsgGate(host: FakeHost(activated: false), breaker: MsgBreaker())
        let check = asleep(gate)
        server.otherwise[Self.version] = active(true)
        XCTAssertFalse(gate.mayUseNetwork)
        check.foreground(cold: true)
        XCTAssertTrue(gate.mayUseNetwork, "woken")
        gate.setPaired(true)
        gate.setPaired(false)   // unpair()
        XCTAssertTrue(gate.mayUseNetwork, "still awake after an unpairing")
        gate.setEnabledInApp(false)
        XCTAssertFalse(gate.mayUseNetwork, "the kill switch still wins")
    }
}
