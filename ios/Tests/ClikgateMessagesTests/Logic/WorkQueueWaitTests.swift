import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The wait before work is given up on counts the work's own time, not the time it waited behind other work.
final class WorkQueueWaitTests: XCTestCase {
    func testTheWaitForStuckWorkStartsWhenTheWorkStarts() {
        let reports = SkipCollector()
        let guardian = MsgGuard()
        guardian.setReporter(reports)
        let queue = MsgWorkQueue(guardian: guardian, stuckAfter: 1)
        let first = expectation(description: "the first work")
        let second = expectation(description: "the second work")
        let answers = Locked<[Int?]>([])
        // Each takes well under the wait; together, the second ends after the wait has passed since it was queued
        queue.run(.layout, MsgRef(id: "a"), limitMilliseconds: 2_000, { _ -> Int in
            Thread.sleep(forTimeInterval: 0.7)
            return 1
        }, completion: { value in
            answers.value.append(value)
            first.fulfill()
        })
        queue.run(.layout, MsgRef(id: "b"), limitMilliseconds: 2_000, { _ -> Int in
            Thread.sleep(forTimeInterval: 0.5)
            return 2
        }, completion: { value in
            answers.value.append(value)
            second.fulfill()
        })
        wait(for: [first, second], timeout: 5)
        XCTAssertEqual(answers.value, [1, 2], "both answered with their work")
        XCTAssertFalse(guardian.breaker.isOpen, "nothing was stuck")
        XCTAssertEqual(reports.reasons, [])
        // The waits end later, with nothing left to give up on
        spin(0.8)
        XCTAssertFalse(guardian.breaker.isOpen)
    }
}
