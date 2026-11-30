import Foundation

// The layout description (schema version 1) as checked, typed values. Nothing here can be half-valid: the parser
// either produces a whole `MsgLayout` or throws the reason the message is skipped.

enum MsgFormat: String, Sendable, CaseIterable {
    case inlineBanner = "inline_banner"
    case inlineCard = "inline_card"
    case inlineCarousel = "inline_carousel"
    case bottomSheet = "bottom_sheet"
    case dialog
    case fullScreen = "full_screen"

    /// Shown in a named place inside a screen (the others are shown over the screen).
    var isInline: Bool { self == .inlineBanner || self == .inlineCard || self == .inlineCarousel }
}

enum MsgDesignMode: String, Sendable {
    case matchApp = "match_app"
    case custom
    case imageBanner = "image_banner"

    /// Custom designs and image banners are laid out on the 360-unit design frame and scaled evenly.
    var usesDesignFrame: Bool { self != .matchApp }
}

enum MsgBlockKind: String, Sendable, CaseIterable {
    case container, heading, text, image, button, badge, icon, divider, spacer, countdown, progress

    var isText: Bool { self == .heading || self == .text }
    var isLabel: Bool { self == .badge || self == .button }
}

enum MsgDirection: String, Sendable { case vertical, horizontal, layered }
enum MsgAlign: String, Sendable { case start, center, end }
enum MsgImageFit: String, Sendable { case cover, contain }

/// A colour as four bytes.
struct MsgColor: Equatable, Sendable {
    var red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8

    init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
        self.red = red; self.green = green; self.blue = blue; self.alpha = alpha
    }

    /// `#RRGGBB` or `#RRGGBBAA`.
    init?(hex: String) {
        let bytes = Array(hex.utf8)
        guard bytes.first == UInt8(ascii: "#"), bytes.count == 7 || bytes.count == 9 else { return nil }
        var parts = [UInt8]()
        var index = 1
        while index + 1 < bytes.count {
            guard let high = Self.nibble(bytes[index]), let low = Self.nibble(bytes[index + 1]) else { return nil }
            parts.append(high << 4 | low)
            index += 2
        }
        self.init(red: parts[0], green: parts[1], blue: parts[2], alpha: parts.count == 4 ? parts[3] : 255)
    }

    private static func nibble(_ c: UInt8) -> UInt8? {
        switch c {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return c - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): return c - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): return c - UInt8(ascii: "A") + 10
        default: return nil
        }
    }

    /// `#RRGGBB`, or `#RRGGBBAA` when not opaque (upper case, as the preview reports compare it).
    var hex: String {
        let digits = Array("0123456789ABCDEF".utf8)
        var out: [UInt8] = [UInt8(ascii: "#")]
        for part in alpha == 255 ? [red, green, blue] : [red, green, blue, alpha] {
            out.append(digits[Int(part >> 4)])
            out.append(digits[Int(part & 15)])
        }
        return String(decoding: out, as: UTF8.self)
    }
}

/// A colour in a style: a theme token (Match my app) or an exact colour (Custom design).
enum MsgColorValue: Equatable, Sendable {
    case token(String)
    case exact(MsgColor)
}

struct MsgGradient: Equatable, Sendable {
    struct Stop: Equatable, Sendable {
        var color: MsgColor
        var at: Double
    }
    /// Degrees, as CSS draws it: 0 upwards, 90 to the right.
    var angle: Double
    var stops: [Stop]
}

enum MsgFillValue: Equatable, Sendable {
    case color(MsgColorValue)
    case gradient(MsgGradient)
    case image(assetId: String)
}

/// Top, right, bottom, left.
struct MsgEdges: Equatable, Sendable {
    var top = 0.0, right = 0.0, bottom = 0.0, left = 0.0
    static let zero = MsgEdges()
    init(top: Double = 0, right: Double = 0, bottom: Double = 0, left: Double = 0) {
        self.top = top; self.right = right; self.bottom = bottom; self.left = left
    }
    init(all: Double) { self.init(top: all, right: all, bottom: all, left: all) }
}

struct MsgShadow: Sendable {
    var x = 0.0, y = 0.0, blur = 0.0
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
struct MsgRawStyle: Sendable {
    var align: MsgAlign?
    var textAlign: MsgAlign?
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
}

/// One building block. Fields a kind doesn't use stay at their defaults.
///
/// A reference type on purpose: a block is filled in once by the parser and never changed afterwards, and it is
/// passed around a lot (every box carries its block). Sharing one object keeps that cheap and small.
final class MsgBlock: @unchecked Sendable {
    let id: String
    let kind: MsgBlockKind
    var style = MsgRawStyle()
    // container
    var direction = MsgDirection.vertical
    var children: [MsgBlock] = []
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

    init(id: String, kind: MsgBlockKind) {
        self.id = id
        self.kind = kind
    }
}

struct MsgDismissRules: Sendable, Equatable {
    var closeButton = true
    var tapOutside = true
    var swipe = false
}

struct MsgCarouselSettings: Sendable, Equatable {
    enum SlideSize: String, Sendable { case full, peek }
    enum Movement: String, Sendable { case auto, swipe }
    enum Indicator: String, Sendable { case pill, dots, counter, none }
    enum Order: String, Sendable { case fixed, priority }

    var slideSize = SlideSize.full
    var movement = Movement.auto
    var intervalSeconds = 5
    var loop = true
    var indicator = Indicator.pill
    var order = Order.fixed
}

struct MsgSlide: Sendable {
    var id: String
    var mode = MsgDesignMode.matchApp
    /// `banner` or `card`.
    var isCard = true
    var root: MsgBlock
    /// A separate dark design (Custom design with `dark.mode: custom`).
    var darkRoot: MsgBlock?
    var tapAction: MsgActionSpec?
    var startsAt: Date?
    var endsAt: Date?
    var hideWhenGoal: String?
    var background: MsgColor?
}

/// A whole, checked layout description.
struct MsgLayout: Sendable {
    var format: MsgFormat
    var mode = MsgDesignMode.matchApp
    var root: MsgBlock?
    var darkRoot: MsgBlock?
    /// A tap on the whole message (inline banner and card).
    var tapAction: MsgActionSpec?
    var dismiss = MsgDismissRules()
    /// Custom design: text that doesn't fit a fixed box shrinks (down to 85 %) instead of wrapping.
    var shrinksText = false
    var carousel: MsgCarouselSettings?
    var slides: [MsgSlide] = []

    // What the layout uses, gathered while parsing
    var textIds = Set<String>()
    var altTextIds = Set<String>()
    var assetIds = Set<String>()
    var goalKeys = Set<String>()
    /// Every action in the layout (buttons, whole-message and slide taps), for the safety check.
    var actions: [MsgActionSpec] = []

    /// The fixed icon set every SDK draws with its own vector.
    static let icons: Set<String> = [
        "arrow_right", "bell", "calendar", "check", "clock", "close", "gift", "heart", "info", "lock", "megaphone",
        "phone", "shield", "shopping_bag", "star", "tag", "ticket", "trophy", "user", "users", "wallet", "warning",
    ]
    /// Match my app: the theme tokens a colour may name.
    static let colorTokens: Set<String> = ["primary", "secondary", "surface", "text", "accent", "on_primary", "muted"]
}
