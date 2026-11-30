import Foundation

/// Strict reads of a decoded JSON object: a value of the wrong type is an error, never a silent default.
/// (JSON booleans and numbers are told apart; `true` is not `1`.)
struct MsgJSON {
    let object: [String: Any]

    init(_ object: [String: Any]) { self.object = object }

    init(any: Any?) throws {
        guard let object = any as? [String: Any] else { throw MsgSkipReason.invalidLayout }
        self.object = object
    }

    var keys: Dictionary<String, Any>.Keys { object.keys }

    func has(_ key: String) -> Bool {
        guard let value = object[key] else { return false }
        return !(value is NSNull)
    }

    /// Refuses any key outside `allowed` (content this SDK version doesn't know is never half-drawn).
    func allow(only allowed: Set<String>, else reason: MsgSkipReason = .unknownField) throws {
        for key in object.keys where !allowed.contains(key) { throw reason }
    }

    func string(_ key: String) throws -> String? {
        guard has(key) else { return nil }
        guard let value = object[key] as? String else { throw MsgSkipReason.invalidLayout }
        return value
    }

    func bool(_ key: String) throws -> Bool? {
        guard has(key) else { return nil }
        guard let number = object[key] as? NSNumber, Self.isBool(number) else { throw MsgSkipReason.invalidLayout }
        return number.boolValue
    }

    /// A finite number (never a boolean, never NaN or infinity).
    func number(_ key: String) throws -> Double? {
        guard has(key) else { return nil }
        guard let value = Self.number(object[key]) else { throw MsgSkipReason.invalidLayout }
        return value
    }

    func int(_ key: String) throws -> Int? {
        guard let value = try number(key) else { return nil }
        guard value == value.rounded(), abs(value) < 1e9 else { throw MsgSkipReason.invalidLayout }
        return Int(value)
    }

    func dictionary(_ key: String) throws -> MsgJSON? {
        guard has(key) else { return nil }
        guard let value = object[key] as? [String: Any] else { throw MsgSkipReason.invalidLayout }
        return MsgJSON(value)
    }

    func array(_ key: String) throws -> [Any]? {
        guard has(key) else { return nil }
        guard let value = object[key] as? [Any] else { throw MsgSkipReason.invalidLayout }
        return value
    }

    static func isBool(_ number: NSNumber) -> Bool { CFGetTypeID(number) == CFBooleanGetTypeID() }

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
final class MsgReader {
    private(set) var reason: MsgSkipReason?
    /// What a value of the wrong type is reported as.
    var wrongType = MsgSkipReason.invalidLayout

    var isBroken: Bool { reason != nil }

    @inline(never)
    func fail(_ why: MsgSkipReason) {
        if reason == nil { reason = why }
    }

    /// Throws the first thing that was wrong, if anything was.
    func finish() throws {
        if let reason = reason { throw reason }
    }

    /// The field's value: nil when absent, `null`, or after something went wrong.
    @inline(never)
    func value(_ object: [String: Any]?, _ key: String) -> Any? {
        guard reason == nil, let found = object?[key], !(found is NSNull) else { return nil }
        return found
    }

    /// Refuses any key outside the space-separated `keys` (content this SDK version doesn't know is never
    /// half-drawn).
    @inline(never)
    func only(_ object: [String: Any]?, _ keys: String, else why: MsgSkipReason = .unknownField) {
        guard reason == nil, let object = object else { return }
        let allowed = keys.components(separatedBy: " ")
        for key in object.keys where !allowed.contains(key) { return fail(why) }
    }

    @inline(never)
    func string(_ object: [String: Any]?, _ key: String) -> String? {
        guard let found = value(object, key) else { return nil }
        guard let text = found as? String else {
            fail(wrongType)
            return nil
        }
        return text
    }

    @inline(never)
    func bool(_ object: [String: Any]?, _ key: String) -> Bool? {
        guard let found = value(object, key) else { return nil }
        guard let number = found as? NSNumber, MsgJSON.isBool(number) else {
            fail(wrongType)
            return nil
        }
        return number.boolValue
    }

    /// A finite number (never a boolean, never NaN or infinity).
    @inline(never)
    func number(_ object: [String: Any]?, _ key: String) -> Double? {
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
    func list(_ object: [String: Any]?, _ key: String) -> [Any]? {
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
    private static let lower = UInt8(ascii: "a")...UInt8(ascii: "z")
    private static let upper = UInt8(ascii: "A")...UInt8(ascii: "Z")
    private static let digit = UInt8(ascii: "0")...UInt8(ascii: "9")

    static func isLower(_ c: UInt8) -> Bool { lower.contains(c) }
    static func isDigit(_ c: UInt8) -> Bool { digit.contains(c) }
    static func isAlphanumeric(_ c: UInt8) -> Bool { lower.contains(c) || upper.contains(c) || digit.contains(c) }

    /// `prefix_` followed by exactly 26 letters and digits (`iam_…`, `lnk_…`, `ias_…`).
    static func isId(_ text: String, prefix: String) -> Bool {
        let bytes = Array(text.utf8), head = Array(prefix.utf8)
        guard bytes.count == head.count + 26, Array(bytes.prefix(head.count)) == head else { return false }
        return bytes.dropFirst(head.count).allSatisfy(isAlphanumeric)
    }

    /// Two to four lowercase letters, `_`, then 26 letters and digits (referral programme ids).
    static func isProgramId(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard let split = bytes.firstIndex(of: UInt8(ascii: "_")), (2...4).contains(split),
              bytes.count == split + 27 else { return false }
        return bytes[..<split].allSatisfy(isLower) && bytes[(split + 1)...].allSatisfy(isAlphanumeric)
    }

    /// `^[a-z][a-z0-9_]{0,59}$` (custom action keys, place keys, value names).
    static func isKey(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        guard let first = bytes.first, isLower(first), bytes.count <= 60 else { return false }
        return bytes.allSatisfy { isLower($0) || isDigit($0) || $0 == UInt8(ascii: "_") }
    }

    /// `^[a-z0-9_]{1,40}$` (text ids, goal keys).
    static func isTextId(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        return (1...40).contains(bytes.count) && bytes.allSatisfy { isLower($0) || isDigit($0) || $0 == UInt8(ascii: "_") }
    }

    /// `^[A-Za-z0-9_-]{1,40}$` (block and slide ids).
    static func isBlockId(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        return (1...40).contains(bytes.count)
            && bytes.allSatisfy { isAlphanumeric($0) || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: "-") }
    }

    /// `^[A-Za-z0-9_.-]{1,120}$` (the app's own translation keys).
    static func isTranslationKey(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        return (1...120).contains(bytes.count) && bytes.allSatisfy {
            isAlphanumeric($0) || $0 == UInt8(ascii: "_") || $0 == UInt8(ascii: ".") || $0 == UInt8(ascii: "-")
        }
    }

    /// 64 lowercase hexadecimal characters.
    static func isSha256(_ text: String) -> Bool {
        let bytes = Array(text.utf8)
        return bytes.count == 64 && bytes.allSatisfy { isDigit($0) || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains($0) }
    }
}
