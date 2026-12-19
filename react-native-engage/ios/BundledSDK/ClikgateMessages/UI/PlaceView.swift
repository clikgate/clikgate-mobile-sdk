import UIKit

/// How much of a view is really on screen.
@MainActor
enum MsgVisibility {
    /// The share of `view`'s area that is inside its window and inside every ancestor that clips (scroll views
    /// included). Zero when the view, an ancestor or the window is hidden or transparent, or it isn't in a window.
    static func fraction(of view: UIView) -> CGFloat {
        let whole = view.convert(view.bounds, to: nil), visible = shown(of: view)
        let area = whole.width * whole.height
        guard area.isFinite, area > 0, !visible.isNull else { return 0 }
        return min(1, max(0, visible.width * visible.height / area))
    }

    /// The part of `view` that is inside its window and every ancestor that clips, in the window's coordinates;
    /// null when there is none.
    private static func shown(of view: UIView) -> CGRect {
        guard let window = view.window, !window.isHidden, !view.isHidden, view.alpha > 0.01 else { return .null }
        var visible = view.convert(view.bounds, to: nil).intersection(window.bounds)
        var ancestor = view.superview
        while let current = ancestor, !visible.isNull {
            if current.isHidden || current.alpha <= 0.01 { return .null }
            if current.clipsToBounds || current is UIScrollView {
                visible = visible.intersection(current.convert(current.bounds, to: nil))
            }
            ancestor = current.superview
        }
        return visible
    }

    /// True when something of the app's is in front of `view`, as far as the system lets that be seen: at two
    /// of three points down the middle of what `fraction(of:)` counts, a touch would land on something that
    /// isn't the message (a sheet over its screen, a cover in its window), or in a window of the scene that is
    /// above its own (an app-lock window). A cover that takes no touches isn't found.
    static func isCovered(_ view: UIView) -> Bool {
        let visible = shown(of: view)
        guard let window = view.window, !visible.isNull else { return true }
        var seen = 0
        for step in 1...3 where window.hitTest(CGPoint(x: visible.midX, y: visible.minY + visible.height * CGFloat(step) / 4), with: nil)?
            .isDescendant(of: view) == true {
            seen += 1
        }
        guard seen > 1, let scene = window.windowScene else { return seen < 2 }
        // (The windows of a scene lie over each other, back to front)
        var above = false
        for other in scene.windows {
            if above, !other.isHidden, !(other is MsgOverlayWindow), other.hitTest(CGPoint(x: visible.midX, y: visible.midY), with: nil) != nil { return true }
            if other === window { above = true }
        }
        return false
    }
}

/// The view behind a named place: where an inline banner, card or carousel appears inside one of the app's
/// screens.
///
/// **An empty place takes no space.** Its height is zero and it is hidden, so a stack view closes the gap
/// entirely. It only ever changes height in one step: from nothing to a finished message (laid out for the place's
/// width, with every image decoded, off the main thread), or from a message back to nothing. There is no
/// in-between state, no placeholder and no second jump when an image arrives, because nothing is shown until
/// everything is ready.
///
/// **Extension point.** The public places (`ClikgatePlace` for SwiftUI, a UIKit view) wrap this view. The wrapper
/// asks for a message when ``onWidthChange`` reports a width, and follows ``onHeightChange`` (SwiftUI: animate a
/// frame's height; a table or collection view: update its row).
@MainActor
final class MsgPlaceView: UIView {
    static let animationSeconds = 0.25

    /// The height the place takes now; zero when it is empty.
    private(set) var currentHeight: CGFloat = 0
    /// The message (a surface or a carousel) showing now.
    private(set) var content: UIView?
    /// The width to lay messages out for, whenever it becomes known or changes. Called at most once per layout,
    /// on the turn of the main thread after it: whatever the answer does to the place (another message, none)
    /// happens outside the screen's own layout pass.
    var onWidthChange: ((CGFloat) -> Void)?
    /// The new height and whether to animate to it. When this is nil the place animates its own superview.
    var onHeightChange: ((CGFloat, Bool) -> Void)?
    /// The place came on screen (ask for a message now; read ``layoutWidth``) or left it.
    var onAttach: (() -> Void)?
    var onDetach: (() -> Void)?
    /// Called at once when the place is taken out of its window (``onDetach`` hears of it a turn later, when the
    /// place may be gone).
    var onLeave: (() -> Void)?
    /// Draws the message again when the text size or light and dark changed (the same showing: nothing counts).
    weak var owner: MsgPresenter?
    private var reportedWidth: CGFloat = -1

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        isHidden = true
        backgroundColor = .clear
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    var isEmpty: Bool { content == nil }

    /// The width a message should be laid out for: the place's own width once it has one, else its superview's
    /// (a hidden view in a stack has no width of its own yet).
    var layoutWidth: CGFloat {
        if bounds.width > 1 { return bounds.width }
        guard let parent = superview else { return 0 }
        return max(0, parent.bounds.width - parent.layoutMargins.left - parent.layoutMargins.right)
    }

    // MARK: Showing and clearing

    /// Shows a finished message. `height` is its height at the place's width.
    func show(_ view: UIView, height: CGFloat, animated: Bool) {
        let height = max(0, MsgGeometry.clean(height))
        guard height > 0 else { return clear(animated: animated) }
        let old = content
        content = view
        view.alpha = 1
        addSubview(view)
        // A surface keeps the size it was built with (a design-frame one is scaled to the place in the next layout
        // pass); anything else, a carousel for one, fills the place
        if view is MsgSurfaceView { view.frame.origin = .zero } else { view.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height) }
        isHidden = false
        setNeedsLayout()
        setHeight(height, animated: animated && old == nil, fadeIn: old == nil ? view : nil)
        old?.removeFromSuperview()
    }

    /// Collapses the place to nothing.
    func clear(animated: Bool) {
        guard let old = content else { return }
        content = nil
        setHeight(0, animated: animated, fadeIn: nil) { [weak self] in
            old.removeFromSuperview()
            if self?.content == nil { self?.isHidden = true }
        }
    }

    private func setHeight(_ height: CGFloat, animated: Bool, fadeIn: UIView?, completion: (() -> Void)? = nil) {
        let moves = animated && !UIAccessibility.isReduceMotionEnabled && window != nil
        // Up to the next whole pixel: Auto Layout rounds frames to pixels, and rounding down would cut the last row
        let pixels = max(1, (window?.screen ?? UIScreen.main).scale)
        currentHeight = (height * pixels - 0.001).rounded(.up) / pixels
        invalidateIntrinsicContentSize()
        if let handler = onHeightChange {
            handler(currentHeight, moves)
            completion?()
            return
        }
        guard moves else {
            superview?.setNeedsLayout()
            completion?()
            return
        }
        fadeIn?.alpha = 0
        UIView.animate(withDuration: Self.animationSeconds, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
            fadeIn?.alpha = 1
            self.superview?.layoutIfNeeded()
        } completion: { _ in completion?() }
    }

    // MARK: Sizing

    override var intrinsicContentSize: CGSize { CGSize(width: UIView.noIntrinsicMetric, height: currentHeight) }

    /// A touch just outside the place may still be the message's: its touch areas are at least 44 points across.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        super.hitTest(point, with: event) ?? content.flatMap { $0.hitTest(convert(point, to: $0), with: event) }
    }

    override func sizeThatFits(_ size: CGSize) -> CGSize { CGSize(width: size.width, height: currentHeight) }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let view = content {
            // A design-frame surface follows the width by scaling (no new layout); its height follows with it
            if let surface = view as? MsgSurfaceView, surface.surface.mode.usesDesignFrame, bounds.width > 1,
               abs(surface.bounds.width - bounds.width) > 0.5 {
                surface.rescale(toWidth: bounds.width)
                if abs(surface.bounds.height - currentHeight) > 1 { setHeight(surface.bounds.height, animated: false, fadeIn: nil) }
            }
            view.frame.origin = .zero
            if !(view is MsgSurfaceView) { view.frame.size = CGSize(width: bounds.width, height: currentHeight) }
        }
        let width = layoutWidth
        if width > 1, abs(width - reportedWidth) > 0.5 {
            reportedWidth = width
            MsgMain.async { [weak self] in self?.onWidthChange?(width) }
        }
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        guard let shown = (content as? MsgSurfaceView)?.message ?? (content as? MsgCarouselView)?.message,
              MsgRuntime.restyles(traitCollection, from: previous) else { return }
        // (Prepared off the main thread and shown later; only a message that may no longer show goes at once)
        owner?.refresh(messageId: shown.id)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let attached = window != nil
        if !attached { onLeave?() }
        // A turn later: by then the screen around the place has been laid out, so `layoutWidth` is known
        MsgMain.async { [weak self] in
            guard let self = self, (self.window != nil) == attached else { return }
            if attached { self.onAttach?() } else { self.onDetach?() }
        }
    }
}
