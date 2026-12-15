import UIKit

/// One part of a story: a full-screen layout of its own, shown for its own time.
@MainActor
final class MsgStoryPart {
    let id: String
    /// How long the part stays up, in milliseconds (0: the default; held to 3 to 15 seconds).
    let milliseconds: Int
    /// Prepares the part for a column so many points wide, through the same gate, guard, image check and time
    /// limit as any message, and answers on the main thread (nil: it can't be shown; the reason was reported).
    /// With `false` everything but decoding its pictures: the check of every part before a story opens.
    let prepare: (CGFloat, Bool, @escaping @MainActor @Sendable (MsgPrepared?) -> Void) -> Void

    init(id: String, milliseconds: Int = 0, prepare: @escaping (CGFloat, Bool, @escaping @MainActor @Sendable (MsgPrepared?) -> Void) -> Void) {
        self.id = id
        self.milliseconds = milliseconds
        self.prepare = prepare
    }
}

/// A story: one to ten parts, shown one after the other.
@MainActor
final class MsgStory {
    let ref: MsgRef
    let parts: [MsgStoryPart]
    /// The person has watched it before: when another story ends, this one isn't moved on to.
    var seen: Bool

    init(ref: MsgRef, parts: [MsgStoryPart], seen: Bool = false) {
        self.ref = ref
        self.parts = parts
        self.seen = seen
    }
}

/// What to play: the stories of one row and the one to start with.
@MainActor
final class MsgStoryRequest {
    let stories: [MsgStory]
    let start: Int
    /// A view of the scene to show in (nil: the scene in front).
    weak var near: UIView?
    /// The colour around a part's frame (nil: the part's own, else the system's background).
    var backdrop: ((MsgPrepared) -> UIColor?)?
    /// The story is gone, with the reason (``MsgStoryEnd``). Called exactly once for a request that was taken.
    var onClosed: ((String) -> Void)?

    init(stories: [MsgStory], start: Int = 0) {
        self.stories = stories
        self.start = start
    }
}

/// Why a story (or one story of a row) was left.
enum MsgStoryEnd {
    static let close = "close"
    static let back = "back"
    static let swipe = "swipe"
    static let action = "action"
    static let end = "end"
    static let next = "next"
    static let previous = "previous"
    /// It couldn't be shown, or shown any longer (a part failed, messages were switched off, the scene went).
    static let gone = "gone"
}

/// What the story's own controls (a close button, next and back for people who don't use gestures) can do.
@MainActor
protocol MsgStoryControls: AnyObject {
    func next()
    func previous()
    func close()
}

/// Follows the part that is up: a progress bar draws from these numbers and nothing else.
@MainActor
protocol MsgStoryProgress: AnyObject {
    /// Part `index` of `count` is up; of its `milliseconds`, `elapsed` are gone and time is `running` or not.
    func part(_ index: Int, of count: Int, milliseconds: Int, elapsed: Int, running: Bool)
    /// Parts don't move on by themselves (reduced motion, a screen reader): show next and back buttons.
    func assist(_ on: Bool)
}

/// **Extension point.** Draws what sits over a story's parts (the header, the progress bar, the next and back
/// buttons) into `view`, which lies over the whole story and lets through every touch that isn't on a control
/// put into it. Called once for each story that comes up; what the last story put there is gone by then.
@MainActor
protocol MsgStoryChrome: AnyObject {
    func decorate(_ view: UIView, story: MsgStory, controls: MsgStoryControls) -> MsgStoryProgress?
}

/// **Extension point.** Hears what was shown and left, for the events and the seen state.
@MainActor
protocol MsgStoryListener: AnyObject {
    /// A part came up. `show` numbers this opening of the story; `first`: the part's first time in it.
    func storyPart(_ story: MsgRef, show: Int, partId: String, index: Int, count: Int, first: Bool)
    /// The story was left at this part. `watched`: it was watched to the end of its last part.
    func storyLeft(_ story: MsgRef, show: Int, partId: String, index: Int, reason: String, watched: Bool)
}

/// Plays stories over one scene of the app, full screen.
///
/// **Behind the same safety as every message.** A story opens only when messages may draw, nothing else of the
/// module is over the app, the app is in front and the keyboard is down. Every part of it is checked first (its
/// images stored and whole, every box worked out); one part that can't be shown means the story doesn't open.
/// Each part is prepared off the main thread inside the time limit, built inside the guard, and a part that fails
/// later closes the story: nothing is ever half-drawn. Switching messages off takes the story down at once.
///
/// **Its own window**, like a pop-up's: above the app's, never the key window, gone when the story is. Rotation,
/// the status bar and the home indicator stay the app's.
///
/// **Time.** One clock (``MsgStoryClock``). It stands still while a finger is held down, the story is pulled,
/// the app is away (the background, the app switcher, a call), the keyboard is up, a part is being prepared (a
/// new window size, another text size) and after a button was tapped; with reduced motion or a screen reader it
/// never runs.
///
/// **Touches** (``MsgStoryTouch``): tap on, tap back, hold, pull down to close, swipe to the next or the last
/// story, a swipe in from the leading edge or the screen reader's escape to go back. Buttons and tappable blocks
/// answer in their own areas, which come first.
///
/// **Memory.** Only the part that is up and the next one hold decoded pictures, each decoded at the size it is
/// shown; the next one isn't held on a phone with little memory, after a memory warning, or in the background.
@MainActor
final class MsgStoryHost: MsgStoryControls {
    private final class Playing {
        let request: MsgStoryRequest
        weak var scene: UIWindowScene?
        var at: Int
        var index = 0
        /// The part asked for and not up yet.
        var wanted: Int?
        var show = 0
        var width: CGFloat
        var prepared: MsgPrepared?
        var ahead: (index: Int, width: CGFloat, prepared: MsgPrepared)?
        var aheadAsk = 0
        var progress: MsgStoryProgress?
        var seenParts: [Int] = []
        var seenNow: [String] = []
        var watched = false
        var isUp = false
        var leaving = false
        var switching = false
        /// The part came back for another width than the window has now, and was asked for again once.
        var again = false
        /// The check of a story's parts that is going on: the answers still waited for, and whether all were good.
        var checksLeft = 0
        var checksGood = true

        init(_ request: MsgStoryRequest, scene: UIWindowScene, width: CGFloat) {
            self.request = request
            self.scene = scene
            at = request.start
            self.width = width
        }

        var story: MsgStory { request.stories[at] }
    }

    private weak var runtime: MsgRuntime?
    private let services: MsgServices
    private let ambient: MsgAmbient
    private let now: () -> Int
    let clock: MsgStoryClock
    private(set) var touch: MsgStoryTouch?
    var chrome: MsgStoryChrome?
    weak var listener: MsgStoryListener?
    /// Asked before a story opens (the organisation's switch for things that show over the app, the audience).
    var allowed: (() -> Bool)?
    /// A button or a tappable block was tapped and its action passed the check: carry it out, and answer whether
    /// the story closes. Nil: the runtime's performer runs it and the story closes.
    var onAction: ((MsgSafeAction, MsgRef, String) -> Bool)?
    /// Whether parts move on by themselves (nil: unless motion is reduced or a screen reader is on).
    var moves: (() -> Bool)?
    /// No part is prepared ahead of its turn.
    private(set) var lean: Bool

    private(set) var window: MsgOverlayWindow?
    private(set) var controller: MsgStoryController?
    private var playing: Playing?
    private var candidate: Playing?
    /// Counts what is being loaded: an answer that isn't the last one asked for is dropped.
    private var turn = 0
    private var shows = 0
    private var sceneToken: NSObjectProtocol?
    private weak var pressed: MsgBoxView?
    /// The finger that is down came in from the leading edge.
    private var fromEdge = false

    init(runtime: MsgRuntime, now: @escaping () -> Int = { Int(DispatchTime.now().uptimeNanoseconds / 1_000_000) },
         after: @escaping (Double, @escaping @MainActor @Sendable () -> Void) -> Void = { MsgMain.after($0, $1) }) {
        self.runtime = runtime
        services = runtime.services
        ambient = runtime.ambient
        self.now = now
        clock = MsgStoryClock(now: now, after: after)
        lean = ProcessInfo.processInfo.physicalMemory < 3 * 1024 * 1024 * 1024
        touch = MsgStoryTouch(after: after) { [weak self] in self?.moved($0) }
        clock.onEnd = { [weak self] in
            guard let self = self, let playing = self.playing else { return }
            self.forward(playing)
        }
        clock.onChange = { [weak self] in self?.tick() }
    }

    // MARK: State

    /// True from the moment a story is taken until it is gone.
    var isBusy: Bool { playing != nil || candidate != nil }
    var isOpen: Bool { playing != nil }
    /// The part that is up, as it was prepared (what a phone preview takes its picture of).
    var currentPrepared: MsgPrepared? { playing?.prepared }
    /// The story of the row and its part that are up.
    var position: (story: Int, part: Int)? { playing.map { ($0.at, $0.index) } }
    var holdsAhead: Bool { playing?.ahead != nil }
    var currentSurface: MsgSurfaceView? { controller?.surface }

    /// A story could open now.
    var canOpen: Bool {
        services.gate.mayDraw && !isBusy && !ambient.overlayIsOpen && !ambient.keyboardIsShowing && ambient.appIsActive && allowed?() != false
    }

    // MARK: Opening

    /// Takes a story to show. False: it can't be shown now, nothing happens and `onClosed` won't be called. True:
    /// its parts are checked and it comes up when its first part is ready, or `onClosed` says it is gone.
    @discardableResult
    func open(_ request: MsgStoryRequest) -> Bool {
        guard canOpen, request.stories.indices.contains(request.start) else { return false }
        let found = request.near?.window?.windowScene ?? MsgPresenter.window(key: true, front: true)?.windowScene
        guard let scene = found else {
            services.guardian.failed(.hostUnavailable, message: request.stories[request.start].ref, site: .storyOpen)
            return false
        }
        let width = MsgOverlayMetrics.contentWidth(.fullScreen, containerWidth: MsgOverlayHost.safeWidth(of: scene, nil))
        let taken = Playing(request, scene: scene, width: width)
        candidate = taken
        load(taken, request.start, nil)
        return true
    }

    /// Checks every part of story `at`, prepares its first and puts it up. `reason`: why the story that is up is
    /// left for it (nil: nothing is up yet).
    private func load(_ p: Playing, _ at: Int, _ reason: String?) {
        let story = p.request.stories[at]
        turn += 1
        let mine = turn
        guard !story.parts.isEmpty, story.parts.count <= MsgLimits.maxStoryParts else { return failed(p, reason) }
        clock.pause(MsgStoryPause.loading)
        p.checksLeft = story.parts.count
        p.checksGood = true
        let width = p.width
        for part in story.parts {
            part.prepare(width, false) { [weak self] checked in
                guard let self = self, self.turn == mine else { return }
                if checked == nil { p.checksGood = false }
                p.checksLeft -= 1
                guard p.checksLeft == 0 else { return }
                guard p.checksGood, self.services.gate.mayDraw else { return self.failed(p, reason) }
                story.parts[0].prepare(width, true) { [weak self] first in
                    guard let self = self, self.turn == mine else { return }
                    guard let first = first else { return self.failed(p, reason) }
                    self.mount(p, at, first, reason)
                }
            }
        }
    }

    private func failed(_ p: Playing, _ reason: String?) {
        if p.isUp {
            // The story to move to can't be shown. Going back, the one that is up stays; going on, the row is over
            guard reason == MsgStoryEnd.previous, p.switching else { return dismiss(reason == MsgStoryEnd.next ? MsgStoryEnd.end : MsgStoryEnd.gone) }
            p.switching = false
            return clock.resume(MsgStoryPause.loading)
        }
        guard candidate === p else { return }
        candidate = nil
        clock.stop()
        p.request.onClosed?(MsgStoryEnd.gone)
    }

    private func mount(_ p: Playing, _ at: Int, _ first: MsgPrepared, _ reason: String?) {
        let story = p.request.stories[at]
        if !p.isUp {
            guard candidate === p, let scene = p.scene, services.gate.mayDraw, !ambient.overlayIsOpen else { return failed(p, reason) }
            let made: Bool? = services.guardian.runTimed(.storyOpen, story.ref) {
                try MsgFault.hit(.storyOpen)
                let controller = MsgStoryController(host: self)
                let window = MsgOverlayWindow(windowScene: scene)
                window.windowLevel = UIWindow.Level.normal + 1
                window.backgroundColor = .clear
                window.rootViewController = controller
                window.frame = scene.coordinateSpace.bounds
                self.window = window
                self.controller = controller
                window.isHidden = false   // never key: the app keeps its first responder
                controller.view.layoutIfNeeded()
                return true
            }
            guard made == true, let controller = controller else {
                tearDown()
                return failed(p, reason)
            }
            candidate = nil
            playing = p
            p.isUp = true
            ambient.setOverlay(open: true, for: self)
            ambient.listen(self) { [weak self] in self?.ambientChanged() }
            sceneToken = NotificationCenter.default.addObserver(forName: UIScene.didDisconnectNotification, object: scene, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss(MsgStoryEnd.gone, animated: false) }
            }
            controller.setShown(false)
            UIView.animate(withDuration: 0.2) { controller.setShown(true) }
        } else if let reason = reason {
            told(p, reason)
        }
        guard let controller = controller else { return }
        p.switching = false
        p.at = at
        p.index = 0
        p.wanted = nil
        p.seenParts = []
        p.watched = false
        p.ahead = nil
        p.aheadAsk += 1
        shows += 1
        p.show = shows
        if !p.seenNow.has(story.ref.id) { p.seenNow.append(story.ref.id) }
        controller.clearChrome()
        p.progress = chrome?.decorate(controller.chromeView, story: story, controls: self)
        ambientChanged()
        arrive(p, 0, first, elapsed: 0)
    }

    // MARK: Parts

    /// Part `index` is ready: it replaces what is up, and its time starts with `elapsed` gone already.
    private func arrive(_ p: Playing, _ index: Int, _ prepared: MsgPrepared, elapsed: Int) {
        guard playing === p, !p.leaving, let runtime = runtime, let controller = controller, p.story.parts.indices.contains(index) else { return }
        let ref = p.story.ref
        let surface = runtime.makeSurface(prepared) { [weak self] box in self?.act(box, prepared) }
        let shown: Bool? = surface.flatMap { surface in
            services.guardian.runTimed(.storyPart, ref) {
                try MsgFault.hit(.storyPart)
                let fill = p.request.backdrop?(prepared) ?? prepared.surfaces.first?.fill(else: nil).map { UIColor(cgColor: $0.cgColor) }
                controller.show(surface, fill: fill ?? .systemBackground)
                return true
            }
        }
        guard shown == true else { return dismiss(MsgStoryEnd.gone) }
        let part = p.story.parts[index]
        // A question holds the part's time from its first touch; the thank-you then gets the part's whole time
        surface?.onHold = { [weak self] hold in
            guard let self = self, self.playing === p, p.index == index else { return }
            if !hold { self.clock.start(MsgStoryClock.duration(part.milliseconds)) }
            if hold { self.clock.pause(MsgStoryPause.answering) } else { self.clock.resume(MsgStoryPause.answering) }
        }
        p.index = index
        p.wanted = nil
        p.prepared = prepared
        let first = !p.seenParts.contains(index)
        if first { p.seenParts.append(index) }
        clock.start(MsgStoryClock.duration(part.milliseconds), elapsed: elapsed)
        clock.resume(MsgStoryPause.loading | MsgStoryPause.answering)
        listener?.storyPart(ref, show: p.show, partId: part.id, index: index, count: p.story.parts.count, first: first)
        UIAccessibility.post(notification: .screenChanged, argument: surface)
        // The window changed size while another story was being made ready: once more, for the size it has now
        let fits = abs((controller.surface?.bounds.width ?? p.width) - p.width) < 0.5
        if !fits, !p.again {
            p.again = true
            return redraw()
        }
        p.again = !fits
        preload(p)
    }

    /// Shows part `index` of the story that is up: the one prepared ahead when it is that one, else prepared now.
    private func go(_ p: Playing, _ index: Int, elapsed: Int = 0) {
        guard playing === p, !p.leaving, !p.switching, p.story.parts.indices.contains(index) else { return }
        clock.pause(MsgStoryPause.loading)
        turn += 1
        let mine = turn
        p.wanted = index
        p.aheadAsk += 1
        if let ahead = p.ahead, ahead.index == index, abs(ahead.width - p.width) < 0.5 {
            p.ahead = nil
            // Made a while ago: the crash note it was made under may be cleared, and it is drawn under one
            services.sentinel.willDraw()
            return arrive(p, index, ahead.prepared, elapsed: elapsed)
        }
        p.ahead = nil
        p.story.parts[index].prepare(p.width, true) { [weak self] got in
            guard let self = self, self.turn == mine, self.playing === p else { return }
            guard let got = got else { return self.dismiss(MsgStoryEnd.gone) }
            self.arrive(p, index, got, elapsed: elapsed)
        }
    }

    /// Prepares the next part while this one is up, so a tap finds it ready.
    private func preload(_ p: Playing) {
        let next = p.index + 1
        guard !lean, ambient.appIsActive, next < p.story.parts.count else { return }
        p.aheadAsk += 1
        let ask = p.aheadAsk, width = p.width
        p.story.parts[next].prepare(width, true) { [weak self] got in
            guard let self = self, self.playing === p, p.aheadAsk == ask, !p.leaving, !self.lean, let got = got else { return }
            p.ahead = (next, width, got)
            // (The crash note it was made under doesn't stand while it waits for its turn)
            self.runtime?.drawn()
        }
    }

    private func forward(_ p: Playing) {
        guard playing === p, !p.leaving, !p.switching else { return }
        let index = (p.wanted ?? p.index) + 1
        if index < p.story.parts.count { return go(p, index) }
        // (The last part is on its way up: the story is left from it, not before it was seen)
        guard p.wanted == nil else { return }
        p.watched = true
        // The next story of the row that the person hasn't seen; when there is none, the story closes
        let stories = p.request.stories
        var next = p.at + 1
        while next < stories.count, stories[next].seen || p.seenNow.has(stories[next].ref.id) { next += 1 }
        if next < stories.count { switchTo(p, next, MsgStoryEnd.next) } else { dismiss(MsgStoryEnd.end) }
    }

    private func backward(_ p: Playing) {
        guard playing === p, !p.leaving, !p.switching else { return }
        let index = (p.wanted ?? p.index) - 1
        if index >= 0 { return go(p, index) }
        // The first part of the first story starts again
        if p.at > 0 { switchTo(p, p.at - 1, MsgStoryEnd.previous) } else { go(p, 0) }
    }

    /// Opens story `at` of the row in place of the one that is up, which stays, its time standing still, until
    /// the other is ready.
    private func switchTo(_ p: Playing, _ at: Int, _ reason: String) {
        guard !p.leaving, !p.switching else { return }
        p.switching = true
        load(p, at, reason)
    }

    private func told(_ p: Playing, _ reason: String) {
        // (A story none of whose parts came up was never shown: nothing is told of it)
        guard p.story.parts.indices.contains(p.index), !p.seenParts.isEmpty else { return }
        listener?.storyLeft(p.story.ref, show: p.show, partId: p.story.parts[p.index].id, index: p.index, reason: reason, watched: p.watched)
    }

    private func tick() {
        guard let p = playing, !p.leaving else { return }
        p.progress?.part(p.index, of: p.story.parts.count, milliseconds: clock.durationMilliseconds, elapsed: clock.elapsedMilliseconds,
                         running: clock.isRunning)
    }

    // MARK: Buttons and taps

    /// A button or a tappable block of the part that is up was tapped: its action is checked again, as at every
    /// tap, and time stands still until the next touch.
    private func act(_ box: MsgBox, _ prepared: MsgPrepared) {
        guard let p = playing, !p.leaving, p.prepared === prepared, let runtime = runtime, services.gate.mayDraw,
              let spec = box.block.action ?? box.block.tap else { return }
        clock.pause(MsgStoryPause.action)
        let ref = p.story.ref
        services.guardian.run(.actionRun, ref) {
            let action = try MsgActionSafety.check(spec, policy: runtime.actionPolicy, values: prepared.values)
            let closes = action.target.kind == .close
            if let handler = onAction {
                guard handler(action, ref, box.id) else { return }
            } else if !closes {
                runtime.performer?.perform(action, message: ref, blockId: box.id)
            }
            dismiss(closes ? MsgStoryEnd.close : MsgStoryEnd.action)
        }
    }

    func next() {
        guard let p = playing else { return }
        clock.resume(MsgStoryPause.action)
        forward(p)
    }

    func previous() {
        guard let p = playing else { return }
        clock.resume(MsgStoryPause.action)
        backward(p)
    }

    func close() { dismiss(MsgStoryEnd.close) }

    // MARK: Touches

    /// A finger came down at `point` (in the story's window).
    func touchBegan(_ point: CGPoint) {
        guard let p = playing, !p.leaving, let controller = controller, let touch = touch else { return }
        let bounds = controller.view.bounds
        touch.width = Double(bounds.width)
        touch.height = Double(bounds.height)
        touch.isRTL = controller.isRTL
        // From the leading edge: a swipe back with no story before this one is the way out
        fromEdge = touch.isRTL ? point.x > bounds.width - 20 : point.x < 20
        let control = controller.surface.flatMap { $0.tappable(at: controller.view.convert(point, to: $0)) }
        pressed = control
        control?.isHighlighted = true
        touch.down(Double(point.x), Double(point.y), at: now(), onControl: control != nil)
    }

    func touchMoved(_ point: CGPoint) {
        touch?.move(Double(point.x), Double(point.y), canPull: (controller?.scroll.contentOffset.y ?? 0) <= 0.5)
    }

    func touchEnded(_ point: CGPoint) {
        touch?.up(Double(point.x), Double(point.y), at: now())
    }

    func touchCancelled() {
        touch?.cancel()
    }

    private func moved(_ move: MsgStoryMove) {
        guard let p = playing, !p.leaving else { return }
        switch move {
        case .hold(let down):
            if down { clock.pause(MsgStoryPause.hold) } else { clock.resume(MsgStoryPause.hold | MsgStoryPause.action) }
        case .tap(let forward):
            if forward { next() } else { previous() }
        case .act:
            pressed?.tapped()
        case .release:
            pressed?.isHighlighted = false
            pressed = nil
        case .pull(let distance):
            if distance > 0 {
                clock.pause(MsgStoryPause.drag)
                controller?.setPull(CGFloat(distance))
            } else {
                clock.resume(MsgStoryPause.drag)
                UIView.animate(withDuration: ambient.reduceMotion ? 0 : 0.2) { self.controller?.setPull(0) }
            }
        case .pulledAway:
            dismiss(MsgStoryEnd.swipe)
        case .side(let forward):
            if !forward {
                // (What the touch rules call a swipe back, and nothing else: not a pull, a hold or a scroll that drifted)
                if p.at > 0 { switchTo(p, p.at - 1, MsgStoryEnd.previous) } else if fromEdge { dismiss(MsgStoryEnd.back) }
            } else if p.at + 1 < p.request.stories.count {
                switchTo(p, p.at + 1, MsgStoryEnd.next)
            } else {
                dismiss(MsgStoryEnd.end)
            }
        }
    }

    // MARK: The phone around the story

    private func ambientChanged() {
        guard let p = playing, !p.leaving else { return }
        let auto = moves?() ?? !(ambient.reduceMotion || ambient.screenReader)
        clock.auto = auto
        p.progress?.assist(!auto)
        if ambient.appIsActive {
            clock.resume(MsgStoryPause.away)
        } else {
            clock.pause(MsgStoryPause.away)
            touch?.cancel()
            // Away, nothing is held ahead
            p.ahead = nil
            p.aheadAsk += 1
        }
        if ambient.keyboardIsShowing { clock.pause(MsgStoryPause.keyboard) } else { clock.resume(MsgStoryPause.keyboard) }
    }

    /// The phone said memory is low: nothing is held ahead from here on.
    func memoryWarning() {
        lean = true
        playing?.ahead = nil
        playing?.aheadAsk += 1
    }

    /// The story's window was laid out with a safe area `width` wide (a rotation, split view, a resized window).
    /// A part on the design frame is scaled at once; every part is then drawn again for the new size, off the
    /// main thread, with its time kept and standing still meanwhile.
    func laidOut(width: CGFloat) {
        guard let p = playing, p.isUp, !p.leaving else { return }
        let wanted = MsgOverlayMetrics.contentWidth(.fullScreen, containerWidth: width)
        guard abs(wanted - p.width) > 0.5 else { return }
        p.width = wanted
        controller?.surface?.rescale(toWidth: wanted)
        redraw()
    }

    /// Draws the part that is up again (another size, another text size, light or dark), after the layout pass
    /// that asked.
    func redraw() {
        guard let p = playing, p.isUp, !p.leaving else { return }
        p.ahead = nil
        p.aheadAsk += 1
        clock.pause(MsgStoryPause.loading)
        let width = p.width
        MsgMain.async { [weak self] in
            guard let self = self, self.playing === p, !p.leaving, !p.switching, abs(p.width - width) < 0.5 else { return }
            if let wanted = p.wanted { self.go(p, wanted) } else { self.go(p, p.index, elapsed: self.clock.elapsedMilliseconds) }
        }
    }

    // MARK: Closing

    /// Closes the story (or gives up one that isn't up yet). `onClosed` hears the reason.
    func dismiss(_ reason: String, animated: Bool = true) {
        turn += 1
        if let waiting = candidate {
            candidate = nil
            clock.stop()
            tearDown()
            return waiting.request.onClosed?(reason) ?? ()
        }
        guard let p = playing, !p.leaving else { return }
        p.leaving = true
        touch?.cancel()
        clock.stop()
        told(p, reason)
        // A story that is leaving takes no more touches: the app underneath is never held by it
        window?.isUserInteractionEnabled = false
        let finish: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self = self, self.playing === p else { return }
            self.tearDown()
            p.request.onClosed?(reason)
        }
        guard animated, reason != MsgStoryEnd.gone, window?.windowScene != nil, let controller = controller else { return finish() }
        UIView.animate(withDuration: 0.18, animations: { controller.setShown(false) }, completion: { _ in finish() })
        MsgMain.after(0.3, finish)
    }

    private func tearDown() {
        if let token = sceneToken { NotificationCenter.default.removeObserver(token) }
        sceneToken = nil
        ambient.stopListening(self)
        controller?.uninstall()
        window?.isHidden = true
        window?.rootViewController = nil
        window?.windowScene = nil
        window = nil
        controller = nil
        pressed = nil
        let wasUp = playing != nil
        playing = nil
        ambient.setOverlay(open: false, for: self)
        if wasUp { UIAccessibility.post(notification: .screenChanged, argument: nil) }
    }
}

/// A view that takes no touches itself: only what is put into it does.
@MainActor
final class MsgPassView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// The story's screen: the colour around the part, the part itself (scrolling when it is taller than the window),
/// and over it the chrome with the close button.
@MainActor
final class MsgStoryController: UIViewController {
    private weak var host: MsgStoryHost?
    /// Darkens the app behind a story that is being pulled away.
    let shade = UIView()
    /// Everything of the story: it moves as one when pulled.
    let frameView = UIView()
    let scroll = UIScrollView()
    /// **Extension point.** Where the chrome is drawn, over the part.
    let chromeView = MsgPassView()
    let closeButton = MsgCloseButton()
    private(set) var surface: MsgSurfaceView?
    private var pull: CGFloat = 0

    init(host: MsgStoryHost) {
        self.host = host
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var isRTL: Bool { UIView.userInterfaceLayoutDirection(for: view.semanticContentAttribute) == .rightToLeft }

    override func loadView() {
        let root = UIView()
        root.backgroundColor = .clear
        shade.backgroundColor = .black
        root.addSubview(shade)
        frameView.clipsToBounds = true
        frameView.accessibilityViewIsModal = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.bounces = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.scrollsToTop = false
        frameView.addSubview(scroll)
        frameView.addSubview(chromeView)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        chromeView.addSubview(closeButton)
        root.addSubview(frameView)
        view = root
        // One recognizer follows the finger from the moment it is down; what the finger means is worked out from
        // its positions. The part's own scrolling goes on beside it
        let press = UILongPressGestureRecognizer(target: self, action: #selector(touched(_:)))
        press.minimumPressDuration = 0
        press.allowableMovement = .greatestFiniteMagnitude
        press.cancelsTouchesInView = false
        _ = press.perform(#selector(setter: UIGestureRecognizer.delegate), with: self)
        frameView.addGestureRecognizer(press)
    }

    // MARK: Content

    func show(_ surface: MsgSurfaceView, fill: UIColor) {
        loadViewIfNeeded()
        self.surface?.removeFromSuperview()
        self.surface = surface
        // The story takes the touches and finds the button or the tappable block under each
        surface.isUserInteractionEnabled = false
        frameView.backgroundColor = fill
        scroll.contentOffset = .zero
        scroll.addSubview(surface)
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    /// Takes out what the last story's chrome put in (the close button stays).
    func clearChrome() {
        for view in chromeView.subviews where view !== closeButton { view.removeFromSuperview() }
    }

    func uninstall() {
        surface?.removeFromSuperview()
        surface = nil
        host = nil
    }

    // MARK: Layout

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if MsgRuntime.restyles(traitCollection, from: previous) { host?.redraw() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let bounds = view.bounds, safe = view.safeAreaInsets
        let width = max(0, bounds.width - safe.left - safe.right)
        host?.laidOut(width: width)
        shade.frame = bounds
        let saved = frameView.transform
        frameView.transform = .identity
        frameView.frame = bounds
        chromeView.frame = frameView.bounds
        scroll.frame = CGRect(x: safe.left, y: safe.top, width: width, height: max(0, bounds.height - safe.top - safe.bottom))
        if let surface = surface {
            // In the middle of its column, from the top; taller than the window, it scrolls
            let content = MsgGeometry.clean(surface.bounds.size)
            surface.frame = CGRect(origin: CGPoint(x: (scroll.bounds.width - content.width) / 2, y: 0), size: content)
            scroll.contentSize = CGSize(width: scroll.bounds.width, height: content.height)
            scroll.isScrollEnabled = MsgScreen.scrolls(Double(content.height), most: Double(scroll.bounds.height))
        }
        let side = MsgOverlayMetrics.closeSize
        let inset = MsgOverlayMetrics.closeTrailing
        closeButton.frame = CGRect(x: isRTL ? safe.left + inset : bounds.width - safe.right - inset - side, y: safe.top + MsgOverlayMetrics.closeTop,
                                   width: side, height: side)
        frameView.transform = saved
    }

    // MARK: Showing, hiding, pulling

    func setShown(_ shown: Bool) {
        frameView.alpha = shown ? 1 : 0
        shade.alpha = shown ? 1 : 0
        if shown, pull == 0 { frameView.transform = .identity }
    }

    func setPull(_ distance: CGFloat) {
        pull = max(0, MsgGeometry.clean(distance))
        frameView.transform = CGAffineTransform(translationX: 0, y: pull)
        shade.alpha = 1 - min(1, pull / max(1, view.bounds.height))
    }

    @objc private func closeTapped() { host?.close() }

    @objc private func touched(_ press: UILongPressGestureRecognizer) {
        let point = press.location(in: view)
        switch press.state {
        case .began: host?.touchBegan(point)
        case .changed: host?.touchMoved(point)
        case .ended: host?.touchEnded(point)
        default: host?.touchCancelled()
        }
    }

    /// A touch on a control of the chrome (the close button, next and back) is that control's alone.
    @objc(gestureRecognizer:shouldReceiveTouch:)
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var view = touch.view
        while let current = view, current !== chromeView {
            if current is UIControl { return false }
            view = current.superview
        }
        return true
    }

    @objc(gestureRecognizer:shouldRecognizeSimultaneouslyWithGestureRecognizer:)
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        true
    }

    override func accessibilityPerformEscape() -> Bool {
        guard let host = host, host.isOpen else { return false }
        host.dismiss(MsgStoryEnd.back)
        return true
    }

    // MARK: The app stays in charge of the screen

    private var appController: UIViewController? { MsgOverlayController.appController(of: view.window?.windowScene) }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        appController?.supportedInterfaceOrientations ?? .all
    }

    override var preferredStatusBarStyle: UIStatusBarStyle {
        let top = appController
        return (top?.childForStatusBarStyle ?? top)?.preferredStatusBarStyle ?? .default
    }

    override var prefersStatusBarHidden: Bool {
        let top = appController
        return (top?.childForStatusBarHidden ?? top)?.prefersStatusBarHidden ?? false
    }

    override var prefersHomeIndicatorAutoHidden: Bool { appController?.prefersHomeIndicatorAutoHidden ?? false }
}
