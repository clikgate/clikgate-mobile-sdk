import Foundation

/// Language codes, which version of a message a person sees, and the words of that version.
///
/// Clikgate follows the app's language, not the phone's. Codes are BCP-47 (`en-NG`, `pcm`, `yo`, `ha`, `ig`,
/// `fr`). The version shown is the first that exists of: the exact code, the base language, the message's own
/// fallback, the organisation's default language. Nigerian Pidgin never falls back to English unless the message
/// says so, and a message set to "don't show if not translated" is left out instead of falling back.
enum MsgLanguages {
    static let rightToLeft = "ar arc dv fa he ks ku ps sd ug ur yi"

    /// `en_ng` → `en-NG`, `zh-hant-tw` → `zh-Hant-TW`. Nil unless it looks like a language code.
    @inline(never)
    static func normalize(_ code: String) -> String? {
        guard code.utf8.count <= 35 else { return nil }
        let parts = code.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "_", with: "-").components(separatedBy: "-")
        var out: [String] = []
        for (index, part) in parts.enumerated() {
            var letters = true
            for byte in part.utf8 {
                if MsgPattern.isDigit(byte) { letters = false; continue }
                guard MsgPattern.isAlphanumeric(byte) else { return nil }
            }
            if index == 0 {
                guard letters, part.utf8.count == 2 || part.utf8.count == 3 else { return nil }
                out.append(part.lowercased())
            } else {
                guard part.utf8.count >= 1, part.utf8.count <= 8 else { return nil }
                if part.utf8.count == 2, letters {
                    out.append(part.uppercased())
                } else if part.utf8.count == 4 {
                    out.append(part.lowercased().capitalized)
                } else {
                    out.append(part.lowercased())
                }
            }
        }
        return out.joined(separator: "-")
    }

    static func base(_ code: String) -> String {
        (code.components(separatedBy: "-").first ?? code).lowercased()
    }

    static func isRTL(_ code: String) -> Bool { MsgWords.has(base(code), in: rightToLeft) }

    final class Choice: @unchecked Sendable {
        /// The translations key to use.
        let key: String
        /// The person sees another language than the app's (reported with views).
        let usedFallback: Bool
        init(key: String, usedFallback: Bool) {
            self.key = key
            self.usedFallback = usedFallback
        }
    }

    /// The key of `available` that is `code` (compared normalised), if any.
    private static func find(_ code: String, in available: [String]) -> String? {
        let wanted = (normalize(code) ?? code).lowercased()
        var found: String?
        for key in available where (normalize(key) ?? key).lowercased() == wanted {
            if found.map({ key < $0 }) ?? true { found = key }
        }
        return found
    }

    /// The version to show of a message translated into `available`, for an app in `app`. Nil: don't show it.
    static func choose(app: String, available: [String], messageDefault: String?, orgDefault: String?,
                       hideIfUntranslated: Bool, pidginFallsBackToEnglish: Bool) -> Choice? {
        if let key = find(app, in: available) { return Choice(key: key, usedFallback: false) }
        let wantedBase = base(normalize(app) ?? app)
        if let key = find(wantedBase, in: available) { return Choice(key: key, usedFallback: false) }
        var sameBase: String?
        for key in available where base(key) == wantedBase {
            if sameBase.map({ key < $0 }) ?? true { sameBase = key }
        }
        if let key = sameBase { return Choice(key: key, usedFallback: false) }
        if hideIfUntranslated { return nil }
        for fallback in [messageDefault, orgDefault] {
            guard let fallback = fallback else { continue }
            if wantedBase == "pcm", !pidginFallsBackToEnglish, base(fallback) == "en" { continue }
            if let key = find(fallback, in: available) ?? find(base(fallback), in: available) { return Choice(key: key, usedFallback: true) }
        }
        return nil
    }

    /// Replaces each of the fixed placeholders with its value, or the message's fallback text for it, or nothing.
    /// Anything else in braces stays as written.
    static func fill(_ text: String, values: [String: String], fallbacks: [String: String]) -> String {
        guard text.contains("{") else { return text }
        var out = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "}") else { return out + rest[open...] }
            let name = String(rest[rest.index(after: open)..<close])
            if MsgActionSafety.placeholders.has(name) {
                out += values[name].flatMap { $0.isEmpty ? nil : $0 } ?? fallbacks[name] ?? ""
            } else {
                out += rest[open...close]
            }
            rest = rest[rest.index(after: close)...]
        }
        return out + rest
    }

    /// Every text block that may use one of the app's own translation keys: text id → key.
    static func translationKeys(_ layout: MsgLayout) -> [String: String] {
        var out: [String: String] = [:]
        var roots = [layout.root, layout.darkRoot]
        for slide in layout.slides { roots += [slide.root, slide.darkRoot] }
        for root in roots { keys(root, into: &out) }
        return out
    }

    private static func keys(_ block: MsgBlock?, into out: inout [String: String]) {
        guard let block = block else { return }
        if let id = block.textId, let key = block.translationKey { out[id] = key }
        for child in block.children { keys(child, into: &out) }
    }

    /// The words of one language version, with placeholders filled. A text that uses one of the app's own
    /// translation keys takes the app's words when the key resolves, else the typed text. Throws `text_missing`
    /// when a text the layout shows has no words.
    /// `language`: the app's language to resolve its own keys in (nil: typed text only, as previews draw).
    static func texts(for layout: MsgLayout, words: [String: String], values: [String: String], fallbacks: [String: String],
                      language: String?, bundle: Bundle = .main) throws -> [String: String] {
        let keys = translationKeys(layout)
        var out: [String: String] = [:]
        for id in layout.textIds + layout.altTextIds {
            if let key = keys[id], let language = language, let own = appString(key, language: language, bundle: bundle), !own.isEmpty {
                out[id] = own
            } else if let typed = words[id] {
                out[id] = fill(typed, values: values, fallbacks: fallbacks)
            } else if layout.textIds.has(id) {
                throw MsgSkipReason.textMissing
            }
        }
        return out
    }

    /// The app's own words for `key` in `language`, from its localized string files; nil when the app doesn't
    /// have the key.
    static func appString(_ key: String, language: String, bundle: Bundle = .main) -> String? {
        let marker = "\u{1}clikgate-missing"
        for code in [language, base(language)] {
            guard let path = bundle.path(forResource: code, ofType: "lproj"), let lproj = Bundle(path: path) else { continue }
            let found = lproj.localizedString(forKey: key, value: marker, table: nil)
            if found != marker { return found }
        }
        return nil
    }

    /// The languages the app is localized into (its `.lproj` folders, without `Base`).
    static func appLanguages(_ bundle: Bundle = .main) -> [String] {
        var out: [String] = []
        for code in bundle.localizations {
            if code != "Base", let code = normalize(code) { out.append(code) }
        }
        return MsgOrder.ascending(out)
    }

    /// The language the app is in now.
    static func appLanguage(_ bundle: Bundle = .main) -> String {
        bundle.preferredLocalizations.first.flatMap(normalize) ?? "en"
    }

    static func phoneLanguage() -> String {
        Locale.preferredLanguages.first.flatMap(normalize) ?? "en"
    }
}
