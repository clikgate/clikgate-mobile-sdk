import Foundation

/// Why a story part's time is standing still. Several can hold at once; time runs again when none is left.
enum MsgStoryPause {
    /// A finger is held on the story.
    static let hold = 1
    /// The app isn't in front (the background, the app switcher, a call, a system sheet over it).
    static let away = 2
    /// Something of the app's or the system's has taken the screen's attention from the story's window.
    static let focus = 4
    /// A button was tapped: until the next touch on the story.
    static let action = 8
    /// The part to show isn't ready yet (its pictures are being decoded, the window is changing size).
    static let loading = 16
    /// The story is being pulled down.
    static let drag = 32
    /// The keyboard is up.
    static let keyboard = 64
    /// A question of the part is being answered.
    static let answering = 128
}

/// The time of the part that is up: one timer at most, and none while anything holds it.
///
/// A part runs for its own time (5 seconds unless it says otherwise, held to 3 to 15), then ``onEnd`` is called
/// once. Time that has gone by is kept across a pause and across the part being drawn again (a rotation, a new
/// window size). With ``auto`` off (reduced motion, a screen reader) nothing ever runs: the person moves on
/// with the next and back buttons.
///
/// Nothing here knows about views. The clock reads time through `now` and waits through `after`, so tests drive
/// both.
@MainActor
final class MsgStoryClock {
    nonisolated static let defaultMilliseconds = 5_000
    nonisolated static let minMilliseconds = 3_000
    nonisolated static let maxMilliseconds = 15_000

    /// A part's time as it is used: 5 seconds when the part says nothing, never under 3 or over 15.
    nonisolated static func duration(_ milliseconds: Int) -> Int {
        milliseconds <= 0 ? defaultMilliseconds : min(max(milliseconds, minMilliseconds), maxMilliseconds)
    }

    private let now: () -> Int
    private let after: (Double, @escaping @MainActor @Sendable () -> Void) -> Void
    /// The part's time ran out.
    var onEnd: (() -> Void)?
    /// Running, standing still or the time gone changed: the progress bar follows.
    var onChange: (() -> Void)?

    private(set) var durationMilliseconds = 0
    private var elapsed = 0
    private var since = 0
    private var started = false
    private(set) var pausedFor = 0
    private(set) var isRunning = false
    /// Counts the waits asked for: only the last one's wake-up counts, so a wait that was given up does nothing.
    private var turn = 0

    /// `now`: milliseconds that only go forward. `after`: calls back on the main thread after so many seconds.
    init(now: @escaping () -> Int = { Int(DispatchTime.now().uptimeNanoseconds / 1_000_000) },
         after: @escaping (Double, @escaping @MainActor @Sendable () -> Void) -> Void = { MsgMain.after($0, $1) }) {
        self.now = now
        self.after = after
    }

    /// False: parts never move on by themselves.
    var auto = true {
        didSet { if auto != oldValue { update() } }
    }

    var elapsedMilliseconds: Int {
        min(durationMilliseconds, elapsed + (isRunning ? max(0, now() - since) : 0))
    }

    /// A part came up: it has `duration` milliseconds, of which `elapsed` are gone already (a part drawn again).
    func start(_ duration: Int, elapsed gone: Int = 0) {
        halt()
        durationMilliseconds = max(0, duration)
        elapsed = min(max(0, gone), durationMilliseconds)
        started = true
        update()
    }

    func pause(_ reason: Int) {
        pausedFor |= reason
        update()
    }

    func resume(_ reason: Int) {
        pausedFor &= ~reason
        update()
    }

    /// The story is over: nothing is left waiting.
    func stop() {
        halt()
        started = false
        pausedFor = 0
    }

    private func halt() {
        turn += 1
        guard isRunning else { return }
        elapsed = elapsedMilliseconds
        isRunning = false
    }

    private func update() {
        let run = started && auto && pausedFor == 0
        if run, !isRunning {
            since = now()
            isRunning = true
            wait(max(0, durationMilliseconds - elapsed))
        } else if !run {
            halt()
        }
        onChange?()
    }

    private func wait(_ milliseconds: Int) {
        turn += 1
        let mine = turn
        after(Double(milliseconds) / 1_000) { [weak self] in
            guard let self = self, self.turn == mine, self.isRunning else { return }
            let left = self.durationMilliseconds - self.elapsedMilliseconds
            // Woken early: wait for the rest
            if left > 0 { return self.wait(left) }
            self.elapsed = self.durationMilliseconds
            self.isRunning = false
            self.started = false
            self.onEnd?()
        }
    }
}
