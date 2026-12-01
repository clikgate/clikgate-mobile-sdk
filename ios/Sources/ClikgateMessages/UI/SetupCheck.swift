import CoreText
import UIKit

/// The app's font as Clikgate is told about it: the family and the weights the app really includes (from the
/// fonts registered in the app), or "the phone's system font". The developer can confirm or correct the weights
/// in the theme.
enum MsgFontReport {
    /// The weights (100 to 900) of the faces of `family` the app has, lightest first; empty when it has none.
    static func weights(of family: String) -> [Int] {
        MsgFontBook().weights(of: family)
    }

    static func theme(_ theme: MsgTheme) -> [String: Any] {
        // The first five tokens: primary, secondary, surface, text, accent
        var colors: [String: String] = [:]
        for (index, token) in MsgLayout.colorTokens.enumerated() where index < 5 && index < theme.light.count { colors[token] = theme.light[index].hex }
        var out: [String: Any] = ["system_font": theme.fontFamily == nil, "colors": colors, "corner_radius": theme.cornerRadius,
                                  "mode": theme.appearance.name]
        if let family = theme.fontFamily {
            out["font_family"] = family.cut(100)
            var weights: [Int] = []
            for weight in theme.weights.isEmpty ? Self.weights(of: family) : theme.weights where weights.count < 9 { weights.append(weight) }
            out["weights"] = weights
        }
        return out
    }

    #if DEBUG
    /// The characters of `text` the app's font can't draw (Yoruba tone marks, Hausa hooked letters, Igbo dotted
    /// letters…). The phone's system font covers them all.
    static func missingCharacters(_ text: String, family: String?) -> [Character] {
        guard let family = family else { return [] }
        let font = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes(NSDictionary(object: family, forKey: kCTFontFamilyNameAttribute as NSString)), 15, nil)
        guard (CTFontCopyFamilyName(font) as String).caseInsensitiveCompare(family) == .orderedSame else { return [] }
        var missing: [Character] = []
        for character in text where !character.isWhitespace && !character.isPunctuation && !missing.contains(character) {
            let units = Array(String(character).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            if !CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count) || glyphs.contains(0) { missing.append(character) }
        }
        return missing
    }
    #endif
}

// "Check my setup" is a developer's tool, run in a debug build with a test SDK key: release builds of the SDK leave
// it out (the public call then answers an empty list).
#if DEBUG
extension MsgPresenter {
    /// "Check my setup": each step passed or not, as the dashboard lists them. Sent to Clikgate from Test mode
    /// devices only.
    func setupCheck() -> [(step: String, passed: Bool)] {
        var steps: [(String, Bool)] = [("sdk_version", true), ("theme", theme.isSet), ("overlay_host", overlayAttached),
                                       ("places", !placeKeys.isEmpty), ("screens", !screensSeen.isEmpty)]
        let entries = manifest?.entries ?? []
        let specs = entries.flatMap { $0.layout.actions }
        let paths = specs.filter { $0.type == "deep_link" }.compactMap { $0.path }
        let canOpenPaths = pathHandler != nil || MsgRuntimeSchemes.preferred(runtime.actionPolicy.appSchemes) != nil
        steps.append(("paths", canOpenPaths && paths.allSatisfy { !$0.hasPrefix("/") || MsgActionSafety.isAppPath($0) }))
        var registered = true
        for spec in specs where spec.type == "custom" {
            if let key = spec.key, customAction(key) == nil { registered = false }
        }
        steps.append(("custom_actions", registered))
        steps.append(("languages", !appLanguages.isEmpty))
        if let switched = languageSwitchMilliseconds { steps.append(("language_switch", switched <= 1_000)) }
        var words = ""
        for entry in entries { for language in entry.languages { words += entry.words(language).values.joined() } }
        steps.append(("font_coverage", MsgFontReport.missingCharacters(words, family: theme.fontFamily).isEmpty && !services.fonts.missedFamily))
        return steps
    }

    /// Runs "Check my setup" and, in Test mode, sends the result with the app's setup.
    func runSetupCheck(completion: @escaping @MainActor @Sendable ([(step: String, passed: Bool)], Bool) -> Void) {
        start()
        let steps = setupCheck()
        guard mode?.hasPrefix("test") == true else { return completion(steps, false) }
        var check: [String: Any] = [:]
        for step in steps { check[step.step] = step.passed }
        report(setupCheck: check) { sent in completion(steps, sent) }
    }
}
#endif
