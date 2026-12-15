import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// What one finger on a story means: tap on, tap back, hold, pull down, swipe sideways.
@MainActor
final class StoryTouchTests: XCTestCase {
    private func touch(_ time: ManualTime, _ moves: Locked<[MsgStoryMove]>, rtl: Bool = false) -> MsgStoryTouch {
        let touch = MsgStoryTouch(after: { time.after($0, $1) }) { moves.value.append($0) }
        touch.width = 390
        touch.height = 800
        touch.isRTL = rtl
        return touch
    }

    func testATapOnTheLeadingThirdGoesBackAndAnywhereElseGoesOn() {
        let time = ManualTime(), moves = Locked<[MsgStoryMove]>([])
        let touch = touch(time, moves)
        for (x, forward) in [(10.0, false), (129.0, false), (131.0, true), (380.0, true)] {
            moves.value = []
            touch.down(x, 400, at: time.milliseconds, onControl: false)
            time.advance(80)
            touch.up(x, 402, at: time.milliseconds)
            XCTAssertEqual(moves.value, [.tap(forward: forward)], "\(x)")
        }
    }

    func testRightToLeftMirrorsTheTapAndTheSwipe() {
        let time = ManualTime(), moves = Locked<[MsgStoryMove]>([])
        let touch = touch(time, moves, rtl: true)
        for (x, forward) in [(380.0, false), (261.0, false), (259.0, true), (10.0, true)] {
            moves.value = []
            touch.down(x, 400, at: time.milliseconds, onControl: false)
            touch.up(x, 400, at: time.milliseconds + 50)
            XCTAssertEqual(moves.value, [.tap(forward: forward)], "\(x)")
        }
        moves.value = []
        touch.down(100, 400, at: 0, onControl: false)
        touch.move(180, 402, canPull: true)
        touch.up(200, 402, at: 400)
        XCTAssertEqual(moves.value, [.side(forward: true)], "to the right is onward, right to left")
    }

    func testAFingerHeldAFifthOfASecondHoldsAndLettingGoNeverMovesOn() {
        let time = ManualTime(), moves = Locked<[MsgStoryMove]>([])
        let touch = touch(time, moves)
        touch.down(300, 400, at: 0, onControl: false)
        time.advance(199)
        XCTAssertEqual(moves.value, [])
        time.advance(1)
        XCTAssertEqual(moves.value, [.hold(true)])
        time.advance(4_000)
        touch.up(300, 400, at: time.milliseconds)
        XCTAssertEqual(moves.value, [.hold(true), .hold(false)])
        // A touch that is taken away while held lets go too
        moves.value = []
        touch.down(300, 400, at: time.milliseconds, onControl: false)
        time.advance(250)
        touch.cancel()
        XCTAssertEqual(moves.value, [.hold(true), .hold(false)])
    }

    func testAPullDownFollowsTheFingerAndClosesPastAQuarterOrWhenFast() {
        let time = ManualTime(), moves = Locked<[MsgStoryMove]>([])
        let touch = touch(time, moves)
        // Slowly, not far: it springs back
        touch.down(200, 100, at: 0, onControl: false)
        touch.move(202, 130, canPull: true)
        touch.move(202, 250, canPull: true)
        touch.up(202, 250, at: 2_000)
        XCTAssertEqual(moves.value, [.pull(30), .pull(150), .pull(0)])
        // Past a quarter of the height
        moves.value = []
        touch.down(200, 100, at: 0, onControl: false)
        touch.move(200, 320, canPull: true)
        touch.up(200, 320, at: 2_000)
        XCTAssertEqual(moves.value, [.pull(220), .pulledAway])
        // Fast
        moves.value = []
        touch.down(200, 100, at: 0, onControl: false)
        touch.move(200, 160, canPull: true)
        touch.up(200, 160, at: 50)
        XCTAssertEqual(moves.value, [.pull(60), .pulledAway])
        // Over content that is scrolled down the pull is the content's, and nothing of the story moves
        moves.value = []
        touch.down(200, 100, at: 0, onControl: false)
        touch.move(200, 400, canPull: false)
        touch.up(200, 400, at: 300)
        XCTAssertEqual(moves.value, [])
        // Upward is never a pull
        touch.down(200, 400, at: 0, onControl: false)
        touch.move(200, 100, canPull: true)
        touch.up(200, 100, at: 300)
        XCTAssertEqual(moves.value, [])
    }

    func testASwipeSidewaysOf64PointsOrAFastOneChangesStory() {
        let time = ManualTime(), moves = Locked<[MsgStoryMove]>([])
        let touch = touch(time, moves)
        touch.down(300, 400, at: 0, onControl: false)
        touch.move(250, 404, canPull: true)
        touch.up(230, 404, at: 2_000)
        XCTAssertEqual(moves.value, [.side(forward: true)], "to the left is onward")
        moves.value = []
        touch.down(100, 400, at: 0, onControl: false)
        touch.move(140, 400, canPull: true)
        touch.up(170, 400, at: 2_000)
        XCTAssertEqual(moves.value, [.side(forward: false)])
        // Short and slow: nothing
        moves.value = []
        touch.down(100, 400, at: 0, onControl: false)
        touch.move(130, 400, canPull: true)
        touch.up(140, 400, at: 2_000)
        XCTAssertEqual(moves.value, [])
        // Short and fast
        touch.down(100, 400, at: 0, onControl: false)
        touch.move(125, 400, canPull: true)
        touch.up(130, 400, at: 20)
        XCTAssertEqual(moves.value, [.side(forward: false)])
    }

    func testATouchOnAButtonIsTheButtonsAndNeverATapOrAHold() {
        let time = ManualTime(), moves = Locked<[MsgStoryMove]>([])
        let touch = touch(time, moves)
        touch.down(300, 600, at: 0, onControl: true)
        time.advance(1_000)
        XCTAssertEqual(moves.value, [], "no hold on a button")
        touch.up(302, 601, at: time.milliseconds)
        XCTAssertEqual(moves.value, [.act, .release])
        // It may still become a pull, and then the button isn't tapped
        moves.value = []
        touch.down(300, 600, at: 0, onControl: true)
        touch.move(300, 640, canPull: true)
        touch.up(300, 900, at: 1_000)
        XCTAssertEqual(moves.value, [.release, .pull(40), .pulledAway])
        // Taken away: let go, not tapped
        moves.value = []
        touch.down(300, 600, at: 0, onControl: true)
        touch.cancel()
        XCTAssertEqual(moves.value, [.release])
    }
}
