import Foundation

/// One image a message in the manifest needs, with what decides when to fetch it.
final class MsgAssetNeed: @unchecked Sendable {
    let ref: MsgAssetRef
    let messageId: String
    /// The message may show now (inside its schedule).
    let isLive: Bool
    /// When a scheduled message starts (nil for live ones).
    let startsAt: Date?
    /// Higher first: 3 high, 2 normal, 1 low.
    let priority: Int
    /// When this phone first saw the need (so "wait for Wi-Fi" has an end).
    let firstSeen: Date

    init(ref: MsgAssetRef, messageId: String, isLive: Bool, startsAt: Date?, priority: Int, firstSeen: Date) {
        self.ref = ref
        self.messageId = messageId
        self.isLive = isLive
        self.startsAt = startsAt
        self.priority = priority
        self.firstSeen = firstSeen
    }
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
    enum Decision: Sendable {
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

    /// Download order: live before scheduled, higher priority first, then the soonest start; one entry per file
    /// (the most urgent need of it).
    static func order(_ needs: ContiguousArray<MsgAssetNeed>) -> ContiguousArray<MsgAssetNeed> {
        var out = ContiguousArray<MsgAssetNeed>()
        for need in needs {
            if let same = out.firstIndex(where: { $0.ref.sha256 == need.ref.sha256 }) {
                guard comesBefore(need, out[same]) else { continue }
                out.remove(at: same)
            }
            var place = 0
            while place < out.count, !comesBefore(need, out[place]) { place += 1 }
            out.append(need)
            var move = out.count - 1
            while move > place {
                out[move] = out[move - 1]
                move -= 1
            }
            out[place] = need
        }
        return out
    }

    /// Live first, then the higher priority, then the sooner start, then the checksum (so the order is always the
    /// same).
    private static func comesBefore(_ a: MsgAssetNeed, _ b: MsgAssetNeed) -> Bool {
        if a.isLive != b.isLive { return a.isLive }
        if a.priority != b.priority { return a.priority > b.priority }
        // A message without a start comes before any that has one
        let left = a.startsAt?.timeIntervalSince1970 ?? -.infinity, right = b.startsAt?.timeIntervalSince1970 ?? -.infinity
        return left != right ? left < right : a.ref.sha256 < b.ref.sha256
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
    private var inFlight: [String] = []

    init(store: MsgAssetStore, fetcher: MsgAssetFetching, queue: MsgWorkQueue, gate: MsgGate) {
        self.store = store
        self.fetcher = fetcher
        self.queue = queue
        self.gate = gate
    }

    /// Brings the store in line with a verified manifest: marks the live files, removes what nothing uses any
    /// more, and downloads what is missing and due. `done` is called on the work queue each time a file was
    /// stored (so eligibility can be worked out again) with that file's checksum.
    func sync(_ needs: ContiguousArray<MsgAssetNeed>, network: MsgNetwork, now: Date = Date(),
              stored: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in
            var all: [String] = [], live: [String] = []
            for need in needs {
                all.append(need.ref.sha256)
                if need.isLive { live.append(need.ref.sha256) }
            }
            store.setLive(live)
            store.keepOnly(all)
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
        if inFlight.has(sha256) { return false }
        inFlight.append(sha256)
        return true
    }

    private func release(_ sha256: String) {
        lock.lock()
        if let index = inFlight.firstIndex(of: sha256) { inFlight.remove(at: index) }
        lock.unlock()
    }
}
