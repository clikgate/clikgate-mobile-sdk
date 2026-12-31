import UIKit

/// Shows one guidance message at a time: finds its anchor, places the bubble (and, for a spotlight or a tour, the
/// dim), and takes care of every way it goes away. What the bubble says is drawn by Clikgate Engage.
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
    /// Seconds an anchor is waited for, a step is on screen before it counts as seen, between looks at the anchor,
    /// and Engage is given to draw the message.
    var anchorWait = 1.0, seenAfter = 1.0, watchEvery = 0.25, drawWait = 3.0
    /// The app's languages, for a tour's own words.
    var languages: () -> [String] = { Bundle.main.preferredLocalizations + Locale.preferredLanguages }
    /// A tour went to another step, or a message ended (step 0 again): Engage is asked to draw that step.
    var onStep: ((String, Int) -> Void)?
    /// A message whose anchor wasn't found, or that Engage drew nothing for: not tried again until the screen or
    /// its anchors change.
    private(set) var missed: [String] = []
    /// The messages that were up in this session: none of them comes back by itself, however it went.
    private(set) var closed: [String] = []

    private(set) var overlay: GuidanceOverlay?
    private var id = ""
    private var content: GuidanceContent?
    private(set) var step = 0
    private var place: UIView?
    private var height: CGFloat = 0
    private var anchor = CGRect.zero
    /// On the screen, and counted as one of the session's pop-ups.
    private(set) var isUp = false
    private var timers: [Timer] = []
    private var seenSteps: [Int] = []
    private var skipped: [String] = []
    private var keyboard = false

    init(engine: GuidanceEngine, anchors: GuidanceAnchors? = nil, window: @escaping () -> UIWindow?) {
        self.engine = engine
        self.anchors = anchors ?? .shared
        self.window = window
        let center = NotificationCenter.default
        _ = center.addObserver(forName: UIResponder.keyboardWillShowNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keyboard = true; self?.dismiss(nil) }
        }
        _ = center.addObserver(forName: UIResponder.keyboardDidHideNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.keyboard = false }
        }
    }

    var isShowing: Bool { content != nil }

    /// The screen or its anchors changed: a message whose anchor was missing may be tried again.
    func screenChanged() { missed = [] }

    /// Shows the message `id` unless something shows already, the keyboard is up, its anchor was just missed or
    /// Engage says not now. True when it was taken on (its anchor is looked for from now).
    @discardableResult
    func show(_ content: GuidanceContent, id: String) -> Bool {
        guard !isShowing, !keyboard, !missed.contains(id), !closed.contains(id), window() != nil, engine.mayShow(id, begin: false) else { return false }
        self.content = content
        self.id = id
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
        found(frame, window)
    }

    private func notFound(_ step: GuidanceContent.Step) {
        // Told once per message and step in a session
        let mark = id + "|" + (step.id ?? "")
        if !skipped.contains(mark) {
            skipped.append(mark)
            var fields: [String: Any] = ["reason": "anchor_not_found", "detail": step.anchor]
            fields["slide_id"] = step.id
            engine.record("inapp_render_skipped", id, fields)
        }
        missed.append(id)
        finish()
    }

    private var width: CGFloat { min(320, (window()?.bounds.width ?? 320) - 2 * GuidancePlace.margin) }

    /// The anchor is on the screen: Engage is asked to draw the message, and the bubble comes up once it has.
    private func found(_ frame: CGRect, _ window: UIWindow) {
        clearTimers()
        anchor = frame
        let overlay = self.overlay ?? GuidanceOverlay(frame: window.bounds)
        overlay.frame = window.bounds
        if place == nil {
            let made = engine.place(GuidanceDocs.key(id)) { [weak self] height in self?.sized(height) }
            made.frame = CGRect(x: 0, y: 0, width: width, height: 1)
            made.layer.cornerRadius = 12
            made.layer.masksToBounds = true
            place = made
            overlay.alpha = 0
            overlay.bubble.addSubview(made)
        }
        if overlay.superview == nil { window.addSubview(overlay) }
        self.overlay = overlay
        if height > 0 {
            arrange(window)
            settle()
        } else {
            // Engage shows nothing for it (its limits are used up, a picture is still on its way): not now
            after(drawWait) { [weak self] in
                guard let self = self, !self.isUp else { return }
                self.missed.append(self.id)
                self.finish()
            }
        }
        watch()
    }

    /// Engage drew the message `height` tall, or took it down (0: one of its own buttons closed it, or it ended).
    private func sized(_ height: CGFloat) {
        guard content != nil else { return }
        guard height > 0 else {
            if isUp { finish() }
            return
        }
        self.height = height
        let first = !isUp
        if let window = window() { arrange(window) }
        if first, isUp { settle() }
    }

    /// Puts the bubble beside the anchor, with the tour's controls and the close button, and brings it up.
    private func arrange(_ window: UIWindow) {
        guard let content = content, let overlay = overlay, let place = place else { return }
        if !isUp {
            guard engine.mayShow(id, begin: true) else { return finish() }
            isUp = true
            closed.append(id)
        }
        let width = self.width
        for old in overlay.bubble.subviews where old !== place { old.removeFromSuperview() }
        place.frame = CGRect(x: 0, y: 0, width: width, height: height)
        var total = height
        if content.format == 2 {
            let controls = self.controls(content, width)
            controls.frame.origin.y = total
            overlay.bubble.addSubview(controls)
            total += controls.frame.height
        }
        let rightToLeft = window.effectiveUserInterfaceLayoutDirection == .rightToLeft
        if content.closeButton {
            let close = button("\u{2715}", #selector(closeTapped))
            close.accessibilityLabel = Bundle(for: UIButton.self).localizedString(forKey: "Close", value: "Close", table: nil)
            close.frame = CGRect(x: rightToLeft ? 0 : width - 44, y: 0, width: 44, height: 44)
            overlay.bubble.addSubview(close)
        }
        let now = content.steps[step]
        overlay.dims = content.format > 0
        let spot = GuidancePlace.make(anchor: anchor, size: CGSize(width: width, height: total), bounds: window.bounds.inset(by: window.safeAreaInsets),
                                      placement: now.placement, rightToLeft: rightToLeft)
        overlay.place(spot, hole: anchor, background: .systemBackground)
        overlay.onEscape = { [weak self] in self?.dismiss("back") }
        overlay.onOutside = { [weak self] inHole in
            guard let self = self, let content = self.content else { return }
            // A tap on the lit-up part itself is what a spotlight asks for: it goes through, and the spotlight goes
            if content.tapOutside || (inHole && content.format == 1) { DispatchQueue.main.async { self.dismiss("tap_outside") } }
        }
        // Under a dim, VoiceOver reaches the bubble only; the anchor stays reachable by touch through the hole
        overlay.accessibilityViewIsModal = content.format > 0
        guard overlay.alpha < 1 else { return }
        if UIAccessibility.isReduceMotionEnabled { overlay.alpha = 1 } else { UIView.animate(withDuration: 0.2) { overlay.alpha = 1 } }
        UIAccessibility.post(notification: .screenChanged, argument: overlay.bubble)
    }

    /// A step is on the screen: it counts as seen after a moment (Engage counts the message's own view), and a
    /// tooltip goes by itself after its time (never while VoiceOver may still be reading it).
    private func settle() {
        guard let content = content else { return }
        let index = step
        after(seenAfter) { [weak self] in self?.seen(index) }
        if let seconds = content.autoDismiss, !UIAccessibility.isVoiceOverRunning {
            after(seconds) { [weak self] in self?.dismiss("auto") }
        }
    }

    /// Follows the anchor while the message is up or on its way: the bubble moves with it, and goes when it does.
    private func watch() {
        after(watchEvery) { [weak self] in
            guard let self = self, let content = self.content, let window = self.window() else { return }
            guard self.engine.screen == content.screen || content.screen == nil,
                  let frame = self.anchors.frame(content.steps[self.step].anchor, in: window) else { return self.dismiss(nil) }
            if frame != self.anchor {
                self.anchor = frame
                if self.height > 0 { self.arrange(window) }
            }
            self.watch()
        }
    }

    private func seen(_ index: Int) {
        guard let content = content, isUp, index == step, !seenSteps.contains(index) else { return }
        seenSteps.append(index)
        if content.format == 2, let id = content.steps[index].id { engine.record("inapp_slide_view", self.id, ["slide_id": id]) }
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
        let last = step == content.steps.count - 1, languages = self.languages()
        var views: [UIView] = []
        if !last { views.append(button(content.word(content.skip, languages) ?? "Skip", #selector(skipTapped))) }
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
        if step > 0 { views.append(button(content.word(content.back, languages) ?? "Back", #selector(backTapped))) }
        views.append(button(content.word(last ? content.done : content.next, languages) ?? (last ? "Done" : "Next"), #selector(nextTapped)))
        let row = UIStackView(arrangedSubviews: views)
        row.spacing = 8
        row.alignment = .center
        row.isLayoutMarginsRelativeArrangement = true
        row.layoutMargins = UIEdgeInsets(top: 0, left: 8, bottom: 4, right: 8)
        let fit = row.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
        row.frame = CGRect(x: 0, y: 0, width: width, height: max(48, fit.height))
        return row
    }

    @objc func closeTapped() { dismiss("close_button") }
    @objc func skipTapped() { dismiss("skip") }
    @objc func backTapped() { move(-1) }
    @objc func nextTapped() { move(1) }

    private func move(_ by: Int) {
        guard let content = content, isUp else { return }
        let next = step + by
        guard next >= 0 else { return }
        guard next < content.steps.count else { return dismiss("done") }
        seen(step)
        step = next
        clearTimers()
        // Engage draws the step's blocks in the same place; the bubble goes to the step's anchor
        onStep?(id, next)
        present(since: Date())
    }

    // MARK: Going away

    /// Takes the message down and tells Clikgate how the person closed it: `close_button`, `tap_outside`, `back`
    /// (Engage's own words), `skip`, `done` (a tour) or `auto` (a tooltip's time). Nil: it wasn't the person (its
    /// anchor went, the keyboard came up), and nothing is told.
    func dismiss(_ reason: String?) {
        guard let content = content else { return }
        if isUp, let reason = reason {
            var fields: [String: Any] = ["reason": reason]
            if content.format == 2 { fields["slide_id"] = content.steps[step].id }
            engine.record("inapp_dismiss", id, fields)
        }
        finish()
    }

    private func finish() {
        clearTimers()
        let gone = overlay, wasUp = isUp, tour = content?.format == 2
        overlay = nil
        place = nil
        height = 0
        isUp = false
        content = nil
        if tour { onStep?(id, 0) }
        guard let gone = gone else { return }
        if UIAccessibility.isReduceMotionEnabled || !wasUp {
            gone.removeFromSuperview()
        } else {
            UIView.animate(withDuration: 0.15, animations: { gone.alpha = 0 }, completion: { _ in gone.removeFromSuperview() })
        }
        if wasUp { UIAccessibility.post(notification: .screenChanged, argument: nil) }
    }

    private func after(_ seconds: Double, _ work: @escaping @MainActor @Sendable () -> Void) {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated { work() } }
        RunLoop.main.add(timer, forMode: .common)
        // (The ones that ran are let go)
        timers = timers.filter(\.isValid) + [timer]
    }

    private func clearTimers() {
        for timer in timers { timer.invalidate() }
        timers = []
    }
}
