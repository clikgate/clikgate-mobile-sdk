import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// A story part's time: how long, what holds it, and that nothing is left running.
@MainActor
final class StoryClockTests: XCTestCase {
    private func clock(_ time: ManualTime, ended: Locked<Int>) -> MsgStoryClock {
        let clock = MsgStoryClock(now: { time.milliseconds }, after: { time.after($0, $1) })
        clock.onEnd = { ended.value += 1 }
        return clock
    }

    func testAPartRunsFiveSecondsUnlessItSaysOtherwiseHeldToThreeToFifteen() {
        XCTAssertEqual(MsgStoryClock.duration(0), 5_000)
        XCTAssertEqual(MsgStoryClock.duration(-4), 5_000)
        XCTAssertEqual(MsgStoryClock.duration(1_000), 3_000)
        XCTAssertEqual(MsgStoryClock.duration(3_000), 3_000)
        XCTAssertEqual(MsgStoryClock.duration(8_000), 8_000)
        XCTAssertEqual(MsgStoryClock.duration(15_000), 15_000)
        XCTAssertEqual(MsgStoryClock.duration(60_000), 15_000)
    }

    func testThePartEndsOnceWhenItsTimeIsUp() {
        let time = ManualTime(), ended = Locked(0)
        let clock = clock(time, ended: ended)
        clock.start(5_000)
        XCTAssertTrue(clock.isRunning)
        time.advance(4_999)
        XCTAssertEqual(ended.value, 0)
        XCTAssertEqual(clock.elapsedMilliseconds, 4_999)
        time.advance(1)
        XCTAssertEqual(ended.value, 1)
        XCTAssertFalse(clock.isRunning)
        time.advance(60_000)
        XCTAssertEqual(ended.value, 1, "once")
    }

    func testEveryReasonHoldsTheTimeAndItGoesOnWhenTheLastOneIsGone() {
        let time = ManualTime(), ended = Locked(0)
        let clock = clock(time, ended: ended)
        clock.start(5_000)
        time.advance(2_000)
        let reasons = [MsgStoryPause.hold, MsgStoryPause.away, MsgStoryPause.focus, MsgStoryPause.action, MsgStoryPause.loading, MsgStoryPause.drag,
                       MsgStoryPause.keyboard]
        for reason in reasons {
            clock.pause(reason)
            XCTAssertFalse(clock.isRunning, "\(reason)")
            time.advance(20_000)
            XCTAssertEqual(clock.elapsedMilliseconds, 2_000, "\(reason)")
            XCTAssertEqual(ended.value, 0, "\(reason)")
            clock.resume(reason)
            XCTAssertTrue(clock.isRunning, "\(reason)")
        }
        // Two at once: it waits for both
        clock.pause(MsgStoryPause.hold)
        clock.pause(MsgStoryPause.away)
        clock.resume(MsgStoryPause.hold)
        XCTAssertFalse(clock.isRunning)
        XCTAssertEqual(clock.pausedFor, MsgStoryPause.away)
        clock.resume(MsgStoryPause.away)
        time.advance(2_999)
        XCTAssertEqual(ended.value, 0)
        time.advance(1)
        XCTAssertEqual(ended.value, 1, "the three seconds that were left")
    }

    func testWithoutAutoNothingEverRunsAndTurningItOnStartsTheTime() {
        let time = ManualTime(), ended = Locked(0)
        let clock = clock(time, ended: ended)
        clock.auto = false
        clock.start(3_000)
        XCTAssertFalse(clock.isRunning)
        XCTAssertEqual(time.waiting, 0, "no timer at all")
        time.advance(60_000)
        XCTAssertEqual(ended.value, 0)
        XCTAssertEqual(clock.elapsedMilliseconds, 0)
        clock.auto = true
        time.advance(3_000)
        XCTAssertEqual(ended.value, 1)
    }

    func testAPartDrawnAgainKeepsTheTimeThatIsGone() {
        let time = ManualTime(), ended = Locked(0)
        let clock = clock(time, ended: ended)
        clock.start(5_000)
        time.advance(3_500)
        let gone = clock.elapsedMilliseconds
        clock.pause(MsgStoryPause.loading)
        time.advance(800)
        clock.start(5_000, elapsed: gone)
        clock.resume(MsgStoryPause.loading)
        XCTAssertEqual(clock.elapsedMilliseconds, 3_500)
        time.advance(1_499)
        XCTAssertEqual(ended.value, 0)
        time.advance(1)
        XCTAssertEqual(ended.value, 1)
    }

    func testStoppingLeavesNothingBehindAndANewPartStartsClean() {
        let time = ManualTime(), ended = Locked(0), changes = Locked(0)
        let clock = clock(time, ended: ended)
        clock.onChange = { changes.value += 1 }
        clock.start(5_000)
        clock.pause(MsgStoryPause.hold)
        clock.stop()
        XCTAssertEqual(clock.pausedFor, 0)
        time.advance(60_000)
        XCTAssertEqual(ended.value, 0, "a stopped clock never ends a part")
        // An earlier part's wait never ends a later part early
        clock.start(5_000)
        time.advance(4_000)
        clock.start(5_000)
        time.advance(4_000)
        XCTAssertEqual(ended.value, 0)
        time.advance(1_000)
        XCTAssertEqual(ended.value, 1)
        XCTAssertGreaterThan(changes.value, 0)
    }
}
