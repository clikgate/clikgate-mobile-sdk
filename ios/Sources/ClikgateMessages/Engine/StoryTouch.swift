import Foundation

/// What one finger on a story means.
enum MsgStoryMove: Sendable {
    /// Held still: the part's time stands (true), then let go (false). Letting go never moves on.
    case hold(Bool)
    /// A tap beside everything that takes taps itself: on to the next part (true) or back to the one before.
    case tap(forward: Bool)
    /// A tap on a button or a tappable block: the touch went down on it and came up without moving.
    case act
    /// The finger left the button or tappable block it went down on (it moved away, or was lifted).
    case release
    /// The story is being pulled down by this much (0: it springs back).
    case pull(Double)
    /// Pulled far or fast enough: the story closes.
    case pulledAway
    /// A swipe sideways: on to the next story (true) or back to the one before.
    case side(forward: Bool)
}

/// Turns the positions of one finger into what it means, the same way on every platform:
/// - A tap on the leading third goes back, anywhere else goes on (mirrored right to left).
/// - A finger held for a fifth of a second holds the part's time until it is lifted.
/// - A pull down moves the story with the finger; let go past a quarter of the height, or fast, it closes.
/// - A swipe sideways of 64 points, or a fast one, changes story.
/// - A touch that starts on a button or a tappable block is never a tap on the story and never a hold; it may
///   still become a pull or a swipe, and then the button isn't tapped.
///
/// Nothing here knows about views: positions and times come in, moves go out, and the hold's wait goes through
/// `after`, so tests drive all of it.
@MainActor
final class MsgStoryTouch {
    static let holdMilliseconds = 200
    static let backShare = 1.0 / 3
    static let closeShare = 0.25
    static let sidePoints = 64.0
    static let flingPointsPerSecond = 800.0
    static let slop = 10.0

    private enum State { case idle, down, holding, pulling, side, lost }

    var width = 0.0, height = 0.0
    var isRTL = false
    private let after: (Double, @escaping @MainActor @Sendable () -> Void) -> Void
    private let out: (MsgStoryMove) -> Void
    private var state = State.idle
    private var onControl = false
    private var downX = 0.0, downY = 0.0, downAt = 0
    private var turn = 0

    init(after: @escaping (Double, @escaping @MainActor @Sendable () -> Void) -> Void = { MsgMain.after($0, $1) },
         out: @escaping (MsgStoryMove) -> Void) {
        self.after = after
        self.out = out
    }

    /// True while a finger is down that hasn't been given up.
    var isTracking: Bool { state != .idle }

    /// A finger came down at (`x`, `y`) at `time` (milliseconds); `onControl`: on something that takes taps itself.
    func down(_ x: Double, _ y: Double, at time: Int, onControl control: Bool) {
        cancel()
        state = .down
        onControl = control
        downX = x
        downY = y
        downAt = time
        turn += 1
        guard !control else { return }
        let mine = turn
        after(Double(Self.holdMilliseconds) / 1_000) { [weak self] in
            guard let self = self, self.turn == mine, self.state == .down else { return }
            self.state = .holding
            self.out(.hold(true))
        }
    }

    /// The finger moved. `canPull`: what is under it isn't scrolled down (a pull down then moves the story, not
    /// its content).
    func move(_ x: Double, _ y: Double, canPull: Bool) {
        switch state {
        case .down:
            let dx = x - downX, dy = y - downY
            guard abs(dx) > Self.slop || abs(dy) > Self.slop else { return }
            turn += 1
            if onControl { out(.release) }
            // Upward, or down over content that is scrolled: the part's own content scrolls, if it does
            state = dy > Self.slop && dy > abs(dx) ? (canPull ? .pulling : .lost) : abs(dx) > abs(dy) ? .side : .lost
            if state == .pulling { out(.pull(max(0, dy))) }
        case .pulling:
            out(.pull(max(0, y - downY)))
        default:
            break
        }
    }

    /// The finger was lifted at (`x`, `y`) at `time`.
    func up(_ x: Double, _ y: Double, at time: Int) {
        turn += 1
        let was = state
        state = .idle
        let seconds = Double(max(1, time - downAt)) / 1_000
        switch was {
        case .down:
            if onControl {
                out(.act)
                out(.release)
            } else {
                out(.tap(forward: isRTL ? x < width * (1 - Self.backShare) : x >= width * Self.backShare))
            }
        case .holding:
            out(.hold(false))
        case .pulling:
            let dy = y - downY
            let fast = dy > 2 * Self.slop && dy / seconds > Self.flingPointsPerSecond
            out(fast || dy > height * Self.closeShare ? .pulledAway : .pull(0))
        case .side:
            let dx = x - downX
            let fast = abs(dx) > 2 * Self.slop && abs(dx) / seconds > Self.flingPointsPerSecond
            if fast || abs(dx) > Self.sidePoints { out(.side(forward: isRTL ? dx > 0 : dx < 0)) }
        case .idle, .lost:
            break
        }
    }

    /// The touch was taken away (the system, another gesture): nothing was tapped.
    func cancel() {
        turn += 1
        let was = state
        state = .idle
        if was == .holding { out(.hold(false)) } else if was == .pulling { out(.pull(0)) } else if was == .down, onControl { out(.release) }
    }
}
