@_spi(ClikgateBlocks) import ClikgateReactNativeEngage
import UIKit

/// What the add-on draws itself: an option's mark, and the stars and faces of a rating (which take their own taps).
final class Marks: UIControl {
    private let box: MsgBox
    private let piece: Piece
    private weak var stage: Board?

    init(_ box: MsgBox, _ piece: Piece, _ stage: Board) {
        self.box = box
        self.piece = piece
        self.stage = stage
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        // A rating's cells are read as one slider, by their row
        isAccessibilityElement = false
        isUserInteractionEnabled = piece.tap
        addTarget(self, action: #selector(tapped), for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    @objc private func tapped() {
        stage?.tap(box, piece, self)
    }

    /// A colour that shows on `color`.
    private static func on(_ color: Int) -> CGColor? {
        let light = ((color >> 24 & 255) * 299 + (color >> 16 & 255) * 587 + (color >> 8 & 255) * 114) / 1000 > 150
        return Board.color(light ? N.inkColor : 0xFFFFFFFF)
    }

    override func draw(_ rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext(), let ask = piece.ask, let live = stage?.live else { return }
        let w = bounds.width, h = bounds.height, m = min(w, h), cx = w / 2, cy = h / 2
        let bits = live.chosen[piece.at]
        let type = piece.type
        let chosen = type == "star" ? piece.n < bits : type == "face" ? piece.n + 1 == bits : bits >> piece.n & 1 == 1
        let value = box.style.color(N.ink)
        let colour = value >= 0 ? value : N.inkColor
        let line = max(1, m / 12)
        c.setStrokeColor(Board.color(colour) ?? UIColor.black.cgColor)
        c.setFillColor(Board.color(colour) ?? UIColor.black.cgColor)
        c.setLineCap(.round)
        c.setLineJoin(.round)
        c.setLineWidth(line)
        let mode: CGPathDrawingMode = chosen ? .fill : .stroke
        switch type {
        case "mark":
            // A ring for a single choice, a square for several; filled, with a tick, when chosen
            let corner = ask.kind == 0 ? m / 2 : m / 5
            c.addPath(CGPath(roundedRect: bounds.insetBy(dx: line, dy: line), cornerWidth: corner - line, cornerHeight: corner - line, transform: nil))
            c.drawPath(using: mode)
            guard chosen, let tick = Marks.on(colour) else { return }
            c.setStrokeColor(tick)
            c.setLineWidth(line * 1.2)
            c.addLines(between: [CGPoint(x: w * 0.27, y: h * 0.52), CGPoint(x: w * 0.43, y: h * 0.68), CGPoint(x: w * 0.74, y: h * 0.33)])
            c.strokePath()
        case "star":
            var points: [CGPoint] = []
            for k in 0..<10 {
                let angle = -CGFloat.pi / 2 + CGFloat(k) * .pi / 5
                let far = m * (k % 2 == 0 ? 0.38 : 0.16)
                points.append(CGPoint(x: cx + cos(angle) * far, y: cy + m * 0.02 + sin(angle) * far))
            }
            c.addLines(between: points)
            c.closePath()
            c.setLineWidth(line * 0.6)
            c.drawPath(using: mode)
        default:
            // Of the faces only the chosen one is marked
            c.setLineWidth(line * 0.6)
            c.addEllipse(in: CGRect(x: cx - m * 0.36, y: cy - m * 0.36, width: m * 0.72, height: m * 0.72))
            c.drawPath(using: mode)
            if chosen, let eyes = Marks.on(colour) {
                c.setFillColor(eyes)
                c.setStrokeColor(eyes)
            }
            for x in [cx - m * 0.13, cx + m * 0.13] { c.fillEllipse(in: CGRect(x: x - m * 0.035, y: cy - m * 0.125, width: m * 0.07, height: m * 0.07)) }
            // From the worst to the best: the mouth turns from down to up
            let turn = CGFloat(piece.n - 2) / 2
            let y = cy + m * 0.12 - turn * m * 0.04
            c.move(to: CGPoint(x: cx - m * 0.15, y: y))
            c.addQuadCurve(to: CGPoint(x: cx + m * 0.15, y: y), control: CGPoint(x: cx, y: cy + m * 0.12 + turn * m * 0.16))
            c.strokePath()
        }
    }
}

/// A rating's row: one slider from 1 to 5 for a screen reader, called by its question.
final class Rating: UIView {
    private let piece: Piece
    private weak var stage: Board?

    init(_ piece: Piece, _ stage: Board) {
        self.piece = piece
        self.stage = stage
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = .adjustable
        accessibilityLabel = piece.ask.flatMap { stage.host?.words($0.textId) }
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func update() {
        guard let stage = stage, let ask = piece.ask else { return }
        let bits = stage.live.chosen[piece.at]
        accessibilityValue = bits == 0 ? nil : ask.faces ? stage.said[bits + 3] : Board.fill(stage.said[9], bits, 5)
    }

    override func accessibilityIncrement() { step(1) }

    override func accessibilityDecrement() { step(-1) }

    private func step(_ by: Int) {
        guard let stage = stage, !stage.busy else { return }
        stage.rate(piece.at, stage.live.chosen[piece.at] + by)
    }
}

/// A code's control: "Copy", and "Copied" for two seconds after a tap.
final class Copy: UIView {
    private let piece: Piece
    private let box: MsgBox
    private weak var stage: Board?
    var copied = false {
        didSet { setNeedsDisplay() }
    }

    init(_ box: MsgBox, _ piece: Piece, _ stage: Board) {
        self.box = box
        self.piece = piece
        self.stage = stage
        super.init(frame: .zero)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func draw(_ rect: CGRect) {
        guard let words = stage?.host?.words(copied ? piece.copiedId : piece.copyId) else { return }
        let ink = Board.color(box.style.color(N.ink)).map { UIColor(cgColor: $0) } ?? .black
        let font = UIFont.systemFont(ofSize: CGFloat(13 * piece.scale), weight: .semibold)
        let text = NSAttributedString(string: words, attributes: [.font: font, .foregroundColor: ink])
        let size = text.size()
        text.draw(at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

/// A short answer's field: a plain text field over the planned box, three lines tall, that scrolls inside itself.
/// It says nothing about what is typed into it (no autofill, no kind of content), Return does what Submit does and
/// never adds a line, a pasted line break becomes a space, and no more than the question's limit of characters
/// gets in. What is typed stays in the field and in the message's answers until the final Submit, and is never
/// written anywhere else.
final class Field: UIView, UITextViewDelegate {
    private let piece: Piece
    private weak var stage: Board?
    let text = UITextView()
    private let hint = UILabel()

    init(_ box: MsgBox, _ piece: Piece, _ stage: Board, _ ordinary: UIView) throws {
        self.piece = piece
        self.stage = stage
        super.init(frame: .zero)
        // The field's own box (its fill, corners and border) as any block's
        ordinary.isUserInteractionEnabled = false
        ordinary.isAccessibilityElement = false
        ordinary.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(ordinary)
        let numbers = box.style
        let ink = Board.color(box.style.color(N.ink)).map { UIColor(cgColor: $0) } ?? UIColor(white: 0.1, alpha: 1)
        let size = CGFloat(numbers[N.size] * piece.scale)
        let line = size * CGFloat(numbers[N.line])
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = line
        paragraph.maximumLineHeight = line
        let align = numbers[N.textAlign]
        paragraph.alignment = align == 1 ? .center : align == 2 ? .right : .natural
        let weight = UIFont.Weight(rawValue: CGFloat((numbers[N.weight] - 400) / 500))
        let font = UIFont.systemFont(ofSize: size, weight: weight)
        text.typingAttributes = [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph]
        text.font = font
        text.textColor = ink
        text.backgroundColor = .clear
        text.textContainerInset = UIEdgeInsets(top: CGFloat(numbers[N.top]), left: CGFloat(numbers[N.left]), bottom: CGFloat(numbers[N.bottom]),
                                               right: CGFloat(numbers[N.right]))
        text.textContainer.lineFragmentPadding = 0
        text.autocapitalizationType = .sentences
        text.returnKeyType = .done
        text.textContentType = nil
        text.delegate = self
        text.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        text.text = stage.live.typed[piece.at] ?? ""
        addSubview(text)
        // The placeholder in the text colour at 0.6
        hint.font = font
        hint.textColor = ink.withAlphaComponent(0.6)
        hint.numberOfLines = 0
        hint.textAlignment = paragraph.alignment
        hint.isAccessibilityElement = false
        let ask = piece.ask
        hint.text = ask.flatMap { stage.host?.words($0.hintId) }
        addSubview(hint)
        ready = true
        setNeedsLayout()
        // Named by the question, with the placeholder and the limit
        text.accessibilityLabel = [ask.flatMap { stage.host?.words($0.textId) }, hint.text, Board.fill(stage.said[3], ask?.most ?? 0)]
            .compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ", ")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// Everything is made: the placeholder can be placed.
    private var ready = false

    override func layoutSubviews() {
        super.layoutSubviews()
        guard ready else { return }
        hint.isHidden = !text.text.isEmpty
        let inner = bounds.inset(by: text.textContainerInset)
        hint.frame = CGRect(x: inner.minX, y: inner.minY, width: inner.width, height: hint.sizeThatFits(inner.size).height)
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        stage?.hold()
    }

    func textViewDidChange(_ textView: UITextView) {
        guard let stage = stage else { return }
        stage.hold()
        stage.live.typed[piece.at] = textView.text
        hint.isHidden = !textView.text.isEmpty
        stage.refresh(false)
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText words: String) -> Bool {
        if words == "\n" {
            // Return does what Submit or Next does, when it doesn't wait
            stage?.submit(piece)
            return false
        }
        var added = words.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        let current = (textView.text ?? "") as NSString
        guard range.location != NSNotFound, NSMaxRange(range) <= current.length else { return false }
        // At most the limit, in characters (code points); more is cut at the limit
        var room = (piece.ask?.most ?? 0)
        for _ in current.replacingCharacters(in: range, with: "").unicodeScalars { room -= 1 }
        var kept = String.UnicodeScalarView(), cut = false
        for scalar in added.unicodeScalars {
            if room <= 0 {
                cut = true
                break
            }
            kept.append(scalar)
            room -= 1
        }
        if cut { added = String(kept) }
        if added == words { return true }
        textView.text = current.replacingCharacters(in: range, with: added)
        let at = range.location + (added as NSString).length
        textView.selectedRange = NSRange(location: at, length: 0)
        textViewDidChange(textView)
        return false
    }
}
