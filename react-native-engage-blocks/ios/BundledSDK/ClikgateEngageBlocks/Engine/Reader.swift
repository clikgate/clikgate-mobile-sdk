@_spi(ClikgateBlocks) import ClikgateReactNativeEngage
import Foundation

/// One question of a Question block.
final class Ask {
    let id: String
    /// single_choice, multiple_choice, rating, short_text (0 to 3).
    let kind: Int
    let textId: String
    let required: Bool
    var options: [Choice] = []
    /// The most options that may be chosen (multiple choice), or the most characters of a short answer.
    var most = 0
    /// A rating of faces (else stars).
    var faces = false
    /// The text id of a short answer's placeholder.
    var hintId: String?

    init(id: String, kind: Int, textId: String, required: Bool) {
        self.id = id
        self.kind = kind
        self.textId = textId
        self.required = required
    }

    /// What the dark design must repeat.
    var same: String { "\(id) \(kind) \(required) \(most) \(faces) " + options.map { $0.id }.joined(separator: " ") }
}

/// One option of a choice.
struct Choice {
    let id: String
    let textId: String
    let icon: String?
    let assetId: String?
    let altId: String?
}

/// What makes a block one of the add-on's: a Question, a Reveal, a code, or one of the parts a Question and a code
/// are made of. `type` is the box type of the layout rules.
final class Piece {
    static let question = "question", reveal = "reveal", code = "code"
    static let closed = "closed", revealed = "revealed", thanks = "thanks"

    let type: String

    // A Question
    var asks: [Ask] = []
    var submitId: String?
    var nextId: String?
    var skipId: String?
    /// A Question's thank-you.
    var thanks: MsgBlock?
    /// Custom design: the style of each part as written (the defaults go under them when the part is laid out).
    var styles: [String: MsgRawStyle]?

    // A Reveal
    var closed: MsgBlock?
    var revealed: MsgBlock?
    /// flip, open, shine, burst (0 to 3).
    var animation = 0
    var confetti = false
    var haptic = false

    // A code
    var copyId: String?
    var copiedId: String?
    /// The one-line width of the copied word (a code's copy control).
    var wide = 0.0

    // A part
    /// The Question or the code it is a part of.
    var of: MsgBlock?
    /// It takes taps on its own account: an option, a rating cell, the field, Submit, Skip.
    var tap = false
    /// The step bar's numbers: the step and how many there are.
    var gauge: (Int, Int)?
    /// The question it answers (`at`, from 0), and which of its options or rating cells it is (from 0; Submit -1,
    /// Skip -2).
    var ask: Ask?
    var at = 0
    var n = 0
    /// An option: how it differs when chosen (drawing only).
    var chosen: MsgStyle?
    /// The field and the copy control: how much larger the app's text is (their words are drawn by the add-on).
    var scale = 1.0
    /// A code's words: how they line up in their box.
    var wordsAlign = Double.nan

    init(_ type: String) {
        self.type = type
    }

    /// The block's states, in order.
    func states() -> [String] {
        type == Piece.reveal ? [Piece.closed, Piece.revealed] : asks.indices.map { "question_\($0 + 1)" } + [Piece.thanks]
    }
}

/// Block kinds by number, as Clikgate Engage numbers them.
enum Kind {
    static let container = 0, heading = 1, text = 2, image = 3, button = 4, badge = 5, icon = 6, progress = 10
}

/// Reads the add-on's blocks as strictly as Engage reads its own, with the rules of the API that saved them.
enum Reader {
    // The style keys each block and part reads, as bits of the parser's style words (background corner
    // corner_radius border shadow opacity align width height position text_align color font_size font_weight
    // line_height letter_spacing padding spacing justify size emphasis)
    static let look: UInt32 = 0x3F, words: UInt32 = 0xFC00
    static let kinds = ["single_choice", "multiple_choice", "rating", "short_text"]
    static let askKeys = [" options", " options max_choices", " scale", " placeholder max_length"]
    static let animations = ["flip", "open", "shine", "burst"]
    static let icons = """
        arrow_right bell calendar check clock close gift heart info lock megaphone phone shield shopping_bag star tag \
        ticket trophy user users wallet warning
        """.components(separatedBy: " ")
    static let maxPictures = 8
    static let maxAnswer = 280

    /// What is known of a tree while it is read.
    final class Seen {
        var tree = 0
        var block = false
        var code = false
        /// The state being read: 0 none, 1 a cover, 2 a reward, 3 a thank-you.
        var within = 0
        var pictures = 0
        var asks: [String] = []
    }

    /// Read and written under the lock.
    private final class Seens: @unchecked Sendable {
        let table = NSMapTable<AnyObject, Seen>.weakToStrongObjects()
    }
    private static let lock = NSLock()
    private static let seens = Seens()

    private static func seen(_ reader: MsgBlockReading) -> Seen {
        lock.lock()
        defer { lock.unlock() }
        if let seen = seens.table.object(forKey: reader), seen.tree == reader.trees { return seen }
        let seen = Seen()
        seen.tree = reader.trees
        seens.table.setObject(seen, forKey: reader)
        return seen
    }

    /// `^[A-Za-z0-9_-]{1,40}$`, as block ids are.
    static func isId(_ any: Any?) -> String? {
        guard let text = any as? String, (1...40).contains(text.utf8.count),
              text.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 95 || $0 == 45 }) else {
            return nil
        }
        return text
    }

    static func isNull(_ json: [String: Any], _ key: String) -> Bool { json[key] == nil || json[key] is NSNull }

    private static func isBool(_ number: NSNumber) -> Bool { CFGetTypeID(number) == CFBooleanGetTypeID() }

    /// A whole number from 1 to `most`; `fallback` when absent.
    private static func whole(_ r: MsgReader, _ json: [String: Any], _ key: String, _ fallback: Int, _ most: Int) -> Int {
        guard let value = json[key] else { return fallback }
        guard let number = value as? NSNumber, !isBool(number), number.doubleValue == number.doubleValue.rounded(),
              number.doubleValue >= 1, number.doubleValue <= Double(most) else {
            r.fail(.invalidLayout)
            return fallback
        }
        return number.intValue
    }

    private static func flag(_ r: MsgReader, _ json: [String: Any], _ key: String, _ fallback: Bool) -> Bool {
        guard let value = json[key] else { return fallback }
        guard let number = value as? NSNumber, isBool(number) else {
            r.fail(.invalidLayout)
            return fallback
        }
        return number.boolValue
    }

    /// Words a part draws: a message without them isn't shown.
    static func words(_ id: String?) -> MsgBlock {
        made("", Kind.text, text: id)
    }

    static func read(_ json: [String: Any], _ w: MsgBlockReading, depth: Int, mode: Int, layered: Bool) -> MsgBlock? {
        let r = w.reader
        let type = json["type"] as? String ?? ""
        let code = type == Piece.code, question = type == Piece.question
        guard code || question || type == Piece.reveal else { return nil }
        let seen = seen(w)
        // Never in an Image banner. (Inside a block that takes a tap it is laid out all the same: that block loses its tap)
        if mode == 2 { r.fail(.invalidLayout) }
        guard let id = w.id(json) else { return nil }
        let match = mode == 0
        let piece = Piece(type)
        // (A `tap` on one of these is never read, and never refuses the message)
        if code {
            // Only in a reward, once
            if seen.within != 2 || seen.code { r.fail(.invalidLayout) }
            seen.code = true
            r.only(json, "id type style tap text copy copied")
            let raw = w.style(json, "style", match ? 0x843 : 0x3FEFF, !match, layered, 17)
            let text = w.text(json, "text", true)
            piece.copyId = w.text(json, "copy", true)
            piece.copiedId = w.text(json, "copied", true)
            return made(id, Kind.container, piece, raw: raw, text: text, parts: [words(piece.copyId), words(piece.copiedId)], row: 1)
        }
        // One in a message, and never inside a state of another
        if seen.within != 0 || seen.block { r.fail(.invalidLayout) }
        seen.block = true
        if !question {
            r.only(json, "id type style tap animation confetti haptic label closed revealed")
            let raw = w.style(json, "style", match ? 0x40 : 0x2C0, !match, layered, 15)
            piece.animation = animations.firstIndex(of: json["animation"] as? String ?? "") ?? -1
            if piece.animation < 0 { r.fail(.invalidLayout) }
            piece.confetti = flag(r, json, "confetti", false)
            piece.haptic = flag(r, json, "haptic", false)
            // What a screen reader calls the cover
            let label = w.text(json, "label", true)
            let buttons = w.buttons
            guard let cover = state(json, Piece.closed, 1, depth, w, seen) else { return nil }
            // The whole cover is the one thing to tap: it holds no button
            if w.buttons != buttons { r.fail(.invalidLayout) }
            guard let reward = state(json, Piece.revealed, 2, depth, w, seen) else { return nil }
            piece.closed = cover
            piece.revealed = reward
            return made(id, Kind.container, piece, raw: raw, label: label, parts: [cover, reward])
        }
        r.only(json, "id type style tap questions submit next skip thanks styles")
        let raw = w.style(json, "style", match ? 0x80043 : 0x302FF, !match, layered, 15)
        // What the block's own parts say and show, for everything that reads a message's texts and pictures
        var holds: [MsgBlock] = []
        let list = json["questions"] as? [Any] ?? []
        if list.isEmpty || list.count > 3 { r.fail(.invalidLayout) }
        var asks: [Ask] = []
        var optional = false
        for item in list {
            guard !r.isBroken, let q = item as? [String: Any], let kind = kinds.firstIndex(of: q["kind"] as? String ?? "") else {
                r.fail(.invalidLayout)
                break
            }
            r.only(q, "id kind text required" + askKeys[kind])
            guard let qid = isId(q["id"]) else {
                r.fail(.invalidLayout)
                break
            }
            let ask = Ask(id: qid, kind: kind, textId: w.text(q, "text", true) ?? "", required: flag(r, q, "required", true))
            if seen.asks.contains(ask.id) { r.fail(.invalidLayout) } else { seen.asks.append(ask.id) }
            holds.append(words(ask.textId))
            optional = optional || !ask.required
            switch kind {
            case 0, 1:
                let options = q["options"] as? [Any] ?? []
                if options.count < 2 || options.count > 8 { r.fail(.invalidLayout) }
                for raw in options {
                    guard !r.isBroken, let option = option(raw as? [String: Any], w, seen, &holds) else { break }
                    if ask.options.contains(where: { $0.id == option.id }) { r.fail(.invalidLayout) }
                    ask.options.append(option)
                }
                if kind == 1 { ask.most = whole(r, q, "max_choices", options.count, options.count) }
            case 2:
                let scale = q["scale"] ?? "stars"
                if scale as? String == "faces" { ask.faces = true } else if scale as? String != "stars" { r.fail(.invalidLayout) }
            default:
                ask.most = whole(r, q, "max_length", maxAnswer, maxAnswer)
                if !isNull(q, "placeholder") {
                    ask.hintId = w.text(q, "placeholder", true)
                    // A placeholder without words is an empty one (like a caption)
                    holds.append(made("", Kind.text, label: ask.hintId))
                }
            }
            asks.append(ask)
        }
        piece.asks = asks
        piece.submitId = w.text(json, "submit", true)
        holds.append(words(piece.submitId))
        if asks.count > 1 || !isNull(json, "next") {
            piece.nextId = w.text(json, "next", true)
            holds.append(words(piece.nextId))
        }
        if optional || !isNull(json, "skip") {
            piece.skipId = w.text(json, "skip", true)
            holds.append(words(piece.skipId))
        }
        guard let thanks = state(json, Piece.thanks, 3, depth, w, seen) else { return nil }
        piece.thanks = thanks
        holds.append(thanks)
        if !isNull(json, "styles") {
            // Match my app styles a question by itself
            if match { r.fail(.invalidLayout) }
            let styles = json["styles"] as? [String: Any] ?? [:]
            if !(json["styles"] is [String: Any]) { r.fail(.invalidLayout) }
            var read: [String: MsgRawStyle] = [:]
            // In the order of their names (the first thing wrong is the one reported)
            var left = Array(styles.keys)
            while let part = left.min() {
                left.removeAll { $0 == part }
                let reads: UInt32
                switch part {
                case "text": reads = words
                case "option": reads = look | words | 0x30000
                case "selected": reads = 0x809
                case "field", "submit", "skip": reads = look | words | 0x10000
                case "rating", "progress": reads = 0x800
                default:
                    r.fail(.invalidLayout)
                    continue
                }
                let style = w.style(styles, part, reads, true, false, part == "text" ? 18 : 15)
                read[part] = style
                // A part's picture fill is one of the message's pictures
                if style.number(14) == 1 { holds.append(made("", Kind.container, raw: style)) }
            }
            piece.styles = read
        }
        if !match, piece.styles == nil { piece.styles = [:] }
        return made(id, Kind.container, piece, raw: raw, parts: holds)
    }

    /// A state's design: a container on its block's own nesting level.
    private static func state(_ json: [String: Any], _ name: String, _ within: Int, _ depth: Int, _ w: MsgBlockReading, _ seen: Seen) -> MsgBlock? {
        guard let root = json[name] as? [String: Any], root["type"] as? String == "container" else {
            w.reader.fail(.invalidLayout)
            return nil
        }
        seen.within = within
        let block = w.tree(root, depth)
        seen.within = 0
        return block
    }

    private static func option(_ json: [String: Any]?, _ w: MsgBlockReading, _ seen: Seen, _ holds: inout [MsgBlock]) -> Choice? {
        let r = w.reader
        guard let o = json else {
            r.fail(.invalidLayout)
            return nil
        }
        r.only(o, "id text icon asset_id alt")
        var icon: String?, asset: String?, alt: String?
        if !isNull(o, "icon") {
            icon = o["icon"] as? String
            if !icons.contains(icon ?? "") || !isNull(o, "asset_id") { r.fail(.invalidLayout) }
        }
        if !isNull(o, "asset_id") {
            asset = o["asset_id"] as? String
            alt = o["alt"] as? String
            // Small pictures, not counted among the message's three: at most eight of them
            seen.pictures += 1
            if seen.pictures > maxPictures { r.fail(.invalidLayout) }
            w.picture(asset ?? "", alt ?? "")
            holds.append(made("", Kind.image, alt: alt, asset: asset))
        } else if !isNull(o, "alt") {
            r.fail(.invalidLayout)
        }
        guard let id = isId(o["id"]) else {
            r.fail(.invalidLayout)
            return nil
        }
        let choice = Choice(id: id, textId: w.text(o, "text", true) ?? "", icon: icon, assetId: asset, altId: alt)
        holds.append(words(choice.textId))
        return choice
    }

    /// The Question or Reveal block of a tree, if it has one.
    static func find(_ block: MsgBlock?) -> MsgBlock? {
        guard let block = block else { return nil }
        if let piece = block.extra as? Piece, piece.type == Piece.question || piece.type == Piece.reveal { return block }
        for child in block.parts {
            if let found = find(child) { return found }
        }
        return nil
    }

    private static func same(_ block: MsgBlock?) -> String? {
        (block?.extra as? Piece).map { piece in piece.type + piece.asks.map { $0.same }.joined(separator: ",") }
    }

    /// The rules of the whole message. Gives each layout's block (nil for one without); nil when a rule is broken.
    static func check(_ layouts: [MsgLayout], format: Int, story: Bool) -> [MsgBlock?]? {
        var found: MsgBlock?
        var out: [MsgBlock?] = []
        for layout in layouts {
            let trees = layout.trees
            var own: MsgBlock?
            var at = 0
            while at + 1 < trees.count {
                let light = find(trees[at])
                // A dark design repeats the block: the same type, and the same questions and options
                if trees[at + 1] != nil, same(light) != same(find(trees[at + 1])) { return nil }
                at += 2
                guard let block = light else { continue }
                if found != nil { return nil }
                found = block
                own = block
            }
            out.append(own)
            guard let block = own, let piece = block.extra as? Piece else {
                // Version 3 is written exactly for a layout with one of the blocks (in a story: in one of its parts)
                if !story, layout.version == 3 { return nil }
                continue
            }
            // The blocks came with schema version 3; where each may be
            let reveal = piece.type == Piece.reveal
            if layout.version < 3 || format == 2 || reveal && (story || format == 0) { return nil }
        }
        if story, found == nil, layouts.first?.version == 3 { return nil }
        return out
    }
}
