import Foundation

/// The app's theme as the message module uses it: colours by token for light and dark, the corner radius, the
/// font family and the weights the app includes.
///
/// Colours start from a neutral palette (the same one the dashboard's previews use); every colour the app gives
/// replaces its token. A brand colour (primary, secondary, accent) given only once is used in dark mode too.
struct MsgTheme: Sendable {
    enum Appearance: String, Sendable { case light, dark, system }

    static let lightDefaults: [String: String] = [
        "primary": "#2563EB", "secondary": "#0F766E", "surface": "#FFFFFF", "text": "#111827", "accent": "#F59E0B",
        "on_primary": "#FFFFFF", "muted": "#6B7280",
    ]
    static let darkDefaults: [String: String] = [
        "primary": "#60A5FA", "secondary": "#2DD4BF", "surface": "#1F2937", "text": "#F9FAFB", "accent": "#FBBF24",
        "on_primary": "#0B1220", "muted": "#9CA3AF",
    ]

    var light: [String: MsgColor]
    var dark: [String: MsgColor]
    var cornerRadius = 12.0
    /// Nil: the phone's system font.
    var fontFamily: String?
    /// The weights the app includes (100 to 900). Empty: every weight (the system font has them all).
    var weights: [Int] = []
    var appearance = Appearance.system
    /// True once the app passed its theme.
    var isSet = false

    init() {
        light = Self.palette(Self.lightDefaults)
        dark = Self.palette(Self.darkDefaults)
    }

    private static func palette(_ hex: [String: String]) -> [String: MsgColor] {
        var out: [String: MsgColor] = [:]
        for (token, value) in hex { out[token] = MsgColor(hex: value) }
        return out
    }

    /// Sets a token's colour. `dark` nil: the same colour serves dark mode for brand colours, and the neutral
    /// default stays for the rest (surface and text must differ in dark mode).
    mutating func set(_ token: String, light value: MsgColor, dark darkValue: MsgColor?) {
        guard MsgLayout.colorTokens.contains(token) else { return }
        light[token] = value
        if let darkValue = darkValue {
            dark[token] = darkValue
        } else if ["primary", "secondary", "accent"].contains(token) {
            dark[token] = value
        }
    }

    func color(_ token: String, isDark: Bool) -> MsgColor {
        let palette = isDark ? dark : light
        return palette[token] ?? palette["text"] ?? MsgDesignFrameStyles.ink
    }

    /// The weight drawn for `wanted`: the exact weight when the app has it; above 500 the next heavier, then the
    /// next lighter; below 400 the next lighter, then the next heavier; otherwise the closest. The same rule the
    /// dashboard's previews follow, so the phone never substitutes a weight the preview didn't show.
    static func resolveWeight(_ wanted: Int, available: [Int]) -> Int {
        let have = available.filter { (100...900).contains($0) }
        guard !have.isEmpty, !have.contains(wanted) else { return wanted }
        let heavier = have.filter { $0 > wanted }.min()
        let lighter = have.filter { $0 < wanted }.max()
        if wanted > 500 { return heavier ?? lighter ?? wanted }
        if wanted < 400 { return lighter ?? heavier ?? wanted }
        return have.min { abs($0 - wanted) == abs($1 - wanted) ? $0 < $1 : abs($0 - wanted) < abs($1 - wanted) } ?? wanted
    }
}

/// "Match my app": every size and colour comes from the app's theme. Custom designs and Image banners keep the
/// published design-frame values (``MsgDesignFrameStyles``). In every mode a weight the app doesn't include is
/// resolved to one it has.
struct MsgThemeStyles: MsgStyleResolving {
    static let textSizes: [MsgBlockKind: [String: Double]] = [
        .heading: ["small": 17, "medium": 20, "large": 24], .text: ["small": 13, "medium": 15, "large": 17],
        .button: ["small": 13, "medium": 15, "large": 17], .badge: ["small": 11, "medium": 12, "large": 13],
    ]
    static let spacing = ["small": 6.0, "medium": 8, "large": 12]
    static let padding = ["small": 12.0, "medium": 16, "large": 20]
    static let buttonHeights = ["small": 36.0, "medium": 44, "large": 52]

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
            style.spacing = Self.spacing[size] ?? 8
            if isRoot { style.padding = MsgEdges(all: Self.padding[size] ?? 16) }
            if let name = fill ?? (isRoot ? "surface" : nil) { style.background = .color(color(name)) }
        case .heading, .text:
            style.fontSize = Self.textSizes[kind]?[size] ?? 15
            style.fontWeight = (emphasis == "high" ? 700 : (kind == .heading ? 600 : 400)) - (emphasis == "low" ? 100 : 0)
            style.lineHeight = kind == .heading ? 1.25 : 1.4
            style.color = color(token ?? (emphasis == "low" ? "muted" : "text"))
        case .badge:
            style.fontSize = Self.textSizes[.badge]?[size] ?? 12
            style.fontWeight = 600
            style.lineHeight = 1.25
            style.padding = MsgEdges(top: 4, right: 8, bottom: 4, left: 8)
            style.isPill = true
            style.background = .color(color(fill ?? "accent"))
            style.color = color(token ?? "on_primary")
        case .button:
            style.fontSize = Self.textSizes[.button]?[size] ?? 15
            style.fontWeight = 600
            style.lineHeight = 1.25
            style.minHeight = Self.buttonHeights[size] ?? 44
            style.padding = block.variant == "text" ? MsgEdges(all: 8) : MsgEdges(top: 8, right: 20, bottom: 8, left: 20)
            switch block.variant {
            case "secondary":
                style.borderWidth = 1
                style.borderColor = color("primary")
                style.color = color(token ?? "primary")
            case "text":
                style.color = color(token ?? "primary")
            default:
                style.background = .color(color(fill ?? "primary"))
                style.color = color(token ?? "on_primary")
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
