import UIKit

/// What has been counted while one message is showing in one spot.
///
/// A showing lasts from the moment a message appears in a place (or pops up) until another message takes its place
/// or it goes away. However often it is drawn again in between (a new width, a rotation of the phone, another
/// language, another theme, a countdown that ended), its view is counted once and each of its slides once: views
/// are what is billed, so a redraw must never add one.
@MainActor
final class MsgShowing {
    /// The message showing (for a rotating place, the place's carousel).
    let id: String
    private var counted: [String] = []

    init(id: String) {
        self.id = id
    }

    /// True when `what` was counted in this showing: "" is the message's own view, anything else a slide (or,
    /// in a rotating place, a message of the carousel).
    func has(_ what: String) -> Bool { counted.has(what) }

    /// Notes `what` as counted. True the first time only.
    func take(_ what: String) -> Bool {
        if counted.has(what) { return false }
        counted.append(what)
        return true
    }
}

/// Counts a view the way billing defines it: on screen for at least one second with at least half of it
/// visible, once per showing (``MsgShowing``). A carousel counts one view per showing, however many slides are
/// seen, and each slide's own view (a second as the slide in front) is reported separately, once.
///
/// The second is a full second by the clock, and it never starts early: not while the message is still arriving
/// (a place opening, a pop-up sliding in), and not for a message in the app's screen while one of the module's
/// own pop-ups is up over it. It starts again from nothing whenever the message stops being half visible.
///
/// No timer runs while the message is off screen: the tracker is told when its view enters or leaves a window,
/// when an enclosing scroll view moves, when a pop-up opens or closes and when the app becomes active or not, and
/// only then starts or stops its one-second wait.
@MainActor
final class MsgViewTracker {
    static let seconds = 1.0
    static let share: CGFloat = 0.5
    /// How long a message takes to arrive (a place opens over a quarter of a second, a pop-up slides in). Nothing
    /// is looked at, and so nothing counted, before that.
    static let arrivalSeconds = MsgPlaceView.animationSeconds + 0.1

    private weak var view: UIView?
    private let ambient: MsgAmbient
    private let probe = MsgWindowProbe()
    private var watcher: MsgVisibilityWatcher?
    private var timer: Timer?
    private var slideTimer: Timer?
    private let showing: MsgShowing
    /// What each slide is counted as: its slide id (or, in a rotating place, its message). Positions stand in
    /// when none are given.
    var slideKeys: [String] = []
    private var page = 0
    /// The view counted (`visible_percent` as a whole number).
    var onView: ((Int) -> Void)?
    /// A carousel slide was on screen for a second.
    var onSlideView: ((Int) -> Void)?
    /// The message is in a screen that isn't the current one (a host keeps the screens beneath it in the window):
    /// it isn't seen there, whatever the window says.
    var isOffScreen = false
    /// Overlays are on screen once shown (their window is above the app's).
    var hasCounted: Bool { showing.has("") }

    init(view: UIView, ambient: MsgAmbient, showing: MsgShowing) {
        self.view = view
        self.ambient = ambient
        self.showing = showing
        view.addSubview(probe)
        probe.onWindowChange = { [weak self] in self?.watcher?.windowChanged() }
        ambient.listen(self) { [weak self] in self?.check() }
        MsgMain.after(Self.arrivalSeconds) { [weak self] in self?.start() }
    }

    /// The message has arrived: watch what can hide it (its window, the scroll views around it) and look for the
    /// first time.
    private func start() {
        guard watcher == nil, probe.superview != nil else { return }   // stopped meanwhile
        let made = MsgVisibilityWatcher(view: probe) { [weak self] in self?.check() }
        watcher = made
        made.windowChanged()
    }

    /// The carousel moved to `page`.
    func pageChanged(_ page: Int) {
        self.page = page
        slideTimer?.invalidate()
        slideTimer = nil
        check()
    }

    func stop() {
        timer?.invalidate()
        slideTimer?.invalidate()
        timer = nil
        slideTimer = nil
        watcher?.stop()
        watcher = nil
        ambient.stopListening(self)
        probe.removeFromSuperview()
    }

    /// How much of the message is seen now: nothing before it has arrived, in an app that isn't active, or (for a
    /// message in the app's own screen) under one of the module's pop-ups.
    var visibleShare: CGFloat {
        guard let view = view, watcher != nil, ambient.appIsActive, !isOffScreen else { return 0 }
        if ambient.overlayIsOpen, !(view.window is MsgOverlayWindow) { return 0 }
        return MsgVisibility.fraction(of: view)
    }

    /// Something of the app's is in front of the message (``MsgVisibility/isCovered(_:)``): it isn't seen.
    private var isCovered: Bool { view.map(MsgVisibility.isCovered) ?? true }
    private var startedCovered = false

    /// Something changed: start or stop the one-second waits.
    func check() {
        let visible = visibleShare >= Self.share
        if !visible {
            timer?.invalidate()
            slideTimer?.invalidate()
            timer = nil
            slideTimer = nil
            return
        }
        // (Whether something covers the message is looked at when a second starts and when it is up, not at
        // every step of a scroll. A second that started or ended under a cover counts nothing, and the next one
        // starts: nothing tells when a cover goes)
        if !showing.has(""), timer == nil {
            startedCovered = isCovered
            timer = wait { [weak self] in self?.fire() }
        }
        if onSlideView != nil, !showing.has(slideKey(page)), slideTimer == nil {
            let current = page
            slideTimer = wait { [weak self] in self?.fireSlide(current) }
        }
    }

    private func wait(_ body: @escaping @MainActor @Sendable () -> Void) -> Timer {
        let made = Timer(timeInterval: Self.seconds, repeats: false) { _ in MainActor.assumeIsolated(body) }
        RunLoop.main.add(made, forMode: .common)
        return made
    }

    /// The second is up (tests call this instead of waiting).
    func fire() {
        timer = nil
        let share = visibleShare
        guard share >= Self.share else { return }
        guard !startedCovered, !isCovered else { return check() }
        guard showing.take("") else { return }
        onView?(Int((share * 100).rounded()))
    }

    func fireSlide(_ index: Int) {
        slideTimer = nil
        guard index == page, visibleShare >= Self.share, !isCovered, showing.take(slideKey(index)) else { return check() }
        onSlideView?(index)
    }

    private func slideKey(_ index: Int) -> String {
        index >= 0 && index < slideKeys.count ? slideKeys[index] : "#" + String(index)
    }
}
