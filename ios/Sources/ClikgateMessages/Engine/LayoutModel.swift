import Foundation

// The layout description (schema version 1) as checked, typed values. Nothing here can be half-valid: the parser
// either produces a whole `MsgLayout` or throws the reason the message is skipped.

/// Names as the layout description spells them, kept as one line of words per enumeration: a case's number is its
/// word's place in the line. (Cases compare as numbers, and no case costs code of its own to read or to name.)
enum MsgWords {
    /// The place of `word` among the space-separated `words`.
    @inline(never)
    static func index(of word: String, in words: String) -> Int? {
        words.components(separatedBy: " ").firstIndex(of: word)
    }

    @inline(never)
    static func word(_ index: Int, in words: String) -> String {
        let all = words.components(separatedBy: " ")
        return index >= 0 && index < all.count ? all[index] : ""
    }

    @inline(never)
    static func has(_ word: String, in words: String) -> Bool {
        index(of: word, in: words) != nil
    }
}

/// Short lists in order, without the standard sort (which brings a copy of itself for every kind of list).
enum MsgOrder {
    /// The strings, lowest first.
    @inline(never)
    static func ascending(_ items: [String]) -> [String] {
        var out = items
        var place = 1
        while place < out.count {
            var at = place
            while at > 0, out[at - 1] > out[at] {
                out.swapAt(at - 1, at)
                at -= 1
            }
            place += 1
        }
        return out
    }
}

enum MsgFormat: Int, Sendable {
    case inlineBanner, inlineCard, inlineCarousel, bottomSheet, dialog, fullScreen

    static let words = "inline_banner inline_card inline_carousel bottom_sheet dialog full_screen"

    init?(name: String) {
        guard let index = MsgWords.index(of: name, in: Self.words) else { return nil }
        self.init(rawValue: index)
    }

    var name: String { MsgWords.word(rawValue, in: Self.words) }

    /// Shown in a named place inside a screen (the others are shown over the screen).
    var isInline: Bool { rawValue <= MsgFormat.inlineCarousel.rawValue }
}

enum MsgDesignMode: Int, Sendable {
    case matchApp, custom, imageBanner

    static let words = "match_app custom image_banner"

    var name: String { MsgWords.word(rawValue, in: Self.words) }

    /// Custom designs and image banners are laid out on the 360-unit design frame and scaled evenly.
    var usesDesignFrame: Bool { self != .matchApp }

    /// The widest a frame of this mode is drawn, in points.
    var maxWidth: Double { self == .imageBanner ? MsgLimits.columnWidth : MsgLimits.designMaxWidth }
}

enum MsgBlockKind: Int, Sendable {
    case container, heading, text, image, button, badge, icon, divider, spacer, countdown, progress

    static let words = "container heading text image button badge icon divider spacer countdown progress"

    var name: String { MsgWords.word(rawValue, in: Self.words) }
    var isText: Bool { self == .heading || self == .text }
    var isLabel: Bool { self == .badge || self == .button }
}

enum MsgDirection: Int, Sendable { case vertical, horizontal, layered }
enum MsgAlign: Int, Sendable { case start, center, end }
enum MsgImageFit: Int, Sendable { case cover, contain }

/// A colour as four bytes.
struct MsgColor: Sendable {
    var red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8

    init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    /// `#RRGGBB` or `#RRGGBBAA`.
    init?(hex: String) {
        var value: UInt32 = 0
        var count = 0
        for byte in hex.utf8 {
            count += 1
            var digit = UInt32(byte)
            switch byte {
            case 35 where count == 1: continue                 // #
            case 48...57 where count > 1: digit -= 48          // 0-9
            case 97...102 where count > 1: digit -= 87         // a-f
            case 65...70 where count > 1: digit -= 55          // A-F
            default: return nil
            }
            value = value << 4 | digit
        }
        if count == 7 { value = value << 8 | 255 } else if count != 9 { return nil }
        self.init(red: UInt8(value >> 24), green: UInt8(value >> 16 & 255), blue: UInt8(value >> 8 & 255), alpha: UInt8(value & 255))
    }

    /// `#RRGGBB`, or `#RRGGBBAA` when not opaque (upper case, as the preview reports compare it).
    var hex: String {
        let rgb = UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue)
        return alpha == 255 ? String(format: "#%06X", rgb) : String(format: "#%08X", rgb << 8 | UInt32(alpha))
    }
}

/// A colour in a style: a theme token (Match my app) or an exact colour (Custom design).
enum MsgColorValue: Sendable {
    case token(String)
    case exact(MsgColor)
}

struct MsgGradient: Sendable {
    struct Stop: Sendable {
        var color: MsgColor
        var at: Double
    }
    /// Degrees, as CSS draws it: 0 upwards, 90 to the right.
    var angle: Double
    var stops: [Stop]
}

enum MsgFillValue: Sendable {
    case color(MsgColorValue)
    case gradient(MsgGradient)
    case image(assetId: String)
}

/// Top, right, bottom, left.
struct MsgEdges: Sendable {
    var top = 0.0, right = 0.0, bottom = 0.0, left = 0.0
    static let zero = MsgEdges()
    init(top: Double = 0, right: Double = 0, bottom: Double = 0, left: Double = 0) {
        self.top = top; self.right = right; self.bottom = bottom; self.left = left
    }
    init(all: Double) { self.init(top: all, right: all, bottom: all, left: all) }
}

/// A shadow as CSS `box-shadow` draws it: moved by `x` and `y`, its shape grown by `spread` on every side (shrunk
/// when negative, its corners with it) and then blurred.
struct MsgShadow: Sendable {
    var x = 0.0, y = 0.0, blur = 0.0, spread = 0.0
    var color: MsgColor?
}

struct MsgPosition: Sendable {
    var x = 0.0, y = 0.0
    var w: Double?
    var h: Double?
    var z = 0
}

/// A block's style exactly as the layout gives it. Resolving it into numbers and colours is the style resolver's
/// job (it depends on the design mode and the app's theme).
///
/// A reference type: the parser fills one in and nothing changes it afterwards. Blocks without a style share
/// ``none``.
@_spi(ClikgateBlocks) public final class MsgRawStyle: @unchecked Sendable {
    static let none = MsgRawStyle()

    var align: MsgAlign?
    var textAlign: MsgAlign?
    /// A row's children when nothing in it shares the space: 0 start, 1 center, 2 end, 3 between.
    var justify = 0
    var size: String?
    var emphasis: String?
    var corner: String?
    var color: MsgColorValue?
    var background: MsgFillValue?
    var fontSize: Double?
    var fontWeight: Int?
    var lineHeight: Double?
    var letterSpacing: Double?
    var padding: MsgEdges?
    var spacing: Double?
    var cornerRadius: Double?
    var borderWidth: Double?
    var borderColor: MsgColor?
    var shadow: MsgShadow?
    var position: MsgPosition?
    var opacity: Double?
    var width: Double?
    var height: Double?

    /// A style that says only `size` (0 small, 1 medium, 2 large): what an add-on's part takes its size from.
    @_spi(ClikgateBlocks) public static func sized(_ size: Int) -> MsgRawStyle {
        let style = MsgRawStyle()
        style.size = MsgWords.word(size, in: "small medium large")
        return style
    }

    /// What an add-on reads of a style by number, NaN where it isn't set: 0 font size, 1 weight, 2 line height, 3
    /// letter spacing, 4 spacing, 5 corner radius, 6 width, 7 height, 8 opacity, 9 align, 10 text align (by number),
    /// 11 size, 12 corner (by the place of the word), and 1 where 13 a colour, 14 a background, 15 a border and 16
    /// padding are set.
    @_spi(ClikgateBlocks) public func number(_ k: Int) -> Double {
        var value: Double?
        switch k {
        case 0: value = fontSize
        case 1: value = fontWeight.map(Double.init)
        case 2: value = lineHeight
        case 3: value = letterSpacing
        case 4: value = spacing
        case 5: value = cornerRadius
        case 6: value = width
        case 7: value = height
        case 8: value = opacity
        case 9: value = align.map { Double($0.rawValue) }
        case 10: value = textAlign.map { Double($0.rawValue) }
        case 11: value = size.flatMap { MsgWords.index(of: $0, in: "small medium large") }.map(Double.init)
        case 12: value = corner.flatMap { MsgWords.index(of: $0, in: "square rounded pill") }.map(Double.init)
        case 13: value = color == nil ? nil : 1
        case 14: value = background == nil ? nil : 1
        case 15: value = borderWidth == nil ? nil : 1
        default: value = padding == nil ? nil : 1
        }
        return value ?? .nan
    }
}

/// One building block. Fields a kind doesn't use stay at their defaults.
///
/// A reference type on purpose: a block is filled in once by the parser and never changed afterwards, and it is
/// passed around a lot (every box carries its block). Sharing one object keeps that cheap and small.
@_spi(ClikgateBlocks) public final class MsgBlock: @unchecked Sendable {
    let id: String
    let kind: MsgBlockKind
    @_spi(ClikgateBlocks) public internal(set) var style = MsgRawStyle.none
    // container
    var direction = MsgDirection.vertical
    var children = ContiguousArray<MsgBlock>()
    // heading, text, badge, button: the id of the words in the message's translations
    var textId: String?
    /// One of the app's own text keys to use instead, when the app has it.
    var translationKey: String?
    // image
    var assetId: String?
    var altId: String?
    var fit = MsgImageFit.cover
    var aspect: Double?
    // button
    var variant = "primary"
    var action: MsgActionSpec?
    // icon
    var iconName: String?
    // spacer
    var spacerSize = "medium"
    // countdown
    var countdownTo: Date?
    var hidesAtEnd = true
    // countdown, progress: the id of the caption's words
    var labelId: String?
    // progress
    var goalKeys: [String] = []
    /// What a tap on the block does (any block but a button, which has its `action`), with the id of the words a
    /// screen reader calls it by. Nil: the block takes no tap.
    var tap: MsgActionSpec?
    var tapLabelId: String?
    /// The block doesn't dim while it is pressed.
    var plainPress = false
    /// What the block is to the add-on that drew it (its block or one of the parts it is made of); nil for
    /// Engage's own blocks.
    @_spi(ClikgateBlocks) public internal(set) var extra: AnyObject?
    /// A part an add-on made: its style, already decided.
    var look: MsgStyle?

    init(id: String, kind: MsgBlockKind) {
        self.id = id
        self.kind = kind
    }

    /// A block an add-on makes: of the kind numbered `kind`, with its words (text, label, picture description,
    /// picture, icon, button variant), its parts inside it, and `row` 1 for a row (2 to 4: a row whose children are
    /// placed in the centre, at the end, spread).
    @_spi(ClikgateBlocks) public static func made(_ id: String, _ kind: Int, _ extra: AnyObject?, _ look: MsgStyle?, _ raw: MsgRawStyle?,
                                                 _ text: String?, _ label: String?, _ alt: String?, _ asset: String?, _ icon: String?,
                                                 _ variant: String?, _ parts: [MsgBlock], _ row: Int) -> MsgBlock {
        let block = MsgBlock(id: id, kind: MsgBlockKind(rawValue: kind) ?? .container)
        block.extra = extra
        block.look = look
        if let raw = raw { block.style = raw }
        block.textId = text
        block.labelId = label
        block.altId = alt
        block.assetId = asset
        block.iconName = icon
        block.variant = variant ?? "primary"
        for part in parts { block.children.append(part) }
        if row > 0 {
            block.direction = .horizontal
            if row > 1 {
                let style = MsgRawStyle()
                style.justify = row - 1
                block.style = style
            }
        }
        return block
    }

    /// Its id, then the words ``made(_:_:_:_:_:_:_:_:_:_:_:_:_:)`` takes, in that order.
    @_spi(ClikgateBlocks) public func word(_ index: Int) -> String? {
        switch index {
        case 0: return id
        case 1: return textId
        case 2: return labelId
        case 3: return altId
        case 4: return assetId
        case 5: return iconName
        default: return variant
        }
    }

    /// The kind's number.
    @_spi(ClikgateBlocks) public var number: Int { kind.rawValue }

    @_spi(ClikgateBlocks) public var parts: ContiguousArray<MsgBlock> { children }
}

struct MsgDismissRules: Sendable {
    var closeButton = true
    var tapOutside = true
    var swipe = false
}

struct MsgCarouselSettings: Sendable {
    enum SlideSize: Int, Sendable { case full, peek, centeredPeek }
    enum Movement: Int, Sendable { case auto, swipe }
    enum Indicator: Int, Sendable { case pill, dots, counter, none }
    enum Order: Int, Sendable { case fixed, priority }

    var slideSize = SlideSize.full
    var movement = Movement.auto
    var intervalSeconds = 5
    var loop = true
    var indicator = Indicator.pill
    var order = Order.fixed
    /// Carousel-wide, in device units: the space between two slides, how much of a neighbour shows, and the corner
    /// radius each slide is clipped to (drawing only).
    var slideGap = 8
    var sideInset = 32
    var slideCornerRadius = 0

    /// Where the slides sit on a place `width` device units wide when `slides` are shown.
    func track(width: Double, slides: Int) -> MsgCarouselTrack {
        func round4(_ value: Double) -> Double { (value * 10_000).rounded() / 10_000 }
        let most = MsgLimits.columnWidth
        var sides: Double = slideSize == .full ? 0 : slideSize == .peek ? 1 : 2
        // One slide: the place's width, at most the column's, in the middle of the place
        if slides < 2 {
            let slide = round4(min(width, most))
            return MsgCarouselTrack(slideWidth: slide, gap: 0, inset: 0, x: round4((width - slide) / 2), pitch: slide)
        }
        var wanted = width - sides * Double(sideInset + slideGap)
        if sides == 0 {
            guard width > most else { return MsgCarouselTrack(slideWidth: round4(width), gap: 0, inset: 0, x: 0, pitch: round4(width)) }
            // A full slide on a place wider than the column sits at the start, and the next one shows beside it
            sides = 1
            wanted = most
        }
        // Never narrower than half the place (the side space is capped, and the inset gives way before the gap),
        // and never wider than the column, which comes last
        let slide = round4(min(max(wanted, width / 2), most))
        let side = round4((width - slide) / sides)
        let gap = round4(min(Double(slideGap), side))
        return MsgCarouselTrack(slideWidth: slide, gap: gap, inset: round4(side - gap), x: sides == 2 ? round4((width - slide) / 2) : 0,
                                pitch: round4(slide + gap))
    }
}

/// A carousel's slides on their track: each slide's width, the gap and the inset, the current slide's left edge
/// (left to right; right to left mirrors it) and the step from one slide to the next. Device units.
struct MsgCarouselTrack: Sendable {
    var slideWidth: Double, gap: Double, inset: Double, x: Double, pitch: Double
}

/// One slide of a carousel. A reference type: the parser fills it in and nothing changes it afterwards.
final class MsgSlide: @unchecked Sendable {
    let id: String
    let mode: MsgDesignMode
    /// `banner` or `card`.
    var isCard = true
    let root: MsgBlock
    /// A separate dark design (Custom design with `dark.mode: custom`).
    var darkRoot: MsgBlock?
    var tapAction: MsgActionSpec?
    var startsAt: Date?
    var endsAt: Date?
    var hideWhenGoal: String?
    var background: MsgColor?
    /// What stands before this slide's text ids in the words it is drawn with, and before its block ids in what a
    /// tap reports. Empty, except for the slides of a rotating place: each of those is a whole message, with text
    /// and block ids of its own.
    var prefix = ""
    /// What fills the placeholders of this slide's buttons, when that isn't what fills its message's (a rotating
    /// place's slide keeps the values of its own message).
    var values: [String: String]?
    /// Whether its text shrinks to fit, when that isn't its message's rule (a rotating place's slide keeps its own).
    var shrinks: Bool?

    init(id: String, mode: MsgDesignMode = .matchApp, root: MsgBlock) {
        self.id = id
        self.mode = mode
        self.root = root
    }
}

/// A whole, checked layout description. A reference type: the parser fills it in and nothing changes it
/// afterwards (``keeping(_:assetIds:)`` makes a new one with fewer slides).
@_spi(ClikgateBlocks) public final class MsgLayout: @unchecked Sendable {
    let format: MsgFormat
    /// The layout version it was written in (2 brings block taps, stories and the app's own variables).
    var schemaVersion = 1
    var mode = MsgDesignMode.matchApp
    var root: MsgBlock?
    var darkRoot: MsgBlock?
    /// A tap on the whole message (inline banner and card).
    var tapAction: MsgActionSpec?
    /// What a screen reader calls a tap on the whole message.
    var tapLabelId: String?
    /// The colour around the frame, where the layout names one (a story part).
    var background: MsgColor?
    /// The actions of tappable blocks. One that fails its check leaves its block without a tap; the message shows.
    var taps = ContiguousArray<MsgActionSpec>()
    var dismiss = MsgDismissRules()
    /// Custom design: text that doesn't fit a fixed box shrinks (down to 85 %) instead of wrapping.
    var shrinksText = false
    var carousel: MsgCarouselSettings?
    var slides = ContiguousArray<MsgSlide>()

    // What the layout uses, gathered while parsing: each id once, in the order found
    var textIds: [String] = []
    var altTextIds: [String] = []
    var assetIds: [String] = []
    var goalKeys: [String] = []
    /// The goals its progress blocks count (what `{goal_progress}` is made from).
    var progressKeys: [String] = []
    /// A slide of this carousel is left out until its picture is on the phone (a phone preview says so).
    var imagesWaiting = false
    /// Every action in the layout (buttons, whole-message and slide taps), for the safety check.
    var actions = ContiguousArray<MsgActionSpec>()
    /// The layout this one keeps some slides of (its limits cover every slide, shown or not).
    private(set) var original: MsgLayout?

    init(format: MsgFormat) {
        self.format = format
    }

    /// A message with an add-on's block has taps of its own, and none on the whole message.
    @_spi(ClikgateBlocks) public func dropWholeTap() {
        tapAction = nil
        tapLabelId = nil
    }

    /// What an add-on reads of a layout: its schema version, its design mode's number and its roots (each slide's
    /// too).
    @_spi(ClikgateBlocks) public var version: Int { schemaVersion }
    @_spi(ClikgateBlocks) public var modeNumber: Int { mode.rawValue }
    @_spi(ClikgateBlocks) public var trees: [MsgBlock?] {
        var out = [root, darkRoot]
        for slide in slides {
            out.append(slide.root)
            out.append(slide.darkRoot)
        }
        return out
    }

    /// The same layout with only `slides`, and the images those slides show.
    func keeping(_ slides: ContiguousArray<MsgSlide>, assetIds: [String]) -> MsgLayout {
        let copy = MsgLayout(format: format)
        copy.schemaVersion = schemaVersion
        copy.mode = mode
        copy.root = root
        copy.darkRoot = darkRoot
        copy.tapAction = tapAction
        copy.tapLabelId = tapLabelId
        copy.background = background
        copy.taps = taps
        copy.dismiss = dismiss
        copy.shrinksText = shrinksText
        copy.carousel = carousel
        copy.slides = slides
        copy.textIds = textIds
        copy.altTextIds = altTextIds
        copy.assetIds = assetIds
        copy.goalKeys = goalKeys
        copy.progressKeys = progressKeys
        copy.actions = actions
        copy.original = original ?? self
        return copy
    }

    /// The fixed icon set every SDK draws with its own vector.
    static let iconWords = """
        arrow_right bell calendar check clock close gift heart info lock megaphone phone shield shopping_bag star tag \
        ticket trophy user users wallet warning
        """
    static var icons: [String] { iconWords.components(separatedBy: " ") }

    /// Match my app: the theme tokens a colour may name.
    static let colorTokenWords = "primary secondary surface text accent on_primary muted"
    static var colorTokens: [String] { colorTokenWords.components(separatedBy: " ") }
}
