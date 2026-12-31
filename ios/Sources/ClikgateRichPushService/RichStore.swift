import Foundation

/// Reads of JSON objects, each in one place (a cast written out where it is used costs its code every time).
@_spi(ClikgateRichPush) public enum J {
    @inline(never) public static func s(_ object: [String: Any]?, _ key: String) -> String? { object?[key] as? String }
    @inline(never) public static func o(_ object: [String: Any]?, _ key: String) -> [String: Any]? { object?[key] as? [String: Any] }
    @inline(never) public static func l(_ object: [String: Any]?, _ key: String) -> [[String: Any]] { (object?[key] as? [[String: Any]]) ?? [] }
    /// A whole number, from a JSON number.
    @inline(never) public static func i(_ object: [String: Any]?, _ key: String) -> Int? { (object?[key] as? NSNumber)?.intValue }
    @inline(never) public static func d(_ object: [String: Any]?, _ key: String) -> Double? { (object?[key] as? NSNumber)?.doubleValue }
    /// The bytes of a text.
    @inline(never) public static func bytes(_ text: String) -> Data { text.data(using: .utf8) ?? Data() }
}

/// What the app and its two notification extensions share: a folder in the app group's container. The app writes
/// what the extensions need to ask Clikgate for a design (`config.json`); the service extension keeps the designs
/// and pictures it fetched, what it drew for each notification (for the expanded view, the buttons and the
/// clean-up) and the events the app sends on. No name, contact or ID of the person is kept; a drawn notification's
/// record holds its title and text as they were shown (an amount can be in them) for up to seven days, in a folder
/// that is left out of backups and never sent anywhere.
@_spi(ClikgateRichPush) public struct RichStore: Sendable {
    /// The Info.plist key (app and extensions) that names the app group.
    public static let groupKey = "ClikgateAppGroup"
    static let maxDesigns = 20, maxShown = 30, maxEvents = 100
    /// A notification's record and a waiting event are kept seven days.
    public static let keptSeconds = 604_800.0

    public let root: URL

    /// The folder of the app group named in the bundle's Info.plist; nil when there is none or it can't be opened.
    public init?(bundle: Bundle = .main, group: String? = nil) {
        guard let group = group ?? (bundle.object(forInfoDictionaryKey: Self.groupKey) as? String), !group.isEmpty,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        self.init(root: container.appendingPathComponent("Clikgate/rich", isDirectory: true))
    }

    public init(root: URL) {
        self.root = root
    }

    public func file(_ folder: String, _ name: String) -> URL {
        root.appendingPathComponent(folder, isDirectory: true).appendingPathComponent(name)
    }

    public func read(_ file: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Writes `data` whole or not at all, readable while the phone is locked (a push arrives then too). A folder
    /// that holds more than `keep` files afterwards loses its oldest.
    @discardableResult
    public func write(_ data: Data, _ file: URL, keep: Int = 0) -> Bool {
        var dir = file.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // Not for another phone: nothing of it comes back from a backup
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? dir.setResourceValues(values)
        }
        guard (try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil else { return false }
        if keep > 0 { trim(dir, keep: keep) }
        return true
    }

    @discardableResult
    public func write(_ object: [String: Any], _ file: URL, keep: Int = 0) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        return write(data, file, keep: keep)
    }

    /// The files of `dir`, in no order.
    public func files(_ dir: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    }

    /// When `file` was written (now, for one that can't be asked).
    public static func date(_ file: URL) -> Date {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date) ?? Date()
    }

    /// Leaves `dir` its `keep` newest files.
    func trim(_ dir: URL, keep: Int) {
        var all = files(dir)
        while all.count > keep {
            var oldest = 0
            for index in all.indices where Self.date(all[index]) < Self.date(all[oldest]) { oldest = index }
            try? FileManager.default.removeItem(at: all.remove(at: oldest))
        }
    }

    // MARK: What the app wrote

    /// The SDK key, the API's address, the installation, the organisation's public keys, the app's identifier and
    /// its languages; nil until the app has written them (or after the person opted out).
    var config: [String: Any]? { read(file("", "config.json")) }

    // MARK: Revoked keys

    /// Kept for good: a revoked key's signature never counts again.
    func isRevoked(_ keyId: String) -> Bool {
        FileManager.default.fileExists(atPath: file("revoked", keyId).path)
    }

    func revoke(_ keyId: String) {
        write(Data(), file("revoked", keyId))
    }

    // MARK: Designs and pictures

    /// A file name can only be made of an ID's own characters (`dash`: a button's or slide's ID, which may have `-`).
    public static func safe(_ id: String, dash: Bool = false) -> Bool {
        !id.isEmpty && id.utf8.count <= 80 && id.utf8.allSatisfy {
            ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 95 || (dash && $0 == 45)
        }
    }

    public func design(_ id: String, _ version: Int, _ variant: String?) -> URL {
        file("designs", "\(id).\(version).\(variant ?? "-").json")
    }

    public func asset(_ sha256: String) -> URL { file("assets", sha256) }

    // MARK: What was drawn

    public func shown(_ group: String) -> URL { file("shown", group + ".json") }

    // MARK: Events

    /// Keeps one event for the app (or this extension) to send: IDs Clikgate made, fixed words and the time.
    /// `once`: what makes a repeat of it the same event. Each names the notification's group, which is how Clikgate
    /// knows where a push was shown when the time comes to clean it up.
    public func addEvent(_ type: String, _ push: [String: Any], once: String, extra: [String: Any] = [:], now: Date = Date()) {
        guard let delivery = J.s(push, "d"), let design = J.s(push, "m") else { return }
        let id = RichSigning.hex(RichSigning.sha256(J.bytes(type + "|" + delivery + "|" + once)).prefix(16))
        var event: [String: Any] = ["event_id": id, "type": type, "delivery_id": delivery, "design_id": design,
                                    "version": (J.i(push, "v")) ?? 0, "at": Self.stamp(now)]
        // (`va`: a drawn notification's record, whose `a` is its buttons)
        event["variant"] = J.s(push, "va") ?? J.s(push, "a")
        event["group"] = J.s(push, "g")
        for (key, value) in extra { event[key] = value }
        write(event, file("events", id + ".json"), keep: Self.maxEvents)
    }

    static func stamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }
}
