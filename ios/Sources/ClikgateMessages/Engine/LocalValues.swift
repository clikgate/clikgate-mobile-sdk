import Foundation

/// The app's own values a message may show: the names the message was signed with, the words to show where the
/// app has no value, and the longest a value may be.
struct MsgLocalNames: Sendable {
    var names: [String] = []
    /// By name: what stands in for a value the app doesn't give (a use's own words, after `|`, come first).
    var fallbacks: [String: String] = [:]
    /// Characters of one value (the organisation's setting, held to 1 to 60).
    var limit = MsgLocalValues.maxCharacters
}

/// Fills a message's words with values only the app knows (a balance, a first name), on the phone, just before the
/// message is drawn.
///
/// - The app is asked only for names that the message was signed with, that its words use, and that the app said
///   it has. It gets 300 milliseconds; after that, or when it gives nothing for a name, the fallback is shown.
/// - A value is plain text and nothing else: anything that isn't a string is dropped, control and direction
///   characters are taken out, and it is cut to the limit. It goes into words only, set apart as a piece of its
///   own, never into an address or an action.
/// - A value lives only in the words handed back and in the picture drawn from them. It is never stored, kept
///   for the next time, sent anywhere or written to a log, and nothing here keeps one after the call.
final class MsgLocalValues: @unchecked Sendable {
    static let maxCharacters = 60
    static let waitMilliseconds = 300
    private static let maxFallback = 120

    /// Asks the app: the names, and where to put the answer (any thread, once; nil or no answer: fallbacks).
    typealias Source = @Sendable ([String], @escaping @Sendable ([String: Any]?) -> Void) -> Void

    private let lock = NSLock()
    private var declared: [String] = []
    private var source: Source?
    private var asking = false
    private let after: @Sendable (Double, @escaping @Sendable () -> Void) -> Void

    /// `after`: calls back after so many seconds, off the main thread.
    init(after: @escaping @Sendable (Double, @escaping @Sendable () -> Void) -> Void = { seconds, work in
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds, execute: work)
    }) {
        self.after = after
    }

    /// The names the app says it has values for, and how it is asked. Either can change at any time.
    func set(declared names: [String]) {
        lock.lock()
        declared = names
        lock.unlock()
    }

    func set(source: Source?) {
        lock.lock()
        self.source = source
        lock.unlock()
    }

    var declaredNames: [String] {
        lock.lock(); defer { lock.unlock() }
        return declared
    }

    /// True for a name a value can have: a letter, then letters, digits and `_`, 40 at most.
    static func isName(_ name: String) -> Bool {
        var count = 0
        for c in name.utf8 {
            count += 1
            let letter = (c >= 97 && c <= 122) || (c >= 65 && c <= 90)
            guard letter || (count > 1 && (MsgPattern.isDigit(c) || c == 95)) else { return false }
        }
        return count >= 1 && count <= 40
    }

    /// `texts` with the app's values in them, and the ids of the texts that hold one (a picture of the message for
    /// the dashboard covers those). `then` is called exactly once: at once when the words use no name of
    /// `local`, else when the app answered or its time ran out, on whatever thread that happened. Never blocks.
    /// The call to the app runs inside the guard: whatever goes wrong there, the fallbacks are shown.
    func fill(_ texts: [String: String], _ local: MsgLocalNames, guardian: MsgGuard, message: MsgRef?,
              then: @escaping @Sendable ([String: String], [String]) -> Void) {
        var used: [String] = []
        if !local.names.isEmpty {
            for words in texts.values { _ = Self.scan(words, local, values: nil, found: &used) }
        }
        guard !used.isEmpty else { return then(texts, []) }
        lock.lock()
        var named: [String] = []
        for name in used where declared.has(name) { named.append(name) }
        let ask = named
        let app = ask.isEmpty || asking ? nil : source
        if app != nil { asking = true }
        lock.unlock()
        guard let app = app else { return then(Self.put(texts, local, nil, ask).0, []) }

        let settled = MsgOnce { _ in }
        let finish: @Sendable ([String: Any]?) -> Void = { got in
            guard settled.take() != nil else { return }
            let filled = Self.put(texts, local, got, ask)
            then(filled.0, filled.1)
        }
        after(Double(Self.waitMilliseconds) / 1_000) { finish(nil) }
        let asked: Bool? = guardian.run(.localValues, message) {
            try MsgFault.hit(.localValues)
            app(ask, finish)
            return true
        }
        lock.lock()
        asking = false
        lock.unlock()
        if asked != true { finish(nil) }
    }

    /// A value as it may be shown: text only, without control or direction characters, at most `limit` characters,
    /// without space at its ends. Nil when nothing is left.
    static func clean(_ value: Any?, limit: Int) -> String? {
        guard let text = value as? String else { return nil }
        var out = String.UnicodeScalarView()
        var count = 0
        for scalar in text.unicodeScalars {
            if count >= limit { break }
            let c = scalar.value
            if c < 0x20 || (c >= 0x7F && c <= 0x9F) || c == 0x061C || c == 0x200E || c == 0x200F || (c >= 0x2028 && c <= 0x202E)
                || (c >= 0x2066 && c <= 0x2069) || c == 0xFEFF { continue }
            out.append(scalar)
            count += 1
        }
        let kept = String(out).trimmingCharacters(in: .whitespacesAndNewlines)
        return kept.isEmpty ? nil : kept
    }

    private static func put(_ texts: [String: String], _ local: MsgLocalNames, _ got: [String: Any]?, _ asked: [String]) -> ([String: String], [String]) {
        let limit = min(max(local.limit, 1), maxCharacters)
        var values: [String: String] = [:]
        if let got = got {
            for name in asked { values[name] = clean(got[name], limit: limit) }
        }
        var out: [String: String] = [:], fromApp: [String] = []
        var none: [String] = []
        for (id, words) in texts {
            let filled = scan(words, local, values: values, found: &none)
            out[id] = filled.text
            if filled.hit { fromApp.append(id) }
        }
        return (out, fromApp)
    }

    /// One pass over `words`: each use of a name of `local` (`{{name}}`, `{{name|fallback}}`, and the same with one
    /// brace) is noted in `found` and, with `values`, replaced: by the app's value set apart as a piece of its own,
    /// else by the use's own fallback, else by the message's, else by nothing. Any other brace stays as written.
    private static func scan(_ words: String, _ local: MsgLocalNames, values: [String: String]?, found: inout [String]) -> (text: String, hit: Bool) {
        let all = Array(words.unicodeScalars)
        guard all.contains("{") else { return (words, false) }
        var out = String.UnicodeScalarView()
        var hit = false
        func text(_ from: Int, _ to: Int) -> String {
            var piece = String.UnicodeScalarView()
            piece.append(contentsOf: all[from..<to])
            return String(piece)
        }
        func write(_ name: String, _ own: String?) {
            if !found.has(name) { found.append(name) }
            guard let values = values else { return }
            if let value = values[name] {
                out.append(contentsOf: ("\u{2068}" + value + "\u{2069}").unicodeScalars)
                hit = true
            } else {
                out.append(contentsOf: (own ?? local.fallbacks[name] ?? "").unicodeScalars)
            }
        }
        var i = 0
        while i < all.count {
            guard all[i] == "{" else {
                out.append(all[i])
                i += 1
                continue
            }
            // Two braces: `{{ name }}` or `{{ name | fallback }}`
            if i + 1 < all.count, all[i + 1] == "{" {
                var at = i + 2
                while at < all.count, all[at] != "{", all[at] != "}", all[at] != "|" { at += 1 }
                if at < all.count, all[at] != "{" {
                    let name = text(i + 2, at).trimmingCharacters(in: .whitespaces)
                    var own: String?
                    var end = at
                    if all[at] == "|" {
                        end = at + 1
                        while end < all.count, all[end] != "{", all[end] != "}" { end += 1 }
                        if end < all.count, all[end] == "}" { own = text(at + 1, end) }
                    }
                    if end + 1 < all.count, all[end] == "}", all[end + 1] == "}", local.names.has(name) {
                        write(name, own)
                        i = end + 2
                        continue
                    }
                }
            }
            // One brace: `{name}` or `{name|fallback}`
            var end = i + 1
            while end < all.count, end - i <= 40, all[end].isASCII, MsgPattern.isAlphanumeric(UInt8(all[end].value)) || all[end] == "_" { end += 1 }
            let name = text(i + 1, end)
            var close = -1
            var own: String?
            if local.names.has(name), end < all.count {
                if all[end] == "}" {
                    close = end
                } else if all[end] == "|" {
                    var stop = end + 1
                    while stop < all.count, stop <= end + 1 + maxFallback, all[stop] != "}", all[stop] != "{" { stop += 1 }
                    if stop < all.count, all[stop] == "}" {
                        close = stop
                        own = text(end + 1, stop)
                    }
                }
            }
            if close < 0 {
                out.append(all[i])
                i += 1
            } else {
                write(name, own)
                i = close + 1
            }
        }
        return (String(out), hit)
    }
}
