import UIKit

/// What is going on around the messages: whether the app is active, whether a pop-up message is open, the
/// accessibility settings, the keyboard, memory warnings. One instance, created with the runtime; everything that
/// has to pause, resume or let go listens here, so no view sets up notifications of its own.
///
/// Listeners are held weakly through their owner: a view that goes away stops being called, and nothing here
/// keeps a view alive.
@MainActor
final class MsgAmbient {
    private struct Listener {
        weak var owner: AnyObject?
        let call: () -> Void
    }

    private(set) var appIsActive: Bool
    /// The keyboard's frame in screen coordinates while it is showing.
    private(set) var keyboardFrame: CGRect?
    /// A bottom sheet, dialog or full-screen message is open (in any scene).
    var overlayIsOpen: Bool { !openOverlays.isEmpty }
    /// (Each host by its identity, as text)
    private var openOverlays: [String] = []

    /// An overlay host opened or closed its overlay. Each host is counted on its own, so one scene closing its
    /// overlay doesn't hide that another scene still shows one.
    func setOverlay(open: Bool, for host: AnyObject) {
        let was = overlayIsOpen
        let id = String(UInt(bitPattern: ObjectIdentifier(host)))
        if let index = openOverlays.firstIndex(of: id) {
            if !open { openOverlays.remove(at: index) }
        } else if open {
            openOverlays.append(id)
        }
        if overlayIsOpen != was { changed() }
    }
    /// The phone warned that memory is low.
    var onMemoryWarning: (() -> Void)?
    /// The app left the foreground / came back.
    var onBackground: (() -> Void)?
    var onForeground: (() -> Void)?

    private var listeners: [Listener] = []
    private var tokens = ContiguousArray<NSObjectProtocol>()

    init() {
        appIsActive = UIApplication.shared.applicationState == .active
        let center = NotificationCenter.default
        func observe(_ name: Notification.Name, _ handler: @escaping @MainActor @Sendable (MsgAmbient, Notification) -> Void) {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let sent = MsgNote(note)   // delivered on the main queue, used on the main actor
                MainActor.assumeIsolated {
                    guard let self = self else { return }
                    handler(self, sent.note)
                }
            })
        }
        observe(UIApplication.didBecomeActiveNotification) { me, _ in me.appIsActive = true; me.changed() }
        observe(UIApplication.willResignActiveNotification) { me, _ in me.appIsActive = false; me.changed() }
        observe(UIApplication.didEnterBackgroundNotification) { me, _ in me.appIsActive = false; me.changed(); me.onBackground?() }
        observe(UIApplication.willEnterForegroundNotification) { me, _ in me.onForeground?() }
        observe(UIApplication.didReceiveMemoryWarningNotification) { me, _ in me.onMemoryWarning?() }
        observe(UIAccessibility.reduceMotionStatusDidChangeNotification) { me, _ in me.changed() }
        observe(UIAccessibility.voiceOverStatusDidChangeNotification) { me, _ in me.changed() }
        observe(UIAccessibility.switchControlStatusDidChangeNotification) { me, _ in me.changed() }
        observe(UIAccessibility.elementFocusedNotification) { me, _ in me.changed() }
        observe(UIResponder.keyboardWillChangeFrameNotification) { me, note in me.keyboard(note, hidden: false) }
        observe(UIResponder.keyboardWillHideNotification) { me, note in me.keyboard(note, hidden: true) }
    }

    /// Stops observing. The runtime's instance lives as long as the app; tests call this when they are done.
    func invalidate() {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
        tokens.removeAll()
        listeners.removeAll()
    }

    var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }
    /// A screen reader or Switch Control is running, or a keyboard (Full Keyboard Access) or another assistive
    /// technology has its focus on something in the app: nothing moves by itself under that focus.
    var screenReader: Bool {
        UIAccessibility.isVoiceOverRunning || UIAccessibility.isSwitchControlRunning || UIAccessibility.focusedElement(using: nil) != nil
    }
    var keyboardIsShowing: Bool { keyboardFrame != nil }

    /// Calls `change` whenever anything here changes, for as long as `owner` lives.
    func listen(_ owner: AnyObject, _ change: @escaping () -> Void) {
        drop(nil)
        listeners.append(Listener(owner: owner, call: change))
    }

    func stopListening(_ owner: AnyObject) {
        drop(owner)
    }

    /// Forgets the listeners whose owner is gone, and `owner`'s.
    private func drop(_ owner: AnyObject?) {
        var kept: [Listener] = []
        for listener in listeners {
            if let alive = listener.owner, alive !== owner { kept.append(listener) }
        }
        listeners = kept
    }

    /// How long and how the keyboard moves (so an overlay can move with it).
    private(set) var keyboardAnimation: (duration: Double, options: UIView.AnimationOptions) = (0.25, [.curveEaseInOut])

    private func keyboard(_ note: Notification, hidden: Bool) {
        let info = note.userInfo
        let frame = (info?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
        let screen = UIScreen.main.bounds
        if hidden || frame == nil || frame.map({ $0.minY >= screen.maxY || $0.height < 1 }) == true {
            keyboardFrame = nil
        } else {
            keyboardFrame = frame
        }
        let duration = (info?[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
        let curve = (info?[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue ?? 0
        keyboardAnimation = (duration, UIView.AnimationOptions(rawValue: curve << 16))
        changed()
    }

    private func changed() {
        drop(nil)
        for listener in listeners { listener.call() }
    }
}

/// A notification on its way from the main queue to main-actor code.
private struct MsgNote: @unchecked Sendable {
    let note: Notification
    init(_ note: Notification) { self.note = note }
}

/// Tells a view when the share of it that is on screen may have changed, without any timer: it watches the scroll
/// views the view sits in, and is told when the view enters or leaves a window.
@MainActor
final class MsgVisibilityWatcher {
    private weak var view: UIView?
    private var observations = ContiguousArray<NSKeyValueObservation>()
    private var scheduled = false
    private let change: () -> Void

    init(view: UIView, change: @escaping () -> Void) {
        self.view = view
        self.change = change
    }

    /// Call from the view's `didMoveToWindow`.
    func windowChanged() {
        observations.forEach { $0.invalidate() }
        observations.removeAll()
        guard let view = view, view.window != nil else { return change() }
        var ancestor = view.superview
        while let current = ancestor {
            if let scroll = current as? UIScrollView {
                observations.append(scroll.observe(\.contentOffset) { [weak self] _, _ in
                    MainActor.assumeIsolated { self?.schedule() }
                })
            }
            ancestor = current.superview
        }
        schedule()
    }

    /// At most one check per turn of the run loop, however often a scroll view moves.
    private func schedule() {
        guard !scheduled else { return }
        scheduled = true
        MsgMain.async { [weak self] in
            self?.scheduled = false
            self?.change()
        }
    }

    func stop() {
        observations.forEach { $0.invalidate() }
        observations.removeAll()
    }
}
