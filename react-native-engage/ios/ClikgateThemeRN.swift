#if !CLIKGATE_BUNDLED_SDK // CocoaPods: the add-on is compiled into this module (BundledSDK)
import ClikgateMessages
#endif
import Foundation
import UIKit

/// The app's theme from JavaScript, handed to the Clikgate Engage add-on as its `ClikgateMessageTheme`.
///
/// JavaScript sends a plain map: `colors` and `darkColors` (token to `#RRGGBB` or `#RRGGBBAA`),
/// `cornerRadius` (0 to 64), `appearance` (`light`, `dark` or `system`), `fontFamily` and
/// `fontWeights` (100 to 900, in hundreds). Every key may be missing; a value of the wrong type or
/// form is left out, and nothing here throws.
///
/// The colours go to the add-on by token, those for light and those for dark as the app gave
/// them, through the add-on's call for wrappers: a colour given for dark only is used in dark
/// only, and a brand colour (primary, secondary, accent) given for light only serves dark too.
@MainActor
enum ClikgateThemeRN {
    /// The tokens as JavaScript names them, each with the add-on's name for it.
    private static let tokens: [(String, String)] = [
        ("primary", "primary"),
        ("secondary", "secondary"),
        ("surface", "surface"),
        ("text", "text"),
        ("accent", "accent"),
        ("onPrimary", "on_primary"),
        ("muted", "muted"),
    ]

    static func apply(_ args: [String: Any]) {
        EngageHooks.theme(theme(args), light: colors(args["colors"]), dark: colors(args["darkColors"]))
    }

    /// Everything of the theme but its colours.
    static func theme(_ args: [String: Any]) -> ClikgateMessageTheme {
        let family = (args["fontFamily"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let appearance = (args["appearance"] as? String).flatMap { ClikgateMessageTheme.Appearance(rawValue: $0) }
        return ClikgateMessageTheme(
            fontFamily: family,
            fontWeights: weights(args["fontWeights"]),
            cornerRadius: radius(args["cornerRadius"]),
            appearance: appearance ?? .system
        )
    }

    /// The colours of one appearance, by the add-on's token. A token that isn't given, or whose
    /// text isn't a colour, is left out.
    private static func colors(_ value: Any?) -> [String: UIColor] {
        guard let given = value as? [String: Any] else { return [:] }
        var out: [String: UIColor] = [:]
        for (name, token) in tokens {
            if let color = rgba(given[name]) { out[token] = color }
        }
        return out
    }

    /// A number JavaScript sent (never a boolean, which also arrives as an `NSNumber`), when finite.
    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    /// 0 to 64; 12 (the add-on's own default) when none was given.
    private static func radius(_ value: Any?) -> CGFloat {
        guard let radius = number(value) else { return 12 }
        return CGFloat(min(64, max(0, radius)))
    }

    /// The weights given, each once and in order; nil (the add-on then finds the family's weights itself) when
    /// none is valid.
    private static func weights(_ value: Any?) -> [Int]? {
        guard let list = value as? [Any] else { return nil }
        var out = Set<Int>()
        for item in list {
            guard let weight = number(item), weight >= 100, weight <= 900, weight.rounded() == weight else { continue }
            let whole = Int(weight)
            if whole % 100 == 0 { out.insert(whole) }
        }
        return out.isEmpty ? nil : out.sorted()
    }

    /// `#RRGGBB` or `#RRGGBBAA` (alpha last; opaque when absent); nil for anything else.
    private nonisolated static func rgba(_ value: Any?) -> UIColor? {
        guard let text = value as? String else { return nil }
        let bytes = Array(text.utf8)
        guard bytes.count == 7 || bytes.count == 9, bytes[0] == UInt8(ascii: "#") else { return nil }
        var packed: UInt32 = 0
        for byte in bytes.dropFirst() {
            let digit: UInt8
            switch byte {
            case UInt8(ascii: "0")...UInt8(ascii: "9"): digit = byte - UInt8(ascii: "0")
            case UInt8(ascii: "A")...UInt8(ascii: "F"): digit = byte - UInt8(ascii: "A") + 10
            case UInt8(ascii: "a")...UInt8(ascii: "f"): digit = byte - UInt8(ascii: "a") + 10
            default: return nil
            }
            packed = packed << 4 | UInt32(digit)
        }
        if bytes.count == 7 { packed = packed << 8 | 0xFF }
        func part(_ shift: UInt32) -> CGFloat { CGFloat((packed >> shift) & 0xFF) / 255 }
        return UIColor(red: part(24), green: part(16), blue: part(8), alpha: part(0))
    }
}
