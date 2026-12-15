import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

final class AutoSwipeTests: XCTestCase {
    private var moving: MsgAutoSwipeConditions {
        MsgAutoSwipeConditions(movesByItself: true, slideCount: 4, isOnScreen: true, appIsActive: true, overlayIsOpen: false,
                               reduceMotion: false, screenReader: false, isTouching: false)
    }

    func testItMovesEveryIntervalWhenNothingIsInTheWay() {
        for seconds in [3, 4, 5, 6, 8] {
            XCTAssertEqual(MsgAutoSwipe.nextMove(moving, interval: seconds, sinceTouchEnded: nil), Double(seconds))
        }
    }

    func testEachConditionAloneStopsIt() {
        let stoppers: [(String, (inout MsgAutoSwipeConditions) -> Void)] = [
            ("swipe only", { $0.movesByItself = false }), ("one slide", { $0.slideCount = 1 }), ("off screen", { $0.isOnScreen = false }),
            ("in the background", { $0.appIsActive = false }), ("under a pop-up", { $0.overlayIsOpen = true }),
            ("reduce motion", { $0.reduceMotion = true }), ("screen reader", { $0.screenReader = true }), ("touching", { $0.isTouching = true }),
        ]
        for (name, change) in stoppers {
            var conditions = moving
            change(&conditions)
            XCTAssertNil(MsgAutoSwipe.nextMove(conditions, interval: 5, sinceTouchEnded: nil), name)
            XCTAssertNil(MsgAutoSwipe.nextMove(conditions, interval: 5, sinceTouchEnded: 60), name)
        }
    }

    func testItStartsAgainFiveSecondsAfterTheLastTouch() {
        XCTAssertEqual(MsgAutoSwipe.nextMove(moving, interval: 3, sinceTouchEnded: 0), 5)
        XCTAssertEqual(MsgAutoSwipe.nextMove(moving, interval: 8, sinceTouchEnded: 2), 3)
        XCTAssertEqual(MsgAutoSwipe.nextMove(moving, interval: 8, sinceTouchEnded: 30) ?? -1, 0.05, accuracy: 1e-9)
    }

    func testLoopingAndTheLastSlide() {
        XCTAssertEqual(MsgAutoSwipe.next(after: 0, count: 4, loop: true), 1)
        XCTAssertEqual(MsgAutoSwipe.next(after: 3, count: 4, loop: true), 0)
        XCTAssertNil(MsgAutoSwipe.next(after: 3, count: 4, loop: false))
        XCTAssertNil(MsgAutoSwipe.next(after: 0, count: 1, loop: true))
        XCTAssertEqual(MsgAutoSwipe.next(after: -5, count: 4, loop: true), 0)
    }

    func testThePageNearestToAnOffset() {
        XCTAssertEqual(MsgAutoSwipe.page(offset: 0, pageWidth: 300, count: 4), 0)
        XCTAssertEqual(MsgAutoSwipe.page(offset: 149, pageWidth: 300, count: 4), 0)
        XCTAssertEqual(MsgAutoSwipe.page(offset: 151, pageWidth: 300, count: 4), 1)
        XCTAssertEqual(MsgAutoSwipe.page(offset: 5_000, pageWidth: 300, count: 4), 3)
        XCTAssertEqual(MsgAutoSwipe.page(offset: -80, pageWidth: 300, count: 4), 0)
        XCTAssertEqual(MsgAutoSwipe.page(offset: .nan, pageWidth: 300, count: 4), 0)
        XCTAssertEqual(MsgAutoSwipe.page(offset: 100, pageWidth: 0, count: 4), 0)
    }
}
