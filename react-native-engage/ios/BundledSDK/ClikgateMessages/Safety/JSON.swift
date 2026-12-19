import Foundation

/// What the readers below share: telling JSON's own kinds apart (`true` is not `1`), and dates.
enum MsgJSON {
    static func isBool(_ number: NSNumber) -> Bool { CFGetTypeID(number) == CFBooleanGetTypeID() }

    /// The whole number `text` starts with (12 for "12-beta"); nil when it starts with no digit. With `whole`,
    /// nil as well unless `text` is that number and nothing else.
    @inline(never)
    static func leadingNumber(_ text: String, whole: Bool = false) -> Int? {
        var value = 0, count = 0
        for byte in text.utf8 {
            guard MsgPattern.isDigit(byte), count < 18 else {
                if whole { return nil }
                break
            }
            value = value * 10 + Int(byte) - 48
            count += 1
        }
        return count == 0 ? nil : value
    }

    static func number(_ any: Any?) -> Double? {
        guard let number = any as? NSNumber, !isBool(number) else { return nil }
        let value = number.doubleValue
        return value.isFinite ? value : nil
    }

    /// ISO 8601 date and time, with or without fractional seconds.
    static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

/// Strict reads of decoded JSON for the parsers, in the fewest instructions per field.
///
/// A parser reads field after field without stopping: the first thing wrong is kept as the reason, every read
/// after it answers nil, and the parser asks once at the end (``finish()``). An absent field (or `null`) is nil
/// and not an error; a field of the wrong type is ``wrongType``.
///
/// A **lenient** reader is for content where a field this SDK doesn't understand takes its default instead: a
/// field of the wrong type is simply absent, and nothing is ever wrong.
@_spi(ClikgateBlocks) public final class MsgReader {
    private(set) var reason: MsgSkipReason?
    /// What a value of the wrong type is reported as.
    var wrongType = MsgSkipReason.invalidLayout
    private let lenient: Bool

    init(lenient: Bool = false) {
        self.lenient = lenient
    }

    @_spi(ClikgateBlocks) public var isBroken: Bool { reason != nil }

    @inline(never)
    @_spi(ClikgateBlocks) public func fail(_ why: MsgSkipReason) {
        if reason == nil, !lenient { reason = why }
    }

    /// Throws the first thing that was wrong, if anything was.
    func finish() throws {
        if let reason = reason { throw reason }
    }

    /// The field's value: nil when absent, `null`, or after something went wrong.
    @inline(never)
    @_spi(ClikgateBlocks) public func value(_ object: [String: Any]?, _ key: String) -> Any? {
        guard reason == nil, let found = object?[key], !(found is NSNull) else { return nil }
        return found
    }

    /// Refuses any key outside the space-separated `keys` (content this SDK version doesn't know is never
    /// half-drawn).
    @inline(never)
    @_spi(ClikgateBlocks) public func only(_ object: [String: Any]?, _ keys: String, else why: MsgSkipReason = .unknownField) {
        guard reason == nil, let object = object else { return }
        let allowed = keys.components(separatedBy: " ")
        for key in object.keys where !allowed.has(key) { return fail(why) }
    }

    @inline(never)
    @_spi(ClikgateBlocks) public func string(_ object: [String: Any]?, _ key: String) -> String? {
        guard let found = value(object, key) else { return nil }
        guard let text = found as? String else {
            fail(wrongType)
            return nil
        }
        return text
    }

    @inline(never)
    @_spi(ClikgateBlocks) public func bool(_ object: [String: Any]?, _ key: String) -> Bool? {
        guard let found = value(object, key) else { return nil }
        guard let number = found as? NSNumber, MsgJSON.isBool(number) else {
            fail(wrongType)
            return nil
        }
        return number.boolValue
    }

    /// A finite number (never a boolean, never NaN or infinity).
    @inline(never)
    @_spi(ClikgateBlocks) public func number(_ object: [String: Any]?, _ key: String) -> Double? {
        guard let found = value(object, key) else { return nil }
        guard let number = MsgJSON.number(found) else {
            fail(wrongType)
            return nil
        }
        return number
    }

    /// A number between `low` and `high`; outside them is `why`.
    @inline(never)
    func number(_ object: [String: Any]?, _ key: String, _ low: Double, _ high: Double, else why: MsgSkipReason) -> Double? {
        guard let number = number(object, key) else { return nil }
        guard number >= low, number <= high else {
            fail(why)
            return nil
        }
        return number
    }

    @inline(never)
    func int(_ object: [String: Any]?, _ key: String) -> Int? {
        guard let number = number(object, key) else { return nil }
        guard number == number.rounded(), abs(number) < 1e9 else {
            fail(wrongType)
            return nil
        }
        return Int(number)
    }

    @inline(never)
    func object(_ object: [String: Any]?, _ key: String) -> [String: Any]? {
        guard let found = value(object, key) else { return nil }
        guard let inner = found as? [String: Any] else {
            fail(wrongType)
            return nil
        }
        return inner
    }

    @inline(never)
    @_spi(ClikgateBlocks) public func list(_ object: [String: Any]?, _ key: String) -> [Any]? {
        guard let found = value(object, key) else { return nil }
        guard let items = found as? [Any] else {
            fail(wrongType)
            return nil
        }
        return items
    }

    /// Where the field's word stands in the space-separated `words`; a word that isn't one of them is `why`.
    @inline(never)
    func word(_ object: [String: Any]?, _ key: String, _ words: String, else why: MsgSkipReason) -> Int? {
        guard let text = string(object, key) else { return nil }
        guard let index = words.components(separatedBy: " ").firstIndex(of: text) else {
            fail(why)
            return nil
        }
        return index
    }

    /// The field as one of an enumeration's cases, which are numbered in the order of `words`.
    func pick<Choice: RawRepresentable>(_ object: [String: Any]?, _ key: String, _ words: String,
                                        else why: MsgSkipReason) -> Choice? where Choice.RawValue == Int {
        word(object, key, words, else: why).flatMap(Choice.init(rawValue:))
    }

    /// An ISO 8601 date and time; anything else is ``wrongType``.
    @inline(never)
    func date(_ object: [String: Any]?, _ key: String) -> Date? {
        guard let text = string(object, key) else { return nil }
        guard let date = MsgJSON.date(text) else {
            fail(wrongType)
            return nil
        }
        return date
    }
}

/// Small pattern checks without regular expressions (they are slow to build and easy to get wrong).
enum MsgPattern {
    static func isLower(_ c: UInt8) -> Bool { c >= 97 && c <= 122 }
    static func isDigit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }
    static func isAlphanumeric(_ c: UInt8) -> Bool { isLower(c) || isDigit(c) || (c >= 65 && c <= 90) }

    /// True when `text` has `low` to `high` characters and each is one of: a lowercase letter up to `lastLetter`
    /// (ASCII code), a digit (with `digits`), an uppercase letter (with `upper`), or a character of `extra`.
    @inline(never)
    static func matches(_ text: String, _ low: Int, _ high: Int, lastLetter: UInt8 = 122, digits: Bool = true, upper: Bool = false,
                        extra: String = "") -> Bool {
        var count = 0
        for c in text.utf8 {
            count += 1
            if (c >= 97 && c <= lastLetter) || (digits && isDigit(c)) || (upper && c >= 65 && c <= 90) || extra.utf8.contains(c) { continue }
            return false
        }
        return count >= low && count <= high
    }

    /// `prefix_` followed by exactly 26 letters and digits (`iam_…`, `lnk_…`, `ias_…`).
    static func isId(_ text: String, prefix: String) -> Bool {
        text.hasPrefix(prefix) && matches(String(text.dropFirst(prefix.count)), 26, 26, upper: true)
    }

    /// Two to four lowercase letters, `_`, then 26 letters and digits (referral programme ids).
    static func isProgramId(_ text: String) -> Bool {
        let parts = text.components(separatedBy: "_")
        return parts.count == 2 && matches(parts[0], 2, 4, digits: false) && matches(parts[1], 26, 26, upper: true)
    }

    /// `^[a-z][a-z0-9_]{0,59}$` (custom action keys, place keys, value names).
    static func isKey(_ text: String) -> Bool {
        matches(text, 1, 60, extra: "_") && matches(String(text.prefix(1)), 1, 1, digits: false)
    }

    /// `^[a-z0-9_]{1,40}$` (text ids, goal keys).
    static func isTextId(_ text: String) -> Bool { matches(text, 1, 40, extra: "_") }

    /// `^[A-Za-z0-9_-]{1,40}$` (block and slide ids).
    static func isBlockId(_ text: String) -> Bool { matches(text, 1, 40, upper: true, extra: "_-") }

    /// `^[A-Za-z0-9_.-]{1,120}$` (the app's own translation keys).
    static func isTranslationKey(_ text: String) -> Bool { matches(text, 1, 120, upper: true, extra: "_.-") }

    /// 64 lowercase hexadecimal characters.
    static func isSha256(_ text: String) -> Bool { matches(text, 64, 64, lastLetter: 102) }
}
