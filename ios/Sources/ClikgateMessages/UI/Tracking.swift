import UIKit

/// Counts a view the way billing defines it: on screen for at least one second with at least half of it
/// visible, once per display. A carousel counts one view per display, however many slides are seen, and each
/// slide's own view (a second on screen) is reported separately.
///
/// No timer runs while the message is off screen: the tracker is told when its view enters or leaves a window,
/// when an enclosing scroll view moves and when the app becomes active or not, and only then starts or stops its
/// one-second wait.
@MainActor
final class MsgViewTracker {
    static let seconds = 1.0
    static let share: CGFloat = 0.5

    private weak var view: UIView?
    private let ambient: MsgAmbient
    private let probe = MsgWindowProbe()
    private var watcher: MsgVisibilityWatcher?
    private var timer: Timer?
    private var slideTimer: Timer?
    private var counted = false
    private var slidesCounted = Set<Int>()
    private var page = 0
    /// The view counted (`visible_percent` as a whole number).
    var onView: ((Int) -> Void)?
    /// A carousel slide was on screen for a second.
    var onSlideView: ((Int) -> Void)?
    /// Overlays are on screen once shown (their window is above the app's).
    var hasCounted: Bool { counted }

    init(view: UIView, ambient: MsgAmbient) {
        self.view = view
        self.ambient = ambient
        view.addSubview(probe)
        watcher = MsgVisibilityWatcher(view: probe) { [weak self] in self?.check() }
        probe.onWindowChange = { [weak self] in self?.watcher?.windowChanged() }
        ambient.listen(self) { [weak self] in self?.check() }
        watcher?.windowChanged()
        // A place takes its height in the next layout pass and an overlay slides in: look again once both settled
        for delay in [0.05, MsgPlaceView.animationSeconds + 0.1, 0.45] {
            MsgMain.after(delay) { [weak self] in self?.check() }
        }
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
        ambient.stopListening(self)
        probe.removeFromSuperview()
    }

    var visibleShare: CGFloat {
        guard let view = view, ambient.appIsActive else { return 0 }
        return MsgVisibility.fraction(of: view)
    }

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
        if !counted, timer == nil { timer = wait { [weak self] in self?.fire() } }
        if onSlideView != nil, !slidesCounted.contains(page), slideTimer == nil {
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
        guard !counted, share >= Self.share else { return }
        counted = true
        onView?(Int((share * 100).rounded()))
    }

    func fireSlide(_ index: Int) {
        slideTimer = nil
        guard index == page, !slidesCounted.contains(index), visibleShare >= Self.share else { return check() }
        slidesCounted.insert(index)
        onSlideView?(index)
    }
}
