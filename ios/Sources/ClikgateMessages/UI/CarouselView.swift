import UIKit

/// The inline carousel: slides side by side in a paging scroll view, so swipes feel exactly as they do everywhere
/// else on the phone.
///
/// - **Recycling.** Only the slide on screen and its two neighbours exist as views (and hold decoded images);
///   the others are built when they come near and let go when they leave. A looping carousel whose slides peek
///   shows the wrapped neighbour at its ends (the last slide before the first, the first after the last): a copy
///   drawn outside the scrolled range, which screen readers skip like every slide that isn't the current one.
/// - **Track.** "peek" puts the current slide at the start, "centered_peek" in the middle; the settings' gap, inset
///   and slide corner radius are carousel-wide.
/// - **Fixed height.** Every slide has the height of the tallest (the engine works that out), so the place never
///   changes size while the person swipes.
/// - **Auto-swipe that really stops.** One timer, and only while every condition in ``MsgAutoSwipe`` holds. Off
///   screen, in the background, under a pop-up message, while touched, or with Reduce Motion, VoiceOver or Switch
///   Control on, no timer exists at all.
/// - **Guarded.** Building a slide runs inside the guard. If one fails, the whole carousel is hidden and reported;
///   the app keeps running.
///
/// **Screen readers.** The carousel is one adjustable element ("Slide 2 of 4"), then its slides: swiping up or down
/// moves to the next or previous slide and says which is in front, whatever indicator is drawn (none too).
///
/// **Extension points.** `onPageChange` (slide view events, the dots), `go(to:animated:)`, `currentPage` and
/// `pageCount`, and `setFooter(_:height:)` for the dots or the counter under the slides.
///
/// The carousel is its scroll view's delegate. UIKit asks a delegate, by name, whether it answers to each call, and
/// the carousel answers to five; it is handed over with the scroll view's own setter and doesn't name the delegate
/// protocol, which would put the whole list of that protocol's calls into the SDK.
@MainActor
final class MsgCarouselView: UIView {
    let pageCount: Int
    let settings: MsgCarouselSettings
    private(set) var currentPage = 0
    /// Called when another slide becomes the current one.
    var onPageChange: ((Int) -> Void)?
    /// Called once when a slide couldn't be built: the owner takes the carousel out. Called on the turn of the
    /// main thread after the failure (which may have been inside a layout pass or a scroll); the carousel hides
    /// itself at once.
    var onFailure: ((MsgSkipReason) -> Void)?

    let scroll = UIScrollView()
    private let slideHeight: CGFloat
    private let isRTL: Bool
    private let ambient: MsgAmbient
    private let guardian: MsgGuard
    let message: MsgRef
    private let makePage: (Int) throws -> UIView
    /// The slides that exist as views now. Each one's `tag` is its place on the track: a slot, or -1 and `pageCount`
    /// for the wrapped neighbours at the ends.
    private var pages = ContiguousArray<UIView>()
    private var timer: Timer?
    private var isTouching = false
    private var touchEnded: UInt64?
    private var failed = false
    /// Counts the moves asked for, so a late check of one move never touches the next.
    private var moveCount = 0
    /// How long a move may take before it is put in place.
    static let moveSeconds = 0.6
    private let clock: MsgClock
    private lazy var watcher = MsgVisibilityWatcher(view: self) { [weak self] in self?.refreshAutoSwipe() }
    private var laidOutWidth: CGFloat = -1
    /// The carousel as screen readers know it: an indicator that draws nothing, under the slides.
    private(set) var adjuster: MsgCarouselIndicator?
    private var footer: UIView?
    private var footerHeight: CGFloat = 0

    /// The height the carousel needs: the slides and whatever sits under them.
    var totalHeight: CGFloat { slideHeight + footerHeight }

    /// Puts a view under the slides (the dots, the counter), `height` points tall. Set it before the carousel is
    /// shown: the place takes the carousel's ``totalHeight``.
    func setFooter(_ view: UIView?, height: CGFloat) {
        footer?.removeFromSuperview()
        footer = view
        footerHeight = view == nil ? 0 : max(0, MsgGeometry.clean(height))
        if let view = view { addSubview(view) }
        laidOutWidth = -1
        setNeedsLayout()
    }

    /// `makePage` builds the view of one slide, sized for ``slideWidth(for:)``; it may throw.
    init(pageCount: Int, settings: MsgCarouselSettings, slideHeight: CGFloat, isRTL: Bool, ambient: MsgAmbient,
         guardian: MsgGuard, message: MsgRef, clock: MsgClock = MsgSystemClock(), makePage: @escaping (Int) throws -> UIView) {
        self.pageCount = max(0, min(pageCount, MsgLimits.maxSlides))
        self.settings = settings
        self.slideHeight = max(0, MsgGeometry.clean(slideHeight))
        self.isRTL = isRTL
        self.ambient = ambient
        self.guardian = guardian
        self.message = message
        self.clock = clock
        self.makePage = makePage
        super.init(frame: .zero)
        clipsToBounds = true
        listen()
        scroll.showsHorizontalScrollIndicator = false
        scroll.showsVerticalScrollIndicator = false
        scroll.scrollsToTop = false
        scroll.alwaysBounceVertical = false
        scroll.clipsToBounds = false
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.decelerationRate = .fast
        scroll.isScrollEnabled = self.pageCount > 1
        addSubview(scroll)
        let element = MsgCarouselIndicator(style: .none, carousel: self, active: MsgDesignFrameStyles.ink, inactive: MsgDesignFrameStyles.ink)
        element.bounds.size = CGSize(width: 1, height: 1)
        insertSubview(element, at: 0)
        adjuster = element
        ambient.listen(self) { [weak self] in self?.refreshAutoSwipe() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// How wide one slide is when the carousel is `width` wide ("peek" and "centered_peek" show neighbours).
    static func slideWidth(for width: CGFloat, settings: MsgCarouselSettings, pageCount: Int) -> CGFloat {
        max(0, CGFloat(settings.track(width: Double(width), slides: pageCount).slideWidth))
    }

    private var track: MsgCarouselTrack { settings.track(width: Double(bounds.width), slides: pageCount) }
    private var slideWidth: CGFloat { max(0, CGFloat(track.slideWidth)) }
    /// The distance from one slide to the next.
    private var stride: CGFloat { CGFloat(track.pitch) }
    /// The current slide's left edge in the carousel (right to left mirrors the track).
    private var lead: CGFloat {
        let track = track
        return isRTL ? bounds.width - CGFloat(track.slideWidth + track.x) : CGFloat(track.x)
    }

    // MARK: Layout and recycling

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, abs(bounds.width - laidOutWidth) > 0.5 else { return }
        laidOutWidth = bounds.width
        scroll.delegate = nil   // moving the content while laying out is not a swipe
        scroll.frame = CGRect(x: 0, y: 0, width: bounds.width, height: slideHeight)
        // The system's own paging stops once every width of the carousel: right only when that is how far apart the
        // slides are. A full slide on a place wider than the column isn't; the carousel's own snapping serves it
        scroll.isPagingEnabled = abs(stride - bounds.width) < 0.5
        // As large as the carousel for screen readers, and one point across for drawing (it draws nothing, and
        // holds no picture the size of the carousel)
        adjuster?.transform = CGAffineTransform(scaleX: bounds.width, y: bounds.height)
        adjuster?.center = CGPoint(x: bounds.midX, y: bounds.midY)
        footer?.frame = CGRect(x: 0, y: slideHeight, width: bounds.width, height: footerHeight)
        scroll.contentSize = CGSize(width: stride * CGFloat(max(0, pageCount - 1)) + bounds.width, height: slideHeight)
        for view in pages { view.frame = frame(at: view.tag) }
        scroll.contentOffset = CGPoint(x: offset(ofPage: currentPage), y: 0)
        listen()
        updatePages()
        refreshAutoSwipe()
    }

    /// Right-to-left languages start at the right and swipe the other way.
    private func slot(_ page: Int) -> Int { isRTL ? pageCount - 1 - page : page }

    private func offset(ofPage page: Int) -> CGFloat { stride * CGFloat(slot(page)) }

    /// The frame of the slide at `position` on the track (a slot; -1 and `pageCount` are the wrapped neighbours).
    private func frame(at position: Int) -> CGRect {
        CGRect(x: lead + stride * CGFloat(position), y: 0, width: slideWidth, height: slideHeight)
    }

    /// Whether `position` holds a slide: a slot, or, looping with peeking slides, a wrapped neighbour where a
    /// neighbour shows ("peek" shows one only at the end side; right to left, that is the left).
    private func holdsSlide(_ position: Int) -> Bool {
        if (0..<pageCount).contains(position) { return true }
        guard settings.loop, settings.slideSize != .full, pageCount > 1, position == -1 || position == pageCount else { return false }
        return settings.slideSize == .centeredPeek || (position == -1) == isRTL
    }

    /// Builds the current slide and its neighbours; lets go of the rest. Only the current one is read aloud.
    private func updatePages() {
        guard !failed, pageCount > 0, bounds.width > 0 else { return }
        let here = slot(currentPage)
        var kept = ContiguousArray<UIView>()
        for view in pages {
            if abs(view.tag - here) > 1 { view.removeFromSuperview() } else { kept.append(view) }
        }
        pages = kept
        for position in (here - 1)...(here + 1) where holdsSlide(position) && !build(position) { return fail() }
        for view in pages { view.accessibilityElementsHidden = view.tag != here }
    }

    /// Makes the slide at `position` unless it exists. False when it can't be built (reported).
    private func build(_ position: Int) -> Bool {
        for view in pages where view.tag == position { return true }
        let made = guardian.runTimed(.carouselPage, message) { try makePage(slot((position + pageCount) % pageCount)) }
        guard let view = made else { return false }
        view.tag = position
        if bounds.width > 0 { view.frame = frame(at: position) }
        if settings.slideCornerRadius > 0 {
            view.layer.cornerRadius = CGFloat(settings.slideCornerRadius)
            view.layer.masksToBounds = true
        }
        scroll.addSubview(view)
        pages.append(view)
        return true
    }

    private func fail() {
        guard !failed else { return }
        failed = true
        stopTimer()
        for view in pages { view.removeFromSuperview() }
        pages.removeAll()
        isHidden = true
        MsgMain.async { [weak self] in self?.onFailure?(.renderFailed) }
    }

    /// Builds the first slide now, before the carousel is shown anywhere: a carousel whose slides can't be built
    /// never appears, not even for a moment. False when it failed (reported).
    func buildFirstPage() -> Bool {
        guard !failed, pageCount > 0 else { return false }
        if build(slot(currentPage)) { return true }
        fail()
        return false
    }

    /// How many slides exist as views right now (never more than three).
    var livePageCount: Int { pages.count }

    // MARK: Moving

    /// Shows `page` (next and previous for screen readers, and the automatic moves).
    func go(to page: Int, animated: Bool) {
        guard (0..<pageCount).contains(page), bounds.width > 0 else { return }
        let target = CGPoint(x: offset(ofPage: page), y: 0)
        let moves = animated && !ambient.reduceMotion && window != nil && UIView.areAnimationsEnabled
        moveCount += 1
        scroll.setContentOffset(target, animated: moves)
        guard moves else { return settle() }
        // The slide takes about a third of a second to move. Where nothing animates (an app whose screen isn't
        // being drawn, a test host), it would never arrive: it is then put in place
        let move = moveCount
        MsgMain.after(Self.moveSeconds) { [weak self] in
            guard let self = self, self.moveCount == move, !self.isTouching, abs(self.scroll.contentOffset.x - target.x) > 0.5 else { return }
            self.scroll.setContentOffset(target, animated: false)
            self.settle()
        }
    }

    /// Makes the carousel its scroll view's delegate.
    private func listen() {
        _ = scroll.perform(#selector(setter: UIScrollView.delegate), with: self)
    }

    // MARK: What the scroll view calls (by these names)

    @objc(scrollViewDidScroll:)
    func scrollViewDidScroll(_ scrollView: UIScrollView) { settle() }

    private func settle() {
        guard stride > 0 else { return }
        let nearest = MsgAutoSwipe.page(offset: Double(scroll.contentOffset.x), pageWidth: Double(stride), count: pageCount)
        let page = slot(nearest)
        guard page != currentPage else { return }
        currentPage = page
        updatePages()
        adjuster?.update(page: page)
        onPageChange?(page)
    }

    @objc(scrollViewWillBeginDragging:)
    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        isTouching = true
        moveCount += 1   // the person took over: no move is put in place under their finger
        refreshAutoSwipe()
    }

    @objc(scrollViewWillEndDragging:withVelocity:targetContentOffset:)
    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        // Peeking slides are narrower than the scroll view, so the snapping is done here
        guard !scroll.isPagingEnabled, stride > 0 else { return }
        var target = MsgAutoSwipe.page(offset: Double(scroll.contentOffset.x), pageWidth: Double(stride), count: pageCount)
        if abs(velocity.x) > 0.3 { target = slot(currentPage) + (velocity.x > 0 ? 1 : -1) }
        target = min(pageCount - 1, max(0, target))
        targetContentOffset.pointee.x = stride * CGFloat(target)
    }

    @objc(scrollViewDidEndDragging:willDecelerate:)
    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { touchReleased() }
    }

    @objc(scrollViewDidEndDecelerating:)
    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { touchReleased() }

    private func touchReleased() {
        isTouching = false
        touchEnded = clock.nowNanos()
        refreshAutoSwipe()
    }

    // MARK: Auto-swipe

    override func didMoveToWindow() {
        super.didMoveToWindow()
        watcher.windowChanged()
        if window == nil { stopTimer() }
    }

    /// The conditions as they are now.
    var conditions: MsgAutoSwipeConditions {
        MsgAutoSwipeConditions(movesByItself: settings.movement == .auto, slideCount: failed ? 0 : pageCount,
                               isOnScreen: MsgVisibility.fraction(of: self) >= 0.5, appIsActive: ambient.appIsActive,
                               overlayIsOpen: ambient.overlayIsOpen, reduceMotion: ambient.reduceMotion,
                               screenReader: ambient.screenReader, isTouching: isTouching)
    }

    /// True while the one auto-swipe timer exists.
    var isAutoSwipeScheduled: Bool { timer != nil }

    /// Works out again whether the carousel may move by itself, and starts or stops the timer to match. Called
    /// whenever something that matters changes; cheap enough to call often.
    func refreshAutoSwipe() {
        let since = touchEnded.map { clock.millisecondsSince($0) / 1_000 }
        guard let delay = MsgAutoSwipe.nextMove(conditions, interval: settings.intervalSeconds, sinceTouchEnded: since) else {
            return stopTimer()
        }
        if timer != nil { return }   // already counting down
        let made = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fire() }
        }
        timer = made
        RunLoop.main.add(made, forMode: .default)
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    /// The timer ran out (tests call this instead of waiting).
    func fire() {
        timer = nil
        touchEnded = nil
        // The conditions may have changed since the timer was set
        guard MsgAutoSwipe.nextMove(conditions, interval: settings.intervalSeconds, sinceTouchEnded: nil) != nil else { return }
        if let next = MsgAutoSwipe.next(after: currentPage, count: pageCount, loop: settings.loop) {
            go(to: next, animated: true)
            refreshAutoSwipe()
        }
    }
}
