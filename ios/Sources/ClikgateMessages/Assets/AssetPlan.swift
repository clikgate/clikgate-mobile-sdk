import Foundation

/// One image a message in the manifest needs, with what decides when to fetch it.
struct MsgAssetNeed: Sendable {
    var ref: MsgAssetRef
    var messageId: String
    /// The message may show now (inside its schedule).
    var isLive: Bool
    /// When a scheduled message starts (nil for live ones).
    var startsAt: Date?
    /// Higher first: 3 high, 2 normal, 1 low.
    var priority: Int
    /// When this phone first saw the need (so "wait for Wi-Fi" has an end).
    var firstSeen: Date
}

/// The network as far as downloads care. Read from the system's path monitor; no permission is needed.
struct MsgNetwork: Sendable {
    var isOnline = true
    /// Mobile data or a personal hotspot.
    var isMetered = false
    /// The person switched Low Data Mode on.
    var isLowData = false

    static let wifi = MsgNetwork()
}

/// When to download which image. Pure decisions; the loader acts on them.
///
/// - Images are fetched in the background as soon as a manifest lists them, never when a message is about to
///   show. Small ones (up to 100 KB) on any network. Larger ones wait for Wi-Fi: two minutes for a message that
///   is live now, and until 24 hours before the start for one scheduled later (messages starting within three
///   days are in the manifest, so their images are ready the moment they begin). The same on every platform.
/// - Nothing is downloaded while the phone is almost out of space or offline.
/// - Live messages come first, by priority; then scheduled ones, soonest first.
enum MsgAssetPlan {
    enum Decision: Equatable, Sendable {
        case now
        case waitForWifi
        case waitForSpace
        case offline
    }

    static let meteredGraceSeconds: Double = 2 * 60
    static let prefetchAnyNetworkSeconds: Double = 24 * 60 * 60

    static func decide(_ need: MsgAssetNeed, network: MsgNetwork, freeBytes: Int64?, now: Date) -> Decision {
        if !network.isOnline { return .offline }
        if let free = freeBytes, free < MsgLimits.lowStorageBytes { return .waitForSpace }
        if need.ref.bytes <= MsgLimits.largeAssetBytes { return .now }
        if !network.isMetered && !network.isLowData { return .now }
        let startsIn = need.isLive ? 0 : (need.startsAt?.timeIntervalSince(now) ?? 0)
        if startsIn > prefetchAnyNetworkSeconds { return .waitForWifi }
        // Live (or about to be): give Wi-Fi a short chance, counted from when the image was first needed, or from
        // when the message came close to its start
        let since = need.isLive ? need.firstSeen : max(need.firstSeen, (need.startsAt ?? now).addingTimeInterval(-prefetchAnyNetworkSeconds))
        return now.timeIntervalSince(since) >= meteredGraceSeconds ? .now : .waitForWifi
    }

    /// Download order: live before scheduled, higher priority first, then the soonest start; one entry per file.
    static func order(_ needs: [MsgAssetNeed]) -> [MsgAssetNeed] {
        var best: [String: MsgAssetNeed] = [:]
        for need in needs {
            if let have = best[need.ref.sha256], !comesBefore(need, have) { continue }
            best[need.ref.sha256] = need
        }
        return best.values.sorted { a, b in
            comesBefore(a, b) || (!comesBefore(b, a) && a.ref.sha256 < b.ref.sha256)
        }
    }

    private static func comesBefore(_ a: MsgAssetNeed, _ b: MsgAssetNeed) -> Bool {
        if a.isLive != b.isLive { return a.isLive }
        if a.priority != b.priority { return a.priority > b.priority }
        return (a.startsAt ?? .distantPast) < (b.startsAt ?? .distantPast)
    }
}

/// Fetches one image file. The live one uses URLSession; tests use a fake.
protocol MsgAssetFetching: Sendable {
    /// Calls back on any thread with the bytes, or nil when the download failed or was refused.
    func fetch(_ ref: MsgAssetRef, completion: @escaping @Sendable (Data?) -> Void)
}

/// Downloads what a manifest needs into the store, in the background.
///
/// Every file is checked against its size and checksum before it is kept; a wrong file is dropped and tried again
/// at the next manifest check. A message becomes eligible only once all its files are in the store, which the
/// store's ``MsgAssetStore/isReady(_:)`` answers.
final class MsgAssetLoader: @unchecked Sendable {
    private let store: MsgAssetStore
    private let fetcher: MsgAssetFetching
    private let queue: MsgWorkQueue
    private let gate: MsgGate
    private let lock = NSLock()
    private var inFlight = Set<String>()

    init(store: MsgAssetStore, fetcher: MsgAssetFetching, queue: MsgWorkQueue, gate: MsgGate) {
        self.store = store
        self.fetcher = fetcher
        self.queue = queue
        self.gate = gate
    }

    /// Brings the store in line with a verified manifest: marks the live files, removes what nothing uses any
    /// more, and downloads what is missing and due. `done` is called on the work queue each time a file was
    /// stored (so eligibility can be worked out again) with that file's checksum.
    func sync(_ needs: [MsgAssetNeed], network: MsgNetwork, now: Date = Date(),
              stored: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in
            store.setLive(Set(needs.filter { $0.isLive }.map { $0.ref.sha256 }))
            store.keepOnly(Set(needs.map { $0.ref.sha256 }))
            guard gate.mayDownload else { return }
            let free = store.freeSpace
            for need in MsgAssetPlan.order(needs) {
                guard (try? store.verifiedFile(need.ref)) == nil,
                      MsgAssetPlan.decide(need, network: network, freeBytes: free, now: now) == .now,
                      claim(need.ref.sha256) else { continue }
                fetcher.fetch(need.ref) { [self] data in
                    queue.async { [self] in
                        release(need.ref.sha256)
                        guard let data = data, gate.mayDownload else { return }
                        let outcome = store.store(data, as: need.ref)
                        if outcome == .stored || outcome == .alreadyStored { stored(need.ref.sha256) }
                    }
                }
            }
        }
    }

    private func claim(_ sha256: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return inFlight.insert(sha256).inserted
    }

    private func release(_ sha256: String) {
        lock.lock()
        inFlight.remove(sha256)
        lock.unlock()
    }
}
