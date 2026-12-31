import ImageIO
import UIKit
import UserNotifications
import UserNotificationsUI

/// The expanded view of a rich push: what shows when the person presses and holds the notification, or pulls it
/// down. Add a Notification Content Extension target to the app and make its principal class a subclass:
///
///     import ClikgateRichPushContent
///     class NotificationViewController: ClikgateRichPushViewController {}
///
/// with the four categories of ``categories`` in `UNNotificationExtensionCategory` and the App Group the app
/// shares with its extensions in `ClikgateAppGroup`, both in the extension's Info.plist (see the guide).
/// It draws the design the app's `ClikgateRichPushService` extension checked and kept: a big image, a countdown
/// that counts, a progress bar or a carousel to swipe, and the design's buttons. It downloads nothing and sends
/// nothing. A notification without a checked design is drawn as its plain title and text.
///
/// Text follows the person's text size, colours follow light and dark mode, and every part is read by VoiceOver.
open class ClikgateRichPushViewController: UIViewController, UNNotificationContentExtension, UIScrollViewDelegate {
    /// The categories the extension's Info.plist names in `UNNotificationExtensionCategory`.
    public static let categories = ["cg_rp_big_image", "cg_rp_countdown", "cg_rp_progress", "cg_rp_carousel"]
    /// What a button's action identifier starts with; the rest is the button's ID in the design.
    public static let actionPrefix = "cg."

    private let stack = UIStackView()
    private var timer: Timer?
    private var model: RichModel?
    private var countdown: UILabel?
    private var pages: UIPageControl?
    private var pager: UIScrollView?
    private var slideCount = 0
    /// The folder shared with the app (tests use their own).
    var root = RichModel.root()

    open override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let bottom = stack.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        // (The view is as tall as its content asks; until it is, the content keeps its own height)
        bottom.priority = .defaultHigh
        NSLayoutConstraint.activate([stack.topAnchor.constraint(equalTo: view.topAnchor), bottom,
                                     stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                                     stack.trailingAnchor.constraint(equalTo: view.trailingAnchor)])
    }

    open override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        timer?.invalidate()
        timer = nil
    }

    // (The system calls a content extension on the main thread)
    nonisolated open func didReceive(_ notification: UNNotification) {
        MainActor.assumeIsolated {
            loadViewIfNeeded()
            show(notification.request.content)
        }
    }

    /// A button was tapped: the notification goes away and the app is told, which reports the tap and does what the
    /// button is for.
    nonisolated open func didReceive(_ response: UNNotificationResponse,
                         completionHandler completion: @escaping (UNNotificationContentExtensionResponseOption) -> Void) {
        completion(.dismissAndForwardAction)
    }

    // MARK: Drawing

    func show(_ content: UNNotificationContent) {
        timer?.invalidate()
        timer = nil
        countdown = nil
        pages = nil
        pager = nil
        for old in stack.arrangedSubviews { old.removeFromSuperview() }
        let model = RichModel(content, root: root)
        self.model = model
        guard let model = model else {
            // No checked design: the notification's own title and text, as the system would show them
            addText(content.title, content.body)
            return resize()
        }
        // (A carousel's slides are decoded smaller: up to five of them, in an extension with little memory)
        let pictures = model.pictures.compactMap { Self.picture($0, maxPixels: model.pictures.count > 1 ? 720 : 1_280) }
        if model.template == 3, pictures.count > 1, pictures.count == model.slides.count {
            addCarousel(pictures, model)
        } else if let first = pictures.first {
            addPicture(first, label: model.slides.first?.title ?? "", into: stack)
        }
        addText(model.title, model.text)
        if model.endsAt != nil { addCountdown(model) }
        if let progress = model.progress { addProgress(progress, model) }
        if !model.buttons.isEmpty, #available(iOS 12.0, *) {
            extensionContext?.notificationActions = model.buttons.map {
                UNNotificationAction(identifier: Self.actionPrefix + $0.id, title: $0.title, options: $0.foreground ? [.foreground] : [])
            }
        }
        resize()
    }

    private func resize() {
        let width = view.bounds.width > 0 ? view.bounds.width : UIScreen.main.bounds.width
        let fit = stack.systemLayoutSizeFitting(CGSize(width: width, height: 0), withHorizontalFittingPriority: .required,
                                                verticalFittingPriority: .fittingSizeLevel)
        preferredContentSize = CGSize(width: width, height: ceil(fit.height))
    }

    private func label(_ text: String, _ style: UIFont.TextStyle, bold: Bool = false, secondary: Bool = false) -> UILabel {
        let label = UILabel()
        label.text = text
        label.numberOfLines = 0
        var font = UIFont.preferredFont(forTextStyle: style)
        if bold, let descriptor = font.fontDescriptor.withSymbolicTraits(.traitBold) { font = UIFont(descriptor: descriptor, size: 0) }
        label.font = font
        label.adjustsFontForContentSizeCategory = true
        label.textColor = secondary ? .secondaryLabel : .label
        return label
    }

    /// `views` with the usual margin at the sides.
    private func padded(_ views: [UIView], axis: NSLayoutConstraint.Axis = .vertical) -> UIStackView {
        let box = UIStackView(arrangedSubviews: views)
        box.axis = axis
        box.spacing = axis == .vertical ? 4 : 8
        box.isLayoutMarginsRelativeArrangement = true
        box.layoutMargins = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 16)
        return box
    }

    private func addText(_ title: String, _ text: String) {
        var views: [UIView] = []
        if !title.isEmpty {
            let heading = label(title, .headline)
            heading.accessibilityTraits = .header
            views.append(heading)
        }
        if !text.isEmpty { views.append(label(text, .subheadline)) }
        guard !views.isEmpty else { return }
        let box = padded(views)
        box.layoutMargins.top = 4
        box.layoutMargins.bottom = 8
        stack.addArrangedSubview(box)
    }

    private func addPicture(_ image: UIImage, label: String, into parent: UIStackView) {
        let picture = UIImageView(image: image)
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        picture.isAccessibilityElement = !label.isEmpty
        picture.accessibilityLabel = label
        picture.accessibilityTraits = .image
        // As wide as the notification, as tall as the picture's shape asks, between a strip and a square
        let shape = min(1, max(0.25, image.size.height / max(1, image.size.width)))
        picture.heightAnchor.constraint(equalTo: picture.widthAnchor, multiplier: shape).isActive = true
        parent.addArrangedSubview(picture)
    }

    private func addCountdown(_ model: RichModel) {
        let clock = label("", .title2, bold: true)
        clock.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .monospacedDigitSystemFont(ofSize: 22, weight: .semibold))
        clock.accessibilityTraits = .updatesFrequently
        countdown = clock
        stack.addArrangedSubview(padded([clock]))
        tick()
        guard model.timeLeft(Date()) != nil else { return }
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        guard let model = model, let clock = countdown else { return }
        if let left = model.timeLeft(Date()) {
            clock.text = left
        } else {
            clock.text = model.over
            clock.isHidden = model.over.isEmpty
            timer?.invalidate()
            timer = nil
        }
    }

    private func addProgress(_ value: Double, _ model: RichModel) {
        let bar = UIProgressView(progressViewStyle: .default)
        bar.progress = Float(value)
        bar.trackTintColor = .tertiarySystemFill
        bar.heightAnchor.constraint(equalToConstant: 8).isActive = true
        bar.layer.cornerRadius = 4
        bar.clipsToBounds = true
        bar.isAccessibilityElement = true
        bar.accessibilityLabel = model.progressLabel
        bar.accessibilityValue = "\(Int((value * 100).rounded())) %"
        var views: [UIView] = [bar]
        if !model.progressLabel.isEmpty {
            let words = label(model.progressLabel, .footnote, secondary: true)
            words.isAccessibilityElement = false
            views.append(words)
        }
        let box = padded(views)
        box.layoutMargins.bottom = 12
        stack.addArrangedSubview(box)
    }

    // MARK: Carousel

    private func addCarousel(_ pictures: [UIImage], _ model: RichModel) {
        let scroll = UIScrollView()
        scroll.isPagingEnabled = true
        scroll.showsHorizontalScrollIndicator = false
        scroll.delegate = self
        let row = UIStackView()
        row.translatesAutoresizingMaskIntoConstraints = false
        row.alignment = .top
        // The first slide first in every language: the row doesn't turn round where the page starts at its left
        row.semanticContentAttribute = .forceLeftToRight
        scroll.semanticContentAttribute = .forceLeftToRight
        scroll.addSubview(row)
        NSLayoutConstraint.activate([row.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
                                     row.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
                                     row.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
                                     row.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
                                     row.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor)])
        slideCount = pictures.count
        for (index, picture) in pictures.enumerated() {
            let slide = index < model.slides.count ? model.slides[index] : RichModel.Slide()
            let page = UIStackView()
            page.axis = .vertical
            page.spacing = 6
            addPicture(picture, label: "", into: page)
            var words: [UIView] = []
            if !slide.title.isEmpty { words.append(label(slide.title, .subheadline, bold: true)) }
            if !words.isEmpty { page.addArrangedSubview(padded(words)) }
            // One element for VoiceOver: what the slide says and where it is in the row
            page.isAccessibilityElement = true
            page.accessibilityLabel = [slide.title, "\(index + 1) / \(pictures.count)"].filter { !$0.isEmpty }.joined(separator: ", ")
            page.accessibilityTraits = [.image, .button]
            page.tag = index
            page.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
            row.addArrangedSubview(page)
            page.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor).isActive = true
        }
        stack.addArrangedSubview(scroll)
        let dots = UIPageControl()
        dots.numberOfPages = pictures.count
        dots.pageIndicatorTintColor = .tertiaryLabel
        dots.currentPageIndicatorTintColor = .label
        dots.hidesForSinglePage = true
        dots.addTarget(self, action: #selector(paged(_:)), for: .valueChanged)
        stack.addArrangedSubview(dots)
        pages = dots
        pager = scroll
    }

    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView.bounds.width > 0 else { return }
        pages?.currentPage = Int((scrollView.contentOffset.x / scrollView.bounds.width).rounded())
    }

    /// (A move VoiceOver or the dots made ends here, not in a deceleration)
    public func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) { scrollViewDidEndDecelerating(scrollView) }

    @objc private func paged(_ dots: UIPageControl) {
        guard let scroll = pager else { return }
        // (VoiceOver and the dots move a slide at a time; no animation with Reduce Motion)
        scroll.setContentOffset(CGPoint(x: CGFloat(dots.currentPage) * scroll.bounds.width, y: 0),
                                animated: !UIAccessibility.isReduceMotionEnabled)
    }

    public override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        guard let dots = pages, direction == .left || direction == .right else { return false }
        let next = dots.currentPage + (direction == .left ? 1 : -1)
        guard next >= 0, next < slideCount else { return false }
        dots.currentPage = next
        paged(dots)
        UIAccessibility.post(notification: .pageScrolled, argument: "\(next + 1) / \(slideCount)")
        return true
    }

    /// A slide was tapped: the app opens, told which slide it was, and opens what the design says the slide opens.
    @objc private func tapped(_ tap: UITapGestureRecognizer) {
        guard let model = model, let index = tap.view?.tag, index < model.slides.count else { return }
        RichModel.noteTap(slide: model.slides[index].id, group: model.group, root: root)
        if #available(iOS 12.0, *) { extensionContext?.performNotificationDefaultAction() }
    }

    // MARK: Pictures

    /// A picture no larger than a notification shows (the extension has little memory); nil when it can't be read.
    static func picture(_ file: URL, maxPixels: Int = 1_280) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: maxPixels, kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}
