import Foundation

/// What the message module needs from the core SDK. The live one reads `Clikgate.shared` through API the core
/// already has; tests use a fake. The core knows nothing about messages.
protocol MsgCoreHost: Sendable {
    /// A feature switch from the configuration the core SDK already fetched and stored (no network call).
    func isFeatureEnabled(_ key: String) -> Bool
}

/// Why the module is doing nothing, for the debug log and tests.
enum MsgGateBlock: Sendable {
    /// The developer switched messages off in code or in Info.plist.
    case switchedOffInApp
    /// The organisation has never published a message in this key's mode (or its plan doesn't include messages).
    case notActivated
    /// The app wasn't given the organisation's public signing keys: no message could be trusted.
    case noSigningKeys
    /// No manifest has been read yet in this session.
    case waitingForManifest
    /// The organisation paused all its messages.
    case paused
    /// Clikgate stopped this organisation's messages.
    case stopped
    case unavailable
    case nothingPublished
    /// The renderer failed too often in this session.
    case circuitOpen
    /// The app ended while drawing a message on earlier launches.
    case previousCrash
}

/// The on/off state the last verified manifest of this mode gave.
enum MsgRemoteState: Sendable {
    case unknown
    case active
    case inactive(MsgGateBlock)

    /// From a manifest's `active` flag and `reason`.
    static func from(active: Bool, reason: String?) -> MsgRemoteState {
        if active { return .active }
        switch reason {
        case "paused": return .inactive(.paused)
        case "stopped": return .inactive(.stopped)
        case "nothing_published": return .inactive(.nothingPublished)
        default: return .inactive(.unavailable)
        }
    }
}

/// Decides whether the module may do anything at all. Every entry point asks it first; all answers are cheap
/// (a few locks, no disk, no network), so asking on the main thread at app start costs nothing.
///
/// From the outside in:
/// 1. **In the app:** `ClikgateMessages.setEnabled(false)`, or `ClikgateInAppMessagesEnabled = NO` in Info.plist.
/// 2. **Signing keys:** the organisation's public keys, given at setup. Without them no message could be
///    trusted, so the module stays off.
/// 3. **Activation:** the `inapp_messages` switch in the configuration the core SDK already keeps. It is on only
///    after the organisation published its first message in this key's mode (Test and Live are separate), so
///    until then the module makes no network call, downloads nothing, reads nothing from disk and draws nothing.
///    (A phone the developer paired as a test device counts as activated: that is how a preview reaches it.)
/// 4. **Remote off switches:** the manifest's `active` flag ("Pause all", a Clikgate stop). The module keeps
///    asking for the manifest, so switching back on reaches phones, but downloads and draws nothing.
/// 5. **Local safety stops:** the breaker (this session) and the crash sentinel (a day).
final class MsgGate: @unchecked Sendable {
    static let featureKey = "inapp_messages"
    static let infoPlistKey = "ClikgateInAppMessagesEnabled"

    private let host: MsgCoreHost
    private let breaker: MsgBreaker
    private let sentinel: MsgCrashSentinel?
    private let signing: MsgSigning?
    private let lock = NSLock()
    private var enabledInApp: Bool
    private var paired = false
    /// Clikgate said, at this launch's one check while asleep, that a message is published (``wake()``).
    private var woken = false
    private var remote = MsgRemoteState.unknown
    private var lastDraw = false
    private var listeners: [@Sendable (Bool) -> Void] = []

    /// `signing`: where the app's signing keys are; without one the gate doesn't ask about keys (tests of the
    /// gate alone).
    init(host: MsgCoreHost, breaker: MsgBreaker, sentinel: MsgCrashSentinel? = nil, signing: MsgSigning? = nil, enabledInInfoPlist: Bool = true) {
        self.host = host
        self.breaker = breaker
        self.sentinel = sentinel
        self.signing = signing
        enabledInApp = enabledInInfoPlist
        breaker.onOpen { [weak self] _ in self?.refresh() }
    }

    /// `ClikgateInAppMessagesEnabled` in the app's Info.plist; true when the key is absent.
    static func enabledInInfoPlist(_ bundle: Bundle = .main) -> Bool {
        (bundle.object(forInfoDictionaryKey: infoPlistKey) as? Bool) ?? true
    }

    // MARK: Switches

    /// The in-code switch. Off hides everything at once and stops all message work.
    func setEnabledInApp(_ enabled: Bool) {
        lock.lock()
        enabledInApp = enabled
        lock.unlock()
        refresh()
    }

    var isEnabledInApp: Bool {
        lock.lock(); defer { lock.unlock() }
        return enabledInApp
    }

    /// The dashboard was paired with this phone (somebody scanned or typed the pairing code, in a test build or
    /// in the store's app). A paired phone asks for the manifest even before the first message is published, so
    /// "Preview on my phone" works on a brand-new organisation. Pairing itself is that person's own, explicit
    /// network call.
    func setPaired(_ value: Bool) {
        lock.lock()
        paired = value
        lock.unlock()
        refresh()
    }

    /// Clikgate said a message is published in this key's mode while the core's cached switch still says not (it
    /// is refreshed hourly): the module counts as activated for the rest of this launch, whatever pairing does.
    func wake() {
        lock.lock()
        woken = true
        lock.unlock()
        refresh()
    }

    /// The state the last verified manifest gave.
    func setRemote(_ state: MsgRemoteState) {
        lock.lock()
        remote = state
        lock.unlock()
        refresh()
    }

    // MARK: Questions

    /// The first reason the module may not use the network, or nil when it may ask for the manifest.
    var networkBlock: MsgGateBlock? {
        lock.lock()
        let enabled = enabledInApp, isPaired = paired || woken
        lock.unlock()
        if !enabled { return .switchedOffInApp }
        if signing?.hasKeys == false { return .noSigningKeys }
        if breaker.isOpen { return .circuitOpen }
        if !isPaired, !host.isFeatureEnabled(Self.featureKey) { return .notActivated }
        return nil
    }

    /// The first reason the module may not download images, or nil.
    var downloadBlock: MsgGateBlock? {
        if let block = networkBlock { return block }
        lock.lock()
        let state = remote
        lock.unlock()
        switch state {
        case .active: return nil
        case .unknown: return .waitingForManifest
        case .inactive(let why): return why
        }
    }

    /// The first reason the module may not draw, or nil when messages may show.
    var drawBlock: MsgGateBlock? {
        if let block = downloadBlock { return block }
        if sentinel?.isBlocked == true { return .previousCrash }
        return nil
    }

    var mayUseNetwork: Bool { networkBlock == nil }
    var mayDownload: Bool { downloadBlock == nil }
    var mayDraw: Bool { drawBlock == nil }

    // MARK: Changes

    /// Called on any thread whenever "may draw" changes (false: hide every surface now).
    func onDrawingChange(_ listener: @escaping @Sendable (Bool) -> Void) {
        lock.lock()
        listeners.append(listener)
        lock.unlock()
    }

    /// Works the answer out again and tells the listeners if it changed. The core's switch has no change
    /// callback, so the module calls this at natural moments: app to foreground, a place appears, a manifest
    /// arrives.
    func refresh() {
        let now = mayDraw
        lock.lock()
        let changed = now != lastDraw
        lastDraw = now
        let toCall = changed ? listeners : []
        lock.unlock()
        for listener in toCall { listener(now) }
    }
}

/// Stops a crash from repeating on every launch.
///
/// The guard can only catch what is thrown. If drawing a message ever ends the app (a crash inside a system
/// framework, the phone running out of memory), nothing in that process can report it. So before the first draw of
/// a burst the module notes "drawing" in a small file, and clears the note a few seconds after the last draw
/// finished (and whenever the app leaves the foreground). A launch that finds the note still there counts one
/// strike; two launches in a row pause all drawing for a day and report `previous_crash`.
final class MsgCrashSentinel: @unchecked Sendable {
    static let strikesToBlock = 2
    static let blockSeconds: Double = 24 * 60 * 60

    private let file: URL
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var loaded = false
    private var drawing = false
    private var strikes = 0
    private var blockedUntil: Double = 0

    init(directory: URL, now: @escaping @Sendable () -> Date = { Date() }) {
        file = directory.appendingPathComponent("drawing.json")
        self.now = now
    }

    /// True while drawing is paused after repeated crashes. False until ``load()`` has run.
    var isBlocked: Bool {
        lock.lock(); defer { lock.unlock() }
        return blockedUntil > now().timeIntervalSince1970
    }

    /// Reads the note the last launch left. Background queue, once per launch, before anything is drawn.
    /// Returns true when this launch found that the last one ended while drawing.
    @discardableResult
    func load() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !loaded else { return false }
        loaded = true
        guard let saved = MsgFile.read(file) as? [String: Any] else { return false }
        strikes = (saved.at("strikes") as? Int) ?? 0
        blockedUntil = (saved.at("blocked_until") as? Double) ?? 0
        guard (saved.at("drawing") as? Bool) == true else { return false }
        strikes += 1
        if strikes >= Self.strikesToBlock {
            blockedUntil = now().timeIntervalSince1970 + Self.blockSeconds
            strikes = 0
        }
        writeLocked(drawing: false)
        return true
    }

    /// A message is about to be drawn. Background queue; a no-op while a burst is already noted.
    func willDraw() {
        lock.lock(); defer { lock.unlock() }
        guard loaded, !drawing else { return }
        drawing = true
        writeLocked(drawing: true)
    }

    /// Drawing finished and the app kept running. Background queue. Clears the note and the strikes.
    func didSettle() {
        lock.lock(); defer { lock.unlock() }
        guard loaded, drawing || strikes > 0 else { return }
        drawing = false
        strikes = 0
        writeLocked(drawing: false)
    }

    /// The app is leaving the foreground: whatever ends it now isn't a drawing crash. Background queue.
    func standDown() {
        lock.lock(); defer { lock.unlock() }
        guard loaded, drawing else { return }
        drawing = false
        writeLocked(drawing: false)
    }

    private func writeLocked(drawing: Bool) {
        MsgFile.write(["drawing": drawing, "strikes": strikes, "blocked_until": blockedUntil] as [String: Any], to: file)
    }
}
