import CoreText
import UIKit

/// The last check before a number reaches a view. UIKit and Core Animation stop the app when they are given a
/// frame that isn't finite, so nothing is assigned to a view or a layer without passing through here.
enum MsgGeometry {
    /// A frame from layout numbers; throws unless every number is finite, in range and not negative in size.
    static func frame(x: Double, y: Double, w: Double, h: Double) throws -> CGRect {
        guard x.isFinite, y.isFinite, w.isFinite, h.isFinite, w >= 0, h >= 0,
              abs(x) <= MsgLimits.maxCoordinate, abs(y) <= MsgLimits.maxCoordinate,
              w <= MsgLimits.maxCoordinate, h <= MsgLimits.maxCoordinate else { throw MsgSkipReason.layoutFailed }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Stops `layer` animating its own changes of size, place, picture and shape: a box appears as it is. (Handed
    /// over with the layer's own setter, so the protocol of layer actions needn't be named for "no action".)
    @inline(never)
    static func still(_ layer: CALayer) {
        let none = NSMutableDictionary()
        for key in "bounds position contents path".components(separatedBy: " ") { none.setObject(NSNull(), forKey: key as NSString) }
        _ = layer.perform(#selector(setter: CALayer.actions), with: none)
    }

    /// `value` when it is finite and within ±`limit`, else `fallback`.
    static func clean(_ value: CGFloat, limit: CGFloat = CGFloat(MsgLimits.maxCoordinate), fallback: CGFloat = 0) -> CGFloat {
        value.isFinite && abs(value) <= limit ? value : fallback
    }

    static func clean(_ size: CGSize) -> CGSize {
        CGSize(width: max(0, clean(size.width)), height: max(0, clean(size.height)))
    }
}

extension MsgColor {
    var cgColor: CGColor {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let parts = [CGFloat(red) / 255, CGFloat(green) / 255, CGFloat(blue) / 255, CGFloat(alpha) / 255]
        return CGColor(colorSpace: space, components: parts) ?? UIColor.clear.cgColor
    }
}

/// One run of text lines inside a view: already broken into lines by the engine, drawn line by line with CoreText
/// exactly where the engine put them (each line font size × line height tall, the text centred in its line).
struct MsgTextRun {
    var lines: [String]
    var font: CTFont
    var color: CGColor
    /// The height of one line, in the view's units.
    var lineHeight: CGFloat
    /// Left edge and width of the space the lines are aligned in.
    var left: CGFloat
    var width: CGFloat
    /// Top of the first line.
    var top: CGFloat
    /// `start` is the left edge (the engine has already mirrored right-to-left layouts).
    var align: MsgAlign
    var letterSpacing: CGFloat = 0
    /// One line that is never wrapped or cut: drawn smaller, as a whole, when it is wider than `width` (countdown
    /// digits).
    var fits = false
    /// For each line, the mark that sets it in its paragraph's direction (none: every line from the left).
    var marks: [String] = []
}

/// A block's box: background (colour, gradient or image), corner radius, border, shadow, opacity, and any text
/// runs on top. Every block is one of these, positioned by the surface from the engine's numbers. Buttons use the
/// control behaviour; everything else ignores touches.
final class MsgBoxView: UIControl, MsgBoxDrawing {
    private(set) var box: MsgBox
    private let image: MsgDecodedImage?
    private var fillLayer: CALayer?
    private(set) var runs: [MsgTextRun] = []
    /// Called when a button is tapped.
    var onTap: ((MsgBox) -> Void)?

    /// A button's touch is the button's own. A single tap that a view around it is listening for (a message that
    /// can also be tapped as a whole) doesn't begin on a button, so the button's action runs and no other. The
    /// system keeps such a tap away from its own controls only, and this is a plain control.
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        if isUserInteractionEnabled, recognizer.view !== self, let tap = recognizer as? UITapGestureRecognizer,
           tap.numberOfTapsRequired == 1, tap.numberOfTouchesRequired == 1 {
            return false
        }
        return super.gestureRecognizerShouldBegin(recognizer)
    }

    init(box: MsgBox, image: MsgDecodedImage? = nil) {
        self.box = box
        self.image = image
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
        applyStyle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    private func applyStyle() {
        let style = box.style
        let radius = CGFloat(box.radius)
        alpha = CGFloat(min(1, max(0, box.opacity)))
        layer.cornerRadius = radius
        if case .color(let color)? = style.background { layer.backgroundColor = color.cgColor }
        if style.borderWidth > 0, let color = style.borderColor {
            layer.borderWidth = CGFloat(style.borderWidth)
            layer.borderColor = color.cgColor
        }
        if let shadow = style.shadow, let color = shadow.color {
            layer.shadowColor = MsgColor(red: color.red, green: color.green, blue: color.blue).cgColor
            layer.shadowOpacity = Float(color.alpha) / 255
            layer.shadowOffset = CGSize(width: shadow.x, height: shadow.y)
            layer.shadowRadius = CGFloat(shadow.blur / 2)
        }
        var fill: CALayer?
        if let picture = image {
            let layer = CALayer()
            layer.contents = picture.image
            let contain = box.kind == .image && box.block.fit == .contain
            layer.contentsGravity = contain ? .resizeAspect : .resizeAspectFill
            fill = layer
        } else if case .gradient(let gradient)? = style.background {
            let layer = CAGradientLayer()
            layer.colors = gradient.stops.map { $0.color.cgColor }
            layer.locations = gradient.stops.map { NSNumber(value: $0.at) }
            fill = layer
        }
        if let fill = fill {
            fill.masksToBounds = true
            fill.cornerRadius = radius
            // No implicit animations: a box appears as it is
            MsgGeometry.still(fill)
            layer.insertSublayer(fill, at: 0)
            fillLayer = fill
        }
        if box.kind == .button {
            isUserInteractionEnabled = true
            addTarget(self, action: #selector(tapped), for: .touchUpInside)
            isAccessibilityElement = true
            accessibilityTraits = .button
        }
    }

    /// Text to draw on top of the box. Also what a screen reader reads, until the block code says otherwise.
    func setRuns(_ runs: [MsgTextRun]) {
        self.runs = runs
        let words = runs.flatMap { $0.lines }.joined(separator: " ")
        if !words.isEmpty {
            isAccessibilityElement = true
            accessibilityLabel = words
            if box.kind != .button { accessibilityTraits = box.kind == .heading ? .header : .staticText }
        }
        setNeedsDisplay()
    }

    /// Its text in `color` (an add-on's part that is chosen), or in the colours it was made with (nil).
    func recolor(_ color: CGColor?) {
        if made.isEmpty { made = runs }
        runs = made
        if let color = color { for index in runs.indices { runs[index].color = color } }
        setNeedsDisplay()
    }

    private var made: [MsgTextRun] = []

    /// A progress bar: a track and the filled part, `top` units down, filled from the start side (the right, right to
    /// left).
    /// (Drawn with the text, pill-shaped; the filled part at least as long as it is tall, and none at 0.)
    func setBar(top: CGFloat, height: CGFloat, track: CGColor, fill: CGColor, share: CGFloat, fromRight: Bool = false) {
        bar = (top, height, track, fill, min(1, max(0, MsgGeometry.clean(share))), fromRight)
        setNeedsDisplay()
    }

    private var bar: (top: CGFloat, height: CGFloat, track: CGColor, fill: CGColor, share: CGFloat, fromRight: Bool)?

    /// How many points one of this view's units is on screen (the surface's scale).
    private var pointsPerUnit: CGFloat = 1

    /// Where the box answers to touches, and the whole frame, both in the box's own units. Nil: it takes no tap.
    private var reach: CGRect?
    private var around = CGRect.zero
    /// Whether the box dims while it is pressed.
    private var dims = true

    /// Sets where a button or a tappable block answers to touches (nil: it lost its tap to another one).
    func setReach(_ reach: CGRect?, around: CGRect) {
        guard box.kind == .button || box.block.tap != nil || box.block.extra != nil else { return }
        self.reach = reach
        self.around = around
        if box.kind == .button || reach == nil { isUserInteractionEnabled = reach != nil }
    }

    /// Makes a block that isn't a button take a tap: a button for screen readers, called by `label`.
    func makeTappable(label: String?) {
        guard box.kind != .button, !isUserInteractionEnabled else { return }
        isUserInteractionEnabled = true
        dims = !box.block.plainPress
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
        isAccessibilityElement = true
        accessibilityTraits = .button
        if let label = label, !label.isEmpty { accessibilityLabel = label }
    }

    /// What is touched is at least 44 points across on screen, even when the design is scaled down: inside the
    /// message the box's own area (which never overlaps another's), and for a button at the message's edge as far
    /// outside the message as 44 points about its middle reach.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard let reach = reach else { return super.point(inside: point, with: event) }
        if reach.contains(point) { return true }
        guard box.kind == .button, !around.contains(point) else { return false }
        let wanted = 44 / max(0.1, pointsPerUnit)
        return bounds.insetBy(dx: min(0, (bounds.width - wanted) / 2), dy: min(0, (bounds.height - wanted) / 2)).contains(point)
    }

    /// The same for screen readers and Switch Control: the area that answers is what they outline and activate.
    override var accessibilityFrame: CGRect {
        get { reach.map { UIAccessibility.convertToScreenCoordinates($0, in: self) } ?? super.accessibilityFrame }
        set { super.accessibilityFrame = newValue }
    }

    /// Sharper text when the surface is scaled up: the backing store follows the screen scale times the surface's.
    func setRenderScale(_ scale: CGFloat, pointsPerUnit: CGFloat = 1) {
        self.pointsPerUnit = MsgGeometry.clean(pointsPerUnit, limit: 100, fallback: 1)
        let wanted = min(6, max(1, MsgGeometry.clean(scale, fallback: 2)))
        if abs(contentScaleFactor - wanted) > 0.01 {
            contentScaleFactor = wanted
            setNeedsDisplay()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        fillLayer?.frame = bounds
        if let gradient = fillLayer as? CAGradientLayer, case .gradient(let spec)? = box.style.background {
            let points = Self.gradientPoints(angle: spec.angle, size: bounds.size)
            gradient.startPoint = points.start
            gradient.endPoint = points.end
        }
        if layer.shadowOpacity > 0 {
            // As CSS box-shadow: the shape grows by the spread on every side before the blur (a negative spread
            // shrinks it, down to nothing), and its corners grow with it
            let spread = CGFloat(box.style.shadow?.spread ?? 0)
            let shape = bounds.insetBy(dx: -spread, dy: -spread)
            layer.shadowPath = shape.isNull || shape.isEmpty ? CGMutablePath()
                : UIBezierPath(roundedRect: shape, cornerRadius: max(0, layer.cornerRadius + spread)).cgPath
        }
    }

    /// A linear gradient as CSS draws it: 0° upwards, 90° to the right, the line long enough to reach the corners.
    static func gradientPoints(angle: Double, size: CGSize) -> (start: CGPoint, end: CGPoint) {
        guard size.width > 0, size.height > 0 else { return (CGPoint(x: 0.5, y: 1), CGPoint(x: 0.5, y: 0)) }
        let radians = angle * .pi / 180
        let dx = CGFloat(sin(radians)), dy = CGFloat(-cos(radians))
        let length = abs(size.width * dx) + abs(size.height * dy)
        let half = CGPoint(x: dx * length / 2, y: dy * length / 2)
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        return (CGPoint(x: (center.x - half.x) / size.width, y: (center.y - half.y) / size.height),
                CGPoint(x: (center.x + half.x) / size.width, y: (center.y + half.y) / size.height))
    }

    /// The fixed-width figures of `font`, where it has them (digits that don't move as they change).
    static func figures(_ font: CTFont) -> CTFont {
        // Number spacing (6): monospaced (0)
        CTFontCreateWithFontDescriptor(CTFontDescriptorCreateCopyWithFeature(CTFontCopyFontDescriptor(font), 6 as NSNumber, 0 as NSNumber),
                                       CTFontGetSize(font), nil)
    }

    /// Each line by its run's alignment, the font's ascent plus descent centred in the line's height (nothing from the
    /// font's own line gap).
    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        if let bar = bar {
            let width = bounds.width, filled = min(width, bar.share > 0 ? max(bar.height, width * bar.share) : 0)
            func pill(_ x: CGFloat, _ length: CGFloat, _ color: CGColor) {
                guard length > 0 else { return }
                let radius = min(bar.height, length) / 2
                context.setFillColor(color)
                context.addPath(CGPath(roundedRect: CGRect(x: x, y: bar.top, width: length, height: bar.height), cornerWidth: radius,
                                       cornerHeight: radius, transform: nil))
                context.fillPath()
            }
            pill(0, width, bar.track)
            pill(bar.fromRight ? width - filled : 0, filled, bar.fill)
        }
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for run in runs {
            let ascent = CTFontGetAscent(run.font), descent = CTFontGetDescent(run.font)
            var top = run.top
            // The values still open before the line (a value filled into the text is set apart by an isolate)
            var open = 0
            for (index, words) in run.lines.enumerated() {
                defer { top += run.lineHeight }
                guard !words.isEmpty else { continue }
                // In its paragraph's direction, and a value that the line's end cuts kept apart on both lines
                let line = MsgTextBreaker.drawn(words, mark: index < run.marks.count ? run.marks[index] : "\u{200E}", open: &open)
                let attributes = NSMutableDictionary()
                attributes.setObject(run.font, forKey: kCTFontAttributeName as NSString)
                attributes.setObject(run.color, forKey: kCTForegroundColorAttributeName as NSString)
                if run.letterSpacing != 0 { attributes.setObject(run.letterSpacing, forKey: kCTKernAttributeName as NSString) }
                guard let text = CFAttributedStringCreate(nil, line as CFString, attributes) else { continue }
                let drawn = CTLineCreateWithAttributedString(text)
                let width = CGFloat(CTLineGetTypographicBounds(drawn, nil, nil, nil))
                // A line that must fit and doesn't is drawn smaller, about the middle of its line
                let factor = run.fits && width > run.width && width > 0 ? run.width / width : 1
                var x = run.left
                switch run.align {
                case .center: x += (run.width - width * factor) / 2
                case .end: x += run.width - width * factor
                case .start: break
                }
                let middle = top + run.lineHeight / 2
                guard x.isFinite, middle.isFinite, factor.isFinite else { continue }
                context.saveGState()
                context.translateBy(x: x, y: middle)
                context.scaleBy(x: factor, y: factor)
                context.textPosition = CGPoint(x: 0, y: ascent - (ascent + descent) / 2)
                CTLineDraw(drawn, context)
                context.restoreGState()
            }
        }
        context.restoreGState()
    }

    override var isHighlighted: Bool {
        didSet { if isUserInteractionEnabled, dims { alpha = CGFloat(box.opacity) * (isHighlighted ? 0.6 : 1) } }
    }

    @objc func tapped() { onTap?(box) }

    /// A screen reader or Switch Control activates it: the same as a tap, wherever the touch would have landed.
    override func accessibilityActivate() -> Bool {
        guard isUserInteractionEnabled, onTap != nil else { return super.accessibilityActivate() }
        tapped()
        return true
    }
}
