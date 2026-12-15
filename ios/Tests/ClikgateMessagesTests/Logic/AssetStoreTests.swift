import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

final class AssetStoreTests: XCTestCase {
    private var folder: URL!
    private let now = Locked(Date(timeIntervalSince1970: 1_800_000_000))

    override func setUp() {
        super.setUp()
        MsgFault.disarmAll()
        folder = TestFiles.folder(self).appendingPathComponent("assets")
    }

    override func tearDown() {
        MsgFault.disarmAll()
        super.tearDown()
    }

    private func store(capacity: Int = MsgLimits.assetStoreBytes, free: Int64? = nil) -> MsgAssetStore {
        MsgAssetStore(directory: folder, capacity: capacity, freeBytes: { free }, now: { [now] in now.value })
    }

    /// `size` bytes that differ per `seed`, with their reference.
    private func blob(_ seed: UInt8, size: Int = 1_000) -> (data: Data, ref: MsgAssetRef) {
        var data = Data(count: size)
        for index in 0..<size { data[index] = UInt8((index &* 31 &+ Int(seed)) & 0xFF) }
        return (data, MsgAssetRef(sha256: MsgDigest.sha256Hex(data), bytes: size)!)
    }

    func testSha256IsTheStandardOne() {
        XCTAssertEqual(MsgDigest.sha256Hex(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(MsgDigest.sha256Hex(Data()), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    func testAReferenceNeedsARealChecksumAndASizeWithinTheLimit() {
        let sha = MsgDigest.sha256Hex(Data("x".utf8))
        XCTAssertNotNil(MsgAssetRef(sha256: sha, bytes: 1))
        XCTAssertNil(MsgAssetRef(sha256: sha.uppercased(), bytes: 1))
        XCTAssertNil(MsgAssetRef(sha256: "../../etc/passwd", bytes: 1))
        XCTAssertNil(MsgAssetRef(sha256: String(sha.dropLast()), bytes: 1))
        XCTAssertNil(MsgAssetRef(sha256: sha, bytes: 0))
        XCTAssertNil(MsgAssetRef(sha256: sha, bytes: MsgLimits.maxAssetBytes + 1))
    }

    func testNothingIsStoredUnlessSizeAndChecksumMatch() {
        let store = store()
        let (data, ref) = blob(1)
        var wrong = data
        wrong[10] ^= 1
        XCTAssertEqual(store.store(wrong, as: ref), .mismatch)
        XCTAssertEqual(store.store(data.dropLast(), as: ref), .mismatch)
        XCTAssertFalse(store.has(ref.sha256))
        XCTAssertFalse(store.isReady([ref]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(ref.sha256).path))
        XCTAssertEqual(store.store(data, as: ref), .stored)
        XCTAssertTrue(store.isReady([ref]))
        XCTAssertEqual(try Data(contentsOf: store.verifiedFile(ref)), data)
    }

    func testTheSameImageIsStoredOnceAndSurvivesARestart() {
        let (data, ref) = blob(2)
        XCTAssertEqual(store().store(data, as: ref), .stored)
        // A new launch: the file is still there and isn't written again
        let later = store()
        XCTAssertTrue(later.has(ref.sha256))
        XCTAssertEqual(later.store(data, as: ref), .alreadyStored)
        XCTAssertEqual(later.totalBytes, data.count)
        XCTAssertEqual(later.missing([ref, ref]), [])
    }

    func testAMessageIsReadyOnlyWhenEveryImageIs() {
        let store = store()
        let a = blob(3), b = blob(4)
        XCTAssertEqual(store.store(a.data, as: a.ref), .stored)
        XCTAssertFalse(store.isReady([a.ref, b.ref]))
        XCTAssertEqual(store.missing([a.ref, b.ref, b.ref]), [b.ref])
        XCTAssertEqual(store.store(b.data, as: b.ref), .stored)
        XCTAssertTrue(store.isReady([a.ref, b.ref]))
        XCTAssertTrue(store.isReady([]))
    }

    func testAFileThatNoLongerMatchesItsChecksumIsDeletedAndFetchedAgain() throws {
        let (data, ref) = blob(5)
        XCTAssertEqual(store().store(data, as: ref), .stored)
        var damaged = data
        damaged[0] ^= 0xFF
        try damaged.write(to: folder.appendingPathComponent(ref.sha256))
        let later = store()   // a new session checks the file again the first time it is used
        XCTAssertThrowsError(try later.verifiedFile(ref)) { XCTAssertEqual($0 as? MsgSkipReason, .assetCorrupt) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: later.fileURL(ref.sha256).path))
        XCTAssertFalse(later.has(ref.sha256))
        XCTAssertEqual(later.missing([ref]), [ref])
        XCTAssertEqual(later.store(data, as: ref), .stored)
        XCTAssertTrue(later.isReady([ref]))
    }

    func testAFileOfTheWrongSizeIsCorruptToo() throws {
        let (data, ref) = blob(6)
        XCTAssertEqual(store().store(data, as: ref), .stored)
        try data.dropLast(3).write(to: folder.appendingPathComponent(ref.sha256))
        XCTAssertThrowsError(try store().verifiedFile(ref)) { XCTAssertEqual($0 as? MsgSkipReason, .assetCorrupt) }
    }

    func testWhenTheSystemClearsTheCacheTheImagesAreSimplyMissing() throws {
        let (data, ref) = blob(7)
        let store = store()
        XCTAssertEqual(store.store(data, as: ref), .stored)
        XCTAssertTrue(store.isReady([ref]))
        try FileManager.default.removeItem(at: folder)   // the system cleared the app's cache folder
        XCTAssertThrowsError(try store.verifiedFile(ref)) { XCTAssertEqual($0 as? MsgSkipReason, .assetMissing) }
        XCTAssertFalse(store.isReady([ref]))
        XCTAssertEqual(store.store(data, as: ref), .stored)
        XCTAssertTrue(store.isReady([ref]))
        // The same after a restart
        try FileManager.default.removeItem(at: folder)
        XCTAssertFalse(self.store().isReady([ref]))
    }

    func testALostIndexIsRebuiltFromTheFolder() throws {
        let a = blob(8), b = blob(9, size: 2_000)
        let first = store()
        XCTAssertEqual(first.store(a.data, as: a.ref), .stored)
        XCTAssertEqual(first.store(b.data, as: b.ref), .stored)
        try FileManager.default.removeItem(at: folder.appendingPathComponent("index.txt"))
        try Data("junk".utf8).write(to: folder.appendingPathComponent("not-an-image.tmp"))
        let later = store()
        XCTAssertEqual(Set(later.storedChecksums), [a.ref.sha256, b.ref.sha256])
        XCTAssertEqual(later.totalBytes, 3_000)
        XCTAssertTrue(later.isReady([a.ref, b.ref]))
    }

    func testLinesOfTheIndexThatCannotBeRightAreLeftOut() throws {
        let a = blob(8)
        XCTAssertEqual(store().store(a.data, as: a.ref), .stored)
        let index = folder.appendingPathComponent("index.txt")
        let saved = try String(contentsOf: index, encoding: .utf8)
        let wrong = ["junk", String(repeating: "g", count: 64) + " 100 0", a.ref.sha256 + " -5 0",
                     String(repeating: "a", count: 64) + " 99999999999 0", a.ref.sha256 + " 12",
                     a.ref.sha256 + " 1000 5"]   // the last one: a file listed twice counts once
        try (saved + wrong.joined(separator: "\n") + "\n").write(to: index, atomically: true, encoding: .utf8)
        let later = store()
        XCTAssertEqual(later.storedChecksums, [a.ref.sha256])
        XCTAssertEqual(later.totalBytes, a.ref.bytes)
        XCTAssertTrue(later.isReady([a.ref]))
    }

    func testTheStoreStaysWithinItsCapByRemovingTheLeastRecentlyUsed() throws {
        let store = store(capacity: 3_500)
        let a = blob(10), b = blob(11), c = blob(12), d = blob(13)
        for item in [a, b, c] {
            XCTAssertEqual(store.store(item.data, as: item.ref), .stored)
            now.value += 10
        }
        _ = try store.verifiedFile(a.ref)   // a was used most recently; b is now the oldest
        now.value += 10
        XCTAssertEqual(store.store(d.data, as: d.ref), .stored)
        XCTAssertEqual(Set(store.storedChecksums), [a.ref.sha256, c.ref.sha256, d.ref.sha256])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(b.ref.sha256).path))
        XCTAssertLessThanOrEqual(store.totalBytes, 3_500)
    }

    func testImagesOfLiveMessagesAreNeverRemovedToMakeRoom() {
        let store = store(capacity: 3_500)
        let a = blob(14), b = blob(15), c = blob(16), d = blob(17), e = blob(18)
        for item in [a, b, c] {
            XCTAssertEqual(store.store(item.data, as: item.ref), .stored)
            now.value += 10
        }
        store.setLive([a.ref.sha256, b.ref.sha256])
        // c is the only one that may go, although a and b are older
        XCTAssertEqual(store.store(d.data, as: d.ref), .stored)
        XCTAssertEqual(Set(store.storedChecksums), [a.ref.sha256, b.ref.sha256, d.ref.sha256])
        // Now every stored image is live: a new one has to wait
        store.setLive([a.ref.sha256, b.ref.sha256, d.ref.sha256])
        XCTAssertEqual(store.store(e.data, as: e.ref), .full)
        XCTAssertEqual(Set(store.storedChecksums), [a.ref.sha256, b.ref.sha256, d.ref.sha256])
        XCTAssertLessThanOrEqual(store.totalBytes, 3_500)
    }

    func testImagesNoMessageUsesAnyMoreAreDeleted() {
        let store = store()
        let a = blob(19), b = blob(20)
        XCTAssertEqual(store.store(a.data, as: a.ref), .stored)
        XCTAssertEqual(store.store(b.data, as: b.ref), .stored)
        store.keepOnly([a.ref.sha256])
        XCTAssertEqual(Set(store.storedChecksums), [a.ref.sha256])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(b.ref.sha256).path))
        XCTAssertEqual(Set(self.store().storedChecksums), [a.ref.sha256])
    }

    func testWithLittleSpaceLeftNothingNewIsWrittenAndStoredImagesStay() {
        let (data, ref) = blob(21)
        XCTAssertEqual(store(free: 10 * 1024 * 1024 * 1024).store(data, as: ref), .stored)
        let low = store(free: MsgLimits.lowStorageBytes - 1)
        let other = blob(22)
        XCTAssertEqual(low.store(other.data, as: other.ref), .lowStorage)
        XCTAssertTrue(low.isReady([ref]))
        XCTAssertFalse(low.has(other.ref.sha256))
        XCTAssertEqual(store(free: MsgLimits.lowStorageBytes).store(other.data, as: other.ref), .stored)
    }

    func testClearCacheRemovesEverything() {
        let store = store()
        let (data, ref) = blob(23)
        XCTAssertEqual(store.store(data, as: ref), .stored)
        store.removeAll()
        XCTAssertFalse(store.has(ref.sha256))
        XCTAssertEqual(store.totalBytes, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertEqual(store.store(data, as: ref), .stored)
    }

    func testLastUseTimesAreKeptAcrossRestartsWithoutReadingFileDates() throws {
        let store = store(capacity: 2_500)
        let a = blob(24), b = blob(25), c = blob(26)
        XCTAssertEqual(store.store(a.data, as: a.ref), .stored)
        now.value += 10
        XCTAssertEqual(store.store(b.data, as: b.ref), .stored)
        now.value += 10
        _ = try store.verifiedFile(a.ref)
        store.flush()
        let later = self.store(capacity: 2_500)
        now.value += 10
        XCTAssertEqual(later.store(c.data, as: c.ref), .stored)
        XCTAssertEqual(Set(later.storedChecksums), [a.ref.sha256, c.ref.sha256])
    }

    func testFaultsWhileReadingAndWriting() {
        let store = store()
        let (data, ref) = blob(27)
        MsgFault.arm(.assetWrite, .error(nil), times: 1)
        XCTAssertEqual(store.store(data, as: ref), .failed)
        XCTAssertEqual(store.store(data, as: ref), .stored)
        MsgFault.arm(.assetRead, .error(nil), times: 1)
        XCTAssertFalse(store.isReady([ref]))
        XCTAssertTrue(store.isReady([ref]))
        // Bytes that changed on the way from the disk are caught by the checksum
        let (other, otherRef) = blob(28)
        XCTAssertEqual(store.store(other, as: otherRef), .stored)
        MsgFault.arm(.assetRead, .corrupt, times: 1)
        XCTAssertThrowsError(try self.store().verifiedFile(otherRef)) { XCTAssertEqual($0 as? MsgSkipReason, .assetCorrupt) }
    }
}

final class AssetPlanTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let plenty: Int64 = 5_000_000_000

    private func need(_ seed: String, bytes: Int, live: Bool = true, startsIn: Double? = nil, priority: Int = 2, seenAgo: Double = 0) -> MsgAssetNeed {
        MsgAssetNeed(ref: MsgAssetRef(sha256: MsgDigest.sha256Hex(Data(seed.utf8)), bytes: bytes)!, messageId: "m-" + seed, isLive: live,
                     startsAt: startsIn.map { now.addingTimeInterval($0) }, priority: priority, firstSeen: now.addingTimeInterval(-seenAgo))
    }

    private let mobile = MsgNetwork(isOnline: true, isMetered: true, isLowData: false)
    private let lowData = MsgNetwork(isOnline: true, isMetered: false, isLowData: true)

    func testSmallImagesDownloadOnAnyNetwork() {
        let small = need("a", bytes: MsgLimits.largeAssetBytes)
        for network in [MsgNetwork.wifi, mobile, lowData] {
            XCTAssertEqual(MsgAssetPlan.decide(small, network: network, freeBytes: plenty, now: now), .now)
        }
    }

    func testLargeImagesPreferWifi() {
        let large = need("b", bytes: MsgLimits.largeAssetBytes + 1)
        XCTAssertEqual(MsgAssetPlan.decide(large, network: .wifi, freeBytes: plenty, now: now), .now)
        XCTAssertEqual(MsgAssetPlan.decide(large, network: mobile, freeBytes: plenty, now: now), .waitForWifi)
        XCTAssertEqual(MsgAssetPlan.decide(large, network: lowData, freeBytes: plenty, now: now), .waitForWifi)
        // A live message doesn't wait for Wi-Fi for ever: two minutes, the same on every platform
        XCTAssertEqual(MsgAssetPlan.meteredGraceSeconds, 120)
        let waiting = need("b", bytes: MsgLimits.largeAssetBytes + 1, seenAgo: 119)
        XCTAssertEqual(MsgAssetPlan.decide(waiting, network: mobile, freeBytes: plenty, now: now), .waitForWifi)
        let waited = need("b", bytes: MsgLimits.largeAssetBytes + 1, seenAgo: MsgAssetPlan.meteredGraceSeconds)
        XCTAssertEqual(MsgAssetPlan.decide(waited, network: mobile, freeBytes: plenty, now: now), .now)
    }

    func testScheduledMessagesAreFetchedAheadOnWifiAndOnAnyNetworkCloseToTheStart() {
        // Wi-Fi only until 24 hours before the start, the same on every platform
        XCTAssertEqual(MsgAssetPlan.prefetchAnyNetworkSeconds, 86_400)
        XCTAssertEqual(MsgLimits.maxSourceSide, 4_096)
        XCTAssertEqual(MsgLimits.maxSourcePixels, 8_000_000)
        let far = need("c", bytes: 250_000, live: false, startsIn: 2 * 86_400, seenAgo: 3_600)
        XCTAssertEqual(MsgAssetPlan.decide(far, network: .wifi, freeBytes: plenty, now: now), .now)
        XCTAssertEqual(MsgAssetPlan.decide(far, network: mobile, freeBytes: plenty, now: now), .waitForWifi)
        let near = need("c", bytes: 250_000, live: false, startsIn: MsgAssetPlan.prefetchAnyNetworkSeconds - MsgAssetPlan.meteredGraceSeconds, seenAgo: 86_400)
        XCTAssertEqual(MsgAssetPlan.decide(near, network: mobile, freeBytes: plenty, now: now), .now)
        let justClose = need("c", bytes: 250_000, live: false, startsIn: MsgAssetPlan.prefetchAnyNetworkSeconds - 60, seenAgo: 86_400)
        XCTAssertEqual(MsgAssetPlan.decide(justClose, network: mobile, freeBytes: plenty, now: now), .waitForWifi)
        XCTAssertEqual(MsgAssetPlan.decide(need("d", bytes: 50_000, live: false, startsIn: 2 * 86_400), network: mobile, freeBytes: plenty, now: now), .now)
    }

    func testNothingDownloadsOfflineOrWhenThePhoneIsAlmostFull() {
        let small = need("e", bytes: 10_000)
        XCTAssertEqual(MsgAssetPlan.decide(small, network: MsgNetwork(isOnline: false), freeBytes: plenty, now: now), .offline)
        XCTAssertEqual(MsgAssetPlan.decide(small, network: .wifi, freeBytes: MsgLimits.lowStorageBytes - 1, now: now), .waitForSpace)
        XCTAssertEqual(MsgAssetPlan.decide(small, network: .wifi, freeBytes: nil, now: now), .now)
    }

    func testLiveMessagesFirstThenByPriorityThenTheSoonestStart() {
        let ordered = MsgAssetPlan.order([
            need("later", bytes: 1, live: false, startsIn: 9_000), need("low", bytes: 1, priority: 1), need("soon", bytes: 1, live: false, startsIn: 100),
            need("high", bytes: 1, priority: 3), need("normal", bytes: 1, priority: 2),
        ])
        XCTAssertEqual(ordered.map { $0.messageId }, ["m-high", "m-normal", "m-low", "m-soon", "m-later"])
    }

    func testAnImageSharedByMessagesIsFetchedOnceForTheMostUrgent() {
        let scheduled = need("same", bytes: 1, live: false, startsIn: 500, priority: 1).of(message: "scheduled")
        let live = need("same", bytes: 1, live: true, priority: 2).of(message: "live")
        let ordered = MsgAssetPlan.order([scheduled, live, scheduled])
        XCTAssertEqual(ordered.count, 1)
        XCTAssertEqual(ordered.first?.messageId, "live")
    }
}

/// Answers image requests from memory and counts them.
final class FakeFetcher: MsgAssetFetching, @unchecked Sendable {
    private let lock = NSLock()
    private var files: [String: Data] = [:]
    private var requested: [String] = []

    func serve(_ data: Data, as sha256: String) {
        lock.lock()
        files[sha256] = data
        lock.unlock()
    }

    var requests: [String] {
        lock.lock(); defer { lock.unlock() }
        return requested
    }

    func fetch(_ ref: MsgAssetRef, completion: @escaping @Sendable (Data?) -> Void) {
        lock.lock()
        requested.append(ref.sha256)
        let data = files[ref.sha256]
        lock.unlock()
        DispatchQueue.global().async { completion(data) }
    }
}

final class AssetLoaderTests: XCTestCase {
    private var services: MsgServices!
    private var host: FakeHost!
    private let fetcher = FakeFetcher()
    private var loader: MsgAssetLoader!

    override func setUp() {
        super.setUp()
        MsgFault.disarmAll()
        let folder = TestFiles.folder(self)
        host = FakeHost(activated: true)
        services = MsgServices(host: host, assetDirectory: folder.appendingPathComponent("assets"), stateDirectory: folder.appendingPathComponent("state")).withKeys()
        services.gate.setRemote(.active)
        loader = MsgAssetLoader(store: services.store, fetcher: fetcher, queue: services.queue, gate: services.gate)
    }

    private func image(_ seed: UInt8, size: Int = 500) -> (data: Data, need: MsgAssetNeed) {
        let data = Data((0..<size).map { UInt8(($0 &+ Int(seed)) & 0xFF) })
        let ref = MsgAssetRef(sha256: MsgDigest.sha256Hex(data), bytes: size)!
        return (data, MsgAssetNeed(ref: ref, messageId: "m\(seed)", isLive: true, startsAt: nil, priority: 2, firstSeen: Date()))
    }

    private func drain() {
        let done = expectation(description: "drained")
        services.queue.async { done.fulfill() }
        wait(for: [done], timeout: 5)
    }

    func testEachImageIsDownloadedOnceAndReusedEverAfter() {
        let (data, need) = image(1)
        fetcher.serve(data, as: need.ref.sha256)
        let stored = Locked<[String]>([])
        loader.sync([need, need], network: .wifi) { stored.value.append($0) }
        wait(5, "the image to be stored") { stored.value == [need.ref.sha256] }
        XCTAssertTrue(services.store.isReady([need.ref]))
        // Later manifests, other messages and new versions with the same image: no request
        let second = need.of(message: "another message")
        for _ in 0..<3 { loader.sync([need, second], network: .wifi) { _ in } }
        drain()
        XCTAssertEqual(fetcher.requests, [need.ref.sha256])
    }

    func testAWrongDownloadIsDroppedAndTriedAgainNextTime() {
        let (data, need) = image(2)
        fetcher.serve(Data(data.reversed()), as: need.ref.sha256)   // the right length, the wrong bytes
        loader.sync([need], network: .wifi) { _ in XCTFail("stored a wrong file") }
        wait(5, "the first request") { self.fetcher.requests.count == 1 }
        drain(); spin(0.05); drain()
        XCTAssertFalse(services.store.isReady([need.ref]))
        fetcher.serve(data, as: need.ref.sha256)
        let stored = Locked(false)
        loader.sync([need], network: .wifi) { _ in stored.value = true }
        wait(5, "the image to be stored") { stored.value }
        XCTAssertEqual(fetcher.requests.count, 2)
        XCTAssertTrue(services.store.isReady([need.ref]))
    }

    func testNothingIsDownloadedWhileTheGateIsClosed() {
        let (data, need) = image(3)
        fetcher.serve(data, as: need.ref.sha256)
        services.gate.setRemote(.from(active: false, reason: "paused"))
        loader.sync([need], network: .wifi) { _ in XCTFail("downloaded while paused") }
        drain()
        services.gate.setRemote(.active)
        host.set(MsgGate.featureKey, false)                       // never activated: nothing published in this mode
        loader.sync([need], network: .wifi) { _ in XCTFail("downloaded before activation") }
        drain()
        host.set(MsgGate.featureKey, true)
        services.gate.setEnabledInApp(false)                       // switched off in the app
        loader.sync([need], network: .wifi) { _ in XCTFail("downloaded while switched off") }
        drain()
        XCTAssertEqual(fetcher.requests, [])
    }

    func testLargeImagesWaitForWifiAndOfflineWaitsToo() {
        let (data, need) = image(4, size: MsgLimits.largeAssetBytes + 10)
        fetcher.serve(data, as: need.ref.sha256)
        loader.sync([need], network: MsgNetwork(isOnline: true, isMetered: true)) { _ in XCTFail("downloaded on mobile data at once") }
        loader.sync([need], network: MsgNetwork(isOnline: false)) { _ in XCTFail("downloaded offline") }
        drain()
        XCTAssertEqual(fetcher.requests, [])
        let stored = Locked(false)
        loader.sync([need], network: .wifi) { _ in stored.value = true }
        wait(5, "the image to be stored") { stored.value }
    }

    func testAManifestThatDropsAnImageDeletesItAndKeepsLiveOnes() {
        let a = image(5), b = image(6)
        fetcher.serve(a.data, as: a.need.ref.sha256)
        fetcher.serve(b.data, as: b.need.ref.sha256)
        let stored = Locked(0)
        loader.sync([a.need, b.need], network: .wifi) { _ in stored.value += 1 }
        wait(5, "both images") { stored.value == 2 }
        loader.sync([a.need], network: .wifi) { _ in }
        drain()
        XCTAssertEqual(Set(services.store.storedChecksums), [a.need.ref.sha256])
    }
}

/// Answers every request of a test's URLSession from memory.
final class StubProtocol: URLProtocol {
    struct Answer {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        var redirect: URL?
    }

    static let answers = Locked<[String: Answer]>([:])
    static let seen = Locked<[URLRequest]>([])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        StubProtocol.seen.value.append(request)
        guard let url = request.url, let answer = StubProtocol.answers.value[url.path] else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        if let target = answer.redirect, let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": target.absoluteString]) {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: response)
            // When the session refuses to follow, the redirect itself is the answer
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        guard let response = HTTPURLResponse(url: url, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: answer.headers) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // In pieces, the way a network delivers
        var rest = answer.body
        while !rest.isEmpty {
            client?.urlProtocol(self, didLoad: rest.prefix(64))
            rest = rest.dropFirst(64)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class AssetFetcherTests: XCTestCase {
    private let data = Data((0..<900).map { UInt8($0 & 0xFF) })
    private var ref: MsgAssetRef { MsgAssetRef(sha256: MsgDigest.sha256Hex(data), bytes: data.count)! }

    override func setUp() {
        super.setUp()
        StubProtocol.answers.value = [:]
        StubProtocol.seen.value = []
    }

    private func fetcher(base: String = "https://sdk.example.com") -> MsgURLSessionAssetFetcher {
        MsgURLSessionAssetFetcher(makeRequest: { ref, done in
            var request = URLRequest(url: URL(string: base)!.appendingPathComponent(MsgURLSessionAssetFetcher.path(ref)))
            request.setValue("cg_sdk_test_x", forHTTPHeaderField: "Clikgate-SDK-Key")
            done(request)
        }, protocolClasses: [StubProtocol.self])
    }

    private func fetch(_ fetcher: MsgURLSessionAssetFetcher) -> Data? {
        let done = expectation(description: "fetched")
        let result = Locked<Data?>(nil)
        fetcher.fetch(ref) { data in
            result.value = data
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        return result.value
    }

    private var path: String { "/v1/sdk/inapp/assets/" + ref.sha256 }

    func testAnImageIsFetchedByItsChecksumWithTheSdkHeaders() {
        StubProtocol.answers.value[path] = .init(headers: ["Content-Type": "image/webp"], body: data)
        XCTAssertEqual(fetch(fetcher()), data)
        let request = StubProtocol.seen.value.first
        XCTAssertEqual(request?.url?.absoluteString, "https://sdk.example.com" + path)
        XCTAssertEqual(request?.httpMethod, "GET")
        XCTAssertEqual(request?.value(forHTTPHeaderField: "Clikgate-SDK-Key"), "cg_sdk_test_x")
    }

    func testABodyLongerThanTheImageIsDroppedWhileItArrives() {
        StubProtocol.answers.value[path] = .init(body: data + Data(count: 5_000))
        XCTAssertNil(fetch(fetcher()))
        StubProtocol.answers.value[path] = .init(headers: ["Content-Length": "999999"], body: data)
        XCTAssertNil(fetch(fetcher()))
    }

    func testAShorterBodyAnErrorStatusOrNoNetworkGiveNothing() {
        StubProtocol.answers.value[path] = .init(body: data.dropLast(10))
        XCTAssertNil(fetch(fetcher()))
        for status in [204, 304, 404, 500] {
            StubProtocol.answers.value[path] = .init(status: status, body: data)
            XCTAssertNil(fetch(fetcher()), "\(status)")
        }
        StubProtocol.answers.value = [:]
        XCTAssertNil(fetch(fetcher()))
    }

    func testRedirectsAreRefused() {
        StubProtocol.answers.value[path] = .init(redirect: URL(string: "https://elsewhere.example.com/x")!)
        StubProtocol.answers.value["/x"] = .init(body: data)
        XCTAssertNil(fetch(fetcher()))
        XCTAssertFalse(StubProtocol.seen.value.contains { $0.url?.host == "elsewhere.example.com" })
    }

    func testOnlyHttpsIsEverRequested() {
        StubProtocol.answers.value[path] = .init(body: data)
        XCTAssertNil(fetch(fetcher(base: "http://sdk.example.com")))
        XCTAssertTrue(StubProtocol.seen.value.isEmpty)
        let none = MsgURLSessionAssetFetcher(makeRequest: { _, done in done(nil) }, protocolClasses: [StubProtocol.self])
        XCTAssertNil(fetch(none))
        XCTAssertTrue(StubProtocol.seen.value.isEmpty)
    }
}

extension MsgAssetNeed {
    /// The same need, of another message.
    func of(message: String) -> MsgAssetNeed {
        MsgAssetNeed(ref: ref, messageId: message, isLive: isLive, startsAt: startsAt, priority: priority, firstSeen: firstSeen)
    }
}
