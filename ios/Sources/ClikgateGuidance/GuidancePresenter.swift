import UIKit

/// Shows one guidance message at a time: finds its anchor, places the bubble (and, for a spotlight or a tour, the
/// dim), and takes care of every way it goes away.
///
/// - **An anchor that isn't on the screen** (not named in this build, hidden, scrolled away) for a second after the
///   screen settled: nothing is shown, and Clikgate is told "anchor not found" once. The bubble is never put
///   anywhere else.
/// - **Always a way out.** A spotlight and a tour always have a close button; VoiceOver's escape gesture closes
///   any of them; a tooltip also goes away after its time (not while VoiceOver reads it) or with a tap outside
///   when the design says so.
/// - **Accessibility.** VoiceOver's focus moves to the bubble and reads it first; under a dim only the bubble and
///   the anchor are reachable; controls are at least 44 points; with Reduce Motion nothing fades or moves.
@MainActor
final class GuidancePresenter {
    private let engine: GuidanceEngine
    private let anchors: GuidanceAnchors
    private let window: () -> UIWindow?
    /// Seconds an anchor is waited for, a message is on screen before it counts as seen, between looks at the anchor.
    var anchorWait = 1.0, viewAfter = 1.0, watchEvery = 0.25

    private(set) var overlay: GuidanceOverlay?
    private var entry: [String: Any] = [:]
    private var content: GuidanceContent?
    private(set) var step = 0
    private var timers: [Timer] = []
    private var seenSteps: Set<Int> = []
    private var skipped: Set<String> = []
    private var keyboard = false

    init(engine: GuidanceEngine, anchors: GuidanceAnchors? = nil, window: @escaping () -> UIWindow?) {
        self.engine = engine
        self.anchors = anchors ?? .shared
        self.window = window
        let center = NotificationCenter.default
        _ = center.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keyboard = true; self?.dismiss("keyboard") }
        }
        _ = center.addObserver(forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keyboard = false }
        }
    }

    var isShowing: Bool { content != nil }

    /// Shows `content` (the checked message of `entry`) unless something shows already, the keyboard is up or
    /// Engage says not now. True when it was taken on (its anchor is looked for from now).
    @discardableResult
    func show(_ content: GuidanceContent, entry: [String: Any]) -> Bool {
        guard !isShowing, !keyboard, window() != nil, engine.mayShow(entry, begin: true) else { return false }
        self.content = content
        self.entry = entry
        step = 0
        seenSteps = []
        present(since: Date())
        return true
    }

    /// Looks for the step's anchor until it is found or its wait is over.
    private func present(since start: Date) {
        guard let content = content, let window = window() else { return finish() }
        let now = content.steps[step]
        guard let frame = anchors.frame(now.anchor, in: window) else {
            if Date().timeIntervalSince(start) >= anchorWait { return notFound(now) }
            return after(min(0.1, anchorWait)) { [weak self] in self?.present(since: start) }
        }
        draw(now, frame, window)
    }

    private func notFound(_ step: GuidanceContent.Step) {
        // Once per message, version and step in a session
        let key = "\(entry["id"] ?? "")|\(entry["version"] ?? "")|\(step.id ?? "")"
        if skipped.insert(key).inserted {
            var fields: [String: Any] = ["reason": "anchor_not_found", "detail": step.anchor]
            fields["slide_id"] = step.id
            engine.record("inapp_render_skipped", of: entry, fields)
        }
        finish()
    }

    private func draw(_ now: GuidanceContent.Step, _ anchor: CGRect, _ window: UIWindow) {
        guard let content = content else { return }
        let width = min(320, window.bounds.width - 2 * GuidancePlace.margin)
        guard let drawn = engine.draw(now.root, of: entry, width: width, tapped: { [weak self] _ in self?.dismiss(nil) }) else { return finish() }
        clearTimers()
        let overlay = self.overlay ?? GuidanceOverlay(frame: window.bounds)
        overlay.frame = window.bounds
        overlay.dims = content.format > 0
        for old in overlay.bubble.subviews { old.removeFromSuperview() }
        // The bubble: Engage's blocks, then the tour's controls, and the close button over its corner
        var height = drawn.height
        drawn.view.frame = CGRect(x: 0, y: 0, width: width, height: drawn.height)
        overlay.bubble.addSubview(drawn.view)
        if content.format == 2 {
            let controls = self.controls(content, width)
            controls.frame.origin.y = height
            overlay.bubble.addSubview(controls)
            height += controls.frame.height
        }
        if content.closeButton {
            let close = button("\u{2715}", #selector(closeTapped))
            close.accessibilityLabel = engine.words(nil, of: entry) ?? "Close"
            close.frame = CGRect(x: window.effectiveUserInterfaceLayoutDirection == .rightToLeft ? 0 : width - 44, y: 0, width: 44, height: 44)
            overlay.bubble.addSubview(close)
        }
        let place = GuidancePlace.make(anchor: anchor, size: CGSize(width: width, height: height), bounds: window.bounds.inset(by: window.safeAreaInsets),
                                       placement: now.placement, rightToLeft: window.effectiveUserInterfaceLayoutDirection == .rightToLeft)
        overlay.place(place, hole: anchor, background: drawn.background)
        overlay.onEscape = { [weak self] in self?.dismiss("back") }
        overlay.onOutside = { [weak self] inHole in
            guard let self = self, let content = self.content else { return }
            // A tap on the lit-up part itself is what a spotlight asks for: it goes through, and the spotlight goes
            if content.tapOutside || (inHole && content.format == 1) { DispatchQueue.main.async { self.dismiss("tap_outside") } }
        }
        // Under a dim, VoiceOver reaches the bubble only; the anchor stays reachable by touch through the hole
        overlay.accessibilityViewIsModal = content.format > 0
        if overlay.superview == nil {
            window.addSubview(overlay)
            if !UIAccessibility.isReduceMotionEnabled {
                overlay.alpha = 0
                UIView.animate(withDuration: 0.2) { overlay.alpha = 1 }
            }
        }
        self.overlay = overlay
        UIAccessibility.post(notification: .screenChanged, argument: overlay.bubble)
        // Seen once it has been on the screen for a moment; a tooltip goes by itself after its time (never while
        // VoiceOver may still be reading it)
        let index = step
        after(viewAfter) { [weak self] in self?.seen(index) }
        if let seconds = content.autoDismiss, !UIAccessibility.isVoiceOverRunning {
            after(seconds) { [weak self] in self?.dismiss("auto") }
        }
        watch(now.anchor, anchor)
    }

    /// Follows the anchor while the bubble shows: it moves with it, and goes when the anchor does.
    private func watch(_ name: String, _ last: CGRect) {
        after(watchEvery) { [weak self] in
            guard let self = self, let content = self.content, let window = self.window() else { return }
            guard self.engine.screen == content.screen || content.screen == nil, let frame = self.anchors.frame(name, in: window) else {
                return self.dismiss("anchor_gone")
            }
            if frame != last, self.step < content.steps.count {
                return self.draw(content.steps[self.step], frame, window)
            }
            self.watch(name, last)
        }
    }

    private func seen(_ index: Int) {
        guard let content = content, index == step, seenSteps.insert(index).inserted else { return }
        if index == 0 { engine.record("inapp_view", of: entry, [:]) }
        if content.format == 2, let id = content.steps[index].id { engine.record("inapp_slide_view", of: entry, ["slide_id": id]) }
    }

    // MARK: A tour's controls

    private func button(_ title: String, _ action: Selector) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .preferredFont(forTextStyle: .callout)
        button.titleLabel?.adjustsFontForContentSizeCategory = true
        button.addTarget(self, action: action, for: .touchUpInside)
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return button
    }

    private func controls(_ content: GuidanceContent, _ width: CGFloat) -> UIView {
        let last = step == content.steps.count - 1
        var views: [UIView] = []
        if !last { views.append(button(engine.words(content.skip, of: entry) ?? "Skip", #selector(skipTapped))) }
        if content.counter {
            let count = UILabel()
            count.text = "\(step + 1) / \(content.steps.count)"
            count.font = .preferredFont(forTextStyle: .footnote)
            count.adjustsFontForContentSizeCategory = true
            count.textColor = .secondaryLabel
            count.textAlignment = .center
            views.append(count)
        }
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        views.append(spacer)
        if step > 0 { views.append(button(engine.words(content.back, of: entry) ?? "Back", #selector(backTapped))) }
        views.append(button(engine.words(last ? content.done : content.next, of: entry) ?? (last ? "Done" : "Next"), #selector(nextTapped)))
        let row = UIStackView(arrangedSubviews: views)
        row.spacing = 8
        row.alignment = .center
        row.isLayoutMarginsRelativeArrangement = true
        row.layoutMargins = UIEdgeInsets(top: 0, left: 8, bottom: 4, right: 8)
        let fit = row.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        row.frame = CGRect(x: 0, y: 0, width: width, height: max(48, fit.height))
        return row
    }

    @objc private func closeTapped() { dismiss("close") }
    @objc private func skipTapped() { dismiss("skip") }
    @objc private func backTapped() { move(-1) }
    @objc private func nextTapped() { move(1) }

    private func move(_ by: Int) {
        guard let content = content else { return }
        let next = step + by
        guard next >= 0 else { return }
        guard next < content.steps.count else { return dismiss("done") }
        seen(step)
        step = next
        clearTimers()
        present(since: Date())
    }

    // MARK: Going away

    /// Takes the message down and tells Clikgate how it went (`how` nil: one of its own buttons was tapped, which
    /// Engage reported already).
    func dismiss(_ how: String?) {
        guard let content = content else { return }
        if overlay?.superview != nil, let how = how {
            var fields: [String: Any] = ["how": how]
            if content.format == 2 { fields["slide_id"] = content.steps[step].id }
            engine.record("inapp_dismiss", of: entry, fields)
        }
        finish()
    }

    private func finish() {
        clearTimers()
        let overlay = self.overlay
        self.overlay = nil
        if content != nil { engine.ended(entry) }
        content = nil
        guard let gone = overlay else { return }
        if UIAccessibility.isReduceMotionEnabled || gone.superview == nil {
            gone.removeFromSuperview()
        } else {
            UIView.animate(withDuration: 0.15, animations: { gone.alpha = 0 }, completion: { _ in gone.removeFromSuperview() })
        }
        UIAccessibility.post(notification: .screenChanged, argument: nil)
    }

    private func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated { work() } }
        RunLoop.main.add(timer, forMode: .common)
        timers.append(timer)
    }

    private func clearTimers() {
        for timer in timers { timer.invalidate() }
        timers = []
    }
}
