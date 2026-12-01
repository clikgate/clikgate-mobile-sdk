import Foundation

/// Receives every "message not shown" report. The event queue implements it (one `inapp_render_skipped` event per
/// report); tests collect them. Called from any thread; must not block.
protocol MsgSkipReporting: AnyObject, Sendable {
    func messageSkipped(_ reason: MsgSkipReason, message: MsgRef?, site: MsgSite)
}

/// Switches the module off for the rest of the session when the renderer keeps failing on this phone.
///
/// Three failures that count against the renderer (see ``MsgSkipReason/countsAgainstRenderer``) open it; so does
/// one call to ``trip(_:)`` (background work that never came back, a long block on the main thread). Once open it
/// stays open until the next launch: every surface is hidden and nothing new is drawn.
final class MsgBreaker: @unchecked Sendable {
    static let strikesToOpen = 3

    private let lock = NSLock()
    private var strikes = 0
    private var openReason: MsgSkipReason?
    private var listeners: [@Sendable (MsgSkipReason) -> Void] = []

    var isOpen: Bool {
        lock.lock(); defer { lock.unlock() }
        return openReason != nil
    }

    /// Called once, from any thread, when the breaker opens (hide everything).
    func onOpen(_ listener: @escaping @Sendable (MsgSkipReason) -> Void) {
        lock.lock()
        listeners.append(listener)
        lock.unlock()
    }

    /// Counts one failure. Returns true when this one opened the breaker.
    @discardableResult
    func strike(_ reason: MsgSkipReason) -> Bool {
        guard reason.countsAgainstRenderer else { return false }
        lock.lock()
        if openReason != nil { lock.unlock(); return false }
        strikes += 1
        guard strikes >= Self.strikesToOpen else { lock.unlock(); return false }
        return openLocked(reason)
    }

    /// Opens at once.
    @discardableResult
    func trip(_ reason: MsgSkipReason) -> Bool {
        lock.lock()
        if openReason != nil { lock.unlock(); return false }
        return openLocked(reason)
    }

    private func openLocked(_ reason: MsgSkipReason) -> Bool {
        openReason = reason
        let toCall = listeners
        lock.unlock()
        for listener in toCall { listener(reason) }
        return true
    }
}

/// Wraps every call into the renderer, the layout engine and the action code.
///
/// Whatever the wrapped code throws is turned into a ``MsgSkipReason``, reported once, counted, and swallowed: the
/// caller gets `nil` (or a failure result) and hides the message. Nothing thrown inside ever reaches the app.
///
/// Swift can only catch what is thrown. A failed `precondition`, a forced unwrap or an out-of-range index would
/// still stop the app, so the module's code doesn't use them (`scripts/check_messages_safety.sh` fails the build if
/// one appears), and every number that reaches a view goes through ``MsgGeometry`` first.
final class MsgGuard: @unchecked Sendable {
    /// At most this many reports in one session, so a broken message can't flood the event queue.
    static let maxReportsPerSession = 40

    let breaker: MsgBreaker
    private let clock: MsgClock
    private let lock = NSLock()
    private weak var reporter: MsgSkipReporting?
    private var reported: [String] = []
    private var longestMainMilliseconds = 0.0

    init(breaker: MsgBreaker = MsgBreaker(), clock: MsgClock = MsgSystemClock()) {
        self.breaker = breaker
        self.clock = clock
    }

    func setReporter(_ reporter: MsgSkipReporting?) {
        lock.lock()
        self.reporter = reporter
        lock.unlock()
    }

    /// Runs `body`. Returns its value, or nil when it threw (after reporting and counting the failure).
    @discardableResult
    func run<T>(_ site: MsgSite, _ message: MsgRef? = nil, _ body: () throws -> T) -> T? {
        var value: T?
        _ = guarded(site, message, timed: false) { value = try body() }
        return value
    }

    /// Like ``run(_:_:_:)`` for callers that need to know why it failed.
    func attempt<T>(_ site: MsgSite, _ message: MsgRef? = nil, _ body: () throws -> T) -> Result<T, MsgSkipReason> {
        var value: T?
        let reason = guarded(site, message, timed: false) { value = try body() }
        guard let made = value else { return .failure(reason ?? .internalError) }
        return .success(made)
    }

    /// Drawing and other main-thread work: guarded like ``run(_:_:_:)`` and timed. A call that held the main
    /// thread for longer than the limit counts against the renderer; a very long one switches the module off.
    @discardableResult
    func runTimed<T>(_ site: MsgSite, _ message: MsgRef? = nil, _ body: () throws -> T) -> T? {
        var value: T?
        _ = guarded(site, message, timed: true) { value = try body() }
        return value
    }

    /// The one guarded call, whatever `body` makes: nil when it ran through, else why it didn't (reported and
    /// counted here).
    @inline(never)
    private func guarded(_ site: MsgSite, _ message: MsgRef?, timed: Bool, _ body: () throws -> Void) -> MsgSkipReason? {
        if breaker.isOpen { return .circuitOpen }
        let start = timed ? clock.nowNanos() : 0
        let reason = Self.caught(site, body)
        if let reason = reason { failed(reason, message: message, site: site) }
        guard timed else { return reason }
        let took = clock.millisecondsSince(start)
        lock.lock()
        if took > longestMainMilliseconds { longestMainMilliseconds = took }
        lock.unlock()
        if took > MsgLimits.mainThreadMilliseconds {
            failed(.renderTimeout, message: message, site: site)
            if took > MsgLimits.mainThreadMilliseconds * 5 { breaker.trip(.renderTimeout) }
        }
        return reason
    }

    /// Runs `body` and turns whatever it throws into a reason. (On its own, and never inlined, so the guard above
    /// stays one piece of code for every caller.)
    @inline(never)
    private static func caught(_ site: MsgSite, _ body: () throws -> Void) -> MsgSkipReason? {
        do {
            try MsgFault.hit(site)
            try body()
            return nil
        } catch {
            return MsgSkipReason.from(error)
        }
    }

    /// Records a failure found outside a guarded closure (a late result, a check that said no).
    func failed(_ reason: MsgSkipReason, message: MsgRef?, site: MsgSite) {
        breaker.strike(reason)
        let key = "\(message?.id ?? "-")|\(message?.version ?? 0)|\(reason.rawValue)\(message?.detail ?? "")"
        lock.lock()
        let first = reported.count < Self.maxReportsPerSession && !reported.has(key)
        if first { reported.append(key) }
        let target = reporter
        lock.unlock()
        if first { target?.messageSkipped(reason, message: message, site: site) }
    }

    /// The longest single piece of guarded main-thread work so far, in milliseconds (the freeze tests read it).
    var longestMainThreadMilliseconds: Double {
        lock.lock(); defer { lock.unlock() }
        return longestMainMilliseconds
    }

    func resetMeasurements() {
        lock.lock()
        longestMainMilliseconds = 0
        lock.unlock()
    }
}

/// Fault injection for tests. In release builds every call here compiles to nothing.
///
/// A test arms a site with a fault and runs a scenario; the guard must turn the fault into a hidden message and a
/// report, never a crash or a long block. `MsgSite.all` lists the sites, so the fault tests can walk all of them.
enum MsgFault {
    enum Kind: Sendable {
        /// Throw at the site (the given reason, or `fault_injected`).
        case error(MsgSkipReason?)
        /// Sleep at the site, then carry on (a slow phone).
        case delay(seconds: Double)
        /// Hand back broken data: flipped bytes, numbers that aren't finite.
        case corrupt
    }

    #if DEBUG
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var armed: [MsgSite: (kind: Kind, left: Int)] = [:]
        var hits: [MsgSite: Int] = [:]
    }

    private static let state = State()

    /// Arms `site` for the next `times` hits.
    static func arm(_ site: MsgSite, _ kind: Kind, times: Int = Int.max) {
        state.lock.lock()
        state.armed[site] = (kind, times)
        state.lock.unlock()
    }

    static func disarmAll() {
        state.lock.lock()
        state.armed.removeAll()
        state.hits.removeAll()
        state.lock.unlock()
    }

    /// How often `site` was reached since the last `disarmAll` (armed or not).
    static func hitCount(_ site: MsgSite) -> Int {
        state.lock.lock(); defer { state.lock.unlock() }
        return state.hits[site] ?? 0
    }

    private static func take(_ site: MsgSite) -> Kind? {
        state.lock.lock(); defer { state.lock.unlock() }
        state.hits[site, default: 0] += 1
        guard let entry = state.armed[site], entry.left > 0 else { return nil }
        if case .corrupt = entry.kind { return nil }   // taken by `shouldCorrupt`, where the data is
        state.armed[site] = (entry.kind, entry.left - 1)
        return entry.kind
    }
    #endif

    /// Called at the start of every guarded step.
    @inline(__always)
    static func hit(_ site: MsgSite) throws {
        #if DEBUG
        switch take(site) {
        case .error(let reason): throw reason ?? MsgSkipReason.faultInjected
        case .delay(let seconds): Thread.sleep(forTimeInterval: seconds)
        case .corrupt, .none: break
        }
        #endif
    }

    /// True when the site is armed to hand back broken data (the step then corrupts what it produced).
    @inline(__always)
    static func shouldCorrupt(_ site: MsgSite) -> Bool {
        #if DEBUG
        state.lock.lock(); defer { state.lock.unlock() }
        guard let entry = state.armed[site], entry.left > 0, case .corrupt = entry.kind else { return false }
        state.armed[site] = (entry.kind, entry.left - 1)
        return true
        #else
        return false
        #endif
    }
}
