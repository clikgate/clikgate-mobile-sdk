import Foundation

/// Language codes, which version of a message a person sees, and the words of that version.
///
/// Clikgate follows the app's language, not the phone's. Codes are BCP-47 (`en-NG`, `pcm`, `yo`, `ha`, `ig`,
/// `fr`). The version shown is the first that exists of: the exact code, the base language, the message's own
/// fallback, the organisation's default language. Nigerian Pidgin never falls back to English unless the message
/// says so, and a message set to "don't show if not translated" is left out instead of falling back.
enum MsgLanguages {
    /// Right-to-left languages, then right-to-left scripts (four letters).
    static let rightToLeft = "ar arc ckb dv fa he ks ku nqo ps sd syr ug ur yi arab hebr thaa syrc nkoo adlm rohg"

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

    /// A script subtag decides when there is one (`ku-Arab`, `pa-Arab`), else the language.
    static func isRTL(_ code: String) -> Bool {
        let parts = (normalize(code) ?? code).lowercased().components(separatedBy: "-")
        return MsgWords.has(parts.first { MsgPattern.matches($0, 4, 4, digits: false) } ?? parts[0], in: rightToLeft)
    }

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

    /// Every text id of a heading, text, badge or button: text id → the app's own translation key, or "" (a caption's
    /// id isn't listed).
    static func translationKeys(_ layout: MsgLayout) -> [String: String] {
        var out: [String: String] = [:]
        keys(layout.root, into: &out)
        keys(layout.darkRoot, into: &out)
        for slide in layout.slides {
            keys(slide.root, into: &out)
            keys(slide.darkRoot, into: &out)
        }
        return out
    }

    private static func keys(_ block: MsgBlock?, into out: inout [String: String]) {
        guard let block = block else { return }
        if let id = block.textId { out[id] = block.translationKey ?? out[id] ?? "" }
        for child in block.children { keys(child, into: &out) }
    }

    /// The words of one language version, with placeholders filled from `values` (``MsgActionSafety/values(_:link:fallbacks:language:other:goals:done:)``;
    /// nil: the words are final already). A text that uses one of the app's own translation keys takes the app's
    /// words when the key resolves, else the typed text. Throws `text_missing` when a text the layout shows has no
    /// words, and ``MsgNoValue`` when a placeholder in them has no value.
    /// `language`: the app's language to resolve its own keys in (nil: typed text only). `listed`: the message's
    /// signed `variables` (the fallback the team typed for each name).
    static func texts(for layout: MsgLayout, words: [String: String], values: [String: String]?, language: String?,
                      listed: [String: Any]? = nil, bundle: Bundle = .main) throws -> [String: String] {
        let keys = translationKeys(layout)
        var out: [String: String] = [:]
        for id in layout.textIds + layout.altTextIds {
            if let key = keys[id], !key.isEmpty, let language = language, let own = appString(key, language: language, bundle: bundle), !own.isEmpty {
                out[id] = own
            } else if let typed = words[id] {
                out[id] = try values.map { try fill(typed, values: $0, listed: listed) } ?? typed
            } else if keys[id] != nil {
                // A heading, text, badge or button without words isn't shown; a caption without words is empty
                throw MsgSkipReason.textMissing
            }
        }
        return out
    }

    /// Clikgate's own values in words: `{name}`, and `{{name}}` or `{{name|fallback}}` as the editor writes them. A
    /// double-brace use takes this person's value, else that use's own fallback, else the one the message lists
    /// for the name (`listed`), else the message's signed words for it; with none of them the message isn't shown
    /// (``MsgNoValue``). The app's own variables (any other name) are left as they are, for the phone to fill
    /// just before drawing. The text is gone through once: what is put in is never read for placeholders again.
    static func fill(_ text: String, values: [String: String], listed: [String: Any]?) throws -> String {
        guard text.contains("{{") else { return try MsgActionSafety.fill(text, values: values, encode: false) }
        let all = Array(text.unicodeScalars)
        var out = "", start = 0, at = 0
        func piece(_ from: Int, _ to: Int) throws -> String {
            try MsgActionSafety.fill(String(String.UnicodeScalarView(all[from..<to])), values: values, encode: false)
        }
        while at < all.count {
            guard let use = MsgVariables.use(all, at: at) else {
                at += 1
                continue
            }
            if MsgWords.has(use.name, in: MsgActionSafety.placeholderWords) {
                let given = values[use.name] ?? ""
                // (A value that isn't signed words was set apart as a piece of its own)
                let value = given.hasPrefix("\u{2068}") ? given : (use.own ?? (listed?.at(use.name) as? [String: Any])?.at("fallback") as? String ?? given)
                guard !value.isEmpty else { throw MsgNoValue() }
                out += try piece(start, at) + value
                start = use.end
            }
            at = use.end
        }
        return out + (try piece(start, all.count))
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

    /// The SDK's own words around a message (what screen readers say for its controls, and the word in a
    /// progress), in `language` (the app's, unless a message's is given): 1 "Close", 2 "Slide" and 3 "of"
    /// ("Slide 2 of 4", "2 of 3"). Nil in a language the SDK has no words of its own in
    /// (English, and every language but these five): then English, and for "Close" UIKit's own word. The same
    /// words as the Android SDK, waiting for a native speaker's check.
    static func word(_ index: Int, in language: String = appLanguage()) -> String? {
        let language = base(language)
        for row in "fr/Fermer/Diapositive/sur|ha/Rufe/Shafi/cikin|ig/Mechie/Ihe ngosi/n'ime|yo/Padé/Àwòrán/nínú|pcm/Close am/Slide/for"
            .components(separatedBy: "|") {
            let words = row.components(separatedBy: "/")
            if words.count == 4, words[0] == language { return words[index] }
        }
        return nil
    }
}
