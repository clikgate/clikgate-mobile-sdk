import CoreText
import UIKit

/// The app's font as Clikgate is told about it: the family and the weights the app really includes (from the
/// fonts registered in the app), or "the phone's system font". The developer can confirm or correct the weights
/// in the theme.
enum MsgFontReport {
    /// The weights (100 to 900) of the faces of `family` the app has; empty when it has none.
    static func weights(of family: String) -> [Int] {
        var found = Set<Int>()
        for name in UIFont.fontNames(forFamilyName: family) {
            let font = CTFontCreateWithName(name as CFString, 12, nil)
            let traits = CTFontCopyTraits(font) as NSDictionary
            let trait = (traits[kCTFontWeightTrait] as? NSNumber)?.doubleValue ?? 0
            found.insert(weight(trait: trait))
        }
        return found.sorted()
    }

    /// The CSS weight nearest to a CoreText weight trait.
    static func weight(trait: Double) -> Int {
        (1...9).map { $0 * 100 }.min { abs(Double(MsgFontBook.weightTrait($0)) - trait) < abs(Double(MsgFontBook.weightTrait($1)) - trait) } ?? 400
    }

    static func theme(_ theme: MsgTheme) -> [String: Any] {
        var colors: [String: String] = [:]
        for token in ["primary", "secondary", "surface", "text", "accent"] { colors[token] = theme.color(token, isDark: false).hex }
        var out: [String: Any] = ["system_font": theme.fontFamily == nil, "colors": colors, "corner_radius": theme.cornerRadius,
                                  "mode": theme.appearance.rawValue]
        if let family = theme.fontFamily {
            out["font_family"] = String(family.prefix(100))
            out["weights"] = Array((theme.weights.isEmpty ? weights(of: family) : theme.weights).prefix(9))
        }
        return out
    }

    /// The characters of `text` the app's font can't draw (Yoruba tone marks, Hausa hooked letters, Igbo dotted
    /// letters…). The phone's system font covers them all.
    static func missingCharacters(_ text: String, family: String?) -> Set<Character> {
        guard let family = family else { return [] }
        let font = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: family] as CFDictionary), 15, nil)
        guard (CTFontCopyFamilyName(font) as String).caseInsensitiveCompare(family) == .orderedSame else { return [] }
        var missing = Set<Character>()
        for character in Set(text) where !character.isWhitespace && !character.isPunctuation {
            let units = Array(String(character).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            if !CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count) || glyphs.contains(0) { missing.insert(character) }
        }
        return missing
    }
}

extension MsgPresenter {
    /// "Check my setup": each step passed or not, as the dashboard lists them. Sent to Clikgate from Test mode
    /// devices only.
    func setupCheck() -> [(step: String, passed: Bool)] {
        var steps: [(String, Bool)] = [("sdk_version", true), ("theme", theme.isSet), ("overlay_host", overlayAttached),
                                       ("places", !placesSeen.isEmpty), ("screens", !screensSeen.isEmpty)]
        let entries = manifest?.entries ?? []
        let specs = entries.flatMap { $0.layout.actions }
        let paths = specs.filter { $0.type == "deep_link" }.compactMap { $0.path }
        let canOpenPaths = pathHandler != nil || MsgRuntimeSchemes.preferred(runtime.actionPolicy.appSchemes) != nil
        steps.append(("paths", canOpenPaths && paths.allSatisfy { !$0.hasPrefix("/") || MsgActionSafety.isAppPath($0) }))
        let keys = Set(specs.filter { $0.type == "custom" }.compactMap { $0.key })
        steps.append(("custom_actions", keys.isSubset(of: Set(customActions.keys))))
        steps.append(("languages", !appLanguages.isEmpty))
        if let switched = languageSwitchMilliseconds { steps.append(("language_switch", switched <= 1_000)) }
        let words = entries.flatMap { $0.translations.values.flatMap { $0.values } }.joined()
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
