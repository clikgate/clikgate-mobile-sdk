import CoreText
import UIKit

/// The block components: each draws one kind of block for its box, on top of the core's plain drawing (the box,
/// its image, its text lines where the engine put them). None of them sizes or positions anything.
///
/// - Heading and text: screen readers read them in order; headings are headers.
/// - Image: its text description is what a screen reader reads.
/// - Button: a button with its label, at least 44 points to touch, dimmed while pressed.
/// - Badge, divider, spacer: as drawn; dividers and spacers are skipped by screen readers.
/// - Icon: the fixed icon set, drawn as vectors in the icon's colour.
/// - Countdown: ticks every second while on screen; tells its owner when it ended (a countdown that hides at its
///   end is then laid out again without it).
/// - Progress: "2/3" for screen readers.
enum MsgBlocks {
    /// Registers every component with `components`. `onCountdownEnd` is called with the message whose countdown
    /// reached zero.
    @MainActor
    static func register(in components: MsgComponents, onCountdownEnd: @escaping @MainActor (MsgRef) -> Void) {
        let text = MsgTextComponent()
        for kind in [MsgBlockKind.heading, .text, .badge, .button, .container] { components.register(text, for: kind) }
        components.register(MsgImageComponent(), for: .image)
        components.register(MsgIconComponent(), for: .icon)
        components.register(MsgQuietComponent(), for: .divider)
        components.register(MsgQuietComponent(), for: .spacer)
        components.register(MsgCountdownComponent(onEnd: onCountdownEnd), for: .countdown)
        components.register(MsgProgressComponent(), for: .progress)
    }
}

/// Text, headings, badges, buttons and containers: the plain drawing plus what screen readers need.
@MainActor
struct MsgTextComponent: MsgBlockComponent {
    func makeView(_ box: MsgBox, _ context: MsgSurfaceContext) throws -> UIView {
        let view = try MsgPlainComponent().makeView(box, context)
        switch box.kind {
        case .heading: view.accessibilityTraits = .header
        case .button: view.accessibilityTraits = .button
        case .container: view.isAccessibilityElement = false
        default: break
        }
        return view
    }
}

@MainActor
struct MsgImageComponent: MsgBlockComponent {
    func makeView(_ box: MsgBox, _ context: MsgSurfaceContext) throws -> UIView {
        let view = try MsgPlainComponent().makeView(box, context)
        let words = box.block.altId.flatMap { context.prepared.env.texts[$0] } ?? ""
        view.isAccessibilityElement = !words.isEmpty
        view.accessibilityLabel = words
        view.accessibilityTraits = .image
        return view
    }
}

/// Dividers and spacers: nothing for a screen reader.
@MainActor
struct MsgQuietComponent: MsgBlockComponent {
    func makeView(_ box: MsgBox, _ context: MsgSurfaceContext) throws -> UIView {
        let view = try MsgPlainComponent().makeView(box, context)
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        return view
    }
}

/// The fixed icon set, drawn as strokes on a 24 × 24 grid scaled to the icon's box (the same shapes the
/// dashboard's previews draw).
@MainActor
struct MsgIconComponent: MsgBlockComponent {
    /// (kind, numbers, filled): `l` a line through points, `p` a closed shape, `r` a rounded box (two corners),
    /// `e` an ellipse (two corners), `d` a dot (its centre).
    static let shapes: [String: [(Character, [CGFloat], Bool)]] = [
        "arrow_right": [("l", [4, 12, 19, 12], false), ("l", [13, 6, 19, 12, 13, 18], false)],
        "bell": [("l", [6, 17, 6, 11, 8, 6, 12, 4, 16, 6, 18, 11, 18, 17, 6, 17], false), ("l", [10, 20, 14, 20], false)],
        "calendar": [("r", [4, 6, 20, 20], false), ("l", [4, 10, 20, 10], false), ("l", [8, 3, 8, 7], false)],
        "check": [("l", [5, 12, 10, 17, 19, 7], false)],
        "clock": [("e", [3, 3, 21, 21], false), ("l", [12, 7, 12, 12, 16, 14], false)],
        "close": [("l", [6, 6, 18, 18], false), ("l", [18, 6, 6, 18], false)],
        "gift": [("r", [4, 10, 20, 20], false), ("r", [3, 7, 21, 10], false), ("l", [12, 7, 12, 20], false)],
        "heart": [("p", [12, 20, 4, 12, 4, 8, 7, 5, 10, 5, 12, 8, 14, 5, 17, 5, 20, 8, 20, 12], true)],
        "info": [("e", [3, 3, 21, 21], false), ("l", [12, 11, 12, 17], false), ("d", [12, 7.5], true)],
        "lock": [("r", [5, 11, 19, 20], true), ("l", [8, 11, 8, 7, 12, 4, 16, 7, 16, 11], false)],
        "megaphone": [("p", [4, 10, 14, 5, 14, 19, 4, 14], true), ("l", [17, 9, 20, 7], false)],
        "phone": [("r", [7, 3, 17, 21], false), ("l", [11, 18, 13, 18], false)],
        "shield": [("p", [12, 3, 19, 6, 19, 12, 12, 21, 5, 12, 5, 6], false)],
        "shopping_bag": [("r", [5, 8, 19, 20], false), ("l", [9, 8, 9, 6, 12, 4, 15, 6, 15, 8], false)],
        "star": [("p", [12, 3, 14.6, 9, 21, 9.3, 16, 13.4, 17.6, 20, 12, 16.4, 6.4, 20, 8, 13.4, 3, 9.3, 9.4, 9], true)],
        "tag": [("p", [3, 12, 12, 3, 21, 3, 21, 12, 12, 21], false), ("d", [16.5, 7.5], true)],
        "ticket": [("r", [3, 7, 21, 17], false), ("l", [14, 7, 14, 17], false)],
        "trophy": [("p", [7, 4, 17, 4, 16, 11, 12, 14, 8, 11], true), ("l", [12, 14, 12, 18, 8, 20, 16, 20], false)],
        "user": [("e", [8, 4, 16, 12], false), ("l", [4, 21, 6, 16, 12, 14, 18, 16, 20, 21], false)],
        "users": [("e", [4, 5, 11, 12], false), ("e", [13, 5, 20, 12], false), ("l", [2, 20, 7, 15, 12, 18, 17, 15, 22, 20], false)],
        "wallet": [("r", [3, 6, 21, 19], false), ("r", [14, 10, 21, 15], true)],
        "warning": [("p", [12, 3, 22, 20, 2, 20], false), ("l", [12, 9, 12, 14], false), ("d", [12, 17], true)],
    ]

    /// The icon's outline and fill in a box of `size`.
    static func paths(_ name: String, size: CGSize) -> (stroke: CGPath, fill: CGPath, width: CGFloat)? {
        guard let shapes = shapes[name], size.width > 0, size.height > 0 else { return nil }
        let unit = min(size.width, size.height) / 24
        let left = (size.width - 24 * unit) / 2, top = (size.height - 24 * unit) / 2
        func point(_ values: [CGFloat], _ index: Int) -> CGPoint {
            CGPoint(x: left + values[index] * unit, y: top + values[index + 1] * unit)
        }
        let stroke = CGMutablePath(), fill = CGMutablePath()
        for (kind, values, filled) in shapes {
            guard values.count >= 2, values.count % 2 == 0 else { continue }
            let shape = CGMutablePath()
            switch kind {
            case "l", "p":
                shape.move(to: point(values, 0))
                for index in Swift.stride(from: 2, to: values.count, by: 2) { shape.addLine(to: point(values, index)) }
                if kind == "p" { shape.closeSubpath() }
            case "r", "e":
                guard values.count == 4 else { continue }
                let a = point(values, 0), b = point(values, 2)
                let rect = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
                if kind == "r" {
                    let radius = min(2 * unit, rect.width / 2, rect.height / 2)
                    shape.addRoundedRect(in: rect, cornerWidth: radius, cornerHeight: radius)
                } else {
                    shape.addEllipse(in: rect)
                }
            default:
                let centre = point(values, 0), radius = 1.3 * unit
                fill.addEllipse(in: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius))
                continue
            }
            stroke.addPath(shape)
            if filled { fill.addPath(shape) }
        }
        return (stroke, fill, max(0.5, 2 * unit))
    }

    func makeView(_ box: MsgBox, _ context: MsgSurfaceContext) throws -> UIView {
        let view = try MsgPlainComponent().makeView(box, context)
        view.isAccessibilityElement = false
        view.accessibilityElementsHidden = true
        guard let name = box.block.iconName else { throw MsgSkipReason.unknownIcon }
        guard let drawn = Self.paths(name, size: CGSize(width: box.w, height: box.h)) else { throw MsgSkipReason.unknownIcon }
        let color = (box.style.color ?? MsgDesignFrameStyles.ink).cgColor
        let line = CAShapeLayer(), solid = CAShapeLayer()
        line.path = drawn.stroke
        line.strokeColor = color
        line.fillColor = nil
        line.lineWidth = drawn.width
        line.lineCap = .round
        line.lineJoin = .round
        solid.path = drawn.fill
        solid.fillColor = color
        for layer in [solid, line] {
            layer.frame = try MsgGeometry.frame(x: 0, y: 0, w: box.w, h: box.h)
            layer.actions = ["bounds": NSNull(), "position": NSNull(), "path": NSNull()]
            view.layer.addSublayer(layer)
        }
        return view
    }
}

/// A countdown that ticks: the digits are drawn again every second while the countdown is in a window (no timer
/// while it isn't), from the box the engine laid out, so nothing moves.
@MainActor
struct MsgCountdownComponent: MsgBlockComponent {
    let onEnd: @MainActor (MsgRef) -> Void

    func makeView(_ box: MsgBox, _ context: MsgSurfaceContext) throws -> UIView {
        let made = try MsgPlainComponent().makeView(box, context)
        guard let view = made as? MsgBoxView, let target = box.block.countdownTo, let size = box.fontSize else { return made }
        let caption = box.caption
        let captionRun = caption.map { caption in
            MsgTextRun(lines: caption.text.lines, font: context.font(for: box, size: caption.fontSize, weight: 400),
                       color: (box.style.color ?? MsgDesignFrameStyles.ink).cgColor,
                       lineHeight: CGFloat(caption.fontSize * MsgDesignFrameStyles.captionLineHeight), left: 0, width: CGFloat(box.w),
                       top: 0, align: box.textAlign)
        }
        let top = CGFloat(caption.map { $0.height + MsgDesignFrameStyles.countdownGap } ?? 0)
        let digits = MsgTextRun(lines: [""], font: context.font(for: box, size: size), color: (box.style.color ?? MsgDesignFrameStyles.ink).cgColor,
                                lineHeight: CGFloat(size * box.style.lineHeight), left: 0, width: CGFloat(box.w), top: top, align: box.textAlign)
        let words = caption?.text.lines.joined(separator: " ")
        let ticker = MsgTicker(target: target, hides: box.block.hidesAtEnd, message: context.prepared.message) { [weak view] now in
            var run = digits
            run.lines = [MsgLayoutEngine.countdownText(to: target, from: now)]
            view?.setRuns((captionRun.map { [$0] } ?? []) + [run])
            view?.accessibilityLabel = ([words] + [MsgTicker.spoken(until: target, from: now)]).compactMap { $0 }.joined(separator: ", ")
        }
        ticker.onEnd = onEnd
        ticker.tick(at: context.prepared.env.now)
        view.addSubview(ticker)
        return view
    }
}

/// Ticks a countdown once a second while it is in a window.
@MainActor
final class MsgTicker: UIView {
    private let target: Date
    private let hides: Bool
    private let message: MsgRef
    private let draw: (Date) -> Void
    private var timer: Timer?
    var onEnd: ((MsgRef) -> Void)?

    init(target: Date, hides: Bool, message: MsgRef, draw: @escaping (Date) -> Void) {
        self.target = target
        self.hides = hides
        self.message = message
        self.draw = draw
        super.init(frame: .zero)
        isHidden = true
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        timer?.invalidate()
        timer = nil
        guard window != nil, target > Date() else { return }
        tick(at: Date())
        let made = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick(at: Date()) }
        }
        made.tolerance = 0.1
        RunLoop.main.add(made, forMode: .common)
        timer = made
    }

    var isTicking: Bool { timer != nil }

    func tick(at now: Date) {
        draw(now)
        guard now >= target, timer != nil || window != nil else { return }
        timer?.invalidate()
        timer = nil
        if hides { onEnd?(message) }
    }

    /// "1 day, 2 hours, 3 minutes" in the phone's language, for screen readers.
    static func spoken(until target: Date, from now: Date) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.day, .hour, .minute, .second]
        formatter.unitsStyle = .full
        formatter.maximumUnitCount = 3
        return formatter.string(from: max(0, target.timeIntervalSince(now))) ?? ""
    }
}

@MainActor
struct MsgProgressComponent: MsgBlockComponent {
    func makeView(_ box: MsgBox, _ context: MsgSurfaceContext) throws -> UIView {
        let view = try MsgPlainComponent().makeView(box, context)
        view.isAccessibilityElement = true
        view.accessibilityLabel = box.caption?.text.lines.joined(separator: " ")
        view.accessibilityValue = "\(box.progressDone)/\(box.progressTotal)"
        view.accessibilityTraits = .updatesFrequently
        return view
    }
}
