import Foundation

/// The module's small state files (manifest, events, limits): JSON, read whole and written atomically.
enum MsgFile {
    /// The JSON value in `url`, or nil when there is none or it can't be read.
    @inline(never)
    static func read(_ url: URL?) -> Any? {
        guard let url = url, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    /// Writes `value` as JSON to `url` (its folder is made when missing). Quietly does nothing when it can't.
    @inline(never)
    static func write(_ value: Any, to url: URL?) {
        guard let url = url, let data = try? JSONSerialization.data(withJSONObject: value) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}
