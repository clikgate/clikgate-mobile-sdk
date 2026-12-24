import CryptoKit
import Foundation

enum MsgDigest {
    static func sha256(_ data: Data) -> Data {
        SHA256.hash(data: data).withUnsafeBytes { b in b.baseAddress.map { Data(bytes: $0, count: b.count) } ?? Data() }
    }

    static func sha256Hex(_ data: Data) -> String {
        var out = ""
        for byte in sha256(data) { out += String(format: "%02x", byte) }
        return out
    }
}

/// One image file a message needs: its checksum (which is also its name on disk) and its size.
struct MsgAssetRef: Equatable, Sendable {
    let sha256: String
    let bytes: Int

    /// Nil unless the checksum is 64 lowercase hex characters and the size is within the limit.
    init?(sha256: String, bytes: Int) {
        guard MsgPattern.isSha256(sha256), bytes > 0, bytes <= MsgLimits.maxAssetBytes else { return nil }
        self.sha256 = sha256
        self.bytes = bytes
    }
}

/// The images of in-app messages, on the phone's disk.
///
/// - **Stored by checksum.** A file's name is the SHA-256 of its bytes, so the same image used by several
///   messages, slides or versions is stored and downloaded once, and a text-only edit downloads nothing.
/// - **Checked twice.** Nothing is written unless its size and checksum match what the manifest said; and the
///   first time a file is used in a session it is hashed again. A file that no longer matches is deleted and
///   downloaded again.
/// - **In the app's cache folder**, so it survives restarts and app updates, and the system may clear it. A
///   missing file simply isn't ready; it is fetched again.
/// - **At most 10 MB.** To make room, the least recently used file that no live message needs goes first. Files of
///   messages that are live now are never removed to make room; if they alone fill the store, a new message
///   waits.
/// - **Low storage.** With less than 50 MB free on the phone, nothing new is written; what is stored stays.
///
/// All calls do file work and belong on the message work queue. The index holds sizes and last-use times; the
/// store never reads file dates.
final class MsgAssetStore: @unchecked Sendable {
    enum Outcome: Equatable, Sendable {
        case stored
        case alreadyStored
        /// The bytes don't match the size or checksum the manifest gave. Nothing was written.
        case mismatch
        /// The phone is almost out of space. Try again later.
        case lowStorage
        /// Files of live messages fill the store.
        case full
        case failed
    }

    /// One stored file. `used` is when it was last shown (seconds since 1970; 0 when not known).
    private final class Item {
        let sha256: String
        let bytes: Int
        var used: Double
        /// Hashed again in this session and found right.
        var verified = false

        init(_ sha256: String, _ bytes: Int, _ used: Double) {
            self.sha256 = sha256
            self.bytes = bytes
            self.used = used
        }
    }

    let directory: URL
    private let capacity: Int
    private let freeBytes: @Sendable () -> Int64?
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var items = ContiguousArray<Item>()
    private var loaded = false
    private var live: [String] = []
    private var dirty = false

    init(directory: URL, capacity: Int = MsgLimits.assetStoreBytes,
         freeBytes: @escaping @Sendable () -> Int64? = { nil },
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.capacity = capacity
        self.freeBytes = freeBytes
        self.now = now
    }

    /// `Library/Caches/com.clikgate.messages/assets` in the app's own container.
    static func defaultDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return caches.appendingPathComponent("com.clikgate.messages/assets", isDirectory: true)
    }

    /// The free space of the volume the store is on (the system's "important usage" figure).
    static func volumeFreeBytes(_ directory: URL) -> Int64? {
        number(directory.deletingLastPathComponent().deletingLastPathComponent(), .volumeAvailableCapacityForImportantUsageKey)?.int64Value
    }

    /// One number the system keeps about a file or its volume.
    private static func number(_ url: URL, _ key: URLResourceKey) -> NSNumber? {
        var value: AnyObject?
        try? (url as NSURL).getResourceValue(&value, forKey: key)
        return value as? NSNumber
    }

    // MARK: Reading

    func has(_ sha256: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return itemLocked(sha256) != nil
    }

    var totalBytes: Int {
        lock.lock(); defer { lock.unlock() }
        loadLocked()
        return totalLocked()
    }

    /// The checksums of the files in the store.
    var storedChecksums: [String] {
        lock.lock(); defer { lock.unlock() }
        loadLocked()
        return items.map { $0.sha256 }
    }

    func fileURL(_ sha256: String) -> URL { directory.appendingPathComponent(sha256) }

    var freeSpace: Int64? { freeBytes() }

    /// The file for `ref`, checked. Throws `asset_missing` when it isn't stored (or the system cleared the cache)
    /// and `asset_corrupt` when it no longer matches (the file is then deleted, to be fetched again).
    func verifiedFile(_ ref: MsgAssetRef) throws -> URL {
        try MsgFault.hit(.assetRead)
        lock.lock(); defer { lock.unlock() }
        guard let item = itemLocked(ref.sha256) else { throw MsgSkipReason.assetMissing }
        let url = fileURL(ref.sha256)
        if item.verified {
            if !FileManager.default.fileExists(atPath: url.path) { throw forgetLocked(item, .assetMissing) }
        } else {
            // Read into memory, never mapped: a mapped file that changes underneath would stop the app
            guard var data = try? Data(contentsOf: url) else { throw forgetLocked(item, .assetMissing) }   // the system cleared the cache
            if MsgFault.shouldCorrupt(.assetRead), !data.isEmpty { data[data.startIndex] ^= 0xFF }
            guard data.count == ref.bytes, MsgDigest.sha256Hex(data) == ref.sha256 else {
                try? FileManager.default.removeItem(at: url)
                throw forgetLocked(item, .assetCorrupt)
            }
            item.verified = true
        }
        item.used = now().timeIntervalSince1970
        dirty = true
        return url
    }

    /// True when every file is stored and matches. This is what makes a message eligible.
    func isReady(_ refs: [MsgAssetRef]) -> Bool {
        for ref in refs where (try? verifiedFile(ref)) == nil { return false }
        return true
    }

    /// The files of `refs` that still have to be downloaded, each once.
    func missing(_ refs: [MsgAssetRef]) -> [MsgAssetRef] {
        var out: [MsgAssetRef] = []
        for ref in refs where !out.contains(ref) && (try? verifiedFile(ref)) == nil { out.append(ref) }
        return out
    }

    // MARK: Writing

    /// Stores downloaded bytes after checking them against the size and checksum the manifest gave.
    func store(_ data: Data, as ref: MsgAssetRef) -> Outcome {
        do { try MsgFault.hit(.assetWrite) } catch { return .failed }
        guard data.count == ref.bytes, MsgDigest.sha256Hex(data) == ref.sha256 else { return .mismatch }
        lock.lock(); defer { lock.unlock() }
        let url = fileURL(ref.sha256)
        if itemLocked(ref.sha256) != nil, FileManager.default.fileExists(atPath: url.path) { return .alreadyStored }
        if let free = freeBytes(), free < MsgLimits.lowStorageBytes { return .lowStorage }
        guard makeRoomLocked(for: ref.bytes) else { return .full }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            return .failed
        }
        dropLocked(ref.sha256)
        let item = Item(ref.sha256, ref.bytes, now().timeIntervalSince1970)
        item.verified = true
        items.append(item)
        saveLocked()
        return .stored
    }

    /// The files messages that are live now need. They are never removed to make room.
    func setLive(_ checksums: [String]) {
        lock.lock()
        live = checksums
        lock.unlock()
    }

    /// Deletes every file that no message in the manifest uses any more.
    func keepOnly(_ referenced: [String]) {
        lock.lock(); defer { lock.unlock() }
        loadLocked()
        for item in items where !referenced.has(item.sha256) { removeLocked(item) }
        saveLocked()
    }

    /// "Clear cache" in the debug options: removes every stored image.
    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: directory)
        items.removeAll()
        loaded = true
        dirty = false
    }

    /// Writes last-use times that changed since the last write (called when the app goes to the background).
    func flush() {
        lock.lock(); defer { lock.unlock() }
        if dirty { saveLocked() }
    }

    // MARK: Private

    private func itemLocked(_ sha256: String) -> Item? {
        loadLocked()
        return items.first { $0.sha256 == sha256 }
    }

    private func totalLocked() -> Int {
        var total = 0
        for item in items { total += item.bytes }
        return total
    }

    /// Removes the least recently used files that no live message needs until `bytes` more fit.
    private func makeRoomLocked(for bytes: Int) -> Bool {
        while totalLocked() + bytes > capacity {
            var oldest: Item?
            for item in items where !live.has(item.sha256) && item.used < oldest?.used ?? .infinity { oldest = item }
            guard let item = oldest else { return false }
            removeLocked(item)
        }
        return true
    }

    private func removeLocked(_ item: Item) {
        try? FileManager.default.removeItem(at: fileURL(item.sha256))
        dropLocked(item.sha256)
    }

    /// Forgets a file that is gone or wrong and hands back the reason to throw.
    private func forgetLocked(_ item: Item, _ reason: MsgSkipReason) -> MsgSkipReason {
        dropLocked(item.sha256)
        return reason
    }

    private func dropLocked(_ sha256: String) {
        var kept = ContiguousArray<Item>()
        for item in items where item.sha256 != sha256 { kept.append(item) }
        items = kept
        dirty = true
    }

    /// One line for each file: its checksum, its size and when it was last used.
    private var indexURL: URL { directory.appendingPathComponent("index.txt") }

    /// The index (sizes and last-use times), or, when it is lost, what the folder holds.
    private func loadLocked() {
        guard !loaded else { return }
        loaded = true
        if let saved = try? String(contentsOf: indexURL, encoding: .utf8) {
            for line in saved.components(separatedBy: "\n") {
                let parts = line.components(separatedBy: " ")
                if parts.count == 3, let bytes = Double(parts[1]), let used = Double(parts[2]) { addLocked(parts[0], bytes, used) }
            }
            return
        }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where MsgPattern.isSha256(name) {
            let size = Self.number(fileURL(name), .fileSizeKey)?.doubleValue ?? 0
            if !addLocked(name, size, 0) { try? FileManager.default.removeItem(at: fileURL(name)) }
        }
        dirty = !items.isEmpty
    }

    /// Puts a file on the list, once, when its name and its size can be an image's. False when they can't.
    @discardableResult
    private func addLocked(_ sha256: String, _ bytes: Double, _ used: Double) -> Bool {
        guard MsgPattern.isSha256(sha256), bytes >= 1, bytes <= Double(MsgLimits.maxAssetBytes) else { return false }
        for item in items where item.sha256 == sha256 { return true }
        items.append(Item(sha256, Int(bytes), used))
        return true
    }

    private func saveLocked() {
        dirty = false
        var out = ""
        for item in items { out += item.sha256 + " " + item.bytes.description + " " + item.used.description + "\n" }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? out.write(to: indexURL, atomically: true, encoding: .utf8)
    }
}
