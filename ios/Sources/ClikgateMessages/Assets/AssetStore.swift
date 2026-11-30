import CryptoKit
import Foundation

enum MsgDigest {
    static func sha256Hex(_ data: Data) -> String {
        let digits = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(64)
        for byte in SHA256.hash(data: data) {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 15)])
        }
        return String(decoding: out, as: UTF8.self)
    }
}

/// One image file a message needs: its checksum (which is also its name on disk) and its size.
struct MsgAssetRef: Hashable, Sendable {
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

    private struct Entry {
        var bytes: Int
        var lastUsed: Double
    }

    let directory: URL
    private let capacity: Int
    private let freeBytes: @Sendable () -> Int64?
    private let now: @Sendable () -> Date
    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var loaded = false
    private var live = Set<String>()
    private var verified = Set<String>()
    private var dirty = false

    init(directory: URL, capacity: Int = MsgLimits.assetStoreBytes,
         freeBytes: @escaping @Sendable () -> Int64? = { nil },
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        self.capacity = capacity
        self.freeBytes = freeBytes
        self.now = now
    }

    /// `<the app's Caches>/com.clikgate.messages/assets`.
    static func defaultDirectory() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return caches.appendingPathComponent("com.clikgate.messages", isDirectory: true)
            .appendingPathComponent("assets", isDirectory: true)
    }

    /// Free space for new files on the volume that holds `directory`, or nil when it can't be read.
    static func volumeFreeBytes(_ directory: URL) -> Int64? {
        let folder = directory.deletingLastPathComponent().deletingLastPathComponent()
        return (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
    }

    // MARK: Reading

    /// True when the file is on disk (not yet whether its checksum still holds; see ``isReady(_:)``).
    func has(_ sha256: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        loadLocked()
        return entries[sha256] != nil
    }

    var totalBytes: Int {
        lock.lock(); defer { lock.unlock() }
        loadLocked()
        return entries.values.reduce(0) { $0 + $1.bytes }
    }

    var storedChecksums: Set<String> {
        lock.lock(); defer { lock.unlock() }
        loadLocked()
        return Set(entries.keys)
    }

    func fileURL(_ sha256: String) -> URL { directory.appendingPathComponent(sha256) }

    /// Free space on the phone for new files, or nil when it can't be read.
    var freeSpace: Int64? { freeBytes() }

    /// The file for `ref`, stored and still matching its checksum. Throws `asset_missing` when it isn't on disk
    /// and `asset_corrupt` when it no longer matches (the file is then deleted, to be fetched again).
    func verifiedFile(_ ref: MsgAssetRef) throws -> URL {
        try MsgFault.hit(.assetRead)
        lock.lock(); defer { lock.unlock() }
        loadLocked()
        guard entries[ref.sha256] != nil else { throw MsgSkipReason.assetMissing }
        let url = fileURL(ref.sha256)
        if !verified.contains(ref.sha256) {
            // Read into memory, never mapped: a mapped file that changes underneath would stop the app
            guard var data = try? Data(contentsOf: url) else {
                forgetLocked(ref.sha256)   // the system cleared the cache
                throw MsgSkipReason.assetMissing
            }
            if MsgFault.shouldCorrupt(.assetRead), !data.isEmpty {
                var bytes = [UInt8](data)
                bytes[0] ^= 0xFF
                data = Data(bytes)
            }
            guard data.count == ref.bytes, MsgDigest.sha256Hex(data) == ref.sha256 else {
                try? FileManager.default.removeItem(at: url)
                forgetLocked(ref.sha256)
                throw MsgSkipReason.assetCorrupt
            }
            verified.insert(ref.sha256)
        } else if !FileManager.default.fileExists(atPath: url.path) {
            forgetLocked(ref.sha256)
            throw MsgSkipReason.assetMissing
        }
        entries[ref.sha256]?.lastUsed = now().timeIntervalSince1970
        dirty = true
        return url
    }

    /// The asset gate: true only when every file is stored and matches its checksum. A message whose files
    /// aren't all ready is never shown, in whole or in part.
    func isReady(_ refs: [MsgAssetRef]) -> Bool {
        for ref in refs where (try? verifiedFile(ref)) == nil { return false }
        return true
    }

    /// The files of `refs` that still have to be downloaded.
    func missing(_ refs: [MsgAssetRef]) -> [MsgAssetRef] {
        var seen = Set<String>()
        return refs.filter { seen.insert($0.sha256).inserted && (try? verifiedFile($0)) == nil }
    }

    // MARK: Writing

    /// Stores downloaded bytes for `ref` after checking their size and checksum.
    func store(_ data: Data, as ref: MsgAssetRef) -> Outcome {
        do { try MsgFault.hit(.assetWrite) } catch { return .failed }
        guard data.count == ref.bytes, MsgDigest.sha256Hex(data) == ref.sha256 else { return .mismatch }
        lock.lock(); defer { lock.unlock() }
        loadLocked()
        if entries[ref.sha256] != nil, FileManager.default.fileExists(atPath: fileURL(ref.sha256).path) {
            return .alreadyStored
        }
        if let free = freeBytes(), free < MsgLimits.lowStorageBytes { return .lowStorage }
        guard makeRoomLocked(for: ref.bytes) else { return .full }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL(ref.sha256), options: .atomic)
        } catch {
            return .failed
        }
        entries[ref.sha256] = Entry(bytes: ref.bytes, lastUsed: now().timeIntervalSince1970)
        verified.insert(ref.sha256)
        saveLocked()
        return .stored
    }

    /// The files of messages that are live now: never removed to make room.
    func setLive(_ checksums: Set<String>) {
        lock.lock()
        live = checksums
        lock.unlock()
    }

    /// Deletes every file that no live or scheduled message uses any more.
    func keepOnly(_ referenced: Set<String>) {
        lock.lock(); defer { lock.unlock() }
        loadLocked()
        for sha in Array(entries.keys) where !referenced.contains(sha) {
            try? FileManager.default.removeItem(at: fileURL(sha))
            forgetLocked(sha)
        }
        saveLocked()
    }

    /// Deletes everything (the "Clear cache" debug option).
    func removeAll() {
        lock.lock(); defer { lock.unlock() }
        try? FileManager.default.removeItem(at: directory)
        entries.removeAll()
        verified.removeAll()
        loaded = true
        dirty = false
    }

    /// Writes the last-use times, if they changed. Call when the app goes to the background.
    func flush() {
        lock.lock(); defer { lock.unlock() }
        if dirty { saveLocked() }
    }

    // MARK: Private

    /// Frees space for `bytes` by removing the least recently used files that no live message needs.
    private func makeRoomLocked(for bytes: Int) -> Bool {
        var total = entries.values.reduce(0) { $0 + $1.bytes }
        if total + bytes <= capacity { return true }
        let removable = entries.filter { !live.contains($0.key) }.sorted { $0.value.lastUsed < $1.value.lastUsed }
        for (sha, entry) in removable {
            try? FileManager.default.removeItem(at: fileURL(sha))
            forgetLocked(sha)
            total -= entry.bytes
            if total + bytes <= capacity { return true }
        }
        return total + bytes <= capacity
    }

    private func forgetLocked(_ sha256: String) {
        entries[sha256] = nil
        verified.remove(sha256)
        dirty = true
    }

    private var indexURL: URL { directory.appendingPathComponent("index.json") }

    /// Reads the index; when it is missing or unreadable, lists the folder instead (names and sizes only).
    private func loadLocked() {
        guard !loaded else { return }
        loaded = true
        if let data = try? Data(contentsOf: indexURL),
           let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: [String: Any]] {
            for (sha, item) in saved where MsgPattern.isSha256(sha) {
                guard let bytes = item["b"] as? Int, bytes > 0, bytes <= MsgLimits.maxAssetBytes else { continue }
                entries[sha] = Entry(bytes: bytes, lastUsed: (item["u"] as? Double) ?? 0)
            }
            return
        }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where MsgPattern.isSha256(name) {
            let size = (try? fileURL(name).resourceValues(forKeys: [.fileSizeKey]))?.fileSize
            if let size = size, size > 0, size <= MsgLimits.maxAssetBytes {
                entries[name] = Entry(bytes: size, lastUsed: 0)
            } else {
                try? FileManager.default.removeItem(at: fileURL(name))
            }
        }
        dirty = !entries.isEmpty
    }

    private func saveLocked() {
        dirty = false
        var out: [String: [String: Any]] = [:]
        for (sha, entry) in entries { out[sha] = ["b": entry.bytes, "u": entry.lastUsed] }
        guard let data = try? JSONSerialization.data(withJSONObject: out) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: indexURL, options: .atomic)
    }
}
