import UIKit

/// A value shared between the main thread and the work queue.
final class MsgShared<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}

/// Where the module learns about links that opened the app, and hands links and shares to the core SDK. The live
/// one reads `Clikgate.shared`; tests use a fake.
@MainActor
protocol MsgLinkSource: AnyObject {
    func latestClickId() -> String?
    func handleLink(_ url: URL) -> Bool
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
    fileprivate var language: String?
    fileprivate var width: CGFloat = 0
    fileprivate var generation = 0
    fileprivate var tracker: MsgViewTracker?
    /// What was counted since the message showing now appeared here (kept through every redraw of it).
    fileprivate var counted: MsgShowing?
    fileprivate var choice: MsgLanguages.Choice?
    /// The messages of a rotating place's carousel now, in order.
    fileprivate var members = ""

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
    static let shared = MsgPresenter(runtime: .shared, server: MsgLiveServer(), links: MsgLiveLinks())

    enum Moment { case appOpen, screen(String), seconds(String, Int), goal, arrival, showNow(String) }

    let runtime: MsgRuntime
    let server: MsgServer
    let links: MsgLinkSource
    let events: MsgEventQueue
    let loader: MsgManifestLoader
    let actions = MsgActionRunner()
    private(set) var ledger = MsgLedger(file: nil)
    var services: MsgServices { runtime.services }

    // What the app set up
    var theme = MsgTheme() { didSet { themeChanged() } }
    var languagesOverride: [String]?
    var languageOverride: String?
    var pathHandler: (@MainActor (String, [String: String]) -> Bool)?
    var customActions: [String: @MainActor ([String: Any]) -> Void] = [:] { didSet { customKeys.value = Array(customActions.keys) } }
    var registeredPaths: [String] = []
    var overlayAttached = false
    private(set) var screensSeen: [String] = []
    private(set) var placesSeen: [String: String] = [:]
    var appVersion: String? = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String

    // State
    private(set) var manifest: MsgManifest?
    private(set) var mode: String?
    private(set) var screen: String?
    private(set) var started = false
    private var booted = false
    private struct WeakSlot { weak var slot: MsgSlot? }
    private var slotRefs: [WeakSlot] = []
    /// The places on screen or alive now (a place that went away is dropped).
    private var slots: [MsgSlot] { slotRefs.compactMap { $0.slot } }
    private let customKeys = MsgShared([String]())
    private var appSchemes: [String] = []
    /// Downloads message images (tests put a fake in).
    var assetFetcher: MsgAssetFetching = MsgLiveCoreHost().assetFetcher()
    private lazy var assetLoader = MsgAssetLoader(store: services.store, fetcher: assetFetcher, queue: services.queue, gate: services.gate)
    private var usable: [String] = []
    /// Message id → the asset ids of it that are stored and checked.
    private var readyAssets: [String: [String]] = [:]
    private var closedInline: [String] = []
    /// Rotating places' carousels, by place key.
    private var rotations: [String: MsgRotation] = [:]
    private var forced: [String: String] = [:]
    private var overlay: (entry: MsgEntry, host: MsgOverlayHost, tracker: MsgViewTracker?, choice: MsgLanguages.Choice?)?
    private var overlayBusy = false
    private var followOn: MsgEntry?
    private var arrival: MsgArrival?
    /// When the app last came to the front (`MsgSystemClock`), for the arrival request; nil in the background.
    private var frontAt: UInt64?
    private var appOpenDone = false
    private var wasActive = false
    private var backgroundAt: Date?
    private var screenTimers: [Timer] = []
    private var firstSeen: [String: Date] = [:]
    private var network = MsgNetwork.wifi
    private var pathWatch: MsgPathWatch?
    private var refreshScheduled = false
    private var reported = false
    private(set) var languageSwitchMilliseconds: Double?
    private var switchStarted: UInt64?
    private var switchWaiting = 0

    /// Where this key mode's manifest, events and limits are kept.
    let stateRoot: URL

    init(runtime: MsgRuntime, server: MsgServer, links: MsgLinkSource, keys: MsgManifestKeys = MsgManifestKeys(),
         stateRoot: URL = MsgServices.defaultStateDirectory()) {
        self.runtime = runtime
        self.server = server
        self.links = links
        self.stateRoot = stateRoot
        let services = runtime.services
        events = MsgEventQueue(server: server, queue: services.queue, gate: services.gate)
        loader = MsgManifestLoader(server: server, queue: services.queue, gate: services.gate, guardian: services.guardian, keys: keys)
    }

    // MARK: Starting

    /// Brings the module up: idempotent, cheap (no disk, no network until the gate is open).
    func start() {
        guard !started else { return wake() }
        started = true
        MsgBlocks.register(in: runtime.components) { [weak self] ref in self?.refresh(messageId: ref.id) }
        services.setStyles(MsgThemeStyles(theme: theme))
        services.guardian.setReporter(events)
        runtime.performer = actions
        actions.presenter = self
        wasActive = runtime.ambient.appIsActive
        runtime.ambient.listen(self) { [weak self] in self?.ambientChanged() }
        services.gate.onDrawingChange { [weak self] mayDraw in
            MsgMain.run { [weak self] in
                if mayDraw { self?.refreshAll() } else { self?.drawingStopped() }
            }
        }
        let guardian = services.guardian, schemes = MsgRuntime.appSchemes()
        appSchemes = schemes
        loader.onManifest = { [weak self, customKeys] manifest in
            // The action check of every message, on the work queue, before anything of it may show
            let checked = MsgPresenter.checkActions(manifest, schemes: schemes, customKeys: customKeys.value, guardian: guardian)
            MsgMain.run { [weak self] in self?.apply(manifest, usable: checked) }
        }
        wake()
    }

    /// Asks the gate again, and once the module may work, reads what this key mode kept and asks for the manifest.
    func wake() {
        guard started else { return }
        services.gate.refresh()
        services.startIfActive()
        guard !booted, services.gate.mayUseNetwork else { return }
        booted = true
        let queue = services.queue, root = stateRoot
        server.mode { [weak self] mode in
            let state = root.appendingPathComponent(mode ?? "unknown", isDirectory: true)
            MsgMain.run { [weak self] in
                guard let self = self else { return }
                self.mode = mode
                self.ledger = MsgLedger(file: state.appendingPathComponent("ledger.json"))
                let ledger = self.ledger, events = self.events, loader = self.loader
                queue.async {
                    ledger.load()
                    events.use(file: state.appendingPathComponent("events.json"))
                    loader.restore(from: state.appendingPathComponent("manifest.json"))
                    events.flush()
                }
                self.pathWatch = MsgPathWatch { [weak self] network, reconnected in
                    self?.network = network
                    if reconnected { self?.fetch(); self?.events.flush() }
                }
                self.fetch()
                self.watchArrivals()
            }
        }
    }

    /// The facts the manifest call sends.
    var facts: MsgAppFacts {
        MsgAppFacts(appVersion: appVersion, language: appLanguage, languages: appLanguages, phoneLanguage: MsgLanguages.phoneLanguage())
    }

    var appLanguages: [String] {
        var list = languagesOverride?.compactMap(MsgLanguages.normalize) ?? MsgLanguages.appLanguages()
        if !list.contains(appLanguage) { list.append(appLanguage) }
        return list
    }

    var appLanguage: String { languageOverride.flatMap(MsgLanguages.normalize) ?? MsgLanguages.appLanguage() }

    func fetch() {
        guard booted else { return }
        loader.fetch(facts)
    }

    private func keepRefreshing() {
        guard let manifest = manifest else { return }
        let facts = self.facts
        let seconds = services.gate.mayDraw && mode?.hasPrefix("test") == true && pairedTestDevice ? 30 : manifest.refreshSeconds
        loader.keepRefreshing(every: seconds) { facts }
    }

    var pairedTestDevice = false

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
            wake()
            fetch()
            keepRefreshing()
            watchArrivals()
            if !appOpenDone, manifest != nil { scheduleAppOpen() }
        } else {
            backgroundAt = Date()
            // A link's message belongs to the visit it opened: not shown after coming back
            arrival = nil
            frontAt = nil
            loader.stopRefreshing()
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
        let name = String(name.prefix(100))
        start()
        screen = name
        if !screensSeen.contains(name) {
            screensSeen.append(name)
            scheduleReport()
        }
        screenTimers.forEach { $0.invalidate() }
        screenTimers.removeAll()
        guard let manifest = manifest else { return }
        trigger(.screen(name))
        var waits: [Int] = []
        for entry in manifest.entries {
            guard let trigger = entry.trigger, trigger.kind == .secondsOnScreen, trigger.screen == name, let seconds = trigger.seconds,
                  !waits.contains(seconds) else { continue }
            waits.append(seconds)
        }
        for seconds in waits {
            let timer = Timer(timeInterval: Double(seconds), repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.trigger(.seconds(name, seconds)) }
            }
            RunLoop.main.add(timer, forMode: .common)
            screenTimers.append(timer)
        }
        if arrival != nil { trigger(.arrival) }
        // A goal moment reaches the phone with the manifest; with a goal trigger waiting, a new screen asks for
        // it (at most once a minute)
        if manifest.entries.contains(where: { $0.trigger?.kind == .goalReached }),
           loader.lastCheck.map({ Date().timeIntervalSince($0) > 60 }) ?? true {
            fetch()
        }
    }

    // MARK: Manifests

    /// The action check of every message (a message with an action that fails is never shown). Work queue.
    nonisolated static func checkActions(_ manifest: MsgManifest, schemes: [String], customKeys: [String], guardian: MsgGuard) -> [String] {
        let policy = MsgActionPolicy(appSchemes: schemes, linkHosts: Array(manifest.settings.linkHosts),
                                     allowedWebDomains: manifest.settings.allowedWebDomains, customKeys: customKeys,
                                     links: manifest.links, messageIds: manifest.entries.map { $0.id })
        var passed: [String] = []
        for entry in manifest.entries {
            let ok: Bool? = guardian.run(.actionCheck, entry.ref) {
                for spec in entry.layout.actions { _ = try MsgActionSafety.check(spec, policy: policy, values: manifest.values) }
                return true
            }
            if ok == true { passed.append(entry.id) }
        }
        return passed
    }

    func apply(_ manifest: MsgManifest, usable: [String]) {
        self.manifest = manifest
        self.usable = usable
        if let reset = manifest.limitsResetAt { ledger.reset(at: reset) }
        runtime.actionPolicy = MsgActionPolicy(appSchemes: appSchemes, linkHosts: Array(manifest.settings.linkHosts),
                                               allowedWebDomains: manifest.settings.allowedWebDomains.map { Array($0) },
                                               customKeys: customKeys.value, links: manifest.links, messageIds: manifest.entries.map { $0.id })
        runtime.actionValues = manifest.values.merging(arrival?.values ?? [:]) { _, new in new }
        MsgDebugLog.note(nil, "manifest: \(manifest.active ? "active" : "inactive (\(manifest.reason ?? "-"))"), \(manifest.entries.count) messages")
        keepRefreshing()
        syncAssets()
        if let show = manifest.showNow, let entry = manifest.entry(show.messageId) {
            if entry.format.isInline, let key = entry.placeKey { forced[key] = entry.id } else { present(entry, ignoreRules: !show.honoursRules, moment: .showNow(entry.id)) }
        }
        for entry in manifest.entries where entry.trigger?.kind == .goalReached && !entry.format.isInline {
            guard let at = entry.goalReachedAt, Date().timeIntervalSince(at) < 86_400, ledger.takeGoalMoment(entry.id, at: at) else { continue }
            trigger(.goal, only: entry.id)
        }
        if !appOpenDone { scheduleAppOpen() }
        if !reported { scheduleReport() }
    }

    private func scheduleAppOpen() {
        appOpenDone = true
        // A moment later: the first screen has been reported by then, so a quiet first screen is respected
        MsgMain.after(1) { [weak self] in self?.trigger(.appOpen) }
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
        var needs: [MsgAssetNeed] = []
        let now = Date()
        var all: [Images] = []
        for entry in manifest.entries where usable.contains(entry.id) {
            let images = Images(id: entry.id)
            for (asset, ref) in assetRefs(entry, layout: entry.layout, language: choice(entry)?.key, scale: scale) {
                images.assetIds.append(asset)
                images.refs.append(ref)
            }
            all.append(images)
            guard download else { continue }
            let seen = firstSeen[entry.id] ?? now
            firstSeen[entry.id] = seen
            for ref in images.refs {
                needs.append(MsgAssetNeed(ref: ref, messageId: entry.id, isLive: !entry.startsLater, startsAt: entry.schedule.startsAt,
                                          priority: entry.priority, firstSeen: seen))
            }
        }
        if download {
            assetLoader.sync(needs, network: network) { [weak self] _ in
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
            if let ref = entry.assets[entry.imageOverride(language, id) ?? id]?.ref(scale: scale) { out[id] = ref }
        }
        return out
    }

    private func isReady(_ entry: MsgEntry, _ layout: MsgLayout) -> Bool {
        let ready = readyAssets[entry.id] ?? []
        return layout.assetIds.allSatisfy { ready.contains($0) }
    }

    // MARK: Who sees what

    func choice(_ entry: MsgEntry) -> MsgLanguages.Choice? {
        MsgLanguages.choose(app: appLanguage, available: entry.languages, messageDefault: entry.defaultLanguage,
                            orgDefault: manifest?.settings.defaultLanguage, hideIfUntranslated: entry.hideIfUntranslated,
                            pidginFallsBackToEnglish: entry.pidginFallsBackToEnglish)
    }

    /// The layout to show for `entry` now (a carousel keeps only its slides that may show), or nil with the
    /// reason for the debug log. `ignoreRules`: Preview and "Show now" (schedule, audience and limits don't apply).
    func eligible(_ entry: MsgEntry, overlay: Bool, ignoreRules: Bool = false) -> MsgLayout? {
        guard let manifest = manifest, manifest.active else { return nil }
        func no(_ why: String) -> MsgLayout? {
            MsgDebugLog.note(entry.id, "not shown: \(why)")
            return nil
        }
        guard usable.contains(entry.id) else { return no("an action isn't allowed") }
        guard choice(entry) != nil else { return no("language not translated") }
        let now = Date()
        if !ignoreRules {
            guard MsgRules.scheduleAllows(entry.schedule, now: now) else { return no("schedule not started or over") }
            guard MsgRules.conditionsAllow(entry.conditions, appVersion: appVersion, appLanguage: appLanguage,
                                           phoneLanguage: MsgLanguages.phoneLanguage()) else { return no("not in audience") }
            if !entry.followOnOnly, let why = ledger.block(entry, settings: manifest.settings, now: now, overlay: overlay) { return no(why) }
        }
        let ready = readyAssets[entry.id] ?? []
        guard let layout = MsgRules.slides(of: entry.layout, now: now, goalsDone: manifest.goalsDone, ready: { ready.contains($0) }) else {
            return no("no slide can show")
        }
        guard isReady(entry, layout) else { return no("image still downloading") }
        return layout
    }

    // MARK: Places

    func register(_ slot: MsgSlot, screen: String? = nil) {
        start()
        slotRefs.removeAll { $0.slot == nil || $0.slot === slot }
        slotRefs.append(WeakSlot(slot: slot))
        if placesSeen[slot.key] == nil {
            placesSeen[slot.key] = screen ?? self.screen ?? ""
            scheduleReport()
        }
        update(slot)
    }

    func unregister(_ slot: MsgSlot) {
        slot.tracker?.stop()
        slot.tracker = nil
        slot.counted = nil
        slotRefs.removeAll { $0.slot == nil || $0.slot === slot }
    }

    func refreshAll() {
        slots.forEach { update($0) }
    }

    /// A message's content changed on its own (a countdown that hides at its end ended): draw it again.
    func refresh(messageId: String) {
        for slot in slots where slot.entryId == messageId { update(slot, force: true) }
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
        var pick: (entry: MsgEntry, layout: MsgLayout)?
        if let id = forced[slot.key], let entry = manifest.entry(id), let layout = eligible(entry, overlay: false, ignoreRules: true) {
            pick = (entry, layout)
        } else {
            var candidates: [MsgEntry] = []
            var layouts: [String: MsgLayout] = [:]
            for entry in manifest.entries where entry.format.isInline && entry.placeKey == slot.key && !entry.followOnOnly
                && !closedInline.contains(entry.id) {
                if let layout = eligible(entry, overlay: false) {
                    candidates.append(entry)
                    layouts[entry.id] = layout
                }
            }
            if candidates.count > 1, manifest.settings.rotatingPlaces.contains(slot.key), let rotation = rotation(slot.key, candidates) {
                pick = (rotation.entry, rotation.entry.layout)
            } else if let entry = MsgRules.pick(candidates, shown: ledger.viewCount), let layout = layouts[entry.id] {
                pick = (entry, layout)
            }
        }
        guard let (entry, layout) = pick else { return clear(slot) }
        let language = choice(entry)?.key
        let members = rotations[slot.key].map { $0.members.map { $0.id }.joined(separator: " ") } ?? ""
        if !force, slot.entryId == entry.id, slot.language == language, slot.members == members, abs(slot.width - width) < 0.5 { return }
        slot.members = members
        slot.generation += 1
        let generation = slot.generation
        // A "peek" carousel's slides are narrower than the place
        let layoutWidth = runtime.layoutWidth(for: layout, placeWidth: width)
        prepare(entry, layout: layout, width: layoutWidth, anchor: slot.place) { [weak self, weak slot] prepared, choice in
            guard let self = self, let slot = slot, slot.generation == generation else { return }
            guard let prepared = prepared else { return self.clear(slot) }
            slot.language = choice?.key
            slot.choice = choice
            slot.width = width
            self.show(prepared, entry: entry, in: slot)
        }
    }

    private func show(_ prepared: MsgPrepared, entry: MsgEntry, in slot: MsgSlot) {
        if let deliver = slot.deliver, slot.place == nil {
            slot.pending = prepared
            slot.entryId = entry.id
            return deliver(prepared)
        }
        guard let place = slot.place else { return }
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
        ledger.markShown(entry.id)
        if entry.isPreview { MsgPreviewMark().pin(to: content) }
        // The same message drawn again where it was (a new width, another language) is still the same showing
        let showing = slot.counted?.id == entry.id ? slot.counted : nil
        let counted = showing ?? MsgShowing(id: entry.id)
        slot.counted = counted
        let tracker = track(content, entry: entry, choice: slot.choice, overlay: false, showing: counted)
        let rotation = entry.id.hasPrefix(MsgRotation.idPrefix) ? rotations[slot.key] : nil
        if let carousel = carousel {
            let previous = carousel.onPageChange
            carousel.onPageChange = { page in
                previous?(page)
                tracker.pageChanged(page)
            }
            let slides = prepared.layout.slides
            if let rotation = rotation {
                // A view for each message whose slide is seen (the carousel itself isn't a message), once each
                // however the carousel is put together again
                tracker.onView = nil
                tracker.slideKeys = rotation.members.map { $0.id }
                tracker.onSlideView = { [weak self] index in
                    guard index >= 0, index < rotation.members.count else { return }
                    self?.counted(rotation.members[index], choice: rotation.choices[index], percent: Int((tracker.visibleShare * 100).rounded()))
                }
            } else {
            tracker.slideKeys = slides.map { $0.id }
            tracker.onSlideView = { [weak self] index in
                guard slides.indices.contains(index) else { return }
                self?.events.add("inapp_slide_view", message: self?.ref(entry) ?? entry.ref, fields: ["slide_id": slides[index].id])
            }
            }
        }
        slot.tracker = tracker
        finishedSwitch()
    }

    /// A SwiftUI place made its view: show what was prepared for it.
    func mount(_ slot: MsgSlot, place: MsgPlaceView) {
        slot.place = place
        guard let prepared = slot.pending, let id = slot.entryId, let entry = manifest?.entry(id) else { return update(slot) }
        slot.entryId = nil
        show(prepared, entry: entry, in: slot)
    }

    private func clear(_ slot: MsgSlot) {
        slot.generation += 1
        slot.tracker?.stop()
        slot.tracker = nil
        slot.counted = nil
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
            slot.deliver?(nil)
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
    func prepare(_ entry: MsgEntry, layout: MsgLayout, width: CGFloat, anchor: UIView?,
                 done: @escaping @MainActor @Sendable (MsgPrepared?, MsgLanguages.Choice?) -> Void) {
        prepareMessage(entry, layout: layout, width: width, anchor: anchor, done: MsgPrepareDone(done))
    }

    /// The work of ``prepare(_:layout:width:anchor:done:)``, taking its completion as one object, so the optimiser
    /// doesn't copy this body into every caller with its closure.
    private func prepareMessage(_ entry: MsgEntry, layout: MsgLayout, width: CGFloat, anchor: UIView?, done: MsgPrepareDone) {
        guard let choice = choice(entry) else { return done.call(nil, nil) }
        let traits = anchor?.traitCollection ?? anchor?.window?.traitCollection ?? UIScreen.main.traitCollection
        var env = MsgLayoutEnvironment(width: Double(width))
        env.textScale = MsgRuntime.textScale(traits, cap: manifest?.settings.textScaleCap ?? 1.3)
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
        let values = (manifest?.values ?? [:]).merging(entry.trigger?.kind == .linkOpen ? arrival?.values ?? [:] : [:]) { _, new in new }
        let fallbacks = entry.fallbacks(choice.key)
        let assets = assetRefs(entry, layout: layout, language: choice.key, scale: scale)
        let language = appLanguage
        let guardian = services.guardian
        let ref = self.ref(entry)
        ref.placeKey = entry.placeKey
        let message = ref, base = env
        services.queue.async { [weak self] in
            let made = MsgPrepareRequest(message: message, layout: layout, env: base, assets: assets, screenScale: scale)
            do {
                made.env.texts = try MsgLanguages.texts(for: layout, words: words, values: values, fallbacks: fallbacks, language: language)
            } catch {
                guardian.failed(MsgSkipReason.from(error), message: message, site: .parse)
                return MsgMain.run { done.call(nil, choice) }
            }
            let request = made
            MsgMain.run { [weak self] in
                guard let self = self else { return done.call(nil, choice) }
                self.runtime.prepare(request) { prepared in done.call(prepared, choice) }
            }
        }
    }

    func ref(_ entry: MsgEntry) -> MsgRef { entry.ref }

    // MARK: Overlays

    /// Something happened that may show a bottom sheet, dialog or full-screen message.
    func trigger(_ moment: Moment, only: String? = nil) {
        guard let manifest = manifest, manifest.active, services.gate.mayDraw else { return }
        guard overlay == nil, !overlayBusy else { return MsgDebugLog.note(nil, "a pop-up message is already showing") }
        if MsgRules.isQuiet(screen, settings: manifest.settings) {
            return MsgDebugLog.note(nil, "quiet screen: no pop-up message now")
        }
        var candidates: [MsgEntry] = []
        for entry in manifest.entries where !entry.format.isInline && !entry.followOnOnly && (only == nil || entry.id == only) {
            guard matches(entry, moment), eligible(entry, overlay: true) != nil else { continue }
            candidates.append(entry)
        }
        guard let entry = MsgRules.pick(candidates, shown: ledger.viewCount) else { return MsgDebugLog.note(nil, "no pop-up message for this moment") }
        if case .arrival = moment { arrival = nil }
        present(entry, ignoreRules: false, moment: moment)
    }

    private func matches(_ entry: MsgEntry, _ moment: Moment) -> Bool {
        let trigger = entry.trigger
        switch moment {
        case .appOpen:
            return trigger == nil ? entry.screen == nil : trigger?.kind == .appOpen
        case .screen(let name):
            if let trigger = trigger { return trigger.kind == .screenView && trigger.screen == name }
            return entry.screen == name
        case .seconds(let name, let seconds):
            return trigger?.kind == .secondsOnScreen && trigger?.screen == name && trigger?.seconds == seconds
        case .goal:
            return trigger?.kind == .goalReached
        case .arrival:
            guard let arrival = arrival, MsgSystemClock().nowNanos() < arrival.until else { return false }
            return trigger?.kind == .linkOpen && arrival.ids.contains(entry.id)
        case .showNow(let id):
            return entry.id == id
        }
    }

    /// Presents an overlay message. `ignoreRules`: Preview, "Show now" and follow-ons.
    func present(_ entry: MsgEntry, ignoreRules: Bool, moment: Moment, followingOn: Bool = false) {
        guard overlay == nil, !overlayBusy, let style = MsgOverlayStyle(entry.format) else { return }
        guard let layout = eligible(entry, overlay: true, ignoreRules: ignoreRules || followingOn) else { return }
        let anchor = overlayAnchor()
        guard let host = runtime.overlayHost(near: anchor), host.canPresent else {
            return MsgDebugLog.note(entry.id, "not shown: no screen in front, or the keyboard is up")
        }
        overlayBusy = true
        prepare(entry, layout: layout, width: host.contentWidth(for: style), anchor: host.window?.rootViewController?.view ?? overlayAnchor()) { [weak self] prepared, choice in
            guard let self = self else { return }
            self.overlayBusy = false
            guard let prepared = prepared, self.overlay == nil else { return MsgDebugLog.note(entry.id, "not shown: couldn't be prepared") }
            let relayout: (CGFloat, @escaping @MainActor @Sendable (MsgPrepared?) -> Void) -> Void = { [weak self] width, done in
                guard let self = self else { return done(nil) }
                self.prepare(entry, layout: layout, width: width, anchor: host.window) { again, _ in done(again) }
            }
            let shown = self.runtime.present(prepared, near: anchor, backdrop: Self.backdrop(prepared), relayout: relayout) { [weak self] cause in
                self?.overlayDismissed(entry, cause: cause)
            }
            guard shown else { return MsgDebugLog.note(entry.id, "not shown: the screen couldn't take a pop-up message now") }
            if !ignoreRules && !followingOn { self.ledger.recordOverlay() }
            self.ledger.markShown(entry.id)
            var tracker: MsgViewTracker?
            if let surface = host.controller?.surface, let card = host.controller?.card {
                if entry.isPreview { MsgPreviewMark().pin(to: surface) }
                // On the card, which stays while the message in it is drawn again (a rotation, another language):
                // one pop-up, one showing, one view
                tracker = self.track(card, entry: entry, choice: choice, overlay: true, counts: !followingOn, showing: MsgShowing(id: entry.id))
            }
            self.overlay = (entry, host, tracker, choice)
            self.finishedSwitch()
        }
    }

    private static func backdrop(_ prepared: MsgPrepared) -> UIColor? {
        guard let root = prepared.surfaces.first?.boxes.first, case .color(let color)? = root.style.background, color.alpha == 255 else { return nil }
        return UIColor(cgColor: color.cgColor)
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
            present(next, ignoreRules: true, moment: .showNow(next.id), followingOn: true)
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
        if let overlay = overlay, overlay.entry.id == message.id {
            followOn = entry
            overlay.host.dismiss(.action)
        } else {
            present(entry, ignoreRules: true, moment: .showNow(id), followingOn: true)
        }
    }

    /// A "close" button in an inline message: it leaves its place for the rest of the session.
    func closeInline(_ message: MsgRef) {
        if !closedInline.contains(message.id) { closedInline.append(message.id) }
        events.add("inapp_dismiss", message: message, fields: ["reason": MsgDismissCause.action.name])
        for slot in slots where slot.entryId == message.id { update(slot) }
    }

    var isOverlayShowing: Bool { overlay != nil }

    /// A view in the scene to show pop-up messages in: a place's window, else the key window.
    private func overlayAnchor() -> UIView? {
        // A view inside a window (a window's own `window` is nil, so the window itself can't serve)
        slots.compactMap { $0.place }.first { $0.window != nil } ?? keyWindow()?.rootViewController?.view
    }

    private func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }.first { $0.isKeyWindow }
    }

    // MARK: Counting

    private func track(_ view: UIView, entry: MsgEntry, choice: MsgLanguages.Choice?, overlay: Bool, counts: Bool = true,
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
        if records { ledger.recordView(entry.id, at: Date()) }
        var fields: [String: Any] = ["visible_ms": 1_000, "visible_percent": percent]
        if let choice = choice {
            fields["language"] = choice.key
            fields["used_fallback"] = choice.usedFallback
        }
        events.add("inapp_view", message: entry.ref, fields: fields)
        let ledger = self.ledger
        services.queue.async { ledger.save() }
    }

    /// A rotating place's carousel: its members in priority order (each with its language), at most five.
    private func rotation(_ key: String, _ candidates: [MsgEntry]) -> MsgRotation? {
        var left = candidates
        var members: [(MsgEntry, MsgLanguages.Choice)] = []
        while members.count < MsgRotation.most, let next = MsgRules.pick(left, shown: ledger.viewCount) {
            left.removeAll { $0 === next }
            if let choice = choice(next) { members.append((next, choice)) }
        }
        rotations[key] = MsgRotation.make(key: key, members: members)
        return rotations[key]
    }

    /// A button or a tap on a message ran its action.
    func tapped(_ message: MsgRef, blockId: String?, action: MsgSafeAction) {
        var message = message
        if message.id.hasPrefix(MsgRotation.idPrefix), let rotation = rotations[String(message.id.dropFirst(MsgRotation.idPrefix.count))],
           let index = rotation.member(blockId) {
            message = rotation.members[index].ref
        }
        ledger.recordTap(message.id)
        var fields: [String: Any] = ["action_type": action.type]
        if let block = blockId { fields["button_id"] = String(block.prefix(40)) }
        if let link = action.linkId { fields["link_id"] = link }
        if let slide = manifest?.entry(message.id)?.layout.slides.first(where: { $0.id == blockId }) { fields["slide_id"] = slide.id }
        events.add("inapp_tap", message: message, fields: fields)
        let ledger = self.ledger
        services.queue.async { ledger.save() }
    }

    // MARK: Opened from a link

    /// After the app comes to the front (or the module wakes up), looks for a new link that opened it, at 0.5,
    /// 1.5, 3, 6 and 12 seconds: the core resolves the link (or the deferred match of a first open) meanwhile.
    func watchArrivals() {
        guard booted else { return }
        if frontAt == nil { frontAt = MsgSystemClock().nowNanos() }
        for delay in [0.5, 1.5, 3, 6, 12] {
            MsgMain.after(delay) { [weak self] in self?.lookForArrival() }
        }
    }

    func lookForArrival() {
        guard services.gate.mayUseNetwork, let click = links.latestClickId(), ledger.takeArrival(click) else { return }
        let now = MsgSystemClock().nowNanos()
        // Whole seconds since the app came to the front (the server keeps its own limit too)
        let opened = min(86_400, (now - min(now, frontAt ?? now)) / 1_000_000_000)
        let ledger = self.ledger
        services.queue.async { ledger.save() }
        server.post("v1/sdk/inapp/arrival", json: ["click_id": String(click.prefix(64)), "opened_seconds_ago": Int(opened)]) { [weak self] response in
            guard let response = response, response.isSuccess,
                  let object = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any] else { return }
            // How long the messages may still show, from now (the answer's own clock time isn't used)
            let r = MsgReader(lenient: true)
            let seconds = min(30, max(0, r.number(object, "expires_in_seconds") ?? 30))
            let made = MsgArrival(ids: r.list(object, "message_ids") as? [String] ?? [], values: MsgManifest.strings(r.object(object, "values")),
                                  until: MsgSystemClock().nowNanos() + UInt64(seconds * 1_000_000_000))
            MsgMain.run { [weak self] in self?.arrived(made) }
        }
    }

    func arrived(_ made: MsgArrival) {
        guard !made.ids.isEmpty, MsgSystemClock().nowNanos() < made.until else { return }
        let values = made.values
        arrival = made
        runtime.actionValues.merge(values) { _, new in new }
        MsgDebugLog.note(nil, "opened from a link: \(made.ids.count) message(s) to show")
        // Once the link's own page has loaded: the next screen report, or a moment from now
        MsgMain.after(1.5) { [weak self] in self?.trigger(.arrival) }
    }

    // MARK: Language and theme

    /// The app switched its language: everything on screen is drawn again in it, within a second.
    func languageChanged() {
        switchStarted = DispatchTime.now().uptimeNanoseconds
        switchWaiting = slots.filter { $0.entryId != nil }.count + (overlay == nil ? 0 : 1)
        refreshAll()
        for slot in slots where slot.entryId != nil { update(slot, force: true) }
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
        if switchWaiting == 0 { finishedSwitch() }
        fetch()
    }

    private func finishedSwitch() {
        guard let start = switchStarted else { return }
        switchWaiting -= 1
        guard switchWaiting <= 0 else { return }
        languageSwitchMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        switchStarted = nil
    }

    private func themeChanged() {
        services.setStyles(MsgThemeStyles(theme: theme))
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
            self.report(setupCheck: nil) { _ in }
        }
    }

    func reportBody(setupCheck: [String: Any]?) -> [String: Any] {
        var places: [[String: Any]] = []
        for key in MsgOrder.ascending(Array(placesSeen.keys)).prefix(200) {
            let screen = placesSeen[key] ?? ""
            places.append(screen.isEmpty ? ["key": key] : ["key": key, "screen": String(screen.prefix(100))])
        }
        var body: [String: Any] = [
            "package": "full", "theme": MsgFontReport.theme(theme), "places": places,
            "screens": Array(MsgOrder.ascending(screensSeen).prefix(500)),
            "custom_actions": Array(MsgOrder.ascending(Array(customActions.keys)).prefix(200)),
            "paths": Array(MsgOrder.ascending(registeredPaths).prefix(500)), "languages": Array(appLanguages.prefix(100)),
            "language": appLanguage,
        ]
        if let version = appVersion { body["app_version"] = String(version.prefix(50)) }
        if let check = setupCheck { body["setup_check"] = check }
        return body
    }

    func report(setupCheck: [String: Any]?, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard booted, services.gate.mayUseNetwork else { return completion(false) }
        reported = true
        server.post("v1/sdk/inapp/report", json: reportBody(setupCheck: setupCheck)) { response in
            let ok = response?.isSuccess == true
            MsgMain.run { completion(ok) }
        }
    }

    // MARK: Test tools

    /// Pairs this phone with the dashboard (Test mode keys only).
    func pair(_ text: String, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        start()
        guard let code = MsgPairCode.parse(text) else { return completion(false) }
        server.mode { [weak self] mode in
            guard mode?.hasPrefix("test") == true else { return MsgMain.run { completion(false) } }
            MsgMain.run { [weak self] in self?.sendPairing(code, completion: completion) }
        }
    }

    private func sendPairing(_ code: String, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        server.post("v1/sdk/inapp/pair", json: ["code": code]) { response in
            MsgMain.run { [weak self] in
                let paired = response?.isSuccess == true
                if paired, let self = self {
                    self.pairedTestDevice = true
                    self.services.gate.setPairedTestDevice(true)
                    self.wake()
                    self.fetch()
                    self.keepRefreshing()
                }
                completion(paired)
            }
        }
    }

    /// Deletes the stored images and manifest (Test mode debug option), then asks for the manifest again.
    func clearCache() {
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

/// The messages a link that opened the app may show, with their values, until `until` (`MsgSystemClock`).
final class MsgArrival: @unchecked Sendable {
    let ids: [String]
    let values: [String: String]
    let until: UInt64
    init(ids: [String], values: [String: String], until: UInt64) {
        self.ids = ids
        self.values = values
        self.until = until
    }
}

extension MsgColor {
    func withAlpha(_ alpha: UInt8) -> MsgColor { MsgColor(red: red, green: green, blue: blue, alpha: alpha) }
}
