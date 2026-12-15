import Foundation

/// How a box is filled.
enum MsgFill: Sendable {
    case color(MsgColor)
    case gradient(MsgGradient)
    case image(assetId: String)
}

/// A block's style in numbers and colours, ready for the layout engine and for drawing. Lengths are in layout
/// units: design units on the 360-unit frame, points for Match my app.
///
/// A reference type: a resolver makes a new one for each block and nothing changes it afterwards.
@_spi(ClikgateBlocks) public final class MsgStyle: @unchecked Sendable {
    var padding = MsgEdges.zero
    var spacing = 0.0
    var background: MsgFill?
    var cornerRadius = 0.0
    /// Fully rounded ends: the radius is half the height, whatever `cornerRadius` says.
    var isPill = false
    var borderWidth = 0.0
    var borderColor: MsgColor?
    var shadow: MsgShadow?
    var opacity = 1.0
    var width: Double?
    var height: Double?
    var align: MsgAlign?
    var textAlign: MsgAlign?
    /// Text, icon, countdown digits and the filled part of a progress bar.
    var color: MsgColor?
    var fontSize = 15.0
    var fontWeight = 400
    /// Line height as a multiple of the font size.
    var lineHeight = 1.4
    var letterSpacing = 0.0
    var position: MsgPosition?
    var minHeight = 0.0
    var iconSize = 24.0
    /// The unfilled part of a progress bar.
    var track: MsgColor?

    @_spi(ClikgateBlocks) public init() {}

    /// What an add-on reads and sets of a style, by number: padding (0 top, 1 right, 2 bottom, 3 left), 4 spacing,
    /// 5 corner radius, 6 border width, 7 opacity, 8 width and 9 height (NaN: not set), 10 font size, 11 weight, 12
    /// line height, 13 letter spacing, 14 least height, 15 icon size, 16 align and 17 text align (by number; NaN: not
    /// set), and 18, 1 for a pill.
    @_spi(ClikgateBlocks) public subscript(_ k: Int) -> Double {
        get {
            switch k {
            case 0: return padding.top
            case 1: return padding.right
            case 2: return padding.bottom
            case 3: return padding.left
            case 4: return spacing
            case 5: return cornerRadius
            case 6: return borderWidth
            case 7: return opacity
            case 8: return width ?? .nan
            case 9: return height ?? .nan
            case 10: return fontSize
            case 11: return Double(fontWeight)
            case 12: return lineHeight
            case 13: return letterSpacing
            case 14: return minHeight
            case 15: return iconSize
            case 16: return align.map { Double($0.rawValue) } ?? .nan
            case 17: return textAlign.map { Double($0.rawValue) } ?? .nan
            default: return isPill ? 1 : 0
            }
        }
        set {
            let whole = newValue.isNaN ? nil : Int(newValue)
            switch k {
            case 0: padding.top = newValue
            case 1: padding.right = newValue
            case 2: padding.bottom = newValue
            case 3: padding.left = newValue
            case 4: spacing = newValue
            case 5: cornerRadius = newValue
            case 6: borderWidth = newValue
            case 7: opacity = newValue
            case 8: width = newValue.isNaN ? nil : newValue
            case 9: height = newValue.isNaN ? nil : newValue
            case 10: fontSize = newValue
            case 11: fontWeight = whole ?? 400
            case 12: lineHeight = newValue
            case 13: letterSpacing = newValue
            case 14: minHeight = newValue
            case 15: iconSize = newValue
            case 16: align = whole.flatMap(MsgAlign.init)
            case 17: textAlign = whole.flatMap(MsgAlign.init)
            default: isPill = newValue == 1
            }
        }
    }

    /// A colour by number (0 colour, 1 border, 2 track, 3 background) as `0xRRGGBBAA`: -1 for none, and a background
    /// that isn't one colour reads -2.
    @_spi(ClikgateBlocks) public func color(_ k: Int) -> Int {
        var color: MsgColor?
        switch k {
        case 0: color = self.color
        case 1: color = borderColor
        case 2: color = track
        default:
            guard let background = background else { return -1 }
            guard case .color(let fill) = background else { return -2 }
            color = fill
        }
        guard let c = color else { return -1 }
        return Int(c.red) << 24 | Int(c.green) << 16 | Int(c.blue) << 8 | Int(c.alpha)
    }

    /// Sets colour `k` (as ``color(_:)`` numbers them; -1: none; -2 leaves a background as it is).
    @_spi(ClikgateBlocks) public func setColor(_ k: Int, _ value: Int) {
        let made = value < 0 ? nil : MsgColor(red: UInt8(value >> 24 & 255), green: UInt8(value >> 16 & 255), blue: UInt8(value >> 8 & 255),
                                              alpha: UInt8(value & 255))
        switch k {
        case 0: color = made
        case 1: borderColor = made
        case 2: track = made
        default: if value != -2 { background = made.map(MsgFill.color) }
        }
    }

    /// Takes the background of `other`, whatever it is.
    @_spi(ClikgateBlocks) public func fill(from other: MsgStyle) {
        background = other.background
    }
}

/// Turns a block's raw style into numbers and colours.
///
/// The design-frame rules (Custom design, Image banner) are the same on every platform and are implemented by
/// ``MsgDesignFrameStyles``. Match my app takes its sizes and colours from the app's theme: the theme code
/// provides that resolver. `isRoot` is true for a surface's outermost container.
protocol MsgStyleResolving: Sendable {
    func style(for block: MsgBlock, mode: MsgDesignMode, isRoot: Bool, isDark: Bool) throws -> MsgStyle
}

/// The published design-frame defaults: a style key that isn't set takes these, on every platform.
struct MsgDesignFrameStyles: MsgStyleResolving {
    static let ink = MsgColor(red: 0x1A, green: 0x1A, blue: 0x1A)
    static let faint = MsgColor(red: 0xE0, green: 0xE0, blue: 0xE0)
    static let white = MsgColor(red: 0xFF, green: 0xFF, blue: 0xFF)
    static let badgeFill = MsgColor(red: 0xF0, green: 0xF0, blue: 0xF0)
    static let minTouch = 44.0
    static let iconSizes = ["small": 16.0, "medium": 24.0, "large": 32.0]
    static let spacerSizes = ["small": 8.0, "medium": 16.0, "large": 24.0]
    static let roundedCorner = 12.0
    static let captionSize = 13.0
    static let captionLineHeight = 1.4
    static let countdownGap = 4.0
    static let progressGap = 6.0
    static let progressBar = 8.0

    init() {}

    func style(for block: MsgBlock, mode: MsgDesignMode, isRoot: Bool, isDark: Bool) throws -> MsgStyle {
        let style = Self.defaults(block)
        Self.apply(block.style, to: style) { value in
            // The design frame only knows exact colours; a theme token has no meaning here
            if case .exact(let color) = value { return color }
            return nil
        }
        return style
    }

    /// The defaults of a block kind on the design frame.
    static func defaults(_ block: MsgBlock) -> MsgStyle {
        let style = MsgStyle()
        switch block.kind {
        case .heading:
            style.fontSize = 22; style.fontWeight = 700; style.lineHeight = 1.25; style.color = ink
        case .text:
            style.fontSize = 15; style.fontWeight = 400; style.lineHeight = 1.4; style.color = ink
        case .badge:
            style.fontSize = 12; style.fontWeight = 600; style.lineHeight = 1.25; style.color = ink
            style.background = .color(badgeFill)
            style.padding = MsgEdges(top: 4, right: 8, bottom: 4, left: 8)
            style.isPill = true
        case .button:
            style.fontSize = 15; style.fontWeight = 600; style.lineHeight = 1.25
            style.padding = MsgEdges(top: 12, right: 20, bottom: 12, left: 20)
            style.minHeight = minTouch
            style.cornerRadius = roundedCorner
            switch block.variant {
            case "secondary":
                style.borderWidth = 1; style.borderColor = ink; style.color = ink
            case "text":
                style.color = ink
                style.padding = MsgEdges(top: 12, right: 8, bottom: 12, left: 8)
            default:
                style.background = .color(ink); style.color = white
            }
        case .icon:
            style.color = ink; style.iconSize = 24
        case .divider:
            style.background = .color(faint)
        case .countdown:
            style.fontSize = 28; style.fontWeight = 700; style.lineHeight = 1.2; style.color = ink
        case .progress:
            style.color = ink; style.track = faint
        case .container, .image, .spacer:
            break
        }
        return style
    }

    /// Lays the raw style's values over `style`. `color` turns a colour value into an exact colour (theme tokens
    /// are the theme resolver's to answer).
    static func apply(_ raw: MsgRawStyle, to style: MsgStyle, color: (MsgColorValue) -> MsgColor?) {
        if let size = raw.size, let icon = iconSizes[size] { style.iconSize = icon }
        switch raw.corner {
        case "pill": style.isPill = true
        case "rounded": style.cornerRadius = roundedCorner; style.isPill = false
        case "square": style.cornerRadius = 0; style.isPill = false
        default: break
        }
        if let value = raw.color, let resolved = color(value) { style.color = resolved }
        switch raw.background {
        case .color(let value): style.background = color(value).map(MsgFill.color)
        case .gradient(let gradient): style.background = .gradient(gradient)
        case .image(let assetId): style.background = .image(assetId: assetId)
        case nil: break
        }
        if let value = raw.fontSize { style.fontSize = value }
        if let value = raw.fontWeight { style.fontWeight = value }
        if let value = raw.lineHeight { style.lineHeight = value }
        if let value = raw.letterSpacing { style.letterSpacing = value }
        if let value = raw.spacing { style.spacing = value }
        if let value = raw.opacity { style.opacity = value }
        if let value = raw.cornerRadius { style.cornerRadius = value; style.isPill = false }
        if let value = raw.width { style.width = value }
        if let value = raw.height { style.height = value }
        if let value = raw.padding { style.padding = value }
        if let width = raw.borderWidth {
            style.borderWidth = width
            style.borderColor = raw.borderColor
        }
        if var shadow = raw.shadow {
            if shadow.color == nil { shadow.color = MsgColor(red: 0, green: 0, blue: 0, alpha: 0x40) }
            style.shadow = shadow
        }
        if let value = raw.align { style.align = value }
        if let value = raw.textAlign { style.textAlign = value }
        if let value = raw.position { style.position = value }
    }
}
