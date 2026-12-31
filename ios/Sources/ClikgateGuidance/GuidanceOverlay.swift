import UIKit

/// Where a bubble goes for an anchor: beside it, inside the window's safe area, with its arrow at the anchor.
struct GuidancePlace: Equatable {
    /// The bubble's frame; the side of the anchor it is on (1 above, 2 below, 3 left, 4 right); where its arrow's
    /// tip is, along that side of the bubble.
    var frame: CGRect
    var side: Int
    var arrow: CGFloat

    static let gap: CGFloat = 10, margin: CGFloat = 12

    /// `placement`: 0 auto, 1 above, 2 below, 3 start, 4 end (`rightToLeft` turns start and end around). A side
    /// without room for the bubble gives way to the one with most room above or below. The bubble never leaves
    /// `bounds` (the window less its safe-area insets) and never covers the anchor.
    static func make(anchor: CGRect, size: CGSize, bounds: CGRect, placement: Int, rightToLeft: Bool) -> GuidancePlace {
        let above = anchor.minY - bounds.minY - gap, below = bounds.maxY - anchor.maxY - gap
        let left = anchor.minX - bounds.minX - gap, right = bounds.maxX - anchor.maxX - gap
        var side = placement
        if side == 3 { side = rightToLeft ? 4 : 3 } else if side == 4 { side = rightToLeft ? 3 : 4 }
        if side == 3 && left < size.width + margin || side == 4 && right < size.width + margin { side = 0 }
        if side == 1 && above < size.height || side == 2 && below < size.height { side = 0 }
        if side == 0 { side = below >= size.height || below >= above ? 2 : 1 }
        func clamp(_ v: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { min(max(v, low), max(low, high)) }
        var frame = CGRect(origin: .zero, size: size)
        if side < 3 {
            frame.origin.x = clamp(anchor.midX - size.width / 2, bounds.minX + margin, bounds.maxX - margin - size.width)
            frame.origin.y = side == 1 ? anchor.minY - gap - size.height : anchor.maxY + gap
            frame.origin.y = clamp(frame.origin.y, bounds.minY, bounds.maxY - size.height)
            return GuidancePlace(frame: frame, side: side, arrow: clamp(anchor.midX - frame.minX, 20, size.width - 20))
        }
        frame.origin.x = side == 3 ? anchor.minX - gap - size.width : anchor.maxX + gap
        frame.origin.y = clamp(anchor.midY - size.height / 2, bounds.minY + margin, bounds.maxY - margin - size.height)
        return GuidancePlace(frame: frame, side: side, arrow: clamp(anchor.midY - frame.minY, 20, size.height - 20))
    }
}

/// What lies over the window while guidance shows: for a spotlight and a tour the dim with a hole at the anchor,
/// and always the bubble with its arrow.
@MainActor
final class GuidanceOverlay: UIView {
    let bubble = UIView()
    private let dim = CAShapeLayer(), arrow = CAShapeLayer()
    /// The anchor's frame (the hole of the dim), in this view's coordinates.
    private(set) var hole = CGRect.zero
    var dims = false
    /// A tap outside the bubble: `inHole` when it was on the anchor itself.
    var onOutside: ((_ inHole: Bool) -> Void)?
    var onEscape: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        // 60 % dim: the rest of the screen stays readable enough to know where one is
        dim.fillColor = UIColor(white: 0, alpha: 0.6).cgColor
        dim.fillRule = .evenOdd
        layer.addSublayer(dim)
        bubble.layer.cornerRadius = 12
        bubble.layer.shadowColor = UIColor.black.cgColor
        bubble.layer.shadowOpacity = 0.2
        bubble.layer.shadowRadius = 8
        bubble.layer.shadowOffset = CGSize(width: 0, height: 2)
        bubble.layer.insertSublayer(arrow, at: 0)
        addSubview(bubble)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func place(_ place: GuidancePlace, hole: CGRect, background: UIColor) {
        self.hole = hole.insetBy(dx: -6, dy: -6)
        bubble.frame = place.frame
        bubble.backgroundColor = background
        dim.isHidden = !dims
        let path = UIBezierPath(rect: bounds)
        path.append(UIBezierPath(roundedRect: self.hole, cornerRadius: 10))
        dim.path = path.cgPath
        // The arrow: a small triangle on the bubble's side that faces the anchor
        let tip = UIBezierPath(), a = place.arrow, w = place.frame.width, h = place.frame.height
        switch place.side {
        case 1: tip.move(to: CGPoint(x: a - 8, y: h)); tip.addLine(to: CGPoint(x: a, y: h + 8)); tip.addLine(to: CGPoint(x: a + 8, y: h))
        case 2: tip.move(to: CGPoint(x: a - 8, y: 0)); tip.addLine(to: CGPoint(x: a, y: -8)); tip.addLine(to: CGPoint(x: a + 8, y: 0))
        case 3: tip.move(to: CGPoint(x: w, y: a - 8)); tip.addLine(to: CGPoint(x: w + 8, y: a)); tip.addLine(to: CGPoint(x: w, y: a + 8))
        default: tip.move(to: CGPoint(x: 0, y: a - 8)); tip.addLine(to: CGPoint(x: -8, y: a)); tip.addLine(to: CGPoint(x: 0, y: a + 8))
        }
        tip.close()
        arrow.path = tip.cgPath
        arrow.fillColor = background.resolvedColor(with: traitCollection).cgColor
    }

    /// The bubble takes its own touches. Under a dim nothing else is reached but the anchor in its hole; without
    /// one (a tooltip) the app stays as usable as it was.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let inside = bubble.hitTest(convert(point, to: bubble), with: event) { return inside }
        let inHole = hole.contains(point)
        if event?.type == .touches || event == nil { onOutside?(inHole) }
        return dims && !inHole ? self : nil
    }

    /// The two-finger scrub of VoiceOver (its "back") always closes guidance.
    override func accessibilityPerformEscape() -> Bool {
        onEscape?()
        return true
    }
}
