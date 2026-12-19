import Foundation

/// The app's theme as the message module uses it: colours by token for light and dark, the corner radius, the
/// font family and the weights the app includes.
///
/// Colours start from a neutral palette (the same one the dashboard's previews use); every colour the app gives
/// replaces its token. A brand colour (primary, secondary, accent) given only once is used in dark mode too, and a
/// primary used that way takes the light on_primary along unless dark mode has its own primary or on_primary.
/// The text on a button or a badge in dark mode is decided by what it sits on (``text(on:isDark:)``).
struct MsgTheme: Sendable {
    enum Appearance: Int, Sendable {
        case light, dark, system
        static let names = "light dark system"
        var name: String { MsgWords.word(rawValue, in: Self.names) }
    }

    /// The neutral palette, in the order of ``MsgLayout/colorTokenWords`` (primary, secondary, surface, text,
    /// accent, on_primary, muted).
    static let lightDefaults = "#2563EB #0F766E #FFFFFF #111827 #F59E0B #FFFFFF #6B7280"
    static let darkDefaults = "#60A5FA #2DD4BF #1F2937 #F9FAFB #FBBF24 #0B1220 #9CA3AF"

    /// The colours by token, in the order of ``MsgLayout/colorTokenWords``.
    var light: [MsgColor]
    var dark: [MsgColor]
    var cornerRadius = 12.0
    /// Nil: the phone's system font.
    var fontFamily: String?
    /// The weights the app includes (100 to 900). Empty: every weight (the system font has them all).
    var weights: [Int] = []
    var appearance = Appearance.system
    /// True once the app passed its theme.
    var isSet = false
    /// What decides the text on the primary in dark mode (see ``set(_:light:dark:)``).
    private var lightPrimary = false
    private var darkPrimary = false
    private var darkOnPrimary: MsgColor?

    init() {
        light = Self.palette(Self.lightDefaults)
        dark = Self.palette(Self.darkDefaults)
    }

    private static func palette(_ hex: String) -> [MsgColor] {
        var out: [MsgColor] = []
        for value in hex.components(separatedBy: " ") { out.append(MsgColor(hex: value) ?? MsgDesignFrameStyles.ink) }
        return out
    }

    /// Sets a token's colour. `dark` nil: the same colour serves dark mode for brand colours, and the neutral
    /// default stays for the rest (surface and text must differ in dark mode). `light` nil: a colour for dark
    /// mode only, which leaves the light one as it is.
    mutating func set(_ token: String, light value: MsgColor?, dark darkValue: MsgColor?) {
        guard let index = MsgWords.index(of: token, in: MsgLayout.colorTokenWords), index < light.count else { return }
        if let value = value { light[index] = value }
        if let darkValue = darkValue {
            dark[index] = darkValue
        } else if let value = value, index <= 1 || index == 4 {
            // A brand colour (primary, secondary, accent) given once serves dark mode too
            dark[index] = value
        }
        if index == 0 {
            if value != nil { lightPrimary = true }
            if darkValue != nil { darkPrimary = true }
        }
        if index == 5, let darkValue = darkValue { darkOnPrimary = darkValue }
        // A primary that serves dark mode takes the text on it along: the dark default on_primary is made for the
        // dark default primary, and on a brand colour it can be unreadable (3.6:1 on a brand green)
        if index == 0 || index == 5 {
            dark[5] = darkOnPrimary ?? (lightPrimary && !darkPrimary ? light[5] : Self.palette(Self.darkDefaults)[5])
        }
    }

    func color(_ token: String, isDark: Bool) -> MsgColor {
        let palette = isDark ? dark : light
        let index = MsgWords.index(of: token, in: MsgLayout.colorTokenWords) ?? 3
        return index < palette.count ? palette[index] : MsgDesignFrameStyles.ink
    }

    /// The text on a button or a badge filled with `fill`: the on_primary. In dark mode, unless the app gave one
    /// for dark, it is decided by what it sits on (a badge is on the accent, not the primary; a primary may have
    /// a dark version of its own): of the app's on_primary and the dark default, the one that reads better there.
    func text(on fill: MsgColor, isDark: Bool) -> MsgColor {
        let own = light[5], other = MsgColor(red: 0x0B, green: 0x12, blue: 0x20)
        guard isDark, darkOnPrimary == nil else { return isDark ? dark[5] : own }
        // (By the contrast ratio of two opaque colours, as WCAG 2 has it: with `a` for the app's colour, 0.0561
        // for the dark default and `on` for what they sit on, the lighter of the two reads at least as well as the
        // darker exactly when on * on <= a * 0.0561)
        let on = Self.glow(fill), a = Self.glow(own)
        return (on * on <= a * 0.0561) == (a >= 0.0561) ? own : other
    }

    /// A colour's relative luminance, and the 0.05 a contrast ratio adds to it.
    @inline(never)
    private static func glow(_ c: MsgColor) -> Double {
        0.2126 * part(c.red) + 0.7152 * part(c.green) + 0.0722 * part(c.blue) + 0.05
    }

    @inline(never)
    private static func part(_ value: UInt8) -> Double {
        let x = Double(value) / 255
        return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
    }

    /// The weight drawn for `wanted`: the exact weight when the app has it; above 500 the next heavier, then the
    /// next lighter; below 400 the next lighter, then the next heavier; otherwise the closest. The same rule the
    /// dashboard's previews follow, so the phone never substitutes a weight the preview didn't show.
    static func resolveWeight(_ wanted: Int, available: [Int]) -> Int {
        MsgFontBook.nearestWeight(wanted, in: available.filter { (100...900).contains($0) }) ?? wanted
    }
}

/// "Match my app": every size and colour comes from the app's theme. Custom designs and Image banners keep the
/// published design-frame values (``MsgDesignFrameStyles``). In every mode a weight the app doesn't include is
/// resolved to one it has.
struct MsgThemeStyles: MsgStyleResolving {
    /// By size (small, medium, large): headings, text and buttons, badges, spacing, padding, button heights.
    static let headingSizes = [17.0, 20, 24]
    static let textSizes = [13.0, 15, 17]
    static let badgeSizes = [11.0, 12, 13]
    static let spacing = [6.0, 8, 12]
    static let padding = [12.0, 16, 20]
    static let buttonHeights = [36.0, 44, 52]

    let theme: MsgTheme
    private let design = MsgDesignFrameStyles()

    init(theme: MsgTheme) { self.theme = theme }

    func style(for block: MsgBlock, mode: MsgDesignMode, isRoot: Bool, isDark: Bool) throws -> MsgStyle {
        let style = mode == .matchApp ? match(block, isRoot: isRoot, isDark: isDark)
            : try design.style(for: block, mode: mode, isRoot: isRoot, isDark: isDark)
        if theme.fontFamily != nil { style.fontWeight = MsgTheme.resolveWeight(style.fontWeight, available: theme.weights) }
        return style
    }

    private func match(_ block: MsgBlock, isRoot: Bool, isDark: Bool) -> MsgStyle {
        let raw = block.style, kind = block.kind
        let size = raw.size ?? "medium", emphasis = raw.emphasis ?? "normal"
        let step = MsgWords.index(of: size, in: "small medium large") ?? 1
        func color(_ token: String) -> MsgColor { theme.color(token, isDark: isDark) }
        var token: String?
        if case .token(let name)? = raw.color { token = name }
        var fill: String?
        if case .color(.token(let name))? = raw.background { fill = name }
        let style = MsgStyle()
        let corner = raw.corner ?? (isRoot || kind == .button ? "rounded" : "square")
        style.cornerRadius = corner == "rounded" ? theme.cornerRadius : 0
        style.isPill = corner == "pill"
        style.align = raw.align
        switch kind {
        case .container:
            style.spacing = Self.spacing[step]
            if isRoot { style.padding = MsgEdges(all: Self.padding[step]) }
            if let name = fill ?? (isRoot ? "surface" : nil) { style.background = .color(color(name)) }
        case .heading, .text:
            style.fontSize = (kind == .heading ? Self.headingSizes : Self.textSizes)[step]
            style.fontWeight = (emphasis == "high" ? 700 : (kind == .heading ? 600 : 400)) - (emphasis == "low" ? 100 : 0)
            style.lineHeight = kind == .heading ? 1.25 : 1.4
            style.color = color(token ?? (emphasis == "low" ? "muted" : "text"))
        case .badge:
            style.fontSize = Self.badgeSizes[step]
            style.fontWeight = 600
            style.lineHeight = 1.25
            style.padding = MsgEdges(top: 4, right: 8, bottom: 4, left: 8)
            style.isPill = true
            let back = color(fill ?? "accent")
            style.background = .color(back)
            style.color = token.map(color) ?? theme.text(on: back, isDark: isDark)
        case .button:
            style.fontSize = Self.textSizes[step]
            style.fontWeight = 600
            style.lineHeight = 1.25
            style.minHeight = Self.buttonHeights[step]
            style.padding = block.variant == "text" ? MsgEdges(all: 8) : MsgEdges(top: 8, right: 20, bottom: 8, left: 20)
            switch block.variant {
            case "secondary":
                style.borderWidth = 1
                style.borderColor = color("primary")
                style.color = color(token ?? "primary")
            case "text":
                style.color = color(token ?? "primary")
            default:
                let back = color(fill ?? "primary")
                style.background = .color(back)
                style.color = token.map(color) ?? theme.text(on: back, isDark: isDark)
            }
        case .icon:
            style.iconSize = MsgDesignFrameStyles.iconSizes[size] ?? 24
            style.color = color(token ?? "accent")
        case .divider:
            style.background = .color(color("muted"))
        case .countdown:
            style.fontSize = 28
            style.fontWeight = 700
            style.lineHeight = 1.2
            style.color = color(token ?? "text")
        case .progress:
            style.color = color(token ?? "primary")
            style.track = color("muted")
        case .image, .spacer:
            break
        }
        return style
    }
}
