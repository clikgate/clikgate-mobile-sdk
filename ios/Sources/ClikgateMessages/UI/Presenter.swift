import UIKit

/// A list of strings shared between the main thread and the work queue.
final class MsgSharedList: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var value: [String] {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

/// Where the module learns about links that opened the app, hands shares to the core SDK and addresses to the
/// system. The live one reads `Clikgate.shared`; tests use a fake.
@MainActor
protocol MsgLinkSource: AnyObject {
    func latestClickId() -> String?
    /// The Clikgate link that opened the app last, by its id.
    func latestLinkId() -> String?
    /// Asks the phone's user whether to pair it with the dashboard, on a screen that names the app and says what
    /// pairing does. `completion`: yes or no. False, and `completion` is never called, when no screen of the app
    /// is in front to ask on.
    func confirmPairing(_ completion: @escaping @MainActor (Bool) -> Void) -> Bool
    func shareReferral(programId: String?, completion: @escaping @MainActor (Bool) -> Void)
    func open(_ url: URL, completion: @escaping @MainActor (Bool) -> Void)
    /// Shows a web page in the in-app browser, over the app. False when there is nowhere to show it.
    func browse(_ url: URL) -> Bool
}

/// Where a prepared message goes: one object handed through the preparation instead of a closure per caller.
final class MsgPrepareDone: @unchecked Sendable {
    let call: @MainActor @Sendable (MsgPrepared?, MsgLanguages.Choice?) -> Void
    init(_ call: @escaping @MainActor @Sendable (MsgPrepared?, MsgLanguages.Choice?) -> Void) { self.call = call }
}

/// One named place as the presenter sees it: the public places (SwiftUI and UIKit) each own one.
@MainActor
final class MsgSlot {
    let key: String
    /// The view the message is shown in. A SwiftUI place has none until it has something to show.
    weak var place: MsgPlaceView?
    /// The width to lay out for while there is no place view yet.
    var guessWidth: CGFloat = 0
    /// A SwiftUI place: the presenter hands it the prepared message (nil: show nothing) instead of showing it.
    var deliver: ((MsgPrepared?) -> Void)?
    var pending: MsgPrepared?
    fileprivate var entryId: String?
    /// Which version, variant and kind (published or preview) of it: ``MsgEntry/stamp``.
    fileprivate var stamp = 0
    fileprivate var width: CGFloat = 0
    fileprivate var generation = 0
    fileprivate var tracker: MsgViewTracker?
    /// What was counted since the message showing now appeared here (kept through every redraw of it).
    fileprivate var counted: MsgShowing?
    fileprivate var choice: MsgLanguages.Choice?
    /// For a place whose host puts places back as it pleases: the showing it left when it was taken out of its
    /// screen, and when that was (seconds of the reference date).
    /// For a place of a host that keeps the screens beneath the current one in the window: the screen the place
    /// is on. Once the app has named its current screen, the place's message is seen, and a view counted, only
    /// while that screen is the current one.
    var screenOnly: String?
    fileprivate var left: MsgShowing?
    fileprivate var leftAt = 0.0
    /// The messages of a rotating place's carousel now, in order.
    fileprivate var members = ""
    /// The row of story circles showing now (what decides how it looks), if any.
    var circles: String?
    /// A SwiftUI place: the row of story circles to show and its height (nil: none).
    var deliverRow: ((UIView?, CGFloat) -> Void)?
    var pendingRow: (view: UIView, height: CGFloat)?

    init(key: String) { self.key = key }

    var layoutWidth: CGFloat {
        if let place = place, place.layoutWidth > 1 { return place.layoutWidth }
        return guessWidth
    }

    /// The message showing now, if any.
    var showing: String? { entryId }
}

/// Decides what shows where and when, and drives the runtime: it reads manifests, keeps the images in step,
/// fills places, presents overlays at their moments, counts views and taps, and redraws when the language or the
/// theme changes. Everything it draws goes through ``MsgRuntime`` (gate, guard, background preparation).
@MainActor
final class MsgPresenter {
    private static let instance = MsgPresenter(runtime: .shared, server: liveServer(), links: liveLinks())
    /// The presenter started last: where the events of an add-on's block go.
    static weak var live: MsgPresenter?
    /// The app's presenter (one check that it exists, not a copy of it in every caller).
    @inline(never)
    static var shared: MsgPresenter { instance }
    @inline(never)
    private static func liveServer() -> MsgServer { MsgLiveServer() }
    @inline(never)
    private static func liveLinks() -> MsgLinkSource { MsgLiveLinks() }


    let runtime: MsgRuntime
    let server: MsgServer
    let links: MsgLinkSource
    let events: MsgEventQueue
    let loader: MsgManifestLoader
    /// Asks whether anything changed (every request passes through it).
    let checker: MsgVersionCheck
    let actions = MsgActionRunner()
    private(set) var ledger = MsgLedger(file: nil)
    var services: MsgServices { runtime.services }

    // What the app set up
    var theme = MsgTheme() { didSet { themeChanged() } }
    var languagesOverride: [String]?
    var languageOverride: String?
    var pathHandler: (@MainActor (String, [String: String]) -> Bool)?
    /// The custom actions the app registered: keys and handlers side by side.
    private var customHandlers: [@MainActor ([String: Any]) -> Void] = []
    var registeredPaths: [String] = []
    var overlayAttached = false
    private(set) var screensSeen: [String] = []
    /// The places seen, and the screen each was first seen on, side by side.
    private(set) var placeKeys: [String] = []
    private var placeScreens: [String] = []
    var appVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

    // State
    private(set) var manifest: MsgManifest?
    private(set) var mode: String?
    private(set) var screen: String?
    private(set) var started = false
    private var booted = false
    /// What this SDK key kept was looked at for a pairing while nothing was published (once).
    private var probed = false
    /// The custom action a button ran last, and the message it belongs to (see ``actionFailed(_:)``).
    var lastCustom: (key: String, message: MsgRef)?
    /// The places a host took out of its screen and may put back (see ``keepShowing(of:)``), each with the
    /// showing it left.
    private var leftSlots = ContiguousArray<MsgSlot>()
    /// False while a host that draws the app's screens itself has none of them up: nothing shows over the app.
    /// (The moment of the app's opening waits for it.)
    var popUpsAllowed = true { didSet { if popUpsAllowed, !appOpenDone, manifest != nil { scheduleAppOpen() } } }
    private var lastLeft = 0.0
    /// The phone is paired with the dashboard (in this launch or an earlier one): its previews are looked for
    /// more often.
    var pairedNow = false
    /// The click of a pairing link that has had its turn in this launch (see ``lookForPairing()``).
    private var dealtClick: String?
    private final class WeakSlot {
        weak var slot: MsgSlot?
        init(_ slot: MsgSlot) { self.slot = slot }
    }
    private var slotRefs = ContiguousArray<WeakSlot>()
    /// The places on screen or alive now (a place that went away is dropped).
    private var slots: ContiguousArray<MsgSlot> { live(except: nil) }

    /// The places alive now, without `except`; the list of places is pruned to them.
    @inline(never)
    private func live(except: MsgSlot?) -> ContiguousArray<MsgSlot> {
        var out = ContiguousArray<MsgSlot>()
        var kept = ContiguousArray<WeakSlot>()
        for ref in slotRefs {
            guard let slot = ref.slot, slot !== except else { continue }
            out.append(slot)
            kept.append(ref)
        }
        slotRefs = kept
        return out
    }
    private let customKeys = MsgSharedList()
    /// The names reports on their way to `v1/sdk/inapp/variables` (``reportVariables()``), by what they hold
    /// (work queue).
    let variablesSending = MsgSharedList()
    /// Downloads message images (tests put a fake in).
    var assetFetcher: MsgAssetFetching = MsgLiveCoreHost().assetFetcher()
    /// Made when the module starts (tests put their fetcher in before).
    private var assetLoader: MsgAssetLoader?
    var usable: [String] = []
    /// Message id → the asset ids of it that are stored and checked.
    var readyAssets: [String: [String]] = [:]
    private var closedInline: [String] = []
    /// Rotating places' carousels, by place key.
    private var rotations = ContiguousArray<MsgRotation>()
    private var forced: [String: String] = [:]
    var overlay: (entry: MsgEntry, host: MsgOverlayHost, tracker: MsgViewTracker?, choice: MsgLanguages.Choice?)?
    var overlayBusy = false
    var followOn: MsgEntry?
    private var arrival: [String]?
    private var arrivalUntil: UInt64 = 0
    /// The values that came with the latest link that opened the app: they fill the placeholders of the messages
    /// that link shows, and of no other.
    private(set) var arrivalValues: [String: String] = [:]
    /// The messages that couldn't be shown with this person's values: a placeholder had none, and the message has
    /// no words for that. Asked again when the values, the manifest or the language change.
    var unfilled: [String] = []
    /// Phone previews (`PhonePreviews.swift`): each look sent or on its way, the fingerprints the server called out
    /// of date ("stale " and the fingerprint) and "refused" when it refused this phone for the rest of the launch.
    var previews: [String: String] = [:]
    /// When the app last came to the front (`MsgSystemClock`), for the arrival request; nil in the background.
    private var frontAt: UInt64?
    private var appOpenDone = false
    private var wasActive = false
    private var backgroundAt: Date?
    /// Counts the screens shown: a wait for "seconds on a screen" only fires while its screen is still the one.
    private var screenCount = 0
    /// Message id → when it was first in a manifest (a `Date`).
    private var firstSeen: [String: Any] = [:]
    private var network = MsgNetwork.wifi
    private var pathWatch: MsgPathWatch?
    private var refreshScheduled = false
    private var reported = false
    #if DEBUG
    /// How long the last language switch took to redraw everything (Check my setup, a debug build's tool).
    private(set) var languageSwitchMilliseconds: Double?
    private var switchStarted: UInt64?
    private var switchWaiting = 0
    #endif

    /// Where this key mode's manifest, events and limits are kept.
    let stateRoot: URL
    /// The app's own variables: names and descriptions, never values (`ClikgateMessages.setLocalVariables`).
    var localVariables: [(name: String, description: String?)] = []
    /// "phone" or "tablet", from the whole screen (the device condition of an audience).
    var deviceType = MsgVariables.deviceType(width: Double(UIScreen.main.bounds.width), height: Double(UIScreen.main.bounds.height))
    /// The story over the app now, if any (`Stories.swift`).
    var storyShowing: MsgStoryShowing?

    init(runtime: MsgRuntime, server: MsgServer, links: MsgLinkSource, stateRoot: URL = MsgServices.defaultStateDirectory()) {
        self.runtime = runtime
        let services = runtime.services
        let checked = MsgVersionCheck(server, gate: services.gate, guardian: services.guardian)
        checker = checked
        self.server = checked
        self.links = links
        self.stateRoot = stateRoot
        events = MsgEventQueue(server: self.server, queue: services.queue, gate: services.gate)
        loader = MsgManifestLoader(server: self.server, queue: services.queue, gate: services.gate, guardian: services.guardian,
                                   signing: services.signing)
    }

    // MARK: Starting

    /// Brings the module up: idempotent, cheap (no disk, no network until the gate is open).
    func start() {
        guard !started else { return wake() }
        started = true
        Self.live = self
        MsgBlocks.register(in: runtime.components) { [weak self] ref in self?.refresh(messageId: ref.id) }
        services.setStyles(Self.styles(theme))
        services.guardian.setReporter(events)
        runtime.performer = actions
        assetLoader = MsgAssetLoader(store: services.store, fetcher: assetFetcher, queue: services.queue, gate: services.gate)
        actions.presenter = self
        wasActive = runtime.ambient.appIsActive
        runtime.ambient.listen(self) { [weak self] in self?.ambientChanged() }
        services.gate.onDrawingChange { [weak self] mayDraw in
            // A turn later, with the runtime's own hiding: never inside the call (a layout pass, maybe) that closed the gate
            MsgMain.async { [weak self] in
                if mayDraw { self?.refreshAll() } else { self?.drawingStopped() }
            }
        }
        let guardian = services.guardian, schemes = MsgRuntime.appSchemes()
        loader.onManifest = { [weak self, customKeys] manifest in
            // The action check of every message, on the work queue, before anything of it may show
            let checked = MsgPresenter.checkActions(manifest, schemes: schemes, customKeys: customKeys.value, guardian: guardian)
            MsgMain.run { [weak self] in self?.apply(manifest, usable: checked) }
        }
        // (Woken first, when the launch's one check found a message published while the module was asleep)
        checker.onChange = { [weak self] in MsgMain.run { [weak self] in self?.wake(); self?.fetch() } }
        loader.onFetch = { [checker] kept in checker.fetched(kept) }
        wake()
        // (An app that starts the add-on with a screen already up hears of no coming to the front)
        watchPairing()
    }

    /// Asks the gate again, and once the module may work, reads what this key mode kept and asks for the manifest.
    func wake() {
        guard started else { return }
        services.gate.refresh()
        services.startIfActive()
        // Once the module may work: what this key mode kept is read, and the manifest asked for. Before that, once:
        // nothing is published for this app, but the phone may be a preview phone from an earlier launch, so what
        // its SDK key kept is looked at (off the main thread), and a paired phone wakes for its previews
        let open = services.gate.mayUseNetwork
        guard !booted, open || !probed else { return }
        probed = true
        booted = open
        // Looked at before, while nothing was published: what the key kept is read already
        if let mode = mode { return boot(mode) }
        let root = stateRoot, signing = services.signing
        server.mode { [weak self] mode in
            if let mode = mode {
                // The revoked keys and newest versions belong to the mode (Live or Test), whatever the SDK key: one
                // file each, beside the folders of the keys, that nothing here ever deletes. Read here, off the main
                // thread, before anything asks about a message. The phone's pairing for this SDK key is in it too
                let test = mode.hasPrefix("test")
                signing.use(file: root.appendingPathComponent(test ? "signing-test.json" : "signing-live.json"), test: test, key: mode)
            }
            MsgMain.run { [weak self] in
                guard let self = self else { return }
                guard let mode = mode else {
                    // The SDK key isn't known yet (the Clikgate SDK isn't set up, or may not call out now): nothing
                    // was read and nothing starts, and the key is asked for again the next time the module is woken
                    self.booted = false
                    self.probed = false
                    return
                }
                self.mode = mode
                // Paired in an earlier launch: a preview phone still, which looks for its previews as often
                if signing.isPaired {
                    self.services.gate.setPaired(true)
                    self.pairedNow = true
                    self.checker.pair(signing.pairedId)
                }
                // (Only looked, while nothing is published: awake now if the phone is paired, asleep as before if not)
                if open { self.boot(mode) } else { self.wake() }
                // Still asleep: the launch's one check, in front
                if !self.booted, self.runtime.ambient.appIsActive { self.checker.foreground(cold: true) }
            }
        }
    }

    /// The module may work: what the key mode `mode` kept is read, and the manifest asked for.
    private func boot(_ mode: String) {
        let state = stateRoot.appendingPathComponent(mode, isDirectory: true)
        ledger = MsgLedger(file: state.appendingPathComponent("ledger.json"))
        let ledger = self.ledger, events = self.events, loader = self.loader
        services.queue.async {
            ledger.load()
            events.use(file: state.appendingPathComponent("events.json"))
            loader.restore(from: state.appendingPathComponent("manifest.json"))
            events.flush()
        }
        pathWatch = MsgPathWatch { [weak self] network, reconnected in
            self?.network = network
            self?.checker.setLowData(network.isLowData)
            if reconnected { self?.checker.reconnected(); self?.events.flush() }
        }
        fetch()
        if runtime.ambient.appIsActive { checker.foreground(cold: true) }
        watchArrivals()
    }

    /// The facts the manifest call sends.
    var facts: MsgAppFacts {
        MsgAppFacts(appVersion: appVersion, language: appLanguage, languages: appLanguages, phoneLanguage: MsgLanguages.phoneLanguage())
    }

    var appLanguages: [String] {
        var list = languagesOverride?.compactMap(MsgLanguages.normalize) ?? MsgLanguages.appLanguages()
        if !list.has(appLanguage) { list.append(appLanguage) }
        return list
    }

    var appLanguage: String { languageOverride.flatMap(MsgLanguages.normalize) ?? MsgLanguages.appLanguage() }

    func fetch() {
        guard booted else { return }
        loader.fetch(facts)
    }


    // MARK: The app's moments

    private func ambientChanged() {
        let active = runtime.ambient.appIsActive
        guard active != wasActive else { return }
        wasActive = active
        if active {
            // Back in front: a new session after 30 minutes away
            if let away = backgroundAt, Date().timeIntervalSince(away) > 30 * 60 {
                ledger.newSession()
                appOpenDone = false
                closedInline.removeAll()
            }
            backgroundAt = nil
            let was = booted
            wake()
            // (No wait runs while the app is away: what ended meanwhile leaves now)
            endsReached()
            // Still asleep with the key's mode known: the launch's one check, unless it was made (a process started
            // in the background makes it here, the first time it is in front)
            if was { checker.foreground(cold: false) } else if !booted, mode != nil { checker.foreground(cold: true) }
            watchArrivals()
            watchPairing()
            if !appOpenDone, manifest != nil { scheduleAppOpen() }
        } else {
            backgroundAt = Date()
            // A link's message belongs to the visit it opened: not shown after coming back
            arrival = nil
            frontAt = nil
            checker.background()
            let ledger = self.ledger, events = self.events
            services.queue.async {
                ledger.save()
                events.save()
                events.flush()
            }
        }
    }

    /// The app showed a screen (by the name the app gives it).
    func setScreen(_ name: String) {
        let name = name.cut(100)
        start()
        screen = name
        if !screensSeen.has(name) {
            screensSeen.append(name)
            scheduleReport()
        }
        screenCount += 1
        // A place that counts only on its own screen is seen from now on, or no longer
        for slot in slots where slot.screenOnly != nil {
            slot.tracker?.isOffScreen = slot.screenOnly != name
            slot.tracker?.check()
        }
        guard let manifest = manifest else { return }
        trigger(MsgTrigger.screenView, screen: name)
        var waits: [Int] = []
        var goalWaiting = false
        for entry in manifest.entries {
            guard let trigger = entry.trigger else { continue }
            if trigger.kind == MsgTrigger.goalReached { goalWaiting = true }
            guard trigger.kind == MsgTrigger.secondsOnScreen, trigger.screen == name, let seconds = trigger.seconds, !waits.contains(seconds) else { continue }
            waits.append(seconds)
            let count = screenCount
            MsgMain.after(Double(seconds)) { [weak self] in
                guard let self = self, self.screenCount == count else { return }
                self.trigger(MsgTrigger.secondsOnScreen, screen: name, seconds: seconds)
            }
        }
        if arrival != nil { trigger(MsgTrigger.linkOpen) }
        // A goal moment reaches the phone with the manifest; with a goal trigger waiting, a new screen asks for
        // it (at most once a minute)
        if goalWaiting {
            if let last = loader.lastCheck, Date().timeIntervalSince(last) <= 60 { return }
            fetch()
        }
    }

    // MARK: Manifests

    /// The action check of every message (a message with an action that fails is never shown). Work queue.
    nonisolated static func checkActions(_ manifest: MsgManifest, schemes: [String], customKeys: [String], guardian: MsgGuard) -> [String] {
        let policy = manifest.policy(schemes: schemes, customKeys: customKeys)
        var passed: [String] = []
        for entry in manifest.entries {
            let ok: Bool? = guardian.run(.actionCheck, entry.ref) {
                for spec in entry.layout.actions { _ = try MsgActionSafety.check(spec, policy: policy, values: nil) }
                return true
            }
            if ok == true { passed.append(entry.id) }
        }
        return passed
    }

    func apply(_ manifest: MsgManifest, usable: [String]) {
        self.manifest = manifest
        self.usable = usable
        // A pop-up on screen whose message this manifest no longer has (withdrawn, signed by a key that was revoked,
        // or with a signature that doesn't hold) closes with it, as a place lets its message go. One whose message
        // is listed in another version stays as it is: nothing changes under the person who is reading it, and the
        // new version shows the next time. Unless this manifest revoked a key: what is up may be what that key signed
        if let shown = overlay {
            let listed = manifest.entry(shown.entry.id)
            if listed == nil || manifest.revokes && listed?.stamp != shown.entry.stamp { shown.host.dismiss(.hostGone) }
        }
        storyCheck()
        if let reset = manifest.limitsResetAt { ledger.reset(at: reset) }
        runtime.actionPolicy = manifest.policy(schemes: MsgRuntime.appSchemes(), customKeys: customKeys.value)
        unfilled.removeAll()
        MsgDebugLog.note(nil, "manifest: \(manifest.active ? "active" : "inactive (\(manifest.reason ?? "-"))"), \(manifest.entries.count) messages")
        syncAssets()
        forced.removeAll()
        // A preview for a place shows there while it is listed; a pop-up only when the dashboard asks for it now
        for entry in manifest.entries where entry.isPreview || entry.id == manifest.showNow {
            if entry.format.isInline, let key = entry.placeKey {
                forced[key] = entry.id
            } else if entry.id == manifest.showNow {
                present(entry, ignoreRules: !manifest.showNowHonoursRules)
            }
        }
        for entry in manifest.entries where entry.trigger?.kind == MsgTrigger.goalReached && !entry.format.isInline {
            // (Looked at here, and used up once its pop-up is being made ready: a moment that came while another
            // pop-up was up, on a quiet screen or while the host allowed none comes again with the next manifest)
            guard !overlayBusy, let at = entry.goalReachedAt, Date().timeIntervalSince(at) < 86_400,
                  ledger.takeGoalMoment(entry.id, at: at, keep: false) else { continue }
            trigger(MsgTrigger.goalReached, only: entry.id)
            if overlayBusy { _ = ledger.takeGoalMoment(entry.id, at: at) }
        }
        if !appOpenDone { scheduleAppOpen() }
        if !reported { scheduleReport() }
    }

    private func scheduleAppOpen() {
        appOpenDone = true
        // A moment later: the first screen has been reported by then, so a quiet first screen is respected
        MsgMain.after(1) { [weak self] in
            guard let self = self else { return }
            // (A host that has none of its screens up yet: the moment comes again when it has)
            if self.popUpsAllowed { self.trigger(MsgTrigger.appOpen) } else { self.appOpenDone = false }
        }
    }

    /// Brings the image store in line with the manifest and works out which messages are ready.
    private func syncAssets() { checkImages(download: true) }

    private func assetArrived() {
        guard !refreshScheduled else { return }
        refreshScheduled = true
        MsgMain.after(0.3) { [weak self] in
            self?.refreshScheduled = false
            self?.checkImages(download: false)
        }
    }

    /// One message's images for this phone and language, and (once checked) which of them are stored.
    private final class Images: @unchecked Sendable {
        let id: String
        var assetIds: [String] = []
        var refs: [MsgAssetRef] = []
        var ready: [String] = []
        init(id: String) { self.id = id }
    }

    /// Works out which images each message needs (and downloads what's missing when `download`), then which are
    /// stored and checked, off the main thread, and shows what became ready.
    private func checkImages(download: Bool) {
        guard let manifest = manifest else { return }
        let scale = Double(UIScreen.main.scale)
        var needs = ContiguousArray<MsgAssetNeed>()
        let now = Date()
        var all = ContiguousArray<Images>()
        for entry in manifest.entries where usable.has(entry.id) {
            let images = Images(id: entry.id)
            for (asset, ref) in assetRefs(entry, layout: entry.layout, language: choice(entry)?.key, scale: scale) {
                images.assetIds.append(asset)
                images.refs.append(ref)
            }
            all.append(images)
            guard download else { continue }
            let seen = firstSeen[entry.id] as? Date ?? now
            firstSeen[entry.id] = seen
            for ref in images.refs {
                needs.append(MsgAssetNeed(ref: ref, messageId: entry.id, isLive: !entry.startsLater, startsAt: entry.schedule.startsAt,
                                          priority: entry.priority, firstSeen: seen))
            }
        }
        if download {
            assetLoader?.sync(needs, network: network) { [weak self] _ in
                MsgMain.run { [weak self] in self?.assetArrived() }
            }
        }
        let store = services.store, checked = all
        services.queue.async { [weak self] in
            for images in checked {
                for (index, ref) in images.refs.enumerated() where store.isReady([ref]) { images.ready.append(images.assetIds[index]) }
            }
            MsgMain.run { [weak self] in
                guard let self = self else { return }
                self.readyAssets.removeAll()
                for images in checked { self.readyAssets[images.id] = images.ready }
                self.refreshAll()
            }
        }
    }

    /// The image file of each asset id of `layout`, for this screen and language (per-language images first).
    func assetRefs(_ entry: MsgEntry, layout: MsgLayout, language: String?, scale: Double) -> [String: MsgAssetRef] {
        var out: [String: MsgAssetRef] = [:]
        for id in layout.assetIds {
            if let ref = entry.asset(entry.imageOverride(language, id) ?? id, scale: scale) { out[id] = ref }
        }
        return out
    }

    func isReady(_ entry: MsgEntry, _ layout: MsgLayout) -> Bool {
        let ready = readyAssets[entry.id] ?? []
        for id in layout.assetIds where !ready.has(id) { return false }
        return true
    }

    // MARK: Who sees what

    func choice(_ entry: MsgEntry) -> MsgLanguages.Choice? {
        MsgLanguages.choose(app: appLanguage, available: entry.languages, messageDefault: entry.defaultLanguage,
                            orgDefault: manifest?.settings.defaultLanguage, hideIfUntranslated: entry.hideIfUntranslated,
                            pidginFallsBackToEnglish: entry.pidginFallsBackToEnglish)
    }

    /// The layout to show for `entry` now (a carousel keeps only its slides that may show), or nil with the
    /// reason for the debug log. `ignoreRules`: Preview and "Show now" (schedule, audience and limits don't apply).
    /// `showing`: the message is on screen in the place that asks. Its limits ("at most N times", "stop after a
    /// tap") were looked at when that showing started, and don't take it away while it is being read.
    func eligible(_ entry: MsgEntry, overlay: Bool, ignoreRules: Bool = false, showing: Bool = false) -> MsgLayout? {
        guard let manifest = manifest, manifest.active else { return nil }
        func no(_ why: String) -> MsgLayout? {
            MsgDebugLog.note(entry.id, "not shown: \(why)")
            return nil
        }
        // A preview is for a paired phone: on one that was unpaired, what it still holds of them shows no more
        if entry.isPreview, !pairedNow { return nil }
        guard usable.has(entry.id) else { return no("an action isn't allowed") }
        guard choice(entry) != nil else { return no("language not translated") }
        guard !unfilled.has(entry.id) else { return no("set aside: a placeholder has no value and no fallback, or a wrapper couldn't show it") }
        let now = Date()
        // Outside the time it was signed for a message is never shown, by the phone's own clock: not before its
        // start, and not at or after its end. A preview never outlives its end. (Only the published Test message
        // a paired test phone was asked to show isn't held to its time: the signing check handed it on without.)
        var outside = false
        if let start = entry.notBefore, now < start { outside = true }
        if let end = entry.notAfter, now >= end { outside = true }
        if outside { return no("outside the time it was signed for") }
        if !ignoreRules {
            guard checker.allows(entry.schedule) else { return no("schedule not started or over") }
            guard MsgRules.conditionsAllow(entry.conditions, appVersion: appVersion, appLanguage: appLanguage,
                                           phoneLanguage: MsgLanguages.phoneLanguage(), device: deviceType) else { return no("not in audience") }
            if !entry.followOnOnly, !showing, let why = ledger.block(entry, settings: manifest.settings, now: now, overlay: overlay) { return no(why) }
        }
        let ready = readyAssets[entry.id] ?? []
        guard let layout = MsgRules.slides(of: entry.layout, now: now, goalsDone: manifest.goalsDone, ready: ready) else {
            return no("no slide can show")
        }
        guard isReady(entry, layout) else { return no("image still downloading") }
        return layout
    }

    // MARK: Places

    func register(_ slot: MsgSlot, screen: String? = nil) {
        start()
        _ = live(except: slot)
        slotRefs.append(WeakSlot(slot))
        // (The places an app has, for the dashboard: 200 are reported, and no more are kept)
        if placeKeys.count < 200, !placeKeys.has(slot.key), !slot.key.hasPrefix("cg_g_") {
            placeKeys.append(slot.key)
            placeScreens.append(screen ?? self.screen ?? "")
            scheduleReport()
        }
        update(slot)
    }

    func unregister(_ slot: MsgSlot) {
        slot.tracker?.stop()
        slot.tracker = nil
        slot.counted = nil
        _ = live(except: slot)
    }

    func refreshAll() {
        for slot in slots { update(slot) }
    }

    /// A message's content changed on its own (a countdown that hides at its end ended): draw it again, in its
    /// place or in the pop-up it shows in (the same showing).
    func refresh(messageId: String) {
        for slot in slots where slot.entryId == messageId { update(slot, force: true) }
        if let shown = overlay, shown.entry.id == messageId, let view = shown.host.controller?.view {
            shown.host.containerLaidOut(width: view.bounds.width, again: true)
        }
    }

    /// The place got a width (first layout, rotation): a message laid out at another width is laid out again.
    func widthChanged(_ slot: MsgSlot) {
        guard let id = slot.entryId, let entry = manifest?.entry(id) else { return update(slot) }
        let needsLayout = !entry.layout.mode.usesDesignFrame || entry.format == .inlineCarousel || entry.layout.slides.contains { !$0.mode.usesDesignFrame }
        if needsLayout, abs(slot.layoutWidth - slot.width) > 0.5 { update(slot, force: true) }
    }

    /// Works out what `slot` shows and shows it.
    func update(_ slot: MsgSlot, force: Bool = false) {
        guard services.gate.mayDraw, let manifest = manifest, manifest.active else { return clear(slot) }
        let width = slot.layoutWidth
        guard width > 1 else { return }
        // A place with stories to show shows their circles, and nothing else
        if let row = storyRow(slot.key) {
            if slot.entryId != nil || slot.pending != nil {
                slot.generation += 1
                slot.tracker?.stop()
                slot.tracker = nil
                slot.counted = nil
                slot.entryId = nil
                slot.pending = nil
                slot.deliver?(nil)
            }
            return showCircles(row, in: slot, force: force)
        }
        var found: MsgEntry?, layout: MsgLayout?
        var members = ""
        if let id = forced[slot.key], let entry = manifest.entry(id), let forcedLayout = eligible(entry, overlay: false, ignoreRules: true) {
            found = entry
            layout = forcedLayout
        } else {
            var candidates = MsgEntries()
            for entry in manifest.entries where entry.format.isInline && entry.placeKey == slot.key && !entry.followOnOnly && !entry.isPreview
                && !closedInline.has(entry.id)
                && eligible(entry, overlay: false, showing: slot.entryId == entry.id || MsgWords.has(entry.id, in: slot.members)) != nil {
                candidates.append(entry)
            }
            if candidates.count > 1, manifest.settings.rotatingPlaces.has(slot.key), let rotation = rotation(slot.key, candidates) {
                found = rotation.entry
                layout = rotation.entry.layout
                members = rotation.memberIds
            } else if let entry = MsgRules.pick(candidates, shown: ledger.viewCount) {
                // Asked again for the one picked (its slides as they are now), rather than kept for every candidate
                found = entry
                layout = eligible(entry, overlay: false, showing: slot.entryId == entry.id)
            }
        }
        guard let entry = found, let layout = layout else { return clear(slot) }
        let language = choice(entry)?.key
        // What the place shows already stays as it is. A message that changed (another version or variant of it, a
        // preview in the place of the published one) is drawn again where it is: the same showing, which counts
        // nothing more
        if !force, slot.entryId == entry.id, slot.stamp == entry.stamp, slot.choice?.key == language, slot.members == members,
           abs(slot.width - width) < 0.5 { return }
        slot.stamp = entry.stamp
        slot.members = members
        slot.generation += 1
        let generation = slot.generation
        // The slides of a carousel whose slides peek are narrower than the place
        let layoutWidth = runtime.layoutWidth(for: layout, placeWidth: width)
        prepare(entry, layout: layout, width: layoutWidth, anchor: slot.place) { [weak self, weak slot] prepared, choice in
            guard let self = self, let slot = slot, slot.generation == generation else { return }
            guard let prepared = prepared else { return self.clear(slot) }
            slot.choice = choice
            slot.width = width
            self.show(prepared, entry: entry, in: slot)
        }
    }

    private func show(_ prepared: MsgPrepared, entry: MsgEntry, in slot: MsgSlot) {
        slot.circles = nil
        slot.pendingRow = nil
        if let deliver = slot.deliver, slot.place == nil {
            slot.pending = prepared
            slot.entryId = entry.id
            return deliver(prepared)
        }
        guard let place = slot.place else { return }
        place.owner = self
        let first = slot.entryId == nil
        slot.tracker?.stop()
        slot.tracker = nil
        var carousel: MsgCarouselView?
        let shown = runtime.show(prepared, in: place, animated: first) { [weak self] made in
            carousel = made
            self?.decorate(made, prepared: prepared)
        }
        guard shown, let content = place.content else { return }
        slot.entryId = entry.id
        slot.pending = nil
        ledger.markShown(entry.counted)
        if entry.isPreview { askPreview(entry, content, prepared, language: slot.choice?.key) }
        // The same message drawn again where it was (a new width, another language) is still the same showing.
        // So is the one a place of this name left, with these messages, less than five seconds ago, when its
        // host takes places out and puts them back as it pleases
        // (a message, and a rotating place's carousel, belongs to one place's name)
        var showing = slot.counted?.id == entry.id ? slot.counted : nil
        if showing == nil {
            let now = Date().timeIntervalSinceReferenceDate
            for other in leftSlots where other.leftAt + 5 >= now && other.left?.id == entry.id && other.members == slot.members {
                // (Taken up once: the next place of that name starts a showing of its own)
                showing = other.left
                other.leftAt = 0
            }
        }
        let counted = showing ?? MsgShowing(id: entry.id)
        slot.counted = counted
        let tracker = track(content, entry: entry, choice: slot.choice, overlay: false, showing: counted)
        // (Only when both are known: while the app has named no screen, the place counts as any other)
        tracker.isOffScreen = slot.screenOnly != nil && screen != nil && slot.screenOnly != screen
        let rotation = entry.id.hasPrefix(MsgRotation.idPrefix) ? rotation(at: slot.key) : nil
        if let carousel = carousel {
            let previous = carousel.onPageChange
            carousel.onPageChange = { [weak tracker] page in
                previous?(page)
                tracker?.pageChanged(page)
            }
            var keys: [String] = []
            if let rotation = rotation {
                // A view for each message whose slide is seen (the carousel itself isn't a message), once each
                // however the carousel is put together again
                tracker.onView = nil
                for member in rotation.members { keys.append(member.id) }
            } else {
                for slide in prepared.layout.slides { keys.append(slide.id) }
            }
            tracker.slideKeys = keys
            tracker.onSlideView = { [weak self, weak tracker] index in
                self?.slideSeen(index, entry: entry, rotation: rotation, keys: keys, share: tracker?.visibleShare ?? 0)
            }
        }
        slot.tracker = tracker
        // (A showing that goes on was waited for when it started)
        if showing == nil {
            leaveAtEnd(entry)
            if let rotation = rotation { for member in rotation.members { leaveAtEnd(member) } }
        }
        finishedSwitch()
    }

    /// A message leaves the screen at its end: a showing that starts waits for the message's signed end and for
    /// its schedule's end (on the clock that reaches it first of the two its schedule is judged by), whichever comes
    /// first, and then every place is asked again (``endsReached()``).
    func leaveAtEnd(_ entry: MsgEntry) {
        var wait = entry.notAfter?.timeIntervalSinceNow ?? .infinity
        if let other = entry.schedule.endsAt.map(checker.until), other < wait { wait = other }
        if wait < .infinity { MsgMain.after(max(0, wait) + 0.05) { [weak self] in self?.endsReached() } }
    }

    /// An end may have passed (a wait is over, or the app is back in front, where no wait runs): every place is
    /// asked again, and a pop-up that is past its signed end is closed.
    func endsReached() {
        refreshAll()
        // A schedule's end still a little ahead (a later answer moved Clikgate's time back): waited for again
        var shown = overlay.map { [$0.entry.id] } ?? []
        for slot in slots { if let id = slot.entryId { shown.append(id) } }
        for id in shown {
            if let left = checker.endAgain(manifest?.entry(id)?.schedule.endsAt) { MsgMain.after(left + 0.05) { [weak self] in self?.endsReached() } }
        }
        if let shown = overlay, (shown.entry.notAfter?.timeIntervalSinceNow ?? 1) <= 0 || shown.entry.isPreview && !pairedNow {
            shown.host.dismiss(.hostGone)
        }
        storyCheck()
    }

    /// True when the message `id` is past its signed end: a tap on it does nothing, and it is taken down.
    func isOver(_ id: String) -> Bool {
        guard (manifest?.entry(id)?.notAfter?.timeIntervalSinceNow ?? 1) <= 0 else { return false }
        endsReached()
        return true
    }

    /// A carousel's slide was seen for a second: in a rotating place, a view of the slide's message; else a slide
    /// view of the message.
    private func slideSeen(_ index: Int, entry: MsgEntry, rotation: MsgRotation?, keys: [String], share: CGFloat) {
        guard index >= 0, index < keys.count else { return }
        if let rotation = rotation {
            counted(rotation.members[index], choice: rotation.choices[index], percent: Int((share * 100).rounded()))
        } else {
            events.add("inapp_slide_view", message: entry.ref, fields: ["slide_id": keys[index]])
        }
    }

    /// A SwiftUI place made its view: show what was prepared for it.
    func mount(_ slot: MsgSlot, place: MsgPlaceView) {
        slot.place = place
        if let row = slot.pendingRow {
            slot.pendingRow = nil
            runtime.track(place)
            return place.show(row.view, height: row.height, animated: false)
        }
        guard let prepared = slot.pending, let id = slot.entryId, let entry = manifest?.entry(id) else { return update(slot) }
        slot.entryId = nil
        show(prepared, entry: entry, in: slot)
    }

    func clear(_ slot: MsgSlot) {
        slot.generation += 1
        slot.tracker?.stop()
        slot.tracker = nil
        slot.counted = nil
        if slot.circles != nil {
            slot.circles = nil
            slot.pendingRow = nil
            slot.place?.clear(animated: true)
            slot.deliverRow?(nil, 0)
        }
        guard slot.entryId != nil || slot.pending != nil else { return }
        slot.entryId = nil
        slot.pending = nil
        slot.place?.clear(animated: true)
        slot.deliver?(nil)
    }

    private func drawingStopped() {
        for slot in slots {
            slot.tracker?.stop()
            slot.tracker = nil
            slot.counted = nil
            slot.entryId = nil
            slot.pending = nil
            slot.circles = nil
            slot.pendingRow = nil
            slot.deliver?(nil)
            slot.deliverRow?(nil, 0)
        }
    }

    /// Dots or a counter under a carousel's slides, in the theme's colours.
    private func decorate(_ carousel: MsgCarouselView, prepared: MsgPrepared) {
        guard let settings = prepared.layout.carousel, settings.indicator != .none, carousel.pageCount > 1 else { return }
        let dark = prepared.env.isDark
        let indicator = MsgCarouselIndicator(style: settings.indicator, carousel: carousel, active: theme.color("primary", isDark: dark),
                                             inactive: theme.color("muted", isDark: dark).withAlpha(110))
        carousel.setFooter(indicator, height: MsgCarouselIndicator.height)
        carousel.onPageChange = { [weak indicator] page in indicator?.update(page: page) }
    }

    // MARK: Preparing

    /// The message's words, images and the phone's settings, worked out on the work queue, then prepared by the
    /// runtime. `done` gets nil when it can't be shown now (the reason was reported or noted).
    @inline(never)
    func prepare(_ entry: MsgEntry, layout: MsgLayout, width: CGFloat, anchor: UIView?, decodes: Bool = true,
                 done: @escaping @MainActor @Sendable (MsgPrepared?, MsgLanguages.Choice?) -> Void) {
        prepareMessage(entry, layout: layout, width: width, anchor: anchor, decodes: decodes, done: MsgPrepareDone(done))
    }

    /// The work of ``prepare(_:layout:width:anchor:done:)``, taking its completion as one object, so the optimiser
    /// doesn't copy this body into every caller with its closure.
    private func prepareMessage(_ entry: MsgEntry, layout: MsgLayout, width: CGFloat, anchor: UIView?, decodes: Bool, done: MsgPrepareDone) {
        guard let choice = choice(entry) else { return done.call(nil, nil) }
        let traits = anchor?.traitCollection ?? anchor?.window?.traitCollection ?? UIScreen.main.traitCollection
        var env = MsgLayoutEnvironment(width: Double(width))
        // The phone's whole setting; the organisation's cap is for the design frame only (each slide on its own)
        env.textScale = MsgRuntime.textScale(traits)
        env.textScaleCap = manifest?.settings.textScaleCap ?? 1.3
        env.isRTL = MsgLanguages.isRTL(choice.key)
        switch theme.appearance {
        case .light: env.isDark = false
        case .dark: env.isDark = true
        case .system: env.isDark = traits.userInterfaceStyle == .dark
        }
        env.fontFamily = theme.fontFamily
        env.goalsDone = manifest?.goalsDone ?? []
        let scale = Double(anchor?.window?.screen.scale ?? UIScreen.main.scale)
        let words = entry.words(choice.key)
        // A rotating place's carousel was filled when it was put together, each slide from its own message
        let filled = entry.id.hasPrefix(MsgRotation.idPrefix)
        let values = filled ? [:] : self.values(entry, layout: layout, language: choice.key)
        let assets = assetRefs(entry, layout: layout, language: choice.key, scale: scale)
        let language = appLanguage
        let guardian = services.guardian, policy = runtime.actionPolicy
        let locals = services.locals, local = entry.local, runtime = runtime
        let ref = self.ref(entry)
        if entry.story == nil { ref.placeKey = entry.placeKey }
        let message = ref, base = env, listed = MsgLoose(entry.raw.at("variables") as? [String: Any])
        services.queue.async { [weak self] in
            let made = MsgPrepareRequest(message: message, layout: layout, env: base, assets: assets, screenScale: scale)
            made.values = values
            made.decodes = decodes
            do {
                // With this person's values in them, the addresses are checked as they will be at a tap
                for spec in layout.actions { _ = try MsgActionSafety.check(spec, policy: policy, values: values) }
                // A tap that fails the same check costs only its own block its tap
                made.env.untappable = layout.untappable(policy: policy, values: values)
                if !made.env.untappable.isEmpty { MsgDebugLog.note(message.id, "taps left out (their action isn't allowed here): " + made.env.untappable.joined(separator: ", ")) }
                made.env.texts = try MsgLanguages.texts(for: layout, words: words, values: filled ? nil : values, language: filled ? nil : language,
                                                         listed: listed.value)
            } catch {
                let reason = error as? MsgSkipReason
                if let reason = reason { guardian.failed(reason, message: message, site: .parse) }
                return MsgMain.run { [weak self] in
                    done.call(nil, choice)
                    // A placeholder without a value: not this message for this person, and the next one gets its turn
                    if reason == nil, let self = self, !self.unfilled.has(message.id) {
                        MsgDebugLog.note(message.id, "not shown: a placeholder has no value and no fallback")
                        self.unfilled.append(message.id)
                        self.refreshAll()
                    }
                }
            }
            let request = made
            // Last before drawing: the app's own values go into the words (the app has 300 milliseconds), and from
            // there straight to the layout
            locals.fill(request.env.texts, local, guardian: guardian, message: message) { texts, fromApp in
                request.env.texts = texts
                request.localTextIds = fromApp
                MsgMain.run { runtime.prepare(request) { prepared in done.call(prepared, choice) } }
            }
        }
    }

    func ref(_ entry: MsgEntry) -> MsgRef { entry.ref }

    /// What fills `entry`'s placeholders in `language`: this person's values (a link's, for a message that link
    /// opened; each was kept only if it had its placeholder's shape), the progress the phone works out, and the
    /// message's own signed words for the rest (in `language`, else in the message's default language).
    ///
    /// The progress counts the goals of the message's progress blocks; a message without one, its own goals: those
    /// its slides leave at, and the one that brings it up.
    func values(_ entry: MsgEntry, layout: MsgLayout, language: String) -> [String: String] {
        var goals = layout.progressKeys
        if goals.isEmpty {
            goals = layout.goalKeys
            if let key = entry.trigger?.goalKey, !goals.has(key) { goals.append(key) }
        }
        return MsgActionSafety.values(manifest?.values, link: entry.trigger?.kind == MsgTrigger.linkOpen ? arrivalValues : nil,
                                      fallbacks: entry.raw.at("placeholder_fallbacks"), language: language, other: entry.defaultLanguage,
                                      goals: goals, done: manifest?.goalsDone ?? [])
    }

    /// The handler the app registered for a custom action key.
    func customAction(_ key: String) -> (@MainActor ([String: Any]) -> Void)? {
        for (index, known) in customKeys.value.enumerated() where known == key { return customHandlers[index] }
        return nil
    }

    /// Registers (or replaces) the handler of a custom action key.
    func setCustomAction(_ key: String, _ handler: @escaping @MainActor ([String: Any]) -> Void) {
        var keys = customKeys.value
        for (index, known) in keys.enumerated() where known == key { return customHandlers[index] = handler }
        keys.append(key)
        customHandlers.append(handler)
        customKeys.value = keys
        // A message was set aside when the manifest was read because a button's action wasn't there (a wrapper's
        // own code often comes up later than the first manifest): the kept manifest is read again, and every
        // message is checked with the actions there are now
        if let manifest = manifest, usable.count < manifest.entries.count {
            services.queue.async { [loader] in loader.reread() }
        }
    }

    /// The app's handler of the custom action `key` failed after its button was tapped (a wrapper runs handlers
    /// in its own time and hears of it later): reported as a failed action of the message whose button ran that
    /// action last, once, like any failure.
    func actionFailed(_ key: String) {
        guard let last = lastCustom, last.key == key else { return }
        lastCustom = nil
        services.guardian.failed(.actionFailed, message: last.message, site: .actionRun)
    }

    /// A wrapper's own code around the place of `slot` failed: the message is reported once as not shown, for
    /// `reason` (one of the shared reasons; a failed draw for anything else), like any failure, and set aside
    /// until the next manifest. The place shows what else it may.
    func failed(_ slot: MsgSlot, reason: String) {
        guard let id = slot.entryId, let entry = manifest?.entry(id) else { return }
        let why = MsgWords.index(of: reason, in: MsgSkipReason.codes).flatMap(MsgSkipReason.init) ?? .renderFailed
        services.guardian.failed(why, message: entry.ref, site: .surfaceBuild)
        unfilled.append(id)
        refreshAll()
    }

    /// The host of the place of `slot` takes it out of its screen and puts it back as it pleases (a wrapper's
    /// view tree made again, a tab switched, a list pulled to refresh). The place has just left: the showing it
    /// leaves waits five seconds for a place of the same name with the same messages, which goes on with it
    /// (``show(_:entry:in:)``), so a view is counted once and the limits are used once.
    func keepShowing(of slot: MsgSlot) {
        let now = Date().timeIntervalSinceReferenceDate
        // Places leave one after the other: when the last one left more than five seconds ago, none still waits.
        // And at most sixteen wait: a host that takes out more than that at once starts the list again
        if leftSlots.count > 15 || lastLeft + 5 < now { leftSlots = ContiguousArray() }
        guard let showing = slot.counted else { return }
        lastLeft = now
        slot.left = showing
        slot.leftAt = now
        leftSlots.append(slot)
    }

    // MARK: Overlays

    /// Something happened that may show a bottom sheet, dialog or full-screen message: a moment of the kind of a
    /// trigger (``MsgTrigger``), on `screen` for a screen or seconds on it.
    func trigger(_ kind: Int, screen name: String? = nil, seconds: Int = 0, only: String? = nil) {
        guard let manifest = manifest, manifest.active, services.gate.mayDraw else { return }
        guard overlay == nil, !overlayBusy, runtime.storyHost?.isBusy != true else { return MsgDebugLog.note(nil, "a pop-up message is already showing") }
        if MsgRules.isQuiet(screen, settings: manifest.settings) {
            return MsgDebugLog.note(nil, "quiet screen: no pop-up message now")
        }
        var candidates = MsgEntries()
        // (A story opens by itself only with a trigger of its own; else from its circle)
        for entry in manifest.entries where !entry.format.isInline && !entry.followOnOnly && !entry.isPreview && (only == nil || entry.id == only)
            && (entry.story == nil || entry.trigger != nil) {
            guard matches(entry, kind, name, seconds), eligible(entry, overlay: true) != nil else { continue }
            candidates.append(entry)
        }
        guard let entry = MsgRules.pick(candidates, shown: ledger.viewCount) else { return MsgDebugLog.note(nil, "no pop-up message for this moment") }
        present(entry, ignoreRules: false)
    }

    private func matches(_ entry: MsgEntry, _ kind: Int, _ name: String?, _ seconds: Int) -> Bool {
        guard let trigger = entry.trigger else {
            // Without a trigger: when the app opens (no screen given), or when its screen shows
            return (kind == MsgTrigger.appOpen || kind == MsgTrigger.screenView) && entry.screen == name
        }
        guard trigger.kind == kind else { return false }
        switch kind {
        case MsgTrigger.screenView:
            return trigger.screen == name
        case MsgTrigger.secondsOnScreen:
            return trigger.screen == name && trigger.seconds == seconds
        case MsgTrigger.linkOpen:
            guard let arrival = arrival, MsgSystemClock().nowNanos() < arrivalUntil else { return false }
            return arrival.has(entry.id)
        default:
            return true
        }
    }

    /// Presents an overlay message. `ignoreRules`: Preview, "Show now" and follow-ons.
    func present(_ entry: MsgEntry, ignoreRules: Bool, followingOn: Bool = false) {
        guard overlay == nil, !overlayBusy, popUpsAllowed, let style = MsgOverlayStyle(entry.format) else { return }
        guard let layout = eligible(entry, overlay: true, ignoreRules: ignoreRules || followingOn) else { return }
        if entry.story != nil { return openStories([entry], at: 0, fromCircle: false, counts: !ignoreRules && !followingOn) }
        let anchor = overlayAnchor()
        guard let host = runtime.overlayHost(near: anchor), host.canPresent else {
            return MsgDebugLog.note(entry.id, "not shown: no screen in front, or the keyboard is up")
        }
        overlayBusy = true
        prepare(entry, layout: layout, width: host.contentWidth(for: style), anchor: host.window?.rootViewController?.view ?? overlayAnchor()) { [weak self] prepared, choice in
            guard let self = self else { return }
            self.overlayBusy = false
            // (Getting it ready took a moment: a manifest that came meanwhile may have withdrawn the message)
            // (and the host may allow no pop-ups by now)
            guard let prepared = prepared, self.overlay == nil, self.popUpsAllowed, let listed = self.manifest?.entry(entry.id) else {
                return MsgDebugLog.note(entry.id, "not shown: couldn't be prepared")
            }
            // (or have brought another version of it: that is the one to put up, not the one that was made ready)
            if listed.stamp != entry.stamp { return self.present(listed, ignoreRules: ignoreRules, followingOn: followingOn) }
            // The person may be on a login or payment screen by now
            if !ignoreRules, !followingOn, let settings = self.manifest?.settings, MsgRules.isQuiet(self.screen, settings: settings) {
                return MsgDebugLog.note(entry.id, "not shown: a quiet screen now")
            }
            let relayout: (CGFloat, @escaping @MainActor @Sendable (MsgPrepared?) -> Void) -> Void = { [weak self] width, done in
                guard let self = self else { return done(nil) }
                self.prepare(entry, layout: layout, width: width, anchor: host.window) { again, _ in done(again) }
            }
            let shown = self.runtime.present(prepared, near: anchor, backdrop: self.backdrop(prepared), relayout: relayout) { [weak self] cause in
                self?.overlayDismissed(entry, cause: cause)
            }
            guard shown else { return MsgDebugLog.note(entry.id, "not shown: the screen couldn't take a pop-up message now") }
            if !ignoreRules && !followingOn { self.ledger.recordOverlay() }
            if let close = MsgLanguages.word(1) { host.closeButton?.accessibilityLabel = close }
            // A link's message shows once: its moment is used up now that it is on screen
            if entry.trigger?.kind == MsgTrigger.linkOpen { self.arrival = nil }
            self.ledger.markShown(entry.counted)
            var tracker: MsgViewTracker?
            if host.controller?.surface != nil, let card = host.controller?.card {
                if entry.isPreview { self.askPreview(entry, card, prepared, language: choice?.key) }
                // On the card, which stays while the message in it is drawn again (a rotation, another language):
                // one pop-up, one showing, one view
                tracker = self.track(card, entry: entry, choice: choice, overlay: true, counts: !followingOn, showing: MsgShowing(id: entry.id))
            }
            self.overlay = (entry, host, tracker, choice)
            self.leaveAtEnd(entry)
            self.finishedSwitch()
        }
    }

    /// The colour around the frame inside a pop-up (a sheet wider than its design, the screen around a full-screen
    /// message): the root's own colour, else the theme's surface.
    func backdrop(_ prepared: MsgPrepared) -> UIColor? {
        let color = prepared.surfaces.first?.fill(else: theme.color("surface", isDark: prepared.env.isDark))
        return color.map { UIColor(cgColor: $0.cgColor) }
    }

    private func overlayDismissed(_ entry: MsgEntry, cause: MsgDismissCause) {
        overlay?.tracker?.stop()
        let choice = overlay?.choice
        overlay = nil
        var fields: [String: Any] = ["reason": cause.name]
        if let choice = choice { fields["language"] = choice.key }
        events.add("inapp_dismiss", message: entry.ref, fields: fields)
        if let next = followOn {
            followOn = nil
            present(next, ignoreRules: true, followingOn: true)
        }
    }

    /// Closes the overlay showing `message` (a button's action, or the app switched messages off).
    func closeOverlay(_ message: MsgRef, cause: MsgDismissCause) {
        guard let overlay = overlay, overlay.entry.id == message.id else { return }
        overlay.host.dismiss(cause)
    }

    /// "Show another in-app message": the follow-on opens once the current overlay has closed.
    func showFollowOn(_ id: String, from message: MsgRef) {
        guard let entry = manifest?.entry(id) else { return MsgDebugLog.note(id, "follow-on isn't in the manifest") }
        guard !entry.format.isInline else { return MsgDebugLog.note(id, "a follow-on shows as a pop-up message only") }
        // From a story: it opens once the story has closed
        if let showing = storyShowing, showing.isOpen(message.id) {
            showing.followOn = entry
            return
        }
        if let overlay = overlay, overlay.entry.id == message.id {
            followOn = entry
            overlay.host.dismiss(.action)
        } else {
            present(entry, ignoreRules: true, followingOn: true)
        }
    }

    /// A "close" button in an inline message: it leaves its place for the rest of the session.
    func closeInline(_ message: MsgRef) {
        if !closedInline.has(message.id) { closedInline.append(message.id) }
        events.add("inapp_dismiss", message: message, fields: ["reason": MsgDismissCause.action.name])
        for slot in slots where slot.entryId == message.id { update(slot) }
    }

    var isOverlayShowing: Bool { overlay != nil }

    /// A view in the scene to show pop-up messages in: a place's window, else the key window.
    func overlayAnchor() -> UIView? {
        // A view inside a window (a window's own `window` is nil, so the window itself can't serve)
        for slot in slots {
            if let place = slot.place, place.window != nil { return place }
        }
        return Self.window(key: true)?.rootViewController?.view
    }

    /// The app's scenes, as the system holds them (a Swift set of them brings code of its own). Nil in a process
    /// that has no app (a unit test's, or an app's own tests that run without it): the application object isn't
    /// there, and asking it for its scenes in this form would stop the process.
    @inline(never)
    static func scenes() -> NSSet? {
        let app = UIApplication.shared
        return unsafeBitCast(app, to: Int.self) != 0 ? app.connectedScenes as NSSet : nil
    }

    /// The app's key window (`key`), or its first window. With `front`: of the scenes in front, a window of the
    /// app's own that shows a screen, the key one before any other.
    @inline(never)
    static func window(key: Bool, front: Bool = false) -> UIWindow? {
        guard let scenes = scenes() else { return nil }
        var first: UIWindow?
        for scene in scenes {
            guard let scene = scene as? UIWindowScene, !front || scene.activationState == .foregroundActive else { continue }
            for window in scene.windows where !front || !(window is MsgOverlayWindow) && !window.isHidden && window.rootViewController != nil {
                if !key || window.isKeyWindow { return window }
                if first == nil { first = window }
            }
        }
        return front ? first : nil
    }

    // MARK: Counting

    func track(_ view: UIView, entry: MsgEntry, choice: MsgLanguages.Choice?, overlay: Bool, counts: Bool = true,
                       showing: MsgShowing) -> MsgViewTracker {
        let tracker = MsgViewTracker(view: view, ambient: runtime.ambient, showing: showing)
        tracker.onView = { [weak self] percent in
            guard let self = self else { return }
            self.counted(entry, choice: choice, percent: percent, records: counts && !entry.isPreview)
        }
        return tracker
    }

    /// A view of `entry` was counted: kept for the limits and sent.
    func counted(_ entry: MsgEntry, choice: MsgLanguages.Choice?, percent: Int, records: Bool = true) {
        if records { ledger.recordView(entry.counted, at: Date()) }
        var fields: [String: Any] = ["visible_ms": 1_000, "visible_percent": percent]
        if let choice = choice {
            fields["language"] = choice.key
            fields["used_fallback"] = choice.usedFallback
        }
        events.add("inapp_view", message: entry.ref, fields: fields)
        saveLedger()
    }

    /// The styles of `theme`, as the runtime takes them.
    @inline(never)
    private static func styles(_ theme: MsgTheme) -> MsgStyleResolving { MsgThemeStyles(theme: theme) }

    /// The carousel of the rotating place `key`, if it has one.
    private func rotation(at key: String) -> MsgRotation? {
        for rotation in rotations where rotation.key == key { return rotation }
        return nil
    }

    /// Writes the limits' file on the work queue.
    @inline(never)
    func saveLedger() {
        let ledger = self.ledger
        services.queue.async { ledger.save() }
    }

    /// A rotating place's carousel: its members in priority order (each with its language), at most five.
    private func rotation(_ key: String, _ candidates: MsgEntries) -> MsgRotation? {
        var left = candidates
        var members = MsgEntries()
        var choices = ContiguousArray<MsgLanguages.Choice>()
        var values: [[String: String]] = []
        while members.count < MsgRotation.most, let next = MsgRules.pick(left, shown: ledger.viewCount) {
            var rest = MsgEntries()
            for entry in left where entry !== next { rest.append(entry) }
            left = rest
            if let choice = choice(next) {
                members.append(next)
                choices.append(choice)
                values.append(self.values(next, layout: next.layout, language: choice.key))
            }
        }
        var kept = ContiguousArray<MsgRotation>()
        for rotation in rotations where rotation.key != key { kept.append(rotation) }
        let made = MsgRotation.make(key: key, entries: members, choices: choices, values: values, policy: runtime.actionPolicy, language: appLanguage)
        if let made = made { kept.append(made) }
        rotations = kept
        return made
    }

    /// A button or a tap on a message ran its action.
    func tapped(_ message: MsgRef, blockId: String?, action: MsgSafeAction) {
        var message = message
        if message.id.hasPrefix(MsgRotation.idPrefix), let rotation = rotation(at: message.placeKey ?? ""), let index = rotation.member(blockId) {
            message = rotation.members[index].ref
        }
        // (A preview's tap isn't kept: "stop after a tap" is for the published message)
        if !message.isPreview { ledger.recordTap(message.counted) }
        var fields: [String: Any] = ["action_type": action.type]
        // A tap on a story's part names the part
        if let part = storyShowing?.part(of: message.id) { fields["slide_id"] = part }
        // From layout version 2 a tap on the whole message is named too
        if blockId == nil, (manifest?.entry(message.id)?.layout.schemaVersion ?? 1) >= 2 { fields["button_id"] = "message" }
        if let block = blockId {
            fields["button_id"] = block.cut(40)
            // (No `?? []` here: an empty literal for a list of this kind brings a copy routine of its own)
            if let slides = manifest?.entry(message.id)?.layout.slides {
                for slide in slides where slide.id == block { fields["slide_id"] = block }
            }
        }
        if let link = action.linkId { fields["link_id"] = link }
        events.add("inapp_tap", message: message, fields: fields)
        saveLedger()
    }

    // MARK: Opened from a link

    /// After the app comes to the front (or the module wakes up), looks for a new link that opened it, at 0.5,
    /// 1.5, 3, 6 and 12 seconds: the core resolves the link (or the deferred match of a first open) meanwhile.
    func watchArrivals() {
        guard booted else { return }
        if frontAt == nil { frontAt = MsgSystemClock().nowNanos() }
        MsgMain.after([0.5, 1.5, 3, 6, 12]) { [weak self] in self?.lookForArrival() }
    }

    func lookForArrival() {
        guard services.gate.mayUseNetwork, let click = links.latestClickId(), ledger.takeArrival(click) else { return }
        let now = MsgSystemClock().nowNanos()
        // Whole seconds since the app came to the front (the server keeps its own limit too)
        let opened = min(86_400, (now - min(now, frontAt ?? now)) / 1_000_000_000)
        saveLedger()
        server.post("v1/sdk/inapp/arrival", json: ["click_id": click.cut(64), "opened_seconds_ago": Int(opened)]) { [weak self] response in
            guard let response = response, response.isSuccess, let object = MsgFile.object(response.body) else { return }
            // How long the messages may still show, from now (the answer's own clock time isn't used)
            let r = MsgReader(lenient: true)
            let seconds = min(30, max(0, r.number(object, "expires_in_seconds") ?? 30))
            let ids = MsgManifest.texts(object.at("message_ids")), values = MsgActionSafety.accepted(object.at("values"))
            let until = MsgSystemClock().nowNanos() + UInt64(seconds * 1_000_000_000)
            MsgMain.run { [weak self] in self?.arrived(ids, values, until: until) }
        }
    }

    /// The messages a link that opened the app may show, with their values, until `until` (`MsgSystemClock`).
    func arrived(_ ids: [String], _ values: [String: String], until: UInt64) {
        guard !ids.isEmpty, MsgSystemClock().nowNanos() < until else { return }
        arrival = ids
        arrivalUntil = until
        arrivalValues = values
        unfilled.removeAll()
        MsgDebugLog.note(nil, "opened from a link: \(ids.count) message(s) to show")
        // Once the link's own page has loaded: the next screen report, or a moment from now
        MsgMain.after(1.5) { [weak self] in self?.trigger(MsgTrigger.linkOpen) }
    }

    // MARK: Language and theme

    /// The app switched its language: everything on screen is drawn again in it, within a second.
    func languageChanged() {
        #if DEBUG
        switchStarted = DispatchTime.now().uptimeNanoseconds
        switchWaiting = overlay == nil ? 0 : 1
        #endif
        unfilled.removeAll()
        refreshAll()
        for slot in slots where slot.entryId != nil {
            #if DEBUG
            switchWaiting += 1
            #endif
            update(slot, force: true)
        }
        if let current = overlay {
            guard choice(current.entry) != nil, let style = MsgOverlayStyle(current.entry.format),
                  let layout = eligible(current.entry, overlay: true, ignoreRules: true) else {
                return current.host.dismiss(.failure, animated: false)
            }
            prepare(current.entry, layout: layout, width: current.host.contentWidth(for: style), anchor: current.host.window) { [weak self] prepared, choice in
                guard let self = self, let open = self.overlay, open.entry.id == current.entry.id else { return }
                guard let prepared = prepared, self.runtime.replaceOverlay(in: open.host, with: prepared) else {
                    return open.host.dismiss(.failure, animated: false)
                }
                self.overlay?.choice = choice
                self.finishedSwitch()
            }
        }
        #if DEBUG
        if switchWaiting == 0 { finishedSwitch() }
        #endif
        fetch()
    }

    /// Something drawn again after a language switch is on screen (timed in debug builds only).
    @inline(__always)
    func finishedSwitch() {
        #if DEBUG
        guard let start = switchStarted else { return }
        switchWaiting -= 1
        guard switchWaiting <= 0 else { return }
        languageSwitchMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        switchStarted = nil
        #endif
    }

    private func themeChanged() {
        services.setStyles(Self.styles(theme))
        guard started else { return }
        for slot in slots where slot.entryId != nil { update(slot, force: true) }
        scheduleReport()
    }

    // MARK: Reporting the setup

    private var reportScheduled = false

    /// Tells Clikgate about the app's setup (theme, fonts, places, screens, actions, paths, languages), a few
    /// seconds after something new was seen. Never screen content.
    func scheduleReport() {
        guard booted, !reportScheduled else { return }
        reportScheduled = true
        MsgMain.after(3) { [weak self] in
            guard let self = self else { return }
            self.reportScheduled = false
            self.report(setupCheck: nil, completion: nil)
        }
    }

    func reportBody(setupCheck: [String: Any]?) -> [String: Any] {
        var places: [[String: Any]] = []
        for key in Self.first(200, of: placeKeys, sorted: true) {
            var place: [String: Any] = ["key": key]
            if let index = placeKeys.firstIndex(of: key), !placeScreens[index].isEmpty { place["screen"] = placeScreens[index].cut(100) }
            places.append(place)
        }
        var body: [String: Any] = [
            // Which Clikgate Engage this is, the Clikgate SDK it runs with and the oldest one it works with
            "engage_version": MsgAddOn.version, "clikgate_sdk_version": MsgAddOn.sdk, "requires_clikgate_sdk": MsgAddOn.firstSDK,
            "theme": MsgFontReport.theme(theme), "places": places,
            "screens": Self.first(500, of: screensSeen, sorted: true), "custom_actions": Self.first(200, of: customKeys.value, sorted: true),
            "paths": Self.first(500, of: registeredPaths, sorted: true), "languages": Self.first(100, of: appLanguages, sorted: false),
            "language": appLanguage, "signing_key_ids": services.signing.keyIds,
        ]
        if let version = appVersion { body["app_version"] = version.cut(50) }
        // The names of the app's own variables and what they are: never a value
        let variables = variablesJSON()
        if !variables.isEmpty { body["variables"] = variables }
        if let check = setupCheck { body["setup_check"] = check }
        return body
    }

    /// The first `count` of `list` (in order, or lowest first when `sorted`).
    @inline(never)
    static func first(_ count: Int, of list: [String], sorted: Bool) -> [String] {
        var out: [String] = []
        for item in sorted ? MsgOrder.ascending(list) : list where out.count < count { out.append(item) }
        return out
    }

    func report(setupCheck: [String: Any]?, completion: (@MainActor @Sendable (Bool) -> Void)?) {
        guard booted, services.gate.mayUseNetwork else { return completion?(false) ?? () }
        reported = true
        reportVariables()
        server.post("v1/sdk/inapp/report", json: reportBody(setupCheck: setupCheck)) { response in
            guard let completion = completion else { return }
            let ok = response?.isSuccess == true
            MsgMain.run { completion(ok) }
        }
    }

    // MARK: Test tools

    /// Pairs this phone with the dashboard, in a test build or in the store's app, with the dashboard's code
    /// (typed, scanned, or the text of its QR code). A phone becomes a preview phone only by what its user does
    /// on it, on a screen that names the app and says what pairing does: the phone asks first, and pairs on yes.
    /// With the code go the phone's model (the dashboard shows it to whoever confirms the phone) and a preview
    /// ID made here for this pairing: previews are signed for it, and the signing check shows this phone no other.
    func pair(_ text: String, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        start()
        guard mayPair, let code = MsgPairCode.parse(text) else { return completion(false) }
        askToPair(code, nil, completion, 60)
    }

    /// False in an app that switched messages off or has no signing keys, and while the module is stopped after
    /// failures: no preview could show there, so nothing pairs. True also while nothing is published.
    private var mayPair: Bool {
        let block = services.gate.networkBlock
        return block == nil || block == .notActivated
    }

    /// A link that opened the app. True when it is the dashboard's pairing code as a link (the text of its QR code,
    /// `clikgate-pair:<code>`), which is then taken as the code is. False for any other link: nothing happens.
    func pair(link: String, completion: @escaping @MainActor @Sendable (Bool) -> Void) -> Bool {
        guard link.lowercased().hasPrefix(MsgPairCode.prefix), MsgPairCode.parse(link) != nil else { return false }
        pair(link, completion: completion)
        return true
    }

    /// The app is in front (or the module was just started): looks a few times which link brought the person.
    func watchPairing() {
        MsgMain.after([0.6, 2, 5, 12, 25]) { [weak self] in self?.lookForPairing() }
    }

    /// The dashboard's pairing link is a Clikgate link, which the Clikgate SDK takes like any link the app hands
    /// it. The SDK says which link brought the person last (a read of what it holds; it says nothing on a phone
    /// that opted out or hasn't consented), and a pairing link's id has a form no other link's has. For one, the
    /// phone asks its user as for any pairing link, and pairs on yes. One click is asked about once, across
    /// launches too, unless no answer came from Clikgate: then it is asked about again the next time the app is
    /// started. Also while nothing is published; not in an app that switched messages off or has no signing keys.
    private func lookForPairing() {
        guard mayPair, let link = links.latestLinkId(), link.hasPrefix("lnk_PAIR"),
              let click = links.latestClickId(), click.hasPrefix("clk_0000000000"), click != dealtClick,
              MsgPattern.matches(link, 30, 30, upper: true, extra: "_"), MsgPattern.matches(click, 30, 30, upper: true, extra: "_"),
              services.signing.isOpen(click) else { return }
        // (The click has its turn in this launch, whatever comes of it)
        dealtClick = click
        askToPair(click, link, { _ in }, 60)
    }

    /// Asks the phone's user whether to pair it, as soon as a screen of the app is in front to ask on and no pop-up
    /// message is over it (looked for twice a second, for half a minute: a link opens the app before its first
    /// screen is up), and on yes sends what pairs it (``sendPairing(_:_:_:)``). `completion`: paired; false also
    /// for "Not now" and when there was no screen to ask on.
    private func askToPair(_ code: String, _ link: String?, _ completion: @escaping @MainActor @Sendable (Bool) -> Void, _ tries: Int) {
        let asked = overlay == nil && links.confirmPairing { [weak self] yes in
            guard let self = self else { return }
            if yes { return self.sendPairing(code, link, completion) }
            // "Not now" is an answer: the click isn't asked about again
            if link != nil { self.answered(code) }
            completion(false)
        }
        if asked { return }
        guard tries > 0 else { return completion(false) }
        MsgMain.after(0.5) { [weak self] in self?.askToPair(code, link, completion, tries - 1) }
    }

    /// The click of a pairing link has had its answer: remembered now, and for good.
    private func answered(_ click: String) {
        _ = services.signing.isOpen(click, take: true)
        saveSigning()
    }

    /// Sends what pairs the phone: the dashboard's code, or (with `link`) the click of its pairing link in `code`
    /// and that link; with a preview ID made here for this pairing, and the phone's model.
    private func sendPairing(_ code: String, _ link: String?, _ completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        let id = MsgPairCode.newPreviewId()
        var body = [String: Any]()
        body["preview_id"] = id
        body["device_model"] = MsgPairCode.model()
        body[link == nil ? "code" : "click_id"] = code
        if let link = link { body["link_id"] = link }
        server.post(link == nil ? "v1/sdk/inapp/pair" : "v1/sdk/inapp/pair-by-click", json: body) { response in
            // Taken, unless the answer names another preview ID: the phone's own is never chosen for it
            let named = MsgFile.object(response?.body ?? Data())?.at("preview_id") as? String
            let paired = response?.isSuccess == true && named ?? id == id
            // No answer, or one that says "later", says nothing about a click
            let status = response?.status ?? 500
            MsgMain.run { [weak self] in
                if let self = self {
                    // A click that has its answer is never asked about again (the dashboard shows whether the
                    // phone arrived)
                    if link != nil, status < 500, status != 429, status != 408 { _ = self.services.signing.isOpen(code, take: true) }
                    if paired {
                        self.services.signing.setPaired(true, id: id)
                        self.services.gate.setPaired(true)
                        self.pairedNow = true
                        self.wake()
                        self.fetch()
                        self.checker.pair(id)
                    }
                    // Written now (the click's answer, the pairing): an app that ends before the next manifest
                    // comes still has them
                    self.saveSigning()
                }
                completion(paired)
            }
        }
    }

    /// The phone is no preview phone any more: its preview ID and its pairing are forgotten at once, on the disk
    /// too, the previews it shows are taken off the screen (none may show on a phone that isn't paired), and the
    /// dashboard is told (once; the phone is unpaired whatever comes of that call).
    func unpair() {
        let signing = services.signing
        guard let id = signing.pairedId else { return }
        signing.setPaired(false)
        services.gate.setPaired(false)
        pairedNow = false
        forced.removeAll()
        endsReached()
        checker.pair(nil)
        saveSigning()
        server.post("v1/sdk/inapp/unpair", json: ["preview_id": id]) { _ in }
    }

    /// Writes what the signing check remembers (the pairing, a pairing link that had its answer) now, off the
    /// main thread, rather than with the next manifest.
    private func saveSigning() {
        let signing = services.signing
        services.queue.async { _ = signing.save() }
    }

    /// Deletes the stored images and manifest (Test mode debug option), then asks for the manifest again.
    func clearCache() {
        // (A tool of Test mode: nothing with a live SDK key)
        guard mode?.hasPrefix("test") == true else { return }
        let store = services.store, loader = self.loader
        services.queue.async {
            store.removeAll()
            loader.forget()
        }
        readyAssets.removeAll()
        refreshAll()
        fetch()
    }
}

extension MsgColor {
    func withAlpha(_ alpha: UInt8) -> MsgColor { MsgColor(red: red, green: green, blue: blue, alpha: alpha) }
}

/// A value handed to another queue whole and never changed after: plain JSON read from the signed message.
struct MsgLoose<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
