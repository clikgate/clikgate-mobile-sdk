import UIKit

/// The carousel's indicator under its slides: dots with the current one stretched into a pill (the default),
/// plain dots, or a "2 / 4" counter. For screen readers it is one adjustable element ("Slide 2 of 4"): swiping up
/// or down moves to the next or previous slide, so nobody has to swipe the slides themselves.
@MainActor
final class MsgCarouselIndicator: UIView {
    static let height: CGFloat = 24
    private let style: MsgCarouselSettings.Indicator
    private let count: Int
    private weak var carousel: MsgCarouselView?
    private let active: UIColor
    private let inactive: UIColor
    private var current = 0
    /// The "2 / 4" counter's text (the counter style only).
    private var counter: UILabel?

    init(style: MsgCarouselSettings.Indicator, carousel: MsgCarouselView, active: MsgColor, inactive: MsgColor) {
        self.style = style
        self.count = carousel.pageCount
        self.carousel = carousel
        self.active = UIColor(cgColor: active.cgColor)
        self.inactive = UIColor(cgColor: inactive.cgColor)
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        if style == .counter {
            let label = UILabel(frame: bounds)
            label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            label.textColor = self.active
            label.textAlignment = .center
            label.isAccessibilityElement = false
            addSubview(label)
            counter = label
        }
        update(page: carousel.currentPage)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func update(page: Int) {
        current = page
        accessibilityLabel = Self.slideLabel(page: page, count: count)
        counter?.text = count > 1 ? String(page + 1) + " / " + String(count) : nil
        setNeedsDisplay()
    }

    /// "Slide 2 of 4", in the app's language where the SDK has words of its own.
    static func slideLabel(page: Int, count: Int) -> String {
        [MsgPreviewMark.word(2) ?? "Slide", String(page + 1), MsgPreviewMark.word(3) ?? "of", String(count)].joined(separator: " ")
    }

    override func accessibilityIncrement() { move(+1) }
    override func accessibilityDecrement() { move(-1) }

    private func move(_ step: Int) {
        guard let carousel = carousel else { return }
        let target = carousel.currentPage + step
        guard (0..<carousel.pageCount).contains(target) else { return }
        carousel.go(to: target, animated: false)
        update(page: target)
        UIAccessibility.post(notification: .pageScrolled, argument: accessibilityLabel)
    }

    /// Where the indicator's marks are, in its own coordinates (reported as the carousel's `$indicator`).
    var marksFrame: CGRect {
        let width: CGFloat
        switch style {
        case .counter: width = 44
        case .pill: width = CGFloat(max(0, count - 1)) * 14 + 20
        default: width = CGFloat(max(0, count - 1)) * 14 + 8
        }
        return CGRect(x: (bounds.width - width) / 2, y: (bounds.height - 8) / 2 - (style == .counter ? 4 : 0),
                      width: width, height: style == .counter ? 16 : 8)
    }

    override func draw(_ rect: CGRect) {
        guard count > 1, style != .counter, let context = UIGraphicsGetCurrentContext() else { return }
        let marks = marksFrame
        var x = marks.minX
        for index in 0..<count {
            let wide = style == .pill && index == current
            let dot = CGRect(x: x, y: marks.minY, width: wide ? 20 : 8, height: 8)
            context.setFillColor((index == current ? active : inactive).cgColor)
            context.addPath(UIBezierPath(roundedRect: dot, cornerRadius: 4).cgPath)
            context.fillPath()
            x += dot.width + 6
        }
    }
}

/// The small "Preview" mark in a corner of a message shown with "Preview on my phone".
@MainActor
final class MsgPreviewMark: UILabel {
    /// What the mark is found by inside a message (it is left out of the picture a test phone sends).
    static let markTag = 0x50524556

    init() {
        super.init(frame: .zero)
        tag = Self.markTag
        text = Self.word(4) ?? "Preview"
        font = .systemFont(ofSize: 10, weight: .bold)
        textColor = .white
        backgroundColor = UIColor(red: 0.85, green: 0.2, blue: 0.2, alpha: 0.9)
        textAlignment = .center
        layer.cornerRadius = 4
        clipsToBounds = true
        isAccessibilityElement = true
        accessibilityLabel = text
        sizeToFit()
        bounds.size = CGSize(width: bounds.width + 10, height: 16)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The SDK's own words around a message (what screen readers say for its controls, and this mark), in the app's
    /// language: 1 "Close", 2 "Slide" and 3 "of" ("Slide 2 of 4"), 4 "Preview". Nil in a language the SDK has no
    /// words of its own in (English, and every language but these five): then English, and for "Close" UIKit's
    /// own word. The same words as the Android SDK, waiting for a native speaker's check.
    static func word(_ index: Int, in language: String = MsgLanguages.appLanguage()) -> String? {
        let language = MsgLanguages.base(language)
        for row in "fr/Fermer/Diapositive/sur/Aperçu|ha/Rufe/Shafi/cikin/Samfoti|ig/Mechie/Ihe ngosi/n'ime/Nlele|yo/Padé/Àwòrán/nínú/Àwòtẹ́lẹ̀|pcm/Close am/Slide/for/Preview"
            .components(separatedBy: "|") {
            let words = row.components(separatedBy: "/")
            if words.count == 5, words[0] == language { return words[index] }
        }
        return nil
    }

    /// Puts the mark in the top trailing corner of `view` (and keeps it there when the view changes size).
    func pin(to view: UIView) {
        view.addSubview(self)
        let inset: CGFloat = 6
        frame.origin = CGPoint(x: max(0, view.bounds.width - bounds.width - inset), y: inset)
        autoresizingMask = [.flexibleLeftMargin, .flexibleBottomMargin]
    }
}

/// Tells its owner when the view it sits in enters or leaves a window. A view the SDK doesn't own (a surface, a
/// carousel) gets one of these as an invisible child, so view counting needs no polling and no subclass.
@MainActor
final class MsgWindowProbe: UIView {
    var onWindowChange: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: .zero)
        isHidden = true
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        accessibilityElementsHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?()
    }
}

extension MsgRuntime {
    /// Swaps the message showing in `host`'s overlay for a newly prepared one (the app's language changed): built
    /// and swapped inside the guard. False when it couldn't be (the caller closes the overlay).
    func replaceOverlay(in host: MsgOverlayHost, with prepared: MsgPrepared) -> Bool {
        guard host.currentMessage?.id == prepared.message.id, let surface = makeSurface(prepared) else { return false }
        let swapped: Bool? = services.guardian.runTimed(.overlayLayout, prepared.message) {
            guard let controller = host.controller else { throw MsgSkipReason.hostUnavailable }
            controller.replaceSurface(surface)
            return true
        }
        return swapped == true
    }
}
