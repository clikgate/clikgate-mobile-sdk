import Foundation

/// Where message work runs.
///
/// Everything except drawing happens on one serial background queue: reading and checking the manifest, parsing
/// layouts, checking actions, the image store, decoding, measuring text and working out boxes. The main thread
/// only builds views from finished results and never waits for this queue (no `sync`, no semaphores), so slow or
/// stuck background work can delay a message but can't freeze the app.
final class MsgWorkQueue: @unchecked Sendable {
    private static let key = DispatchSpecificKey<Bool>()

    private let queue: DispatchQueue
    private let guardian: MsgGuard
    private let clock: MsgClock
    private let stuckAfter: Double

    init(guardian: MsgGuard, label: String = "com.clikgate.messages.work", clock: MsgClock = MsgSystemClock(),
         stuckAfter: Double = MsgLimits.stuckWorkSeconds) {
        queue = DispatchQueue(label: label, qos: .utility)
        queue.setSpecific(key: Self.key, value: true)
        self.guardian = guardian
        self.clock = clock
        self.stuckAfter = stuckAfter
    }

    /// True on this queue.
    var isCurrent: Bool { DispatchQueue.getSpecific(key: Self.key) == true }

    /// Runs `work` on the background queue.
    func async(_ work: @escaping @Sendable () -> Void) {
        queue.async(execute: work)
    }

    /// Runs `work` in the background, inside the guard and with a time limit, then hands the result to
    /// `completion` on the main thread (nil when it failed, ran out of time or the module was switched off).
    ///
    /// The limit works twice. `work` gets a deadline and stops itself with a timeout when it passes. And if it
    /// still hasn't come back after ``MsgLimits/stuckWorkSeconds`` (a decoder stuck in a broken file, say), the
    /// module is switched off for the session and the late result is thrown away.
    func run<T: Sendable>(_ site: MsgSite, _ message: MsgRef? = nil, limitMilliseconds: Int,
                          timeoutReason: MsgSkipReason = .prepareTimeout,
                          _ work: @escaping @Sendable (MsgDeadline) throws -> T,
                          completion: @escaping @MainActor @Sendable (T?) -> Void) {
        runAny(site, message, limitMilliseconds, timeoutReason, { try work($0) }, completion: { completion($0 as? T) })
    }

    /// The same for any kind of result, so there is one copy of this however many kinds of work there are.
    @inline(never)
    private func runAny(_ site: MsgSite, _ message: MsgRef?, _ limitMilliseconds: Int, _ timeoutReason: MsgSkipReason,
                        _ work: @escaping @Sendable (MsgDeadline) throws -> any Sendable,
                        completion: @escaping @MainActor @Sendable ((any Sendable)?) -> Void) {
        let once = MsgOnce(completion)
        let guardian = self.guardian
        let clock = self.clock
        let stuckAfter = self.stuckAfter
        queue.async {
            // From when the work starts: the time it waited behind other work isn't its own
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + stuckAfter) {
                guard let done = once.take() else { return }   // the work came back in time
                guardian.failed(timeoutReason, message: message, site: site)
                guardian.breaker.trip(timeoutReason)
                MsgMain.async { done(nil) }
            }
            let deadline = MsgDeadline(milliseconds: limitMilliseconds, reason: timeoutReason, clock: clock)
            let value = guardian.run(site, message) { try work(deadline) }
            guard let done = once.take() else { return }   // given up on: the result is late, drop it
            MsgMain.async { done(value) }
        }
    }
}

/// Holds a completion until the first taker: the work that came back, or the wait that ran out. Taking it also
/// lets go of everything the completion captured, so nothing is kept alive while the other side is still pending.
final class MsgOnce: @unchecked Sendable {
    typealias Completion = @MainActor @Sendable ((any Sendable)?) -> Void

    private let lock = NSLock()
    private var completion: Completion?

    init(_ completion: @escaping Completion) { self.completion = completion }

    func take() -> Completion? {
        lock.lock(); defer { lock.unlock() }
        let taken = completion
        completion = nil
        return taken
    }
}

/// The main thread: the only place views are created, changed or removed.
enum MsgMain {
    /// Runs `body` on the main thread, later (even when already there).
    @inline(never)
    static func async(_ body: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated(body) }
    }

    /// Runs `body` on the main thread: now when already there, else later.
    static func run(_ body: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated(body) } else { async(body) }
    }

    /// Runs `body` on the main thread after `seconds`.
    @inline(never)
    static func after(_ seconds: Double, _ body: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { MainActor.assumeIsolated(body) }
    }

    /// Runs `body` on the main thread once after each of `seconds`: a look that is taken a few times.
    static func after(_ seconds: [Double], _ body: @escaping @MainActor @Sendable () -> Void) {
        for delay in seconds { after(delay, body) }
    }
}
