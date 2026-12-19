import Foundation

// Optional blocks (layout schema version 3): a question and a reveal, which an add-on draws. Clikgate Engage draws
// neither: while no add-on is installed, a layout that holds one is refused whole, before anything else, and
// nothing of this is used. What an add-on is given is kept to these hooks; numbers and words stand for the
// engine's own types where an add-on only needs to read or set a few of them.

/// The optional blocks an add-on draws. Its rules are the shared layout rules for those blocks.
@_spi(ClikgateBlocks) public protocol MsgBlockAddOn: AnyObject {
    /// The block types it draws, as the manifest request names them: lower case, comma-separated.
    var names: String { get }

    /// A block of a type Engage doesn't draw, read as strictly as Engage's own (through `reader`); nil for a type
    /// the add-on doesn't know either. `mode`: the design mode's number.
    func read(_ json: [String: Any], _ reader: MsgBlockReading, depth: Int, mode: Int, layered: Bool) -> MsgBlock?

    /// The rules of a whole message (its layouts: one, or each part of a story), once they are read. False: the
    /// message is refused (`invalid_layout`).
    func check(_ layouts: [MsgLayout], format: Int, story: Bool) -> Bool

    /// A message with one of its blocks is laid out in every state of the block (`one` lays it out in a state) and
    /// must fit in each; gives the surface of the state it is in now. Nil for a layout without such a block.
    func plan(_ layout: MsgLayout, _ one: (String) throws -> MsgSurfaceLayout) throws -> MsgSurfaceLayout?

    /// The box of one of its blocks or parts, or nil for a part the engine lays out as the kind of block it is.
    func lay(_ block: MsgBlock, _ pass: MsgBlockLaying, _ style: MsgStyle, _ maxWidth: Double, _ fixedWidth: Double?,
             _ fixedHeight: Double?) throws -> MsgBox?

    /// What takes a tap on a surface with one of its blocks (it calls ``MsgSurfaceLayout/settle(_:_:_:)``); false for
    /// a surface without one. `candidates`: the boxes that would take one without the block.
    func taps(_ surface: MsgSurfaceLayout, _ candidates: ContiguousArray<MsgBox>) -> Bool

    /// The surface in every state of its block (it among them), for the pictures each state shows; empty without.
    func states(_ surface: MsgSurfaceLayout) -> [MsgSurfaceLayout]
}

/// What an add-on reads its blocks with: the parser of the layout being read.
@_spi(ClikgateBlocks) public protocol MsgBlockReading: AnyObject {
    /// The JSON reader: everything read through it keeps the first thing wrong.
    var reader: MsgReader { get }
    /// The buttons read so far.
    var buttons: Int { get }
    /// How many trees (a root, a dark root, a slide's) were begun: one more when the next begins.
    var trees: Int { get }
    /// A block's `id`: a block id not used before in the message.
    func id(_ json: [String: Any]) -> String?
    /// A text id at `key` (nil when absent and not `required`), noted among the message's words.
    func text(_ json: [String: Any], _ key: String, _ required: Bool) -> String?
    /// The style at `key`: `reads` says which style keys may be there (bit n: the nth of the parser's style words),
    /// `size` is the font size letter spacing is held to when the style sets none.
    func style(_ json: [String: Any], _ key: String, _ reads: UInt32, _ custom: Bool, _ layered: Bool, _ size: Double) -> MsgRawStyle
    /// A container of Engage's own at `depth`, with everything inside it.
    func tree(_ json: [String: Any], _ depth: Int) -> MsgBlock?
    /// A picture the block shows besides the message's own: its asset id and its text description.
    func picture(_ asset: String, _ alt: String)
}

/// What an add-on lays its blocks out with: the engine's pass over one surface.
@_spi(ClikgateBlocks) public protocol MsgBlockLaying: AnyObject {
    /// The state the message's block is laid out in; nil: its first.
    var state: String? { get }
    /// The design mode's number.
    var modeNumber: Int { get }
    /// What font sizes are multiplied by on this surface.
    var textScale: Double { get }
    /// A block of Engage's own `width` wide, in a column (`root`: styled as a surface's outermost container).
    func lay(_ block: MsgBlock, _ width: Double, _ root: Bool) throws -> MsgBox
    /// A container with `style`, `width` wide and at least `height` tall.
    func container(_ block: MsgBlock, _ style: MsgStyle, _ width: Double, _ height: Double?) throws -> MsgBox
    /// The style the design gives `block` on this surface.
    func style(_ block: MsgBlock) throws -> MsgStyle
    /// The one-line width of the words of `textId`, at `size` (already scaled) and `weight`.
    func width(_ textId: String?, _ size: Double, _ weight: Int) throws -> Double
}

@_spi(ClikgateBlocks) public enum MsgBlockHost {
    /// The add-on, once the app has installed it. Behind a lock: it is installed from any thread while the work
    /// queue and the main thread read it.
    public internal(set) static var installed: MsgBlockAddOn? {
        @inline(never) get { lock.lock(); defer { lock.unlock() }; return held }
        set { lock.lock(); held = newValue; lock.unlock() }
    }
    static let lock = NSLock()
    nonisolated(unsafe) static var held: MsgBlockAddOn?

    /// The optional block in `content` that isn't drawn here, `question` before `reveal`; nil when there is none.
    /// Any object anywhere whose type is one of the two counts, wherever it sits.
    static func missing(_ content: Any?) -> String? {
        var found = ""
        func walk(_ any: Any?) {
            if let object = any as? [String: Any] {
                if let type = object["type"] as? String, type == "question" || type == "reveal" { found += type }
                for (_, value) in object { walk(value) }
            } else if let list = any as? [Any] {
                for value in list { walk(value) }
            }
        }
        walk(content)
        let drawn = installed?.names ?? ""
        for name in ["question", "reveal"] where found.contains(name) && !drawn.contains(name) { return name }
        return nil
    }
}
