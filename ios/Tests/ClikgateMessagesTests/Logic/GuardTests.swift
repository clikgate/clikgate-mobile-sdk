import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

final class GuardTests: XCTestCase {
    private var reports: SkipCollector!
    private var guardian: MsgGuard!
    private let message = MsgRef(id: TestIds.make("iam_", "M"), version: 3)

    override func setUp() {
        super.setUp()
        MsgFault.disarmAll()
        reports = SkipCollector()
        guardian = MsgGuard()
        guardian.setReporter(reports)
    }

    override func tearDown() {
        MsgFault.disarmAll()
        super.tearDown()
    }

    func testReasonCodesFitTheEventField() {
        XCTAssertEqual(Set(MsgSkipReason.allCases.map { $0.code }).count, MsgSkipReason.allCases.count)
        for reason in MsgSkipReason.allCases {
            XCTAssertLessThanOrEqual(reason.code.count, 40)
            XCTAssertFalse(reason.code.isEmpty)
            XCTAssertTrue(reason.code.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" }, reason.code)
        }
    }

    func testTheReasonsAreTheListEveryPlatformShares() {
        // The list the server files skipped messages under (anything else becomes "other"), and the one reason
        // only tests produce
        let shared = ["schema_version_unsupported", "unknown_block", "unknown_field", "unknown_style", "unknown_icon", "unknown_action",
                      "invalid_layout", "limit_exceeded", "text_missing", "action_unsafe", "action_unavailable", "action_failed",
                      "asset_missing", "asset_corrupt", "asset_store_full", "image_decode_failed", "image_too_large",
                      "image_format_unsupported", "memory_low", "out_of_memory", "prepare_timeout", "layout_timeout", "layout_failed",
                      "render_failed", "render_timeout", "host_unavailable", "signature_invalid", "previous_crash", "circuit_open",
                      "internal_error", "block_not_drawn"]
        XCTAssertEqual(Set(MsgSkipReason.allCases.map { $0.code }), Set(shared + ["fault_injected"]))
        // Each case has the code its name says
        XCTAssertEqual(MsgSkipReason.schemaVersionUnsupported.code, "schema_version_unsupported")
        XCTAssertEqual(MsgSkipReason.actionFailed.code, "action_failed")
        XCTAssertEqual(MsgSkipReason.outOfMemory.code, "out_of_memory")
        XCTAssertEqual(MsgSkipReason.prepareTimeout.code, "prepare_timeout")
        XCTAssertEqual(MsgSkipReason.layoutTimeout.code, "layout_timeout")
        XCTAssertEqual(MsgSkipReason.memoryLow.code, "memory_low")
        XCTAssertEqual(MsgSkipReason.imageFormatUnsupported.code, "image_format_unsupported")
        XCTAssertEqual(MsgSkipReason.hostUnavailable.code, "host_unavailable")
        XCTAssertEqual(MsgSkipReason.faultInjected.code, "fault_injected")
        XCTAssertEqual(MsgSkipReason.internalError.code, "internal_error")
        // Getting a message ready too slowly, running out of memory or a failed action say nothing against the renderer
        for reason in [MsgSkipReason.prepareTimeout, .outOfMemory, .memoryLow, .actionFailed] {
            XCTAssertFalse(reason.countsAgainstRenderer, reason.code)
        }
        XCTAssertTrue(MsgSkipReason.layoutTimeout.countsAgainstRenderer)
    }

    func testAValueComesBackAndNothingIsReported() {
        XCTAssertEqual(guardian.run(.layout, message) { 7 }, 7)
        XCTAssertEqual(reports.count, 0)
    }

    func testAThrownReasonHidesReportsAndNeverEscapes() {
        let value: Int? = guardian.run(.layout, message) { throw MsgSkipReason.unknownBlock }
        XCTAssertNil(value)
        XCTAssertEqual(reports.reasons, [.unknownBlock])
    }

    func testAnyOtherErrorIsAnInternalError() {
        struct Odd: Error {}
        XCTAssertEqual(guardian.attempt(.surfaceBuild, message) { throw Odd() }.failure, .internalError)
        let ns: Result<Int, MsgSkipReason> = guardian.attempt(.surfaceBuild, message) { throw NSError(domain: "x", code: 1) }
        XCTAssertEqual(ns.failure, .internalError)
    }

    func testOneReportPerMessageVersionAndReason() {
        for _ in 0..<5 { guardian.run(.parse, message) { throw MsgSkipReason.invalidLayout } }
        guardian.run(.parse, MsgRef(id: message.id, version: 4)) { throw MsgSkipReason.invalidLayout }
        guardian.run(.parse, message) { throw MsgSkipReason.unknownIcon }
        XCTAssertEqual(reports.reasons, [.invalidLayout, .invalidLayout, .unknownIcon])
    }

    func testReportsStopAtTheSessionLimit() {
        for index in 0..<(MsgGuard.maxReportsPerSession + 20) {
            guardian.run(.parse, MsgRef(id: "m\(index)")) { throw MsgSkipReason.invalidLayout }
        }
        XCTAssertEqual(reports.count, MsgGuard.maxReportsPerSession)
    }

    func testContentProblemsNeverOpenTheBreaker() {
        for index in 0..<30 { guardian.run(.parse, MsgRef(id: "m\(index)")) { throw MsgSkipReason.unknownBlock } }
        XCTAssertFalse(guardian.breaker.isOpen)
    }

    func testThreeRendererFailuresSwitchTheModuleOffForTheSession() {
        let opened = Locked<[MsgSkipReason]>([])
        guardian.breaker.onOpen { opened.value.append($0) }
        guardian.run(.surfaceBuild, message) { throw MsgSkipReason.renderFailed }
        guardian.run(.layout, message) { throw MsgSkipReason.layoutTimeout }
        XCTAssertFalse(guardian.breaker.isOpen)
        guardian.run(.surfaceBuild, message) { throw MsgSkipReason.internalError }
        XCTAssertTrue(guardian.breaker.isOpen)
        XCTAssertEqual(opened.value, [.internalError])
        // Once open, nothing runs any more
        var ran = false
        XCTAssertEqual(guardian.attempt(.layout, message) { ran = true }.failure, .circuitOpen)
        XCTAssertFalse(ran)
    }

    func testTheBreakerOpensOnceAndTellsEveryListener() {
        let breaker = MsgBreaker()
        let calls = Locked(0)
        breaker.onOpen { _ in calls.value += 1 }
        breaker.onOpen { _ in calls.value += 1 }
        XCTAssertTrue(breaker.trip(.renderTimeout))
        XCTAssertFalse(breaker.trip(.renderTimeout))
        XCTAssertFalse(breaker.strike(.renderFailed))
        XCTAssertEqual(calls.value, 2)
    }

    func testMainThreadWorkOverTheLimitCountsAgainstTheRenderer() {
        let clock = ManualClock()
        let timed = MsgGuard(clock: clock)
        timed.setReporter(reports)
        XCTAssertEqual(timed.runTimed(.surfaceBuild, message) { clock.advance(milliseconds: 20); return 1 }, 1)
        XCTAssertEqual(reports.count, 0)
        XCTAssertEqual(timed.longestMainThreadMilliseconds, 20, accuracy: 0.01)
        _ = timed.runTimed(.surfaceBuild, message) { clock.advance(milliseconds: MsgLimits.mainThreadMilliseconds + 1) }
        XCTAssertEqual(reports.reasons, [.renderTimeout])
        XCTAssertFalse(timed.breaker.isOpen)
        // Half a second on the main thread is a freeze: off at once
        _ = timed.runTimed(.surfaceBuild, MsgRef(id: "other")) { clock.advance(milliseconds: MsgLimits.mainThreadMilliseconds * 5 + 1) }
        XCTAssertTrue(timed.breaker.isOpen)
    }

    func testFaultPointsThrowDelayAndCount() {
        MsgFault.arm(.layout, .error(nil), times: 1)
        XCTAssertEqual(guardian.attempt(.layout, message) { 1 }.failure, .faultInjected)
        XCTAssertEqual(try? guardian.attempt(.layout, message) { 1 }.get(), 1)
        MsgFault.arm(.imageDecode, .error(.memoryLow))
        XCTAssertEqual(guardian.attempt(.imageDecode, message) { 1 }.failure, .memoryLow)
        XCTAssertEqual(MsgFault.hitCount(.layout), 2)
        MsgFault.disarmAll()
        XCTAssertEqual(MsgFault.hitCount(.layout), 0)
    }

    func testEverySiteIsListedOnce() {
        XCTAssertEqual(Set(MsgSite.all).count, MsgSite.all.count)
        XCTAssertGreaterThanOrEqual(MsgSite.all.count, 16)
    }

    func testADeadlineThrowsItsReasonOnceItHasPassed() {
        let clock = ManualClock()
        let deadline = MsgDeadline(milliseconds: 50, clock: clock)
        XCTAssertNoThrow(try deadline.check())
        clock.advance(milliseconds: 49)
        XCTAssertFalse(deadline.isPast)
        clock.advance(milliseconds: 2)
        XCTAssertThrowsError(try deadline.check()) { XCTAssertEqual($0 as? MsgSkipReason, .layoutTimeout) }
        XCTAssertThrowsError(try deadline.reporting(.imageDecodeFailed).check()) { XCTAssertEqual($0 as? MsgSkipReason, .imageDecodeFailed) }
        XCTAssertFalse(MsgDeadline.none.isPast)

        // A tighter limit inside another one reports its own reason when it passes first, else the outer one's
        let outer = MsgDeadline(milliseconds: 100, reason: .prepareTimeout, clock: clock)
        let inner = outer.within(milliseconds: 30, reason: .layoutTimeout)
        clock.advance(milliseconds: 31)
        XCTAssertThrowsError(try inner.check()) { XCTAssertEqual($0 as? MsgSkipReason, .layoutTimeout) }
        XCTAssertNoThrow(try outer.check())
        let late = outer.within(milliseconds: 500, reason: .layoutTimeout)
        clock.advance(milliseconds: 70)
        XCTAssertThrowsError(try late.check()) { XCTAssertEqual($0 as? MsgSkipReason, .prepareTimeout) }
        XCTAssertFalse(MsgDeadline.none.within(milliseconds: 50, reason: .layoutTimeout).isPast)
    }
}

extension Result {
    var failure: Failure? {
        if case .failure(let error) = self { return error }
        return nil
    }
}
