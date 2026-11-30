import XCTest
@testable import ClikgateMessages

/// The event queue (offline, sent once, 7-day drop) and the manifest loader (ETag, signature, keys, languages in
/// headers, kept for offline use).
final class EventsAndManifestLoaderTests: XCTestCase {
    private func parts(activated: Bool = true) -> (server: FakeServer, guardian: MsgGuard, queue: MsgWorkQueue, gate: MsgGate, host: FakeHost) {
        let breaker = MsgBreaker()
        let guardian = MsgGuard(breaker: breaker)
        let host = FakeHost(activated: activated)
        return (FakeServer(), guardian, MsgWorkQueue(guardian: guardian), MsgGate(host: host, breaker: breaker), host)
    }

    private func drain(_ queue: MsgWorkQueue, _ seconds: Double = 0.3) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            let done = expectation(description: "drained")
            queue.async { done.fulfill() }
            wait(for: [done], timeout: 5)
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    private let message = MsgRef(id: TestIds.make("iam_", "E"), version: 3, variant: "b", placeKey: "home_top")

    // MARK: Events

    func testEventsAreSentInBatchesOnceAndKeptUntilTheServerTookThem() throws {
        let p = parts()
        let folder = TestFiles.folder(self)
        let events = MsgEventQueue(server: p.server, queue: p.queue, gate: p.gate)
        events.flushDelay = 0
        p.server.queue("v1/sdk/inapp/events", MsgHTTPResponse(status: 503))
        p.server.queue("v1/sdk/inapp/events", MsgHTTPResponse(status: 200))
        events.use(file: folder.appendingPathComponent("events.json"))
        events.add("inapp_view", message: message, fields: ["visible_ms": 1_000, "visible_percent": 80])
        events.add("not_ours", message: MsgRef(id: "probe"))
        drain(p.queue)
        let first = try XCTUnwrap(p.server.requests("v1/sdk/inapp/events").first?.json as? [String: Any])
        let sent = try XCTUnwrap((first["events"] as? [[String: Any]])?.first)
        XCTAssertEqual(sent["type"] as? String, "inapp_view")
        XCTAssertEqual(sent["message_id"] as? String, message.id)
        XCTAssertEqual(sent["version"] as? Int, 3)
        XCTAssertEqual(sent["variant"] as? String, "b")
        XCTAssertEqual(sent["place_key"] as? String, "home_top")
        XCTAssertNotNil(MsgJSON.date(sent["occurred_at"] as? String ?? ""))
        XCTAssertEqual(Set(sent.keys), ["event_id", "type", "message_id", "version", "variant", "place_key", "occurred_at", "preview",
                                        "visible_ms", "visible_percent"], "ids and facts only")
        XCTAssertEqual(events.count, 1, "kept after a failed send")
        events.flush()
        drain(p.queue)
        XCTAssertEqual(events.count, 0)
        let ids = p.server.requests("v1/sdk/inapp/events").compactMap { (($0.json as? [String: Any])?["events"] as? [[String: Any]])?.first?["event_id"] as? String }
        XCTAssertEqual(Set(ids).count, 1, "the same event id each time it is sent")
    }

    func testEventsSurviveARestartAndOldOnesAreDropped() throws {
        let p = parts(activated: false)
        let folder = TestFiles.folder(self)
        let file = folder.appendingPathComponent("events.json")
        let old = Date().addingTimeInterval(-8 * 86_400)
        let events = MsgEventQueue(server: p.server, queue: p.queue, gate: p.gate, now: { old })
        events.use(file: file)
        events.add("inapp_tap", message: message, fields: ["button_id": "go"])
        let fresh = MsgEventQueue(server: p.server, queue: p.queue, gate: p.gate)
        fresh.add("inapp_dismiss", message: message, fields: ["reason": "close_button"])
        drain(p.queue)
        events.save()
        fresh.use(file: file)
        drain(p.queue)
        XCTAssertEqual(fresh.waiting.map { $0["type"] as? String }, ["inapp_dismiss"], "the 8-day-old tap was dropped")
        XCTAssertTrue(p.server.requests.isEmpty, "nothing sent before the module is activated")
    }

    func testRefusedEventsAreDroppedAndSkippedRendersBecomeEvents() {
        let p = parts()
        let events = MsgEventQueue(server: p.server, queue: p.queue, gate: p.gate)
        events.flushDelay = 0
        p.server.always("v1/sdk/inapp/events", MsgHTTPResponse(status: 422))
        p.guardian.setReporter(events)
        p.guardian.failed(.assetMissing, message: message, site: .assetRead)
        p.guardian.failed(.assetMissing, message: message, site: .assetRead)
        drain(p.queue)
        XCTAssertEqual(p.server.requests("v1/sdk/inapp/events").count, 1, "once per message, version and reason")
        XCTAssertEqual(events.count, 0, "a refused batch is never sent again")
        let sent = ((p.server.requests.first?.json as? [String: Any])?["events"] as? [[String: Any]])?.first
        XCTAssertEqual(sent?["type"] as? String, "inapp_render_skipped")
        XCTAssertEqual(sent?["reason"] as? String, "asset_missing")
    }

    // MARK: Manifest loader

    private func loader(_ p: (server: FakeServer, guardian: MsgGuard, queue: MsgWorkQueue, gate: MsgGate, host: FakeHost),
                        keys: MsgManifestKeys) -> (MsgManifestLoader, Locked<[MsgManifest]>) {
        let loader = MsgManifestLoader(server: p.server, queue: p.queue, gate: p.gate, guardian: p.guardian, keys: keys)
        let got = Locked<[MsgManifest]>([])
        loader.onManifest = { manifest in got.value.append(manifest) }
        return (loader, got)
    }

    private let facts = MsgAppFacts(appVersion: "3.4.0", language: "yo-NG", languages: ["en", "yo", "pcm"], phoneLanguage: "en-NG")

    func testASignedManifestIsUsedAndTheNextCheckAsksWithItsETag() throws {
        let p = parts()
        let signer = TestSigner()
        let (loader, got) = loader(p, keys: signer.keys)
        p.server.queue("v1/sdk/inapp/manifest", signer.response(TestManifest.body([TestManifest.card()]), etag: "W/\"abc\""))
        p.server.queue("v1/sdk/inapp/manifest", MsgHTTPResponse(status: 304))
        loader.fetch(facts)
        drain(p.queue)
        XCTAssertEqual(got.value.count, 1)
        XCTAssertEqual(got.value.first?.entries.count, 1)
        XCTAssertTrue(p.gate.mayDraw, "an active manifest opens the gate")
        loader.fetch(facts)
        drain(p.queue)
        XCTAssertEqual(got.value.count, 1, "304: nothing new")
        let requests = p.server.requests("v1/sdk/inapp/manifest")
        XCTAssertEqual(requests.count, 2)
        XCTAssertNil(requests[0].headers["If-None-Match"])
        XCTAssertEqual(requests[1].headers["If-None-Match"], "W/\"abc\"")
        XCTAssertEqual(requests[0].headers["Clikgate-App-Language"], "yo-NG")
        XCTAssertEqual(requests[0].headers["Clikgate-App-Languages"], "en,yo,pcm")
        XCTAssertEqual(requests[0].headers["Clikgate-Phone-Language"], "en-NG")
        XCTAssertEqual(requests[0].query, ["app_version": "3.4.0"], "languages never in the address")
    }

    func testABadSignatureIsDroppedAndAnUnknownKeyIsFetchedOnceAnHour() throws {
        let p = parts()
        let signer = TestSigner(), other = TestSigner()
        let (loader, got) = loader(p, keys: MsgManifestKeys(pinned: [:]))
        var tampered = signer.response(TestManifest.body([]))
        tampered.body.append(contentsOf: Array(" ".utf8))
        p.server.queue("v1/sdk/inapp/manifest", tampered)
        p.server.queue("v1/sdk/inapp/keys", MsgHTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: [
            "keys": [signer.keyId: signer.key.publicKey.rawRepresentation.base64EncodedString()], "current": signer.keyId,
        ])))
        loader.fetch(facts)
        drain(p.queue)
        XCTAssertTrue(got.value.isEmpty, "a body that doesn't match its signature is never read")
        XCTAssertEqual(p.server.requests("v1/sdk/inapp/keys").count, 1)
        p.server.queue("v1/sdk/inapp/manifest", signer.response(TestManifest.body([])))
        loader.fetch(facts)
        drain(p.queue)
        XCTAssertEqual(got.value.count, 1, "the fetched key verifies it")
        p.server.queue("v1/sdk/inapp/manifest", other.response(TestManifest.body([])))
        loader.fetch(facts)
        drain(p.queue)
        XCTAssertEqual(got.value.count, 1)
        XCTAssertEqual(p.server.requests("v1/sdk/inapp/keys").count, 1, "keys at most once an hour")
    }

    func testNothingIsAskedBeforeActivationAndTheLastManifestIsKeptForOfflineUse() throws {
        let p = parts(activated: false)
        let signer = TestSigner()
        let folder = TestFiles.folder(self)
        let (loader, got) = loader(p, keys: signer.keys)
        loader.fetch(facts)
        drain(p.queue)
        XCTAssertTrue(p.server.requests.isEmpty)
        p.host.set(MsgGate.featureKey, true)
        loader.restore(from: folder.appendingPathComponent("manifest.json"))
        p.server.queue("v1/sdk/inapp/manifest", signer.response(TestManifest.body([TestManifest.card()])))
        loader.fetch(facts)
        drain(p.queue)
        XCTAssertEqual(got.value.count, 1)
        // A later launch, offline: the kept manifest is checked again and used
        let (offline, again) = self.loader(parts(), keys: signer.keys)
        offline.restore(from: folder.appendingPathComponent("manifest.json"))
        XCTAssertEqual(again.value.first?.entries.first?.id, TestIds.make("iam_", "C"))
        XCTAssertEqual(offline.currentETag, "W/\"1\"")
        // Kept with another key's signature: refused
        let (stranger, none) = self.loader(parts(), keys: TestSigner().keys)
        stranger.restore(from: folder.appendingPathComponent("manifest.json"))
        XCTAssertTrue(none.value.isEmpty)
    }
}

