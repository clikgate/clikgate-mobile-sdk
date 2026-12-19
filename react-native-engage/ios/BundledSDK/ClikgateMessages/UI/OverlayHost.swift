import UIKit

enum MsgOverlayStyle: Sendable {
    case sheet, dialog, fullScreen

    init?(_ format: MsgFormat) {
        switch format {
        case .bottomSheet: self = .sheet
        case .dialog: self = .dialog
        case .fullScreen: self = .fullScreen
        default: return nil
        }
    }
}

/// How an overlay was closed (the `inapp_dismiss` event says which).
enum MsgDismissCause: Int, Sendable {
    case closeButton
    case tapOutside
    case swipe
    /// The edge swipe on a full-screen message, or the screen reader's escape gesture.
    case back
    /// A button's action closed it.
    case action
    /// The scene went away, or the message module was switched off.
    case hostGone
    /// The content couldn't be laid out again for a new size.
    case failure

    /// The cause as the `inapp_dismiss` event names it.
    var name: String { MsgWords.word(rawValue, in: "close_button tap_outside swipe back action host_gone failure") }
}

/// Sizes of the overlay formats, the same numbers the previews are drawn with.
enum MsgOverlayMetrics {
    static let dialogMargin = CGFloat(MsgScreen.dialogMargin)
    static let sheetCorner: CGFloat = 16
    static let closeSize: CGFloat = 32
    static let closeTop: CGFloat = 8
    static let closeTrailing: CGFloat = 12
    static let handleSize = CGSize(width: 36, height: 5)
    static let minTouch: CGFloat = 44

    /// The width a message of `style` gets in a window whose safe area is `containerWidth` wide: a dialog at most
    /// 480 points and 24 from each edge, a sheet at most 640, a full-screen message a column of at most 600 (a
    /// design frame narrower than that is centred in it).
    static func contentWidth(_ style: MsgOverlayStyle, containerWidth: CGFloat) -> CGFloat {
        let format: MsgFormat = style == .dialog ? .dialog : style == .sheet ? .bottomSheet : .fullScreen
        return max(1, CGFloat(MsgScreen.column(format, space: Double(containerWidth))))
    }
}

/// What to show over the screen.
@MainActor
final class MsgOverlayRequest {
    let style: MsgOverlayStyle
    let message: MsgRef
    let rules: MsgDismissRules
    /// The message, built for ``MsgOverlayMetrics/contentWidth(_:containerWidth:)``.
    var surface: MsgSurfaceView
    /// Colour behind the message inside a sheet or a full-screen message (so it reaches the screen's edges).
    let backdrop: UIColor?
    /// A new surface for another width (rotation, split view). Design-frame surfaces are scaled and never ask.
    /// Answer nil when it can't be made: the overlay then closes.
    var relayout: ((CGFloat, @escaping (MsgSurfaceView?) -> Void) -> Void)?
    /// The overlay is gone. Called exactly once.
    let onDismiss: (MsgDismissCause) -> Void

    init(style: MsgOverlayStyle, message: MsgRef, rules: MsgDismissRules, surface: MsgSurfaceView, backdrop: UIColor? = nil,
         onDismiss: @escaping (MsgDismissCause) -> Void) {
        self.style = style
        self.message = message
        self.rules = rules
        self.surface = surface
        self.backdrop = backdrop
        self.onDismiss = onDismiss
    }
}

/// The window overlays are shown in. Its own class so the rest of the SDK (and tests) can tell it apart.
final class MsgOverlayWindow: UIWindow {}

/// Shows bottom sheets, dialogs and full-screen messages over one scene of the app.
///
/// **Its own window.** The overlay lives in a window of its own above the app's, in the same scene. Nothing is
/// added to the app's view controllers and nothing is presented from them, so the app can keep presenting and
/// dismissing its own screens underneath, and removing the overlay never leaves anything behind. The window exists
/// only while an overlay is showing and never becomes the key window, so the app keeps its first responder and
/// its keyboard.
///
/// **The app stays in charge of the screen.** Rotation, the status bar and the home indicator follow the app's
/// own top view controller.
///
/// **Ways out.** The close button (always there on a full-screen message), a tap outside and a swipe down where
/// the message allows them, an edge swipe on a full-screen message, and the screen reader's escape gesture.
///
/// **Sizes.** Rotation, split view and Slide Over on iPad just change the container's size: a design-frame message
/// is scaled to the new width at once; a Match my app message is laid out again off the main thread and swapped
/// in when ready. The keyboard pushes a sheet up and re-centres a dialog; nothing is shown while it is up.
///
/// **Extension point.** The format code calls ``present(_:)`` with a built surface and gets `onDismiss`; chrome
/// colours can be restyled through ``closeButton`` and ``handle`` after presenting.
@MainActor
final class MsgOverlayHost {
    private enum Phase { case idle, presenting, presented, dismissing }

    /// The scene this host shows in. Nil once that scene no longer exists.
    private(set) weak var scene: UIWindowScene?
    private let ambient: MsgAmbient
    private let guardian: MsgGuard
    private var phase = Phase.idle
    private(set) var window: MsgOverlayWindow?
    private(set) var controller: MsgOverlayController?
    private var request: MsgOverlayRequest?
    private(set) var animator: UIViewPropertyAnimator?
    private var sceneToken: NSObjectProtocol?
    private var pendingWidth: CGFloat?
    /// Counts the new drawings asked for, so only the latest one is put in.
    private var asked = 0

    init(scene: UIWindowScene, ambient: MsgAmbient, guardian: MsgGuard) {
        self.scene = scene
        self.ambient = ambient
        self.guardian = guardian
    }

    var isPresenting: Bool { phase != .idle }

    /// The message showing now.
    var currentMessage: MsgRef? { request?.message }

    /// False when an overlay shouldn't start now: one is already up, the scene isn't in front, or the person is
    /// typing (the keyboard is showing).
    var canPresent: Bool {
        phase == .idle && sceneIsInFront && !ambient.keyboardIsShowing
    }

    /// The scene is in the foreground and active. An app that doesn't use scenes has one implicit scene that
    /// isn't among the connected ones; then the app's own state is the one to follow.
    private var sceneIsInFront: Bool {
        guard let scene = scene else { return false }
        if scene.activationState == .foregroundActive { return true }
        return MsgPresenter.scenes()?.contains(scene) != true && scene.activationState != .background && ambient.appIsActive
    }

    /// The width to build a message of `style` for, in this scene as it is now.
    func contentWidth(for style: MsgOverlayStyle) -> CGFloat {
        MsgOverlayMetrics.contentWidth(style, containerWidth: Self.safeWidth(of: scene, controller?.view))
    }

    /// The width of the safe area of a pop-up's window: `view`'s once it is up; before, the scene's, less what the
    /// app's widest window keeps clear at its sides.
    static func safeWidth(of scene: UIWindowScene?, _ view: UIView?) -> CGFloat {
        if let view = view { return max(0, view.bounds.width - view.safeAreaInsets.left - view.safeAreaInsets.right) }
        var widest: UIWindow?
        for window in scene?.windows ?? [] where !(window is MsgOverlayWindow) && !window.isHidden && window.bounds.width > widest?.bounds.width ?? 0 {
            widest = window
        }
        let safe = widest?.safeAreaInsets ?? .zero
        return max(0, (scene?.coordinateSpace.bounds.width ?? 0) - safe.left - safe.right)
    }

    // MARK: Presenting

    /// Shows the overlay. False when it can't be shown now (see ``canPresent``); `onDismiss` isn't called then.
    @discardableResult
    func present(_ request: MsgOverlayRequest, animated: Bool = true) -> Bool {
        guard canPresent, let scene = scene else { return false }
        let shown: Bool? = guardian.runTimed(.overlayPresent, request.message) {
            let controller = MsgOverlayController(host: self, style: request.style, rules: request.rules)
            let window = MsgOverlayWindow(windowScene: scene)
            window.windowLevel = UIWindow.Level.normal + 1
            window.backgroundColor = .clear
            window.rootViewController = controller
            window.frame = scene.coordinateSpace.bounds
            self.window = window
            self.controller = controller
            self.request = request
            controller.install(request.surface, backdrop: request.backdrop)
            window.isHidden = false   // never key: the app keeps its first responder
            controller.view.layoutIfNeeded()
            return true
        }
        guard shown == true, let controller = controller else {
            tearDown()
            return false
        }
        phase = .presenting
        ambient.setOverlay(open: true, for: self)
        ambient.listen(self) { [weak self] in self?.ambientChanged() }
        sceneToken = NotificationCenter.default.addObserver(forName: UIScene.didDisconnectNotification, object: scene, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sceneDisconnected() }
        }
        let moves = animated && !ambient.reduceMotion
        controller.fadeOnly = !moves
        controller.setShown(false)
        run(duration: moves ? 0.32 : (animated ? 0.15 : 0), spring: moves, fadeOnly: !moves, { controller.setShown(true) }) { [weak self] in
            guard let self = self, self.phase == .presenting, self.controller === controller else { return }
            controller.setShown(true)   // where it belongs, whatever became of the animation
            self.phase = .presented
            UIAccessibility.post(notification: .screenChanged, argument: controller.card)
        }
        return true
    }

    /// The scene is going away: the overlay goes with it, at once.
    func sceneDisconnected() {
        dismiss(.hostGone, animated: false)
    }

    /// Closes the overlay. Safe to call at any time, from any state, more than once.
    func dismiss(_ cause: MsgDismissCause, animated: Bool = true) {
        guard phase == .presenting || phase == .presented, let controller = controller else { return }
        animator?.stopAnimation(true)
        animator = nil
        phase = .dismissing
        // A pop-up that is leaving takes no more touches: the app underneath is never held by it
        window?.isUserInteractionEnabled = false
        let finish: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self = self, self.phase == .dismissing, self.controller === controller else { return }
            let done = self.request?.onDismiss
            self.tearDown()
            done?(cause)
        }
        let gone = cause == .hostGone || window?.windowScene == nil
        guard animated, !gone else { return finish() }
        let moves = !ambient.reduceMotion
        run(duration: moves ? 0.24 : 0.12, spring: false, fadeOnly: !moves, { controller.setShown(false) }, completion: finish)
    }

    /// Removes the window and lets go of everything, without animation and without calling `onDismiss`.
    func tearDown() {
        animator?.stopAnimation(true)
        animator = nil
        if let token = sceneToken { NotificationCenter.default.removeObserver(token) }
        sceneToken = nil
        ambient.stopListening(self)
        controller?.uninstall()
        window?.isHidden = true
        window?.rootViewController = nil
        window?.windowScene = nil
        window = nil
        controller = nil
        request = nil
        pendingWidth = nil
        let wasOpen = phase != .idle
        phase = .idle
        ambient.setOverlay(open: false, for: self)
        if wasOpen { UIAccessibility.post(notification: .screenChanged, argument: nil) }
    }

    /// Animates, then calls `completion`. Nothing depends on the animation ending: an animation that is cancelled
    /// (the app left the front, something stopped it) never says so, so `completion` is also called a moment after
    /// the time the animation takes. It checks for itself that it still applies, and so may be called twice.
    private func run(duration: Double, spring: Bool, fadeOnly: Bool, _ animations: @escaping () -> Void,
                     completion: @escaping @MainActor @Sendable () -> Void) {
        guard duration > 0 else {
            animations()
            return completion()
        }
        controller?.fadeOnly = fadeOnly
        let made = spring
            ? UIViewPropertyAnimator(duration: duration, dampingRatio: 0.92, animations: animations)
            : UIViewPropertyAnimator(duration: duration, curve: .easeOut, animations: animations)
        made.addCompletion { [weak self] _ in
            if self?.animator === made { self?.animator = nil }
            completion()
        }
        animator = made
        made.startAnimation()
        MsgMain.after(duration + 0.1, completion)
    }

    // MARK: Size, keyboard, content

    /// The container changed size (rotation, split view) or was laid out: make the content fit its width.
    /// `again`: the text size or light and dark changed, and the message is drawn again whatever its width (the
    /// same showing: the card and what counts it stay).
    func containerLaidOut(width: CGFloat, again: Bool) {
        guard phase != .idle, phase != .dismissing, let request = request, let controller = controller else { return }
        let wanted = MsgOverlayMetrics.contentWidth(request.style, containerWidth: width)
        guard let surface = controller.surface, again || abs(surface.bounds.width - wanted) > 0.5 else { return }
        if surface.surface.mode.usesDesignFrame, !again {
            surface.rescale(toWidth: wanted)
            controller.view.setNeedsLayout()
            return
        }
        guard again || pendingWidth.map({ abs($0 - wanted) > 0.5 }) ?? true else { return }   // already asked for this width
        pendingWidth = wanted
        guard let relayout = request.relayout else {
            if again { return }   // it stays as it is
            // This is the pop-up's own layout pass: it is taken down after the pass, never inside it
            return MsgMain.async { [weak self] in self?.dismiss(.failure, animated: false) }
        }
        asked += 1
        let ask = asked
        relayout(wanted) { [weak self] replacement in
            guard let self = self, self.asked == ask, self.phase == .presenting || self.phase == .presented else { return }
            self.pendingWidth = nil
            guard let replacement = replacement else { return self.dismiss(.failure, animated: false) }
            let swapped: Bool? = self.guardian.runTimed(.overlayLayout, request.message) {
                self.controller?.replaceSurface(replacement)
                return true
            }
            if swapped != true { self.dismiss(.failure, animated: false) }
        }
    }

    private func ambientChanged() {
        guard let controller = controller, phase == .presenting || phase == .presented else { return }
        let overlap = keyboardOverlap()
        guard abs(overlap - controller.keyboardOverlap) > 0.5 else { return }
        controller.keyboardOverlap = overlap
        let motion = ambient.keyboardAnimation
        UIView.animate(withDuration: ambient.reduceMotion ? 0 : motion.duration, delay: 0,
                       options: [motion.options, .beginFromCurrentState, .allowUserInteraction]) {
            controller.view.setNeedsLayout()
            controller.view.layoutIfNeeded()
        }
    }

    /// How much of the overlay's window the keyboard covers at the bottom.
    private func keyboardOverlap() -> CGFloat {
        guard let frame = ambient.keyboardFrame, let window = window else { return 0 }
        let inWindow = window.convert(frame, from: window.screen.coordinateSpace)
        return max(0, MsgGeometry.clean(window.bounds.maxY - inWindow.minY))
    }

    // MARK: Gestures and buttons

    func closeTapped() { dismiss(.closeButton) }

    func scrimTapped() {
        if request?.rules.tapOutside == true { dismiss(.tapOutside) }
    }

    func escape() -> Bool {
        guard phase == .presented || phase == .presenting else { return false }
        dismiss(.back)
        return true
    }

    /// A drag that may close the overlay: down on a sheet, in from the leading edge on a full-screen message.
    func dragged(_ translation: CGPoint, velocity: CGPoint, state: UIGestureRecognizer.State, vertical: Bool) {
        guard phase == .presented, let controller = controller else { return }
        let distance = max(0, vertical ? translation.y : abs(translation.x))
        let extent = max(1, vertical ? controller.card.bounds.height : controller.view.bounds.width)
        switch state {
        case .began, .changed:
            controller.setDrag(vertical ? CGPoint(x: 0, y: distance) : CGPoint(x: translation.x, y: 0), progress: min(1, distance / extent))
        case .ended:
            let speed = vertical ? velocity.y : abs(velocity.x)
            if distance > extent * 0.3 || speed > 900 {
                dismiss(vertical ? .swipe : .back)
            } else {
                UIView.animate(withDuration: ambient.reduceMotion ? 0 : 0.2) { controller.setDrag(.zero, progress: 0) }
            }
        default:
            UIView.animate(withDuration: ambient.reduceMotion ? 0 : 0.2) { controller.setDrag(.zero, progress: 0) }
        }
    }

    // MARK: Reporting

    /// The overlay's close button and handle, when showing.
    var closeButton: UIControl? { controller?.closeButton }
    var handle: UIView? { controller?.handle }

    /// The blocks and the chrome as they are on screen, in the window's coordinates (the tests compare them with
    /// the layout).
    func reportedBoxes() -> [MsgReportedBox] {
        guard let controller = controller, let surface = controller.surface else { return [] }
        var boxes = surface.reportedBoxes(in: nil)
        for (name, view) in [("$close", controller.closeButton as UIView?), ("$handle", controller.handle)] {
            guard let view = view, !view.isHidden else { continue }
            let frame = view.convert(view.bounds, to: nil)
            boxes.append(MsgReportedBox(chrome: name, x: Double(frame.minX), y: Double(frame.minY), w: Double(frame.width), h: Double(frame.height)))
        }
        return boxes
    }
}

/// The overlay's view controller: a dimmed background, the card that holds the message, and the chrome. Laid out
/// by hand from the container's bounds every time they change.
@MainActor
final class MsgOverlayController: UIViewController {
    private weak var host: MsgOverlayHost?
    private let style: MsgOverlayStyle
    private let rules: MsgDismissRules
    let scrim = UIControl()
    let card = UIView()
    let scroll = UIScrollView()
    private(set) var surface: MsgSurfaceView?
    private(set) var closeButton: UIControl?
    private(set) var handle: UIView?
    var keyboardOverlap: CGFloat = 0
    var fadeOnly = false
    private var shown = true
    private var drag = CGPoint.zero

    init(host: MsgOverlayHost, style: MsgOverlayStyle, rules: MsgDismissRules) {
        self.host = host
        self.style = style
        self.rules = rules
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let root = UIView()
        root.backgroundColor = .clear
        scrim.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        scrim.addTarget(self, action: #selector(scrimTapped), for: .touchUpInside)
        scrim.isAccessibilityElement = false
        root.addSubview(scrim)
        card.clipsToBounds = true
        card.accessibilityViewIsModal = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.alwaysBounceVertical = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.scrollsToTop = false
        card.addSubview(scroll)
        root.addSubview(card)
        view = root

        if style == .sheet {
            card.layer.cornerRadius = MsgOverlayMetrics.sheetCorner
            card.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
            if rules.swipe {
                let pan = UIPanGestureRecognizer(target: self, action: #selector(sheetPanned(_:)))
                // Its delegate, handed over with the recognizer's own setter: UIKit asks a delegate by name
                // whether it answers to each call, so the protocol and its whole list of calls needn't be named
                _ = pan.perform(#selector(setter: UIGestureRecognizer.delegate), with: self)
                card.addGestureRecognizer(pan)
                let grip = UIView()
                grip.backgroundColor = UIColor.gray.withAlphaComponent(0.5)
                grip.layer.cornerRadius = MsgOverlayMetrics.handleSize.height / 2
                grip.isUserInteractionEnabled = false
                card.addSubview(grip)
                handle = grip
            }
        }
        if style == .fullScreen {
            // The message never blocks the way back: a swipe in from the leading edge closes it
            let edge = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(edgePanned(_:)))
            edge.edges = UIView.userInterfaceLayoutDirection(for: root.semanticContentAttribute) == .rightToLeft ? .right : .left
            root.addGestureRecognizer(edge)
        }
        // A full-screen message always has a visible close button, whatever the layout says
        if rules.closeButton || style == .fullScreen {
            let button = MsgCloseButton()
            button.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
            card.addSubview(button)
            closeButton = button
        }
    }

    // MARK: Content

    func install(_ surface: MsgSurfaceView, backdrop: UIColor?) {
        loadViewIfNeeded()
        card.backgroundColor = backdrop ?? .clear
        self.surface = surface
        scroll.addSubview(surface)
        view.setNeedsLayout()
    }

    func replaceSurface(_ replacement: MsgSurfaceView) {
        surface?.removeFromSuperview()
        surface = replacement
        scroll.addSubview(replacement)
        view.setNeedsLayout()
        view.layoutIfNeeded()
    }

    func uninstall() {
        surface?.removeFromSuperview()
        surface = nil
        host = nil
    }

    // MARK: Layout

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        if MsgRuntime.restyles(traitCollection, from: previous) { host?.containerLaidOut(width: safeWidth, again: true) }
    }

    /// The width of the window's safe area: what a pop-up's width is worked out from.
    private var safeWidth: CGFloat { max(0, view.bounds.width - view.safeAreaInsets.left - view.safeAreaInsets.right) }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        host?.containerLaidOut(width: safeWidth, again: false)
        let bounds = view.bounds
        scrim.frame = bounds
        guard let surface = surface, bounds.width > 0, bounds.height > 0 else { return }
        let safe = view.safeAreaInsets
        let content = MsgGeometry.clean(surface.bounds.size)
        let saved = card.transform
        card.transform = .identity
        switch style {
        case .sheet:
            let bottomInset = keyboardOverlap > 0 ? 0 : safe.bottom
            // At most nine tenths of the window's height (and never under the status bar while the keyboard is up)
            let most = CGFloat(MsgScreen.mostHeight(.bottomSheet, height: Double(bounds.height - safe.top - safe.bottom)))
            let room = max(0, min(most + bottomInset, bounds.height - safe.top - 24 - keyboardOverlap))
            let height = min(content.height + bottomInset, room)
            let width = min(bounds.width, max(content.width, 1))
            card.frame = CGRect(x: safe.left + (safeWidth - width) / 2, y: bounds.height - keyboardOverlap - height, width: width, height: height)
            scroll.frame = CGRect(x: 0, y: 0, width: width, height: max(0, height - bottomInset))
        case .dialog:
            let room = max(0, bounds.height - safe.top - safe.bottom - keyboardOverlap - 2 * MsgOverlayMetrics.dialogMargin)
            let height = min(content.height, room)
            let top = safe.top + MsgOverlayMetrics.dialogMargin + (room - height) / 2
            card.frame = CGRect(x: safe.left + (safeWidth - content.width) / 2, y: top, width: content.width, height: height)
            scroll.frame = card.bounds
        case .fullScreen:
            card.frame = bounds
            scroll.frame = CGRect(x: safe.left, y: safe.top, width: safeWidth, height: max(0, bounds.height - safe.top - max(safe.bottom, keyboardOverlap)))
        }
        surface.frame = CGRect(origin: CGPoint(x: max(0, (scroll.bounds.width - content.width) / 2), y: 0), size: content)
        scroll.contentSize = CGSize(width: scroll.bounds.width, height: content.height)
        scroll.isScrollEnabled = content.height > scroll.bounds.height + 0.5
        if let button = closeButton {
            let side = MsgOverlayMetrics.closeSize
            let top = (style == .fullScreen ? safe.top : 0) + MsgOverlayMetrics.closeTop
            let trailing = card.bounds.width - MsgOverlayMetrics.closeTrailing - side
            let leading = MsgOverlayMetrics.closeTrailing
            let rightToLeft = UIView.userInterfaceLayoutDirection(for: view.semanticContentAttribute) == .rightToLeft
            button.frame = CGRect(x: rightToLeft ? leading : trailing, y: top, width: side, height: side)
            card.bringSubviewToFront(button)
        }
        if let grip = handle {
            let size = MsgOverlayMetrics.handleSize
            grip.frame = CGRect(x: (card.bounds.width - size.width) / 2, y: 6, width: size.width, height: size.height)
            card.bringSubviewToFront(grip)
        }
        card.transform = saved
        applyState()
    }

    // MARK: Showing, hiding, dragging

    func setShown(_ value: Bool) {
        shown = value
        drag = .zero   // a drag that ends in a dismissal carries on from where the finger left it
        applyState()
    }

    func setDrag(_ offset: CGPoint, progress: CGFloat) {
        drag = offset
        card.transform = CGAffineTransform(translationX: offset.x, y: offset.y)
        scrim.alpha = 1 - min(1, max(0, progress))
    }

    private func applyState() {
        guard drag == .zero else { return }
        scrim.alpha = shown ? 1 : 0
        if shown {
            card.transform = .identity
            card.alpha = 1
        } else if fadeOnly {
            card.transform = .identity
            card.alpha = 0
        } else {
            switch style {
            case .sheet: card.transform = CGAffineTransform(translationX: 0, y: card.bounds.height + keyboardOverlap)
            case .dialog: card.transform = CGAffineTransform(scaleX: 0.94, y: 0.94); card.alpha = 0
            case .fullScreen: card.transform = CGAffineTransform(translationX: 0, y: view.bounds.height)
            }
        }
    }

    @objc private func scrimTapped() { host?.scrimTapped() }
    @objc private func closeTapped() { host?.closeTapped() }

    @objc private func sheetPanned(_ pan: UIPanGestureRecognizer) {
        host?.dragged(pan.translation(in: view), velocity: pan.velocity(in: view), state: pan.state, vertical: true)
    }

    @objc private func edgePanned(_ pan: UIScreenEdgePanGestureRecognizer) {
        host?.dragged(pan.translation(in: view), velocity: pan.velocity(in: view), state: pan.state, vertical: false)
    }

    /// The sheet's swipe starts only on a downward drag while the content is at its top (so it never fights the
    /// content's own scrolling).
    @objc(gestureRecognizerShouldBegin:)
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let velocity = pan.velocity(in: view)
        return velocity.y > abs(velocity.x) && scroll.contentOffset.y <= 0.5
    }

    @objc(gestureRecognizer:shouldRecognizeSimultaneouslyWithGestureRecognizer:)
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        false
    }

    override func accessibilityPerformEscape() -> Bool { host?.escape() ?? false }

    // MARK: The app stays in charge of the screen

    /// The app's own top view controller in this scene.
    private var appController: UIViewController? { Self.appController(of: view.window?.windowScene) }

    /// The app's own top view controller in `scene`: what the screen follows while a message is over it.
    static func appController(of scene: UIWindowScene?) -> UIViewController? {
        guard let scene = scene else { return nil }
        // The key window; else the app's largest visible window
        var main: UIWindow?
        var area: CGFloat = -1
        for window in scene.windows where !(window is MsgOverlayWindow) && !window.isHidden && window.rootViewController != nil {
            let size = window.isKeyWindow ? .greatestFiniteMagnitude : window.bounds.width * window.bounds.height
            if size > area {
                main = window
                area = size
            }
        }
        var top = main?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }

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

/// A plain round close button with a cross, drawn here so it needs no image file. 32 points across, with a touch
/// area of at least 44.
@MainActor
final class MsgCloseButton: UIControl {
    /// The cross and the disc behind it. The theme code may change them.
    var crossColor = UIColor.white { didSet { setNeedsDisplay() } }
    var discColor = UIColor.black.withAlphaComponent(0.55) { didSet { setNeedsDisplay() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = Bundle(for: UIButton.self).localizedString(forKey: "Close", value: "Close", table: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let grow = max(0, (MsgOverlayMetrics.minTouch - min(bounds.width, bounds.height)) / 2)
        return bounds.insetBy(dx: -grow, dy: -grow).contains(point)
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), bounds.width > 0 else { return }
        context.setFillColor(discColor.cgColor)
        context.fillEllipse(in: bounds)
        let inset = bounds.width * 0.34
        context.setStrokeColor(crossColor.cgColor)
        context.setLineWidth(max(1.5, bounds.width / 16))
        context.setLineCap(.round)
        context.move(to: CGPoint(x: inset, y: inset))
        context.addLine(to: CGPoint(x: bounds.width - inset, y: bounds.height - inset))
        context.move(to: CGPoint(x: bounds.width - inset, y: inset))
        context.addLine(to: CGPoint(x: inset, y: bounds.height - inset))
        context.strokePath()
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.6 : 1 }
    }
}
