@_spi(ClikgateBlocks) import ClikgateReactNativeEngage
import ObjectiveC
import UIKit

extension AddOn: MsgBlockStage {
    func view(_ box: MsgBox, _ surface: MsgSurfaceDrawing, _ ordinary: () throws -> UIView) throws -> UIView? {
        guard let piece = box.block.extra as? Piece else { return nil }
        return try Board.of(surface).view(box, piece, ordinary)
    }

    func built(_ surface: MsgSurfaceDrawing) {
        Board.of(surface).fix()
    }
}

/// A message's block while it is on screen: what a tap does to it, what a screen reader hears, and the change from
/// one of its states to the next, which shows the next state's planned surface in place of this one. Nothing is
/// measured here: every state was planned before the message was shown. One for each showing. Main thread.
@MainActor
final class Board {
    private nonisolated(unsafe) static var key: UInt8 = 0

    /// The stage of the showing `surface` draws (whichever state it is in).
    static func of(_ surface: MsgSurfaceDrawing) -> Board {
        if let stage = objc_getAssociatedObject(surface.content, &key) as? Board { return stage }
        let stage = Board(surface, AddOn.shared.frame(surface.surface).live ?? Live())
        objc_setAssociatedObject(surface.content, &key, stage, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return stage
    }

    weak var host: MsgSurfaceDrawing?
    let live: Live
    private let preview: Bool
    /// A reveal is being animated: nothing takes a tap, and the buttons that waited still wait.
    var busy = false
    /// The "code copied" event of this showing has been sent.
    private var copied = false
    /// A story's time is held for the question.
    private var held = false
    /// Counts the times "Copied" was shown, so only the last one's timer puts the word back.
    private var copies = 0
    /// Each view's own opacity, before any dimming.
    private var alphas: [ObjectIdentifier: CGFloat] = [:]
    /// Words a screen reader says, in the app's language: see ``Board/words``.
    let said: [String]

    private init(_ host: MsgSurfaceDrawing, _ live: Live) {
        self.host = host
        self.live = live
        preview = host.isPreview
        live.shown += 1
        said = Board.words(Bundle.main.preferredLocalizations.first ?? "en")
    }

    deinit {
        // Closed before the final Submit, the next showing starts again (not at once: a message drawn again carries
        // on). A reveal stays revealed, except in a preview, which is tried again
        let live = live, preview = preview
        live.shown -= 1
        DispatchQueue.main.asyncAfter(deadline: .now() + Times.forget) {
            guard live.shown <= 0, preview || live.state != Piece.revealed else { return }
            live.state = nil
            live.chosen = [0, 0, 0]
            live.typed = [nil, nil, nil]
            live.skipped = [false, false, false]
        }
    }

    /// The question's place, "Required", "Choose up to #", "# characters at most", the five faces and "# of #".
    static func words(_ language: String) -> [String] {
        let code = language.prefix { $0 != "-" && $0 != "_" }
        let text: String
        switch code {
        case "fr":
            text = "Question # sur #|Obligatoire|Choisissez jusqu'à #|# caractères au maximum|Très mécontent|Mécontent|Neutre|Content|Très content|# sur #"
        case "pcm":
            text = "Question # for inside #|You must answer|Choose reach #|# letters na the highest|E no make me happy at all|E no make me happy|E dey okay|E make me happy|E make me happy well well|# for #"
        default:
            text = "Question # of #|Required|Choose up to #|# characters at most|Very unhappy|Unhappy|Neutral|Happy|Very happy|# of #"
        }
        return text.components(separatedBy: "|")
    }

    /// `word` with its marks filled in by `values`, in order.
    static func fill(_ word: String, _ values: Int...) -> String {
        var out = word
        for value in values {
            if let range = out.range(of: "#") { out.replaceSubrange(range, with: String(value)) }
        }
        return out
    }

    private var frame: Frame? { host.map { AddOn.shared.frame($0.surface) } }

    /// The places of the boxes of block `id` and of everything inside it, in the boxes of `surface`.
    static func inside(_ surface: MsgSurfaceLayout, _ id: String) -> [Int] {
        var out: [Int] = []
        var depth = -1.0
        for (index, box) in surface.boxes.enumerated() {
            let at = box[4]
            if depth >= 0, at <= depth { break }
            if depth < 0, box.block.word(0) == id { depth = at }
            if depth >= 0 { out.append(index) }
        }
        return out
    }

    /// The view of the box of block `id`, if it is on show.
    func view(of id: String) -> UIView? {
        guard let host = host else { return nil }
        let boxes = host.surface.boxes
        for (index, view) in host.blockViews.enumerated() where index < boxes.count && boxes[index].block.word(0) == id { return view }
        return nil
    }

    // MARK: Views

    func view(_ box: MsgBox, _ piece: Piece, _ ordinary: () throws -> UIView) throws -> UIView? {
        switch piece.type {
        case "field": return try Field(box, piece, self, try ordinary())
        case "mark", "star", "face": return Marks(box, piece, self)
        case "copy": return Copy(box, piece, self)
        case "rating": return Rating(piece, self)
        default: return nil
        }
    }

    /// Puts the views on show right: what answers for what, what a screen reader is told, what waits.
    func fix() {
        guard let host = host, let frame = frame else { return }
        // A message revealed before opens revealed (a preview never remembers)
        if live.state == nil, frame.state == Piece.closed, !preview, host.remembers(1), let next = frame.surface(Piece.revealed) {
            live.state = Piece.revealed
            if (try? host.show(next)) != nil { return }
        }
        let boxes = host.surface.boxes
        var cover = -1.0
        for (index, view) in host.blockViews.enumerated() where index < boxes.count {
            let box = boxes[index], depth = box[4]
            alphas[ObjectIdentifier(view)] = view.alpha
            if depth <= cover { cover = -1 }
            // What a cover, an option and a code hold is read with them, not on its own
            if cover >= 0 {
                view.isAccessibilityElement = false
                view.accessibilityElementsHidden = true
            }
            guard let piece = box.block.extra as? Piece else {
                if let ask = ask(of: box.block.word(0) ?? "") { question(view, ask.0, ask.1) }
                if let drawn = view as? MsgBoxDrawing, frame.dimmed.contains(box.block.word(0) ?? "") {
                    // An app button that waits does nothing, however it is activated
                    let tap = drawn.onTap
                    drawn.onTap = { [weak self] box in if self?.waits(box.block.word(0)) == false { tap?(box) } }
                }
                continue
            }
            let id = box.block.word(0) ?? ""
            let top = piece.of == nil
            if cover < 0, piece.tap || top && (piece.type == Piece.code || index + 1 < boxes.count && boxes[index + 1].block === piece.closed) {
                cover = depth
                (view as? MsgBoxDrawing)?.onTap = { [weak self, weak view] _ in if let view = view { self?.tap(box, piece, view) } }
            }
            label(view, box, piece, id)
        }
        refresh(false)
    }

    /// What a screen reader is told of the view of one of the add-on's boxes.
    private func label(_ view: UIView, _ box: MsgBox, _ piece: Piece, _ id: String) {
        guard let host = host else { return }
        var parts: [String?] = []
        if piece.of == nil {
            if piece.type == Piece.code {
                parts = [host.words(box.block.word(1)), host.words(piece.copyId)]
            } else if piece.type == Piece.reveal, let closed = piece.closed, frame?.state == Piece.closed {
                // The cover by its label, else by what it says
                let label = host.words(box.block.word(2))?.trimmingCharacters(in: .whitespaces)
                if let label = label, !label.isEmpty {
                    parts = [label]
                } else {
                    let surface = host.surface
                    parts = Board.inside(surface, closed.word(0) ?? "").map { host.words(surface.boxes[$0].block.word(1)) }
                }
            } else {
                return
            }
            view.accessibilityTraits = .button
        } else if let ask = piece.ask, piece.type == "option" {
            let option = ask.options[piece.n]
            parts = [host.words(option.textId), host.words(option.altId), Board.fill(said[9], piece.n + 1, ask.options.count)]
        } else {
            return
        }
        speak(view, parts)
    }

    /// A question is named by its words, with its step and what it asks for.
    private func question(_ view: UIView, _ piece: Piece, _ at: Int) {
        let one = piece.asks[at]
        var parts: [String?] = []
        if piece.asks.count > 1 { parts.append(Board.fill(said[0], at + 1, piece.asks.count)) }
        parts.append(host?.words(one.textId))
        if one.required { parts.append(said[1]) }
        if one.kind == 1, one.most < one.options.count { parts.append(Board.fill(said[2], one.most)) }
        view.accessibilityTraits = .header
        speak(view, parts)
    }

    private func speak(_ view: UIView, _ parts: [String?]) {
        view.isAccessibilityElement = true
        view.accessibilityElementsHidden = false
        view.accessibilityLabel = parts.compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: ", ")
    }

    /// The Question and the question shown, for its `$text` part `id`.
    private func ask(of id: String) -> (Piece, Int)? {
        guard id.hasSuffix("$text"), let frame = frame, let state = frame.state, state.hasPrefix("question_"),
              let host = host else { return nil }
        // (Question n's state is `question_n`, n from 1)
        var index = 0
        for digit in state.utf8.dropFirst(9) {
            guard digit >= 48, digit <= 57, index < 1_000 else { return nil }
            index = index * 10 + Int(digit - 48)
        }
        guard state.utf8.count > 9 else { return nil }
        let owner = String(id.dropLast(5))
        for box in host.surface.boxes where box.block.word(0) == owner {
            if let piece = box.block.extra as? Piece, piece.type == Piece.question, index - 1 < piece.asks.count { return (piece, index - 1) }
        }
        return nil
    }

    /// True when the button `id` can't be used now.
    private func waits(_ id: String?) -> Bool {
        busy || frame?.dimmed.contains(id ?? "") == true
    }

    /// Draws what is chosen, and dims what can't be used now (`fade`: over 200 ms).
    func refresh(_ fade: Bool) {
        guard let host = host, let frame = frame else { return }
        let boxes = host.surface.boxes
        for (index, view) in host.blockViews.enumerated() where index < boxes.count {
            let box = boxes[index]
            let id = box.block.word(0) ?? ""
            var dim = frame.dimmed.contains(id) || busy && box.block.number == Kind.button
            if let piece = box.block.extra as? Piece, let ask = piece.ask {
                let bits = live.chosen[piece.at]
                let on = bits >> piece.n & 1 == 1
                switch piece.type {
                case "button":
                    if piece.n == -1 { dim = !live.has(ask, piece.at) || busy }
                case "option":
                    // With the most chosen, the others wait
                    dim = ask.kind == 1 && !on && bits.nonzeroBitCount >= ask.most
                    chosen(view, box, on ? piece.chosen : nil)
                    (self.view(of: id + "$label") as? MsgBoxDrawing)?.recolor(on && piece.chosen.map { $0.color(N.ink) != box.style.color(N.ink) } == true
                        ? Board.color(piece.chosen?.color(N.ink) ?? -1) : nil)
                    view.accessibilityTraits = on ? [.button, .selected] : .button
                default:
                    view.setNeedsDisplay()
                    (view as? Rating)?.update()
                }
            }
            if dim { view.accessibilityTraits.insert(.notEnabled) } else { view.accessibilityTraits.remove(.notEnabled) }
            (view as? UIControl)?.isEnabled = !dim
            let alpha = (alphas[ObjectIdentifier(view)] ?? 1) * (dim ? CGFloat(Times.dimmed) : 1)
            if fade, view.alpha != alpha {
                UIView.animate(withDuration: Times.buttons) { view.alpha = alpha }
            } else {
                view.alpha = alpha
            }
        }
    }

    /// An option's box as chosen (`style`), or as it was made (nil).
    private func chosen(_ view: UIView, _ box: MsgBox, _ style: MsgStyle?) {
        let s = style ?? box.style
        let layer = view.layer
        let fill = s.color(N.fill)
        if fill != -2 { layer.backgroundColor = Board.color(fill) }
        layer.borderWidth = CGFloat(s[N.border])
        layer.borderColor = Board.color(s.color(N.edge))
        let h = CGFloat(box[3]), w = CGFloat(box[2])
        layer.cornerRadius = s[N.pill] == 1 ? h / 2 : min(CGFloat(s[N.radius]), w / 2, h / 2)
    }

    /// `0xRRGGBBAA` as a colour (nil for none).
    static func color(_ value: Int) -> CGColor? {
        guard value >= 0 else { return nil }
        func part(_ shift: Int) -> CGFloat { CGFloat(value >> shift & 255) / 255 }
        return UIColor(red: part(24), green: part(16), blue: part(8), alpha: part(0)).cgColor
    }

    // MARK: Taps

    /// A story's part waits from the first touch of its question.
    func hold() {
        guard !held else { return }
        held = true
        host?.onHold?(true)
    }

    func tap(_ box: MsgBox, _ piece: Piece, _ view: UIView) {
        guard !busy, host != nil else { return }
        guard let ask = piece.ask else {
            if piece.type == Piece.code { copy(box, piece) } else { reveal(box, piece) }
            return
        }
        hold()
        let i = piece.at, bits = live.chosen[i]
        switch piece.type {
        case "option":
            let bit = 1 << piece.n
            if ask.kind == 0 {
                live.chosen[i] = bit
            } else if bits & bit != 0 || bits.nonzeroBitCount < ask.most {
                live.chosen[i] = bits ^ bit
            }
        case "button":
            return move(piece, ask)
        case "field":
            return
        default:
            live.chosen[i] = piece.n + 1
        }
        refresh(false)
    }

    /// Return in the field of `piece`'s question: what its Submit or Next does, when that doesn't wait.
    func submit(_ piece: Piece) {
        guard let id = piece.of?.word(0), let view = view(of: id + "$submit"), (view as? UIControl)?.isEnabled != false,
              let drawn = view as? MsgBoxDrawing else { return }
        drawn.onTap?(drawn.box)
    }

    /// A rating of question `i` set to `value` (1 to 5).
    func rate(_ i: Int, _ value: Int) {
        hold()
        live.chosen[i] = min(5, max(1, value))
        refresh(false)
    }

    /// Next, Skip and Submit.
    func move(_ piece: Piece, _ ask: Ask) {
        let i = piece.at
        let skip = piece.n == -2
        if skip {
            live.chosen[i] = 0
            live.typed[i] = nil
        } else if !live.has(ask, i) {
            return
        }
        live.skipped[i] = skip
        guard let block = piece.of, let asks = (block.extra as? Piece)?.asks, let host = host, let frame = frame else { return }
        let last = i == asks.count - 1
        let name = last ? Piece.thanks : "question_\(i + 2)"
        guard let next = frame.surface(name) else { return }
        if last {
            // One event a question, in order, and only now: nothing leaves the phone before the final Submit
            for (k, a) in asks.enumerated() {
                var fields: [String: Any] = ["question_id": a.id]
                let chosen = live.chosen[k]
                if live.skipped[k] || !live.has(a, k) {
                    fields["skipped"] = true
                } else if a.kind == 2 {
                    fields["rating"] = chosen
                } else if a.kind == 3 {
                    fields["text"] = (live.typed[k] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    fields["option_ids"] = a.options.indices.filter { chosen >> $0 & 1 == 1 }.map { a.options[$0].id }
                }
                // Asked once: by the grant that brought the message, else by the message
                host.record("inapp_question_answered", fields, remember: k == asks.count - 1 ? 2 : 0)
            }
        }
        live.state = name
        guard let swapped = swap(next, block.word(0) ?? "", 1) else { return }
        // The block's content fades from one step to the next
        Show.run(Show.step, self, swapped, confetti: false)
        if last { host.onHold?(false) }
        UIAccessibility.post(notification: .layoutChanged, argument: swapped.new.first { $0.isAccessibilityElement })
    }

    /// What changes when a block goes to another state: pictures of the old state (as many as asked), the views of
    /// the new one, and where the block is.
    struct Swapped {
        var old: [UIView]
        var new: [UIView]
        var rect: CGRect
        var radius: CGFloat
        var colors: [CGColor]
    }

    /// Shows `next` (the same frame with block `id` in another state) in place of what is shown.
    private func swap(_ next: MsgSurfaceLayout, _ id: String, _ pictures: Int) -> Swapped? {
        guard let host = host else { return nil }
        let before = host.surface
        let gone = Board.inside(before, id)
        guard let first = gone.first else { return nil }
        let box = before.boxes[first]
        let rect = CGRect(x: box[0], y: box[1], width: box[2], height: box[3])
        // The clip: the block's box with the state container's corners
        let shape = gone.count > 1 ? before.boxes[gone[1]] : box
        let look = shape.style
        let radius = look[N.pill] == 1 ? rect.height / 2 : min(CGFloat(look[N.radius]), rect.width / 2, rect.height / 2)
        // The cover's colours, for pieces that fly
        var colors: [CGColor] = []
        for index in gone {
            for value in [before.boxes[index].style.color(N.fill), before.boxes[index].style.color(N.ink)] where value >= 0 && value & 255 > 0 {
                if let color = Board.color(value) { colors.append(color) }
            }
        }
        var old: [UIView] = []
        for _ in 0..<pictures {
            if let picture = host.content.resizableSnapshotView(from: rect, afterScreenUpdates: false, withCapInsets: .zero) { old.append(picture) }
        }
        do {
            try host.show(next)
        } catch {
            // The next state can't be drawn: the message goes rather than show half of it
            host.content.superview?.isHidden = true
            return nil
        }
        let views = host.blockViews
        let new = Board.inside(next, id).compactMap { $0 < views.count ? views[$0] : nil }
        return Swapped(old: old, new: new, rect: rect, radius: radius, colors: colors)
    }

    /// The cover was tapped.
    private func reveal(_ box: MsgBox, _ piece: Piece) {
        guard let host = host, let next = frame?.surface(Piece.revealed) else { return }
        live.state = Piece.revealed
        // Stored at the tap, and told once: a message revealed before opens revealed, with no second event
        if preview || !host.remembers(1) { host.record("inapp_reveal", [:], remember: 1) }
        busy = true
        let moving = !UIAccessibility.isReduceMotionEnabled
        let kind = moving ? piece.animation : Show.fade
        guard let swapped = swap(next, box.block.word(0) ?? "", kind == Show.open ? 2 : 1) else { return }
        let appears = Show.appears(kind)
        if piece.haptic {
            DispatchQueue.main.asyncAfter(deadline: .now() + appears) { [weak self] in
                if self?.host != nil { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
            }
        }
        Show.run(kind, self, swapped, confetti: moving && piece.confetti)
    }

    /// The reveal's animation has ended: the reward is there, and what waited can be used.
    func revealed(_ new: [UIView]) {
        busy = false
        refresh(true)
        guard let host = host else { return }
        // The reward is announced once, and the screen reader goes to it
        var said: [String] = []
        let boxes = host.surface.boxes
        for (index, view) in host.blockViews.enumerated() where index < boxes.count && new.contains(view) {
            if let words = host.words(boxes[index].block.word(1)), !words.isEmpty { said.append(words) }
        }
        UIAccessibility.post(notification: .announcement, argument: said.joined(separator: ", "))
        UIAccessibility.post(notification: .layoutChanged, argument: new.first { $0.isAccessibilityElement })
    }

    /// Puts text on the pasteboard (tests put their own here).
    static var paste: (String) -> Void = { UIPasteboard.general.string = $0 }

    /// The code was tapped: its words are copied, and its control says so for two seconds.
    private func copy(_ box: MsgBox, _ piece: Piece) {
        guard let host = host else { return }
        let id = box.block.word(0) ?? ""
        // Without the marks that set the direction of text (they are never part of a code)
        var words = String.UnicodeScalarView()
        for scalar in (host.words(box.block.word(1)) ?? "").unicodeScalars {
            switch scalar.value {
            case 0x200E, 0x200F, 0x061C, 0x202A...0x202E, 0x2066...0x2069: continue
            default: words.append(scalar)
            }
        }
        Board.paste(String(words))
        if !copied {
            copied = true
            host.record("inapp_code_copied", ["block_id": id], remember: 0)
        }
        guard let word = view(of: id + "$copy") as? Copy else { return }
        word.copied = true
        UIAccessibility.post(notification: .announcement, argument: host.words(piece.copiedId))
        copies += 1
        let now = copies
        DispatchQueue.main.asyncAfter(deadline: .now() + Times.copied) { [weak self, weak word] in
            if self?.copies == now { word?.copied = false }
        }
    }
}
