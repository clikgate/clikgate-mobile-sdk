import Foundation

/// The module's small state files (manifest, events, limits): JSON, read whole and written atomically.
enum MsgFile {
    /// The JSON value in `url`, or nil when there is none or it can't be read.
    @inline(never)
    static func read(_ url: URL?) -> Any? {
        guard let url = url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    /// The JSON object in `data`, or nil when it isn't one.
    @inline(never)
    static func object(_ data: Data?) -> [String: Any]? {
        guard let data = data else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// `value` as JSON, or nil when it can't be written as that (a value that isn't an object or a list would raise
    /// an Objective-C exception, which `try?` doesn't catch).
    @inline(never)
    static func data(_ value: Any) -> Data? {
        JSONSerialization.isValidJSONObject(value) ? try? JSONSerialization.data(withJSONObject: value) : nil
    }

    /// Writes `value` as JSON to `url` (its folder is made when missing): whole, in place of the old file. False
    /// when it couldn't (nothing else happens then).
    @inline(never)
    @discardableResult
    static func write(_ value: Any, to url: URL?) -> Bool {
        guard let url = url, let data = data(value) else { return false }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? data.write(to: url, options: .atomic)) != nil
    }
}

extension Array where Element == String {
    /// True when `item` is in the list: one function for every list of strings, instead of a copy of the standard
    /// `contains` with its closure at each call.
    @inline(never)
    func has(_ item: String) -> Bool {
        for element in self where element == item { return true }
        return false
    }
}

extension Dictionary where Key == String, Value == Any {
    /// The value of `key`: one function for every lookup in decoded JSON, instead of the lookup's code at each.
    @inline(never)
    func at(_ key: String) -> Any? { self[key] }
}

extension String {
    /// The first `count` characters (one function for every cut, instead of the standard `prefix` at each).
    @inline(never)
    func cut(_ count: Int) -> String { String(prefix(count)) }
}
