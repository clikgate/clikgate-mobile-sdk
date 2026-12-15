@_spi(ClikgateBlocks) import ClikgateMessages
import Foundation

/// What a message's block is doing while the message is on screen: the state it shows and the answers so far. It
/// lives with the message's layout, so a message laid out again (the screen turned, a countdown ended) carries on
/// where it was; nothing of it is ever stored.
final class Live {
    /// The state shown; nil: the block's first.
    var state: String?
    /// By question: the options chosen (one bit each) or the rating; the words typed; skipped. Main thread.
    var chosen = [0, 0, 0]
    var typed: [String?] = [nil, nil, nil]
    var skipped = [false, false, false]
    /// The showings of the message that are on screen now. Main thread.
    var shown = 0

    /// Question `i` has an answer.
    func has(_ ask: Ask, _ i: Int) -> Bool {
        ask.kind == 3 ? !(typed[i] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : chosen[i] != 0
    }
}

/// A planned surface of a message with a block: the block's states, the one it is in, and what waits.
final class Frame {
    var names: [String] = []
    var states: [MsgSurfaceLayout] = []
    var state: String?
    var dimmed: [String] = []
    var live: Live?

    /// The surface of the state `name`.
    func surface(_ name: String) -> MsgSurfaceLayout? { names.firstIndex(of: name).map { states[$0] } }
}

/// How the add-on's blocks change over time, in seconds: a Reveal's animations (flip, open, shine, burst), its one
/// fade when the phone reduces motion, a Question's step, confetti at most, the buttons that waited fading in, how
/// long "Copied" shows, and when what a block was doing is forgotten after its message closes. What waits is drawn
/// at `dimmed` of its opacity.
enum Times {
    static let flip = 0, open = 1, shine = 2, burst = 3, fade = 4, step = 5
    static let lengths = [0.6, 0.8, 1.0, 1.0, 0.2, 0.2]
    static let confetti = 1.5, buttons = 0.2, copied = 2.0, forget = 1.5
    static let dimmed = 0.4
}

/// Style numbers by place (``MsgStyle/numbers``), colours by place (``MsgStyle/colors``) and what a raw style says
/// (``MsgRawStyle/numbers``).
enum N {
    static let top = 0, right = 1, bottom = 2, left = 3, spacing = 4, radius = 5, border = 6, opacity = 7, width = 8, height = 9
    static let size = 10, weight = 11, line = 12, letter = 13, least = 14, icon = 15, align = 16, textAlign = 17, pill = 18
    static let ink = 0, edge = 1, fill = 3
    // A raw style
    static let rSize = 0, rWeight = 1, rLine = 2, rLetter = 3, rSpacing = 4, rRadius = 5, rTextAlign = 10, rWord = 11, rCorner = 12
    static let rColor = 13, rFill = 14, rBorder = 15, rPadding = 16
    static let inkColor = 0x1A1A1AFF, faint = 0xE0E0E0FF, badge = 0xF0F0F0FF, gold = 0xF5B700FF
}

extension MsgStyle {
    subscript(_ k: Int) -> Double {
        get { numbers[k] }
        set {
            var all = numbers
            all[k] = newValue
            numbers = all
        }
    }

    func color(_ k: Int) -> Int { colors[k] }

    func setColor(_ k: Int, _ value: Int) {
        var all = colors
        all[k] = value
        colors = all
    }

    /// Padding of `v` above and below and `h` at the sides.
    func pad(_ v: Double, _ h: Double) {
        var all = numbers
        all[N.top] = v
        all[N.bottom] = v
        all[N.left] = h
        all[N.right] = h
        numbers = all
    }
}

/// The add-on as Clikgate Engage sees it.
final class AddOn: MsgBlockAddOn {
    static let shared = AddOn()

    var names: String { "question,reveal" }

    private let lock = NSLock()
    private let lives = NSMapTable<MsgLayout, Live>.weakToStrongObjects()
    private let blocks = NSMapTable<MsgLayout, MsgBlock>.weakToStrongObjects()
    private let frames = NSMapTable<MsgSurfaceLayout, Frame>.weakToStrongObjects()

    func live(_ layout: MsgLayout) -> Live {
        lock.lock()
        defer { lock.unlock() }
        if let live = lives.object(forKey: layout) { return live }
        let live = Live()
        lives.setObject(live, forKey: layout)
        return live
    }

    /// The block of a layout that was checked, if it has one.
    func block(_ layout: MsgLayout) -> MsgBlock? {
        lock.lock()
        defer { lock.unlock() }
        return blocks.object(forKey: layout)
    }

    func frame(_ surface: MsgSurfaceLayout) -> Frame {
        lock.lock()
        defer { lock.unlock() }
        if let frame = frames.object(forKey: surface) { return frame }
        let frame = Frame()
        frames.setObject(frame, forKey: surface)
        return frame
    }

    func read(_ json: [String: Any], _ reader: MsgBlockReading, depth: Int, mode: Int, layered: Bool) -> MsgBlock? {
        Reader.read(json, reader, depth: depth, mode: mode, layered: layered)
    }

    func check(_ layouts: [MsgLayout], format: Int, story: Bool) -> Bool {
        guard let found = Reader.check(layouts, format: format, story: story) else { return false }
        lock.lock()
        for (index, layout) in layouts.enumerated() {
            if let block = found[index] {
                blocks.setObject(block, forKey: layout)
                // Its block has taps of its own, and nothing else is a tap on the whole message
                layout.dropWholeTap()
            }
        }
        lock.unlock()
        return true
    }

    func plan(_ layout: MsgLayout, _ one: (String) throws -> MsgSurfaceLayout) throws -> MsgSurfaceLayout? {
        guard let piece = block(layout)?.extra as? Piece else { return nil }
        let live = live(layout)
        let names = piece.states()
        // Every state in order, so the first one that can't be shown says why; each must fit
        var plans: [MsgSurfaceLayout] = []
        for name in names { plans.append(try one(name)) }
        for (index, plan) in plans.enumerated() {
            let frame = frame(plan)
            frame.names = names
            frame.states = plans
            frame.state = names[index]
            frame.live = live
        }
        return plans[max(0, names.firstIndex(of: live.state ?? "") ?? 0)]
    }

    func lay(_ block: MsgBlock, _ pass: MsgBlockLaying, _ style: MsgStyle, _ maxWidth: Double, _ fixedWidth: Double?,
             _ fixedHeight: Double?) throws -> MsgBox? {
        guard let piece = block.extra as? Piece else { return nil }
        return try Lay.lay(pass, piece, block, style, maxWidth, fixedWidth, fixedHeight)
    }

    func states(_ surface: MsgSurfaceLayout) -> [MsgSurfaceLayout] {
        lock.lock()
        defer { lock.unlock() }
        return frames.object(forKey: surface)?.states ?? []
    }

    /// Two boxes share more than 0.01 on both axes.
    private static func overlap(_ a: MsgBox, _ b: MsgBox) -> Bool {
        let one = a.place, two = b.place
        return min(one[0] + one[2], two[0] + two[2]) - max(one[0], two[0]) > 0.01 && min(one[1] + one[3], two[1] + two[3]) - max(one[1], two[1]) > 0.01
    }

    func taps(_ surface: MsgSurfaceLayout, _ candidates: ContiguousArray<MsgBox>) -> Bool {
        var found = false, closed = false
        var asking: String?
        // Everything inside a closed cover: no tap of its own
        var cover = -1
        var parts = ContiguousArray<MsgBox>(), own = ContiguousArray<MsgBox>()
        let boxes = surface.boxes
        for (index, box) in boxes.enumerated() {
            let depth = Int(box.place[4])
            if depth <= cover { cover = -1 }
            let piece = box.block.extra as? Piece
            if let piece = piece, piece.tap {
                parts.append(box)
                continue
            }
            let next = index + 1 < boxes.count ? boxes[index + 1].block : nil
            switch piece?.of == nil ? piece?.type : nil {
            case Piece.reveal?:
                found = true
                if next === piece?.closed {
                    closed = true
                    cover = depth
                    own.append(box)
                }
            case Piece.code?:
                own.append(box)
            case Piece.question?:
                found = true
                if next !== piece?.thanks { asking = box.block.word(0).map { $0 + "$submit" } }
            default:
                if cover < 0, candidates.contains(where: { $0 === box }) { own.append(box) }
            }
        }
        guard found else { return false }
        // A Question's parts are never dropped and never counted, and a box over one of them loses its tap
        var eligible = ContiguousArray<MsgBox>()
        for box in own where !parts.contains(where: { Self.overlap(box, $0) }) { eligible.append(box) }
        surface.settle(own, eligible, parts)
        var dimmed: [String] = []
        for box in boxes where box.block.number == Kind.button {
            let id = box.block.word(0) ?? ""
            if closed || id == asking { dimmed.append(id) }
        }
        frame(surface).dimmed = dimmed
        return true
    }
}

/// The boxes of a Question, a Reveal and a code, by the rules every renderer shares.
enum Lay {
    private static func own(_ style: MsgStyle, _ maxWidth: Double, _ fixedWidth: Double?) -> Double {
        if let fixed = fixedWidth { return fixed }
        let width = style[N.width]
        return width.isNaN ? maxWidth : min(width, maxWidth)
    }

    static func lay(_ pass: MsgBlockLaying, _ piece: Piece, _ block: MsgBlock, _ style: MsgStyle, _ maxWidth: Double, _ fixedWidth: Double?,
                    _ fixedHeight: Double?) throws -> MsgBox? {
        if piece.of != nil {
            // The field and the step bar are boxes of a fixed size, or across their space
            let kind = block.number
            guard kind == Kind.text || kind == Kind.progress else { return nil }
            let height = style[N.height]
            let box = MsgBox(block, style, w: own(style, maxWidth, fixedWidth), h: fixedHeight ?? (height.isNaN ? 0 : height))
            if let gauge = piece.gauge { box.gauge = [gauge.0, gauge.1] }
            return box
        }
        let width = own(style, maxWidth, fixedWidth)
        let least = fixedHeight ?? 0
        switch piece.type {
        case Piece.question: return try question(pass, piece, block, style, width, least)
        case Piece.reveal: return try reveal(pass, piece, block, style, width, least)
        case Piece.code: return try code(pass, piece, block, style, maxWidth, fixedWidth, fixedHeight)
        default: return nil
        }
    }

    /// A state root in its block's box: it takes the box's height, and what it holds moves to the middle.
    private static func centre(_ item: MsgBox, _ height: Double) {
        var place = item.place
        let slack = height - place[3]
        guard slack > 0 else { return }
        for child in item.parts {
            var at = child.place
            at[1] += slack / 2
            child.place = at
        }
        place[3] = height
        item.place = place
    }

    /// As tall as the taller of its two states, in both.
    private static func reveal(_ pass: MsgBlockLaying, _ piece: Piece, _ block: MsgBlock, _ style: MsgStyle, _ width: Double, _ least: Double) throws -> MsgBox {
        guard let closed = piece.closed, let revealed = piece.revealed else { throw MsgSkipReason.invalidLayout }
        let cover = try pass.lay(closed, width, true)
        let reward = try pass.lay(revealed, width, true)
        let out = MsgBox(block, style, w: width, h: max(cover.place[3], reward.place[3], least))
        let shown = pass.state == Piece.revealed ? reward : cover
        centre(shown, out.place[3])
        out.parts = [shown]
        return out
    }

    /// As tall as its tallest state; the buttons at the bottom of that, the thank-you in the middle.
    private static func question(_ pass: MsgBlockLaying, _ piece: Piece, _ block: MsgBlock, _ style: MsgStyle, _ width: Double, _ least: Double) throws -> MsgBox {
        guard let thanksBlock = piece.thanks else { throw MsgSkipReason.invalidLayout }
        let at = max(0, piece.states().firstIndex(of: pass.state ?? "") ?? 0)
        if piece.styles != nil, block.style.numbers[N.rSpacing].isNaN { style[N.spacing] = 12 }
        var height = least
        var shown: MsgBox?
        for index in piece.asks.indices {
            let step = try step(pass, piece, block, style, width, index)
            height = max(height, step.place[3])
            if index == at { shown = step }
        }
        let numbers = style.numbers
        let inner = max(width - numbers[N.left] - numbers[N.right], 0)
        let thanks = try pass.lay(thanksBlock, inner, false)
        let pads = numbers[N.top] + numbers[N.bottom]
        height = max(height, thanks.place[3] + pads)
        let out = MsgBox(block, style, w: width, h: height)
        if let shown = shown {
            let parts = shown.parts
            let kept = parts.count - (piece.asks[at].required ? 1 : 2)
            let drop = height - shown.place[3]
            for (n, part) in parts.enumerated() where n >= kept {
                var place = part.place
                place[1] += drop
                part.place = place
            }
            out.parts = parts
        } else {
            centre(thanks, height - pads)
            var place = thanks.place
            place[0] = numbers[N.left]
            place[1] = numbers[N.top]
            thanks.place = place
            out.parts = [thanks]
        }
        return out
    }

    private static func probe(_ pass: MsgBlockLaying, _ kind: Int, _ raw: MsgRawStyle?, _ variant: String? = nil) throws -> MsgStyle {
        try pass.style(MsgBlock.made("", kind, nil, look: nil, raw: raw, words: [nil, nil, nil, nil, nil, variant], parts: [], row: 0))
    }

    /// The box an option, a field and a code share where the design sets none: padding 12 and `side`, 12 between
    /// its parts, corners of 12.
    private static func box(_ s: MsgStyle, _ raw: [Double], _ side: Double) {
        if raw[N.rPadding].isNaN { s.pad(12, side) }
        if raw[N.rSpacing].isNaN { s[N.spacing] = 12 }
        if raw[N.rRadius].isNaN, raw[N.rCorner].isNaN { s[N.radius] = 12 }
    }

    /// The style of one part of a Question (a new one each time).
    private static func look(_ pass: MsgBlockLaying, _ piece: Piece, _ block: MsgBlock, _ part: String) throws -> MsgStyle {
        let button = part == "submit" ? "primary" : part == "skip" ? "text" : nil
        if let styles = piece.styles {
            // Custom design: the part's style over its defaults, on the block it is closest to
            let raw = styles[part]
            let given = raw?.numbers ?? Array(repeating: Double.nan, count: 17)
            let s = try probe(pass, button != nil ? Kind.button : part == "progress" ? Kind.progress : Kind.text, raw, button)
            switch part {
            case "text":
                if given[N.rSize].isNaN { s[N.size] = 18 }
                if given[N.rWeight].isNaN { s[N.weight] = 600 }
                if given[N.rLine].isNaN { s[N.line] = 1.3 }
            case "option", "field":
                if part == "option", given[N.rWeight].isNaN { s[N.weight] = 500 }
                box(s, given, part == "option" ? 16 : 12)
                if given[N.rBorder].isNaN {
                    s[N.border] = 1
                    s.setColor(N.edge, N.faint)
                }
                if part == "option" { s[N.least] = 44 }
            case "rating":
                if given[N.rColor].isNaN { s.setColor(N.ink, N.gold) }
            default:
                break
            }
            return s
        }
        // Match my app: by the block's size and the theme
        let word = block.style.numbers[N.rWord]
        let size = word.isNaN ? 1 : Int(word)
        if let variant = button { return try probe(pass, Kind.button, MsgRawStyle.sized(size), variant) }
        if part == "progress" { return try probe(pass, Kind.progress, nil) }
        let s = MsgStyle()
        switch part {
        case "rating":
            s.setColor(N.ink, try probe(pass, Kind.icon, nil).color(N.ink))
        case "text":
            s[N.size] = 15 + 2 * Double(size)
            s[N.weight] = 600
            s[N.line] = 1.3
        default:
            var all = s.numbers
            all[N.size] = 13 + 2 * Double(size)
            all[N.radius] = try probe(pass, Kind.button, nil)[N.radius]
            all[N.border] = 1
            var v = 12.0, h = 12.0
            if part == "option" {
                v = [8.0, 12, 14][size]
                h = 12 + 4 * Double(size)
                all[N.spacing] = 12
                all[N.least] = 36 + 8 * Double(size)
            }
            all[N.top] = v
            all[N.bottom] = v
            all[N.left] = h
            all[N.right] = h
            s.numbers = all
            s.setColor(N.edge, try probe(pass, 7, nil).color(N.fill))
        }
        if part != "rating" { s.setColor(N.ink, try probe(pass, Kind.text, nil).color(N.ink)) }
        return s
    }

    private static func part(_ id: String, _ kind: Int, _ look: MsgStyle, _ type: String?, _ of: MsgBlock, words: [String?] = [],
                             parts: [MsgBlock] = [], row: Int = 0) -> MsgBlock {
        var extra: Piece?
        if let type = type {
            extra = Piece(type)
            extra?.of = of
        }
        return MsgBlock.made(id, kind, extra, look: look, raw: nil, words: words, parts: parts, row: row)
    }

    /// A box `side` by `side` that keeps its size (a mark, a rating cell, an option's picture).
    private static func square(_ side: Double, _ color: Int = -1) -> MsgStyle {
        let s = MsgStyle()
        var all = s.numbers
        all[N.width] = side
        all[N.height] = side
        all[N.textAlign] = 0
        s.numbers = all
        if color >= 0 { s.setColor(N.ink, color) }
        return s
    }

    /// Says which question, and which option or cell of it, a part is.
    @discardableResult
    private static func mark(_ part: MsgBlock, _ ask: Ask, _ n: Int, _ index: Int, tap: Bool = false) -> Piece {
        let piece = part.extra as? Piece ?? Piece("")
        piece.ask = ask
        piece.n = n
        piece.at = index
        piece.tap = tap
        return piece
    }

    /// Question `index` as a column: the step bar, the question, its answer, the buttons.
    private static func step(_ pass: MsgBlockLaying, _ piece: Piece, _ block: MsgBlock, _ style: MsgStyle, _ width: Double, _ index: Int) throws -> MsgBox {
        let id = block.word(0) ?? ""
        let ask = piece.asks[index]
        // A part's lines follow the block's own alignment unless the part says otherwise
        let alignment = style[N.align]
        let across = alignment.isNaN ? 0 : alignment
        let custom = piece.styles
        func own(_ part: String) -> Double { custom?[part]?.numbers[N.rTextAlign] ?? .nan }
        var parts: [MsgBlock] = []
        if piece.asks.count > 1 {
            let bar = try look(pass, piece, block, "progress")
            bar[N.height] = 8
            bar[N.textAlign] = across
            let made = part(id + "$progress", Kind.progress, bar, "progress", block)
            (made.extra as? Piece)?.gauge = (index + 1, piece.asks.count)
            parts.append(made)
        }
        let text = try look(pass, piece, block, "text")
        text[N.textAlign] = own("text").isNaN ? across : own("text")
        parts.append(part(id + "$text", Kind.heading, text, nil, block, words: [ask.textId]))
        switch ask.kind {
        case 0, 1:
            for (n, option) in ask.options.enumerated() {
                let row = try look(pass, piece, block, "option")
                var numbers = row.numbers
                numbers[N.height] = numbers[N.least]
                numbers[N.textAlign] = across
                row.numbers = numbers
                let ink = row.color(N.ink)
                let oid = id + "$o$" + option.id
                var inside: [MsgBlock] = []
                let tick = part(oid + "$mark", Kind.icon, square(20, ink), "mark", block)
                mark(tick, ask, n, index)
                inside.append(tick)
                if let icon = option.icon {
                    let style = MsgStyle()
                    style.setColor(N.ink, ink)
                    style[N.textAlign] = 0
                    inside.append(part(oid + "$media", Kind.icon, style, nil, block, words: [nil, nil, nil, nil, icon]))
                } else if let asset = option.assetId {
                    let picture = square(40)
                    picture[N.radius] = 8
                    inside.append(part(oid + "$media", Kind.image, picture, nil, block, words: [nil, nil, option.altId, asset]))
                }
                let words = MsgStyle()
                var all = words.numbers
                for k in [N.size, N.weight, N.line, N.letter] { all[k] = numbers[k] }
                all[N.textAlign] = own("option").isNaN ? 0 : own("option")
                words.numbers = all
                words.setColor(N.ink, ink)
                inside.append(part(oid + "$label", Kind.text, words, nil, block, words: [option.textId]))
                let made = part(oid, Kind.container, row, "option", block, parts: inside, row: 1)
                let p = mark(made, ask, n, index, tap: true)
                // How the row differs when chosen: the `selected` style over its own, or its words' colour around it
                let chosen = try look(pass, piece, block, "option")
                if let selected = custom?["selected"] {
                    let given = selected.numbers
                    let drawn = try probe(pass, Kind.container, selected)
                    if !given[N.rColor].isNaN { chosen.setColor(N.ink, drawn.color(N.ink)) }
                    if !given[N.rFill].isNaN { chosen.fill(from: drawn) }
                    if !given[N.rBorder].isNaN {
                        chosen[N.border] = drawn[N.border]
                        chosen.setColor(N.edge, drawn.color(N.edge))
                    }
                } else {
                    chosen[N.border] = max(chosen[N.border], 2)
                    chosen.setColor(N.edge, chosen.color(N.ink))
                }
                p.chosen = chosen
                parts.append(made)
            }
        case 2:
            let row = MsgStyle()
            row[N.spacing] = 4
            row[N.textAlign] = across
            let colour = try look(pass, piece, block, "rating").color(N.ink)
            var cells: [MsgBlock] = []
            for n in 0..<5 {
                let cell = part(id + "$r$\(n + 1)", Kind.icon, square(44, colour), ask.faces ? "face" : "star", block)
                mark(cell, ask, n, index, tap: true)
                cells.append(cell)
            }
            let made = part(id + "$rating", Kind.container, row, "rating", block, parts: cells, row: 2)
            mark(made, ask, 0, index)
            parts.append(made)
        default:
            let field = try look(pass, piece, block, "field")
            var numbers = field.numbers
            numbers[N.textAlign] = own("field").isNaN ? across : own("field")
            // Three lines tall
            numbers[N.height] = 3 * numbers[N.size] * pass.textScale * numbers[N.line] + numbers[N.top] + numbers[N.bottom]
            field.numbers = numbers
            let made = part(id + "$field", Kind.text, field, "field", block, words: [nil, ask.hintId])
            mark(made, ask, 0, index, tap: true).scale = pass.textScale
            parts.append(made)
        }
        let last = index == piece.asks.count - 1
        let numbers = style.numbers
        let submitStyle = try look(pass, piece, block, "submit")
        // As wide as its space
        submitStyle[N.width] = max(width - numbers[N.left] - numbers[N.right], 0)
        let submit = part(id + "$submit", Kind.button, submitStyle, "button", block, words: [last ? piece.submitId : piece.nextId, nil, nil, nil, nil, "primary"])
        mark(submit, ask, -1, index, tap: true)
        parts.append(submit)
        if !ask.required {
            let skipStyle = try look(pass, piece, block, "skip")
            skipStyle[N.align] = 1
            let skip = part(id + "$skip", Kind.button, skipStyle, "button", block, words: [piece.skipId, nil, nil, nil, nil, "text"])
            mark(skip, ask, -2, index, tap: true)
            parts.append(skip)
        }
        let column = MsgBlock.made(id, Kind.container, nil, look: nil, raw: nil, words: [], parts: parts, row: 0)
        return try pass.container(column, style, width, nil)
    }

    /// The code's words and, at the end of the same row, the word that copies them.
    private static func code(_ pass: MsgBlockLaying, _ piece: Piece, _ block: MsgBlock, _ style: MsgStyle, _ maxWidth: Double, _ fixedWidth: Double?,
                             _ fixedHeight: Double?) throws -> MsgBox {
        let raw = block.style.numbers
        var all = style.numbers
        if pass.modeNumber == 0 {
            all[N.size] = 17
            all[N.weight] = 700
            all[N.line] = 1.25
            all[N.letter] = 1
            all[N.top] = 12
            all[N.bottom] = 12
            all[N.left] = 16
            all[N.right] = 16
            all[N.spacing] = 12
            if raw[N.rCorner].isNaN { all[N.radius] = try probe(pass, Kind.button, nil)[N.radius] }
            style.numbers = all
            style.setColor(N.ink, try probe(pass, Kind.text, block.style).color(N.ink))
            if style.color(N.fill) == -1 {
                style[N.border] = 1
                style.setColor(N.edge, try probe(pass, 7, nil).color(N.fill))
            }
            all = style.numbers
        } else {
            // The Custom design's defaults, under what the design sets
            if raw[N.rSize].isNaN { all[N.size] = 17 }
            if raw[N.rWeight].isNaN { all[N.weight] = 700 }
            if raw[N.rLine].isNaN { all[N.line] = 1.25 }
            if raw[N.rLetter].isNaN { all[N.letter] = 1 }
            style.numbers = all
            if raw[N.rColor].isNaN { style.setColor(N.ink, N.inkColor) }
            if raw[N.rFill].isNaN { style.setColor(N.fill, N.badge) }
            box(style, raw, 16)
            all = style.numbers
        }
        // Its `text_align` is its words', not its box's
        piece.wordsAlign = raw[N.rTextAlign]
        all[N.textAlign] = .nan
        all[N.height] = 44
        style.numbers = all
        let ink = style.color(N.ink)
        let words = MsgStyle()
        var numbers = words.numbers
        for k in [N.size, N.weight, N.line, N.letter] { numbers[k] = all[k] }
        numbers[N.textAlign] = piece.wordsAlign.isNaN ? 0 : piece.wordsAlign
        words.numbers = numbers
        words.setColor(N.ink, ink)
        let label = MsgStyle()
        numbers = label.numbers
        numbers[N.size] = 13
        numbers[N.weight] = 600
        numbers[N.line] = 1.25
        numbers[N.textAlign] = 1
        // As wide as the wider of its two words, so "Copied" never moves a box
        let size = 13 * pass.textScale
        numbers[N.width] = max(try pass.width(piece.copyId, size, 600), try pass.width(piece.copiedId, size, 600))
        label.numbers = numbers
        label.setColor(N.ink, ink)
        let id = block.word(0) ?? ""
        let copy = part(id + "$copy", Kind.badge, label, "copy", block, words: [piece.copyId])
        let control = copy.extra as? Piece
        control?.scale = pass.textScale
        control?.copyId = piece.copyId
        control?.copiedId = piece.copiedId
        let row = MsgBlock.made(id, Kind.container, nil, look: nil, raw: nil, words: [], parts: [
            part(id + "$text", Kind.text, words, nil, block, words: [block.word(1)]),
            copy,
        ], row: 1)
        let laid = try pass.container(row, style, own(style, maxWidth, fixedWidth), fixedHeight)
        let place = laid.place
        let out = MsgBox(block, style, w: place[2], h: place[3])
        out.parts = laid.parts
        return out
    }
}
