import Foundation

/// What the app and its two notification extensions share: a folder in the app group's container. The app writes
/// what the extensions need to ask Clikgate for a design (`config.json`); the service extension keeps the designs
/// and pictures it fetched, what it drew for each notification (for the expanded view, the buttons and the
/// clean-up) and the events the app sends on. Nothing here names the person.
struct RichStore {
    /// The Info.plist key (app and extensions) that names the app group.
    static let groupKey = "ClikgateAppGroup"
    static let maxDesigns = 20, maxShown = 30, maxEvents = 100
    /// A notification's record and a waiting event are kept seven days.
    static let keptSeconds = 604_800.0

    let root: URL

    /// The folder of the app group named in the bundle's Info.plist; nil when there is none or it can't be opened.
    init?(bundle: Bundle = .main) {
        guard let group = bundle.object(forInfoDictionaryKey: Self.groupKey) as? String, !group.isEmpty,
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        self.init(root: container.appendingPathComponent("Clikgate/rich", isDirectory: true))
    }

    init(root: URL) {
        self.root = root
    }

    func file(_ folder: String, _ name: String) -> URL {
        root.appendingPathComponent(folder, isDirectory: true).appendingPathComponent(name)
    }

    func read(_ file: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Writes `data` whole or not at all, readable while the phone is locked (a push arrives then too). A folder
    /// that holds more than `keep` files afterwards loses its oldest.
    @discardableResult
    func write(_ data: Data, _ file: URL, keep: Int = 0) -> Bool {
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
    func write(_ object: [String: Any], _ file: URL, keep: Int = 0) -> Bool {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return false }
        return write(data, file, keep: keep)
    }

    /// The files of `dir`, oldest first.
    func files(_ dir: URL) -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let all = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? []
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? .distantPast }
        return all.sorted { date($0) < date($1) }
    }

    func trim(_ dir: URL, keep: Int) {
        let all = files(dir)
        for old in all.prefix(max(0, all.count - keep)) { try? FileManager.default.removeItem(at: old) }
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

    /// A file name can only be made of an ID's own characters.
    static func safe(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 80 && id.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 95 }
    }

    func design(_ id: String, _ version: Int, _ variant: String?) -> URL {
        file("designs", "\(id).\(version).\(variant ?? "-").json")
    }

    func asset(_ sha256: String) -> URL { file("assets", sha256) }

    // MARK: What was drawn

    func shown(_ group: String) -> URL { file("shown", group + ".json") }

    // MARK: Events

    /// Keeps one event for the app (or this extension) to send: IDs Clikgate made, fixed words and the time.
    /// `once`: what makes a repeat of it the same event.
    func addEvent(_ type: String, _ push: [String: Any], once: String, extra: [String: Any] = [:], now: Date = Date()) {
        guard let delivery = push["d"] as? String, let design = push["m"] as? String else { return }
        let id = RichSigning.hex(RichSigning.sha256(Data((type + "|" + delivery + "|" + once).utf8)).prefix(16))
        var event: [String: Any] = ["event_id": id, "type": type, "delivery_id": delivery, "design_id": design,
                                    "version": (push["v"] as? Int) ?? 0, "at": Self.stamp(now)]
        event["variant"] = push["a"] as? String
        for (key, value) in extra { event[key] = value }
        write(event, file("events", id + ".json"), keep: Self.maxEvents)
    }

    static func stamp(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }
}
