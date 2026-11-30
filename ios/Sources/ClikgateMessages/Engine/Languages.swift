import Foundation

/// Language codes, which version of a message a person sees, and the words of that version.
///
/// Clikgate follows the app's language, not the phone's. Codes are BCP-47 (`en-NG`, `pcm`, `yo`, `ha`, `ig`,
/// `fr`). The version shown is the first that exists of: the exact code, the base language, the message's own
/// fallback, the organisation's default language. Nigerian Pidgin never falls back to English unless the message
/// says so, and a message set to "don't show if not translated" is left out instead of falling back.
enum MsgLanguages {
    static let rightToLeft: Set<String> = ["ar", "arc", "dv", "fa", "he", "ks", "ku", "ps", "sd", "ug", "ur", "yi"]

    /// `en_ng` → `en-NG`, `zh-hant-tw` → `zh-Hant-TW`. Nil unless it looks like a language code.
    static func normalize(_ code: String) -> String? {
        let parts = code.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "_", with: "-")
            .split(separator: "-", omittingEmptySubsequences: false)
        guard let first = parts.first, (2...3).contains(first.count), first.allSatisfy({ $0.isASCII && $0.isLetter }),
              code.utf8.count <= 35 else { return nil }
        var out = [first.lowercased()]
        for part in parts.dropFirst() {
            guard (1...8).contains(part.count), part.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
            switch part.count {
            case 2 where part.allSatisfy({ $0.isLetter }): out.append(part.uppercased())
            case 4: out.append(part.prefix(1).uppercased() + part.dropFirst().lowercased())
            default: out.append(part.lowercased())
            }
        }
        return out.joined(separator: "-")
    }

    static func base(_ code: String) -> String {
        String(code.split(separator: "-").first ?? Substring(code)).lowercased()
    }

    static func isRTL(_ code: String) -> Bool { rightToLeft.contains(base(code)) }

    struct Choice: Equatable, Sendable {
        /// The translations key to use.
        var key: String
        /// The person sees another language than the app's (reported with views).
        var usedFallback: Bool
    }

    /// The version to show of a message translated into `available`, for an app in `app`. Nil: don't show it.
    static func choose(app: String, available: [String], messageDefault: String?, orgDefault: String?,
                       hideIfUntranslated: Bool, pidginFallsBackToEnglish: Bool) -> Choice? {
        let wanted = normalize(app) ?? app
        let keys = MsgOrder.ascending(available)
        let index = Dictionary(keys.map { ((normalize($0) ?? $0).lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        if let key = index[wanted.lowercased()] { return Choice(key: key, usedFallback: false) }
        let wantedBase = base(wanted)
        if let key = index[wantedBase] { return Choice(key: key, usedFallback: false) }
        if let key = keys.first(where: { base($0) == wantedBase }) { return Choice(key: key, usedFallback: false) }
        if hideIfUntranslated { return nil }
        for fallback in [messageDefault, orgDefault].compactMap({ $0 }) {
            if wantedBase == "pcm", !pidginFallsBackToEnglish, base(fallback) == "en" { continue }
            let normal = (normalize(fallback) ?? fallback).lowercased()
            if let key = index[normal] ?? index[base(fallback)] { return Choice(key: key, usedFallback: true) }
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
            if MsgActionSafety.placeholders.contains(name) {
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
        func walk(_ block: MsgBlock?) {
            guard let block = block else { return }
            if let id = block.textId, let key = block.translationKey { out[id] = key }
            block.children.forEach(walk)
        }
        walk(layout.root)
        walk(layout.darkRoot)
        for slide in layout.slides {
            walk(slide.root)
            walk(slide.darkRoot)
        }
        return out
    }

    /// The words of one language version, with placeholders filled. A text that uses one of the app's own
    /// translation keys takes the app's words when the key resolves, else the typed text. Throws `text_missing`
    /// when a text the layout shows has no words.
    static func texts(for layout: MsgLayout, words: [String: String], values: [String: String], fallbacks: [String: String],
                      resolveKey: (String) -> String?) throws -> [String: String] {
        let keys = translationKeys(layout)
        var out: [String: String] = [:]
        for id in layout.textIds + layout.altTextIds {
            if let key = keys[id], let own = resolveKey(key), !own.isEmpty {
                out[id] = own
            } else if let typed = words[id] {
                out[id] = fill(typed, values: values, fallbacks: fallbacks)
            } else if layout.textIds.contains(id) {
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
        MsgOrder.ascending(bundle.localizations.filter { $0 != "Base" }.compactMap(normalize))
    }

    /// The language the app is in now.
    static func appLanguage(_ bundle: Bundle = .main) -> String {
        bundle.preferredLocalizations.first.flatMap(normalize) ?? "en"
    }

    static func phoneLanguage() -> String {
        Locale.preferredLanguages.first.flatMap(normalize) ?? "en"
    }
}
