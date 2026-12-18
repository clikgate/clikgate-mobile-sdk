import Foundation

/// Asks Clikgate whether anything changed for this app's messages (`GET v1/sdk/inapp/version`, a few hundred bytes),
/// and has the manifest asked for only when it did. It is the module's server: every request of the module passes
/// through it, so it knows when Clikgate last answered, and it counts its own calls where they are made.
///
/// - **How often:** every `interval` seconds (the app's setting, 60 to 900, default 180), or Clikgate's own minimum
///   when that is longer, and at least every 600 seconds in Low Data Mode. A turn is skipped when any request
///   succeeded within that time, but never twice in a row.
/// - **Foreground only:** ``background()`` cancels the timer, a random wait and the preview wait.
/// - **At most** 60 version calls, 240 preview waits and 30 manifests in any hour, however they are asked for (a
///   paired phone's manifests follow its preview waits, as with Android).
/// - **A failure** waits 60, 120, 240, 480, then 900 seconds (never less than the Low Data floor or Clikgate's
///   minimum); nothing shows, and the stored manifest stays.
/// - **A changed version** has the manifest asked for after a random wait of up to 30 seconds.
/// - **A paired phone** waits for its previews (`POST v1/sdk/inapp/preview/wait`) while in the foreground: in a loop
///   while the dashboard has a preview session open, else once per the time the answer names.
/// - **Guarded:** each turn of the timer and the reading of each answer run inside the Engage guard, off the main
///   thread; when one fails, the next turn is still set.
///
/// - **The manifest** is owed while the version last seen isn't the one whose manifest the phone kept: asked for
///   again at the next turn or return to the front (a random wait given up is still owed), with its own waits after
///   a failure (60 to 900 seconds) and at most 30 times an hour.
///
/// The caps count on a clock that only moves forward; "within the interval" also counts time asleep. Clikgate's
/// time is the phone's date moved by the difference its last answer showed (one more than a day off is ignored).
final class MsgVersionCheck: MsgServer, @unchecked Sendable {
    static let path = "v1/sdk/inapp/version", waitPath = "v1/sdk/inapp/preview/wait", manifestPath = "v1/sdk/inapp/manifest"
    /// The guarded step of the timer and of reading an answer. (Not in `MsgSite.extra`: the fault walk draws
    /// messages and never runs the timer; `VersionCheckTests` injects its faults.)
    static let site = MsgSite("version.check")
    private let inner: MsgServer
    private let gate: MsgGate
    private let guardian: MsgGuard
    private let lock = NSLock()
    /// Tests: the clock, the phone's date (seconds since 1970), the waits (run by hand), the random wait in seconds.
    var clock: MsgClock = MsgSystemClock()
    var date: @Sendable () -> Double = { Date().timeIntervalSince1970 }
    var later: (@Sendable (Double, @escaping @Sendable () -> Void) -> Void)?
    var jitter: Double?
    /// Asks for the manifest (any thread).
    var onChange: (@Sendable () -> Void)?
    /// `asleep`: the one check of a launch while the core's switch says nothing is published (``foreground(cold:)``).
    private var interval = 180.0, remote = 0.0, lowData = false, front = false, skipped = false, asleep = false
    /// The version the last answer named; the one whose manifest the phone kept ("": the opening's, asked for
    /// before any version was known); the one seen when the manifest request on its way went out.
    private var seen: String?, applied: String?, fetchFor: String?, previewId: String?
    /// When any request last succeeded, and the version check: on the clock and by the date. Clikgate's time less
    /// the phone's date. When the manifest may be asked for again.
    private var answeredUp = -1e9, answeredDate = -1e9, checkedUp = -1e9, checkedDate = -1e9, skew = 0.0, nextFetch = 0.0
    private var calls: [Double] = [], waits: [Double] = [], fetches: [Double] = []
    /// `arm`: advanced when a manifest request goes out or fails, so an ask armed before either is let go.
    private var failures = 0, waitFailures = 0, fetchFailures = 0, turn = 0, arm = 0
    /// The launch's one check while asleep was made. `paid`: the manifest request an owed manifest counted already.
    private var probed = false, paid = false

    init(_ inner: MsgServer, gate: MsgGate, guardian: MsgGuard) {
        self.inner = inner
        self.gate = gate
        self.guardian = guardian
    }

    private var time: Double { Double(clock.nowNanos()) / 1e9 }

    /// Seconds since a moment taken on the clock (`up`) and by the date: the longer, so time asleep counts.
    private func since(_ up: Double, _ at: Double) -> Double { max(time - up, date() - at) }

    // MARK: Settings

    /// The app's interval in seconds: 60 to 900, with one debug log line for a value outside.
    func setInterval(_ seconds: Double) {
        let used = seconds.isNaN ? 180 : min(900, max(60, seconds))
        if used != seconds { MsgDebugLog.note(nil, "checkInterval clamped to \(Int(used)) s") }
        lock.lock(); interval = used; lock.unlock()
    }

    func setLowData(_ on: Bool) { lock.lock(); lowData = on; lock.unlock() }

    /// The seconds between checks now.
    var effective: Double {
        lock.lock(); defer { lock.unlock() }
        return max(interval, floorLocked)
    }

    /// What no wait may be shorter than: Clikgate's minimum, and 600 seconds in Low Data Mode.
    private var floorLocked: Double { max(remote, lowData ? 600 : 0) }

    /// Clikgate's time.
    var now: Date {
        lock.lock(); defer { lock.unlock() }
        return Date(timeIntervalSince1970: date() + skew)
    }

    /// A message's schedule allows it now on the phone's date and on Clikgate's time, both.
    func allows(_ schedule: MsgSchedule) -> Bool {
        MsgRules.scheduleAllows(schedule, now: Date(timeIntervalSince1970: date())) && MsgRules.scheduleAllows(schedule, now: now)
    }

    /// The wait to arm again for a schedule's end that is still a little ahead when the first wait is over (a later
    /// answer moved Clikgate's time back), or nil.
    func endAgain(_ end: Date?) -> Double? {
        guard let end = end else { return nil }
        let left = until(end)
        return left > 0 && left < 5 ? left : nil
    }

    /// Seconds until `end` on whichever of the two comes to it first.
    func until(_ end: Date) -> Double {
        lock.lock(); defer { lock.unlock() }
        return end.timeIntervalSince1970 - date() - max(0, skew)
    }

    // MARK: The app's moments

    /// The app is in front: a check now (`cold`: the app opened; else unless one succeeded within the interval),
    /// then the timer, the manifest if one is owed, and a paired phone's preview wait.
    /// At the launch, with the module asleep (the core's cached switch says nothing is published yet): one check,
    /// past that switch only, whose `active` wakes the module as if the switch had turned on (``onChange``).
    /// Whatever the answer, or none, nothing more is asked in this launch while asleep.
    func foreground(cold: Bool) { start(cold ? 2 : 1) }

    /// The network came back: one check, in the foreground (in Low Data Mode, once the floor has passed).
    func reconnected() { startIfFront(3) }

    /// The phone's preview ID while it is paired (nil: not paired): its preview wait starts or stops.
    func pair(_ id: String?) {
        lock.lock(); previewId = id; lock.unlock()
        startIfFront(0)
    }

    /// The app left the front: nothing more is asked until it is back (a manifest owed is asked for then).
    func background() {
        lock.lock()
        // (The launch's one check while asleep is on its way, and a Face ID or permission question right at the
        // launch took the app from the front: its answer is read all the same, or an "active" would be lost)
        if asleep { return lock.unlock() }
        front = false
        turn += 1
        if fetchFailures == 0, nextFetch.isFinite { nextFetch = 0 }
        lock.unlock()
    }

    private func startIfFront(_ how: Int) {
        lock.lock(); let on = front; lock.unlock()
        if on { start(how) }
    }

    /// `how`: 0 the timer and the preview wait again, 1 back in front, 2 the app opened, 3 a reconnect.
    private func start(_ how: Int) {
        let shut = !gate.mayUseNetwork
        lock.lock()
        // Asleep, with the launch's one check made already
        if shut, how == 2, probed { return lock.unlock() }
        asleep = how == 2 && shut
        front = true
        turn += 1
        if asleep { probed = true }
        let mine = turn, wait = max(interval, floorLocked), floor = floorLocked, ago = since(checkedUp, checkedDate)
        lock.unlock()
        if how == 2 || how == 1 && ago >= wait || how == 3 && ago >= floor { check(mine) } else { schedule(mine, max(0, wait - ago)) }
        owe(mine, nil)
        waitForPreviews(mine)
    }

    // MARK: Checking

    private func current(_ mine: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return front && turn == mine
    }

    private func after(_ seconds: Double, _ run: @escaping @Sendable () -> Void) {
        if let later = later { return later(seconds, run) }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds, execute: run)
    }

    private func schedule(_ mine: Int, _ seconds: Double) { after(seconds) { [weak self] in self?.tick(mine) } }

    /// The timer's turn: skipped when Clikgate answered anything within the interval, but never twice in a row.
    private func tick(_ mine: Int) {
        guard current(mine) else { return }
        guarded(mine) { [self] in
            lock.lock()
            let ago = since(answeredUp, answeredDate), wait = max(interval, floorLocked), skip = ago + 0.5 < wait && !skipped
            skipped = skip
            lock.unlock()
            if skip { return schedule(mine, wait - ago) }
            check(mine)
        }
    }

    /// Runs a step inside the Engage guard. When it fails (reported and counted there), the next turn is still
    /// set, an interval from now: a fault never stops the checks, nor runs them in a loop.
    private func guarded(_ mine: Int, _ body: () throws -> Void) {
        let ran: Bool? = guardian.run(Self.site) { try body(); return true }
        if ran == nil, current(mine) { schedule(mine, effective) }
    }

    /// Every answer is whole (no "if it changed"): it carries Clikgate's minimum and time each time.
    private func check(_ mine: Int) {
        lock.lock()
        let headers = ["X-Clikgate-Check-Interval": String(Int(interval))]
        lock.unlock()
        get(Self.path, headers: headers) { [weak self] response in
            guard let self = self, self.current(mine) else { return }
            self.guarded(mine) { self.read(response, mine) }
        }
    }

    private func read(_ response: MsgHTTPResponse?, _ mine: Int) {
        let object = response?.status == 200 ? MsgFile.object(response?.body) : nil
        // (Read before the lock is taken)
        let minimum = object?.at("min_interval_seconds"), named = object?.at("version") as? String
        let server = (object?.at("server_time") as? String).flatMap(MsgJSON.date)?.timeIntervalSince1970, today = date()
        lock.lock()
        let woke = asleep && object?.at("active") as? Bool == true
        if asleep { asleep = false; front = false; turn += 1 }
        if object == nil {
            failures += 1
        } else {
            failures = 0
            checkedUp = time
            checkedDate = today
            // A whole number of seconds up to an hour, or none; anything else is left out
            if minimum == nil || minimum is NSNull {
                remote = 0
            } else if let value = MsgJSON.number(minimum), value >= 0, value <= 3_600, value.rounded() == value {
                remote = value
            }
            if let server = server, abs(server - today) <= 86_400 { skew = server - today }
            if let named = named, named.utf8.count <= 32 {
                seen = named
                if applied == "" { applied = named }
            }
        }
        let wait = object == nil ? max(Self.backoff(failures), floorLocked) : max(interval, floorLocked)
        lock.unlock()
        if woke {
            gate.wake()
            onChange?()
        }
        schedule(mine, wait)
        owe(mine, nil)
    }

    /// The wait after `failures` failures in a row: 60, 120, 240, 480, then 900 seconds.
    static func backoff(_ failures: Int) -> Double { [60.0, 120, 240, 480, 900][min(max(failures, 1), 5) - 1] }

    // MARK: The manifest

    /// Asks for the manifest when one is owed and may be asked for now: after `wait` (nil: the random wait, so not
    /// every phone at the same moment), given up when the app leaves the front (it is still owed then).
    private func owe(_ mine: Int, _ wait: Double?) {
        let delay = wait ?? jitter ?? Double(arc4random_uniform(31))
        lock.lock()
        let go = front && turn == mine && seen != nil && seen != applied && time >= nextFetch && take(&fetches, 30)
        if go { nextFetch = time + delay + 1; paid = true }
        let token = arm
        lock.unlock()
        guard go else { return }
        after(delay) { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            let owed = self.front && self.turn == mine && self.seen != self.applied && self.arm == token
            self.lock.unlock()
            if owed { self.onChange?() }
        }
    }

    /// What became of a request for the manifest (from whatever asked): nil when it went out (none is asked for
    /// while it is on its way), true when its answer was kept (a new version may be asked for at once), false when
    /// it wasn't (asked again after 60, 120, 240, 480, then 900 seconds).
    func fetched(_ kept: Bool?) {
        lock.lock()
        guard let kept = kept else {
            fetchFor = seen ?? ""
            nextFetch = .infinity
            arm += 1
            return lock.unlock()
        }
        fetchFailures = kept ? 0 : fetchFailures + 1
        if kept { applied = fetchFor == "" ? seen ?? "" : fetchFor } else { arm += 1 }
        let wait = Self.backoff(fetchFailures), mine = turn
        nextFetch = kept ? time : time + wait
        lock.unlock()
        if !kept { after(wait) { [weak self] in self?.owe(mine, 0) } }
    }

    /// The manifest is wanted again, whole as the version is the same (the blocks add-on was installed): true when
    /// it may be asked for now (none failed and is waiting, or one is on its way, which keeps it); else it is owed,
    /// and asked for when its wait is over.
    func askAgain() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if nextFetch == .infinity || time >= nextFetch { return true }
        applied = nil
        return false
    }

    // MARK: Previews

    /// A paired phone in the foreground asks whether the dashboard has a preview for it.
    private func waitForPreviews(_ mine: Int) {
        lock.lock(); let id = previewId; lock.unlock()
        guard let id = id, current(mine) else { return }
        post(Self.waitPath, json: ["preview_id": id]) { [weak self] response in
            guard let self = self, self.current(mine) else { return }
            let ran: Bool? = self.guardian.run(Self.site) { self.waited(response, mine); return true }
            // (A failed step waits as after a failed answer)
            if ran == nil { self.waited(nil, mine) }
        }
    }

    private func waited(_ response: MsgHTTPResponse?, _ mine: Int) {
        let object = response?.isSuccess == true ? MsgFile.object(response?.body) : nil
        lock.lock()
        waitFailures = object == nil ? waitFailures + 1 : 0
        var wait = Self.backoff(waitFailures)
        if object?.at("session_open") as? Bool == true {
            wait = 0
        } else if let object = object {
            wait = min(900, max(15, MsgJSON.number(object.at("retry_after_seconds")) ?? max(interval, floorLocked)))
        }
        lock.unlock()
        // A preview, Show now or a limits reset is waiting: the manifest at once
        if object?.at("pending") as? Bool == true { onChange?() }
        if wait == 0 { return waitForPreviews(mine) }
        after(wait) { [weak self] in self?.waitForPreviews(mine) }
    }

    // MARK: The module's server

    /// Every request of the module. A version call, preview wait or manifest past its hourly cap, or while the
    /// module may not use the network, isn't made (nil, as offline). A success of any is noted.
    func send(_ path: String, method: String, query: [String: String], headers: [String: String], body: Data?,
              completion: @escaping @Sendable (MsgHTTPResponse?) -> Void) {
        if path == Self.path || path == Self.waitPath, !allowed(path == Self.path) { return completion(nil) }
        if path == Self.manifestPath, !manifestAllowed() { return completion(nil) }
        inner.send(path, method: method, query: query, headers: headers, body: body, completion: noting(completion))
    }

    /// Counts a version call (`version`) or preview wait in the last hour, at most 60 and 240.
    @inline(never)
    private func allowed(_ version: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard gate.mayUseNetwork || asleep && version && gate.networkBlock == .notActivated else { return false }
        return version ? take(&calls, 60) : take(&waits, 240)
    }

    /// The manifest: at most 30 an hour, whoever asks (one an owed manifest counted already isn't counted again; a
    /// paired phone's are bounded by its preview waits).
    @inline(never)
    private func manifestAllowed() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if paid { paid = false; return true }
        return previewId != nil || take(&fetches, 30)
    }

    /// Takes one of at most `most` in the last hour of `list` (under the lock).
    @inline(never)
    private func take(_ list: inout [Double], _ most: Int) -> Bool {
        let now = time
        while let first = list.first, first + 3_600 <= now { list.removeFirst() }
        guard list.count < most else { return false }
        list.append(now)
        return true
    }

    @inline(never)
    private func noting(_ completion: @escaping @Sendable (MsgHTTPResponse?) -> Void) -> @Sendable (MsgHTTPResponse?) -> Void {
        { [weak self] response in
            if let self = self, let status = response?.status, status < 400 {
                let today = self.date()
                self.lock.lock(); self.answeredUp = self.time; self.answeredDate = today; self.lock.unlock()
            }
            completion(response)
        }
    }

    func report(serverError code: String) { inner.report(serverError: code) }

    func mode(completion: @escaping @Sendable (String?) -> Void) { inner.mode(completion: completion) }
}
