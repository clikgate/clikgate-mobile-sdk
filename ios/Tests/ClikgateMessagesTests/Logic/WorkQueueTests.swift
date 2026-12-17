import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

final class WorkQueueTests: XCTestCase {
    private var reports: SkipCollector!
    private var guardian: MsgGuard!

    override func setUp() {
        super.setUp()
        MsgFault.disarmAll()
        reports = SkipCollector()
        guardian = MsgGuard()
        guardian.setReporter(reports)
    }

    func testWorkRunsOffTheMainThreadAndAnswersOnIt() {
        let queue = MsgWorkQueue(guardian: guardian)
        let answered = expectation(description: "answered")
        let ranOnMain = Locked(true), onQueue = Locked(false)
        queue.run(.layout, nil, limitMilliseconds: 1_000, { _ in
            ranOnMain.value = Thread.isMainThread
            onQueue.value = queue.isCurrent
            return 5
        }, completion: { value in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(value, 5)
            answered.fulfill()
        })
        wait(for: [answered], timeout: 5)
        XCTAssertFalse(ranOnMain.value)
        XCTAssertTrue(onQueue.value)
        XCTAssertFalse(queue.isCurrent)
    }

    func testWorkThatPassesItsLimitStopsWithATimeout() {
        let queue = MsgWorkQueue(guardian: guardian)
        let answered = expectation(description: "answered")
        queue.run(.layout, MsgRef(id: "m"), limitMilliseconds: 20, { deadline -> Int in
            while true {
                try deadline.check()
                Thread.sleep(forTimeInterval: 0.005)
            }
        }, completion: { value in
            XCTAssertNil(value)
            answered.fulfill()
        })
        wait(for: [answered], timeout: 5)
        XCTAssertEqual(reports.reasons, [.prepareTimeout])
    }

    func testAThrowInTheBackgroundIsCaughtAndAnswersNil() {
        let queue = MsgWorkQueue(guardian: guardian)
        let answered = expectation(description: "answered")
        queue.run(.imageDecode, MsgRef(id: "m"), limitMilliseconds: 500, { _ -> Int in
            throw MsgSkipReason.imageDecodeFailed
        }, completion: { value in
            XCTAssertNil(value)
            answered.fulfill()
        })
        wait(for: [answered], timeout: 5)
        XCTAssertEqual(reports.reasons, [.imageDecodeFailed])
    }

    func testWorkThatNeverComesBackIsGivenUpOnAndTheModuleSwitchesOff() {
        let queue = MsgWorkQueue(guardian: guardian, stuckAfter: 0.15)
        let answered = expectation(description: "answered once")
        let release = DispatchSemaphore(value: 0)
        let late = Locked(0)
        queue.run(.imageDecode, MsgRef(id: "m"), limitMilliseconds: 50, timeoutReason: .imageDecodeFailed, { _ -> Int in
            release.wait()   // a decoder stuck in a broken file: it ignores its deadline
            late.value += 1
            return 1
        }, completion: { value in
            XCTAssertNil(value)
            answered.fulfill()
        })
        wait(for: [answered], timeout: 5)
        XCTAssertTrue(guardian.breaker.isOpen)
        XCTAssertEqual(reports.reasons, [.imageDecodeFailed])
        // The stuck work finally returns: its result is thrown away and the completion isn't called again
        release.signal()
        wait(2, "the late work to finish") { late.value == 1 }
        spin(0.05)
    }

    func testTheMainThreadIsNeverBlockedWhileBackgroundWorkIsSlow() {
        let queue = MsgWorkQueue(guardian: guardian)
        let answered = expectation(description: "answered")
        queue.run(.layout, nil, limitMilliseconds: 2_000, { _ in
            Thread.sleep(forTimeInterval: 0.3)
            return 1
        }, completion: { _ in answered.fulfill() })
        // While the work sleeps, the main run loop keeps turning quickly
        var longest = 0.0, last = Date()
        let end = Date().addingTimeInterval(0.25)
        while Date() < end {
            RunLoop.current.run(until: Date().addingTimeInterval(0.002))
            longest = max(longest, Date().timeIntervalSince(last))
            last = Date()
        }
        XCTAssertLessThan(longest, 0.1)
        wait(for: [answered], timeout: 5)
    }

    func testACompletionIsLetGoOfAsSoonAsTheWorkComesBack() {
        final class Witness: @unchecked Sendable {}
        let queue = MsgWorkQueue(guardian: guardian, stuckAfter: 30)
        weak var seen: Witness?
        let answered = expectation(description: "answered")
        do {
            let witness = Witness()
            seen = witness
            queue.run(.layout, nil, limitMilliseconds: 500, { _ in 1 }, completion: { _ in
                _ = witness
                answered.fulfill()
            })
        }
        wait(for: [answered], timeout: 5)
        wait(2, "the completion to be released") { seen == nil }
    }
}

/// A value shared between threads in a test.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}
