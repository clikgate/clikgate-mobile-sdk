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
        // An API address of the developer's own (a test environment): the keys that server lists are used
        let p = parts()
        let signer = TestSigner(), other = TestSigner()
        let (loader, got) = loader(p, keys: MsgManifestKeys(pinned: [:]))
        func elsewhere(_ response: MsgHTTPResponse) -> MsgHTTPResponse {
            var response = response
            response.host = "sdk.staging.example.com"
            return response
        }
        var tampered = elsewhere(signer.response(TestManifest.body([])))
        tampered.body.append(contentsOf: Array(" ".utf8))
        p.server.queue("v1/sdk/inapp/manifest", tampered)
        p.server.queue("v1/sdk/inapp/keys", elsewhere(MsgHTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: [
            "keys": [signer.keyId: signer.key.publicKey.rawRepresentation.base64EncodedString()], "current": signer.keyId,
        ]))))
        loader.fetch(facts)
        drain(p.queue)
        XCTAssertTrue(got.value.isEmpty, "a body that doesn't match its signature is never read")
        XCTAssertEqual(p.server.requests("v1/sdk/inapp/keys").count, 1)
        p.server.queue("v1/sdk/inapp/manifest", elsewhere(signer.response(TestManifest.body([]))))
        loader.fetch(facts)
        drain(p.queue)
        XCTAssertEqual(got.value.count, 1, "the fetched key verifies it")
        p.server.queue("v1/sdk/inapp/manifest", elsewhere(other.response(TestManifest.body([]))))
        loader.fetch(facts)
        drain(p.queue)
        XCTAssertEqual(got.value.count, 1)
        XCTAssertEqual(p.server.requests("v1/sdk/inapp/keys").count, 1, "keys at most once an hour")
    }

    func testOnClikgatesOwnAPIAKeyNobodyPinnedIsNeverTrustedBecauseItIsServed() throws {
        for host in ["sdk.clikgate.com", nil] as [String?] {
            let p = parts()
            let pinned = TestSigner(), stranger = TestSigner(keyId: "x9")
            let (loader, got) = loader(p, keys: pinned.keys)
            var manifest = stranger.response(TestManifest.body([]))
            manifest.host = host
            // The keys endpoint lists the stranger's key, unsigned, and then signed by the stranger itself
            let listed = try JSONSerialization.data(withJSONObject: ["keys": [stranger.keyId: stranger.key.publicKey.rawRepresentation.base64EncodedString()]])
            p.server.queue("v1/sdk/inapp/manifest", manifest)
            p.server.queue("v1/sdk/inapp/keys", MsgHTTPResponse(status: 200, body: listed, host: host))
            loader.fetch(facts)
            drain(p.queue)
            XCTAssertTrue(got.value.isEmpty, "an unsigned list of keys adds nothing (host \(host ?? "unknown"))")
            XCTAssertEqual(p.server.requests("v1/sdk/inapp/keys").count, 1)

            var keys = pinned.keys
            XCTAssertEqual(keys.accept(answer: listed, signature: nil, ownAPI: true), 0)
            XCTAssertEqual(keys.accept(answer: listed, signature: stranger.header(listed), ownAPI: true), 0, "signed by a key that isn't pinned")
            var tampered = listed
            tampered.append(contentsOf: Array(" ".utf8))
            XCTAssertEqual(keys.accept(answer: tampered, signature: pinned.header(listed), ownAPI: true), 0, "the signature is over the exact bytes")
            XCTAssertNil(keys.key(stranger.keyId))
        }
    }

    func testANewKeyIsRotatedInWhenAPinnedKeySignsTheKeysAnswer() throws {
        let p = parts()
        let pinned = TestSigner(), next = TestSigner(keyId: "t2")
        let (loader, got) = loader(p, keys: pinned.keys)
        var manifest = next.response(TestManifest.body([]))
        manifest.host = "sdk.clikgate.com"
        let listed = try JSONSerialization.data(withJSONObject: ["keys": [
            pinned.keyId: next.key.publicKey.rawRepresentation.base64EncodedString(),   // never replaces the pinned key
            next.keyId: next.key.publicKey.rawRepresentation.base64EncodedString(),
        ]])
        p.server.queue("v1/sdk/inapp/manifest", manifest)
        p.server.queue("v1/sdk/inapp/keys", MsgHTTPResponse(status: 200, headers: ["clikgate-signature": pinned.header(listed)], body: listed,
                                                            host: "sdk.clikgate.com"))
        loader.fetch(facts)
        drain(p.queue)
        XCTAssertEqual(got.value.count, 1, "the manifest signed with the new key is read")

        var keys = pinned.keys
        XCTAssertEqual(keys.accept(answer: listed, signature: pinned.header(listed), ownAPI: true), 1)
        XCTAssertEqual(keys.key(next.keyId), next.key.publicKey.rawRepresentation)
        XCTAssertEqual(keys.key(pinned.keyId), pinned.key.publicKey.rawRepresentation, "a pinned key is never replaced")

        // The key brought in that way is trusted from then on: it can sign the list that brings in the one after it,
        // in the server's own form of the answer. A list signed by a key the phone has never trusted adds nothing.
        let third = TestSigner(keyId: "t3"), stranger = TestSigner(keyId: "x9")
        let later = try JSONSerialization.data(withJSONObject: [
            "object": "inapp_signing_keys", "current": next.keyId, "generated_at": "2026-12-01T00:00:00Z",
            "keys": [next.keyId: next.key.publicKey.rawRepresentation.base64EncodedString(),
                     third.keyId: third.key.publicKey.rawRepresentation.base64EncodedString()],
            "keys_list": [["kid": next.keyId, "alg": "Ed25519", "status": "current"], ["kid": third.keyId, "alg": "Ed25519", "status": "next"]],
        ])
        XCTAssertEqual(keys.accept(answer: later, signature: stranger.header(later), ownAPI: true), 0)
        XCTAssertNil(keys.key(third.keyId))
        XCTAssertEqual(keys.accept(answer: later, signature: next.header(later), ownAPI: true), 1)
        XCTAssertEqual(keys.key(third.keyId), third.key.publicKey.rawRepresentation)

        // A key that some other API address listed counts for that address only, never for Clikgate's own API
        let elsewhere = try JSONSerialization.data(withJSONObject: ["keys": [stranger.keyId: stranger.key.publicKey.rawRepresentation.base64EncodedString()]])
        XCTAssertEqual(keys.accept(answer: elsewhere, signature: nil, ownAPI: false), 1)
        XCTAssertNil(keys.key(stranger.keyId))
        XCTAssertEqual(keys.key(stranger.keyId, ownAPI: false), stranger.key.publicKey.rawRepresentation)
        let forged = Data("{\"schema_version\":1,\"active\":true}".utf8)
        XCTAssertEqual(MsgManifestSignature.verify(body: forged, header: stranger.header(forged), keys: keys).failure, .unknownKey(stranger.keyId))
        XCTAssertNoThrow(try MsgManifestSignature.verify(body: forged, header: stranger.header(forged), keys: keys, ownAPI: false).get())
        XCTAssertNoThrow(try MsgManifestSignature.verify(body: forged, header: next.header(forged), keys: keys).get())
        XCTAssertTrue(MsgManifestKeys.isOwnAPI(host: "sdk.clikgate.com"))
        XCTAssertTrue(MsgManifestKeys.isOwnAPI(host: "SDK.Clikgate.com"))
        XCTAssertTrue(MsgManifestKeys.isOwnAPI(host: nil), "an answer from nobody knows where gets the strict rules")
        XCTAssertFalse(MsgManifestKeys.isOwnAPI(host: "sdk.clikgate.com.example.net"))
        XCTAssertFalse(MsgManifestKeys.isOwnAPI(host: "notclikgate.com"))
        XCTAssertFalse(MsgManifestKeys.isOwnAPI(host: "localhost"))
    }

    func testTheSignedKeyListIsAskedForOnceADayWhileManifestsVerifySoARotationNeedsNoNewSDK() throws {
        let p = parts()
        let pinned = TestSigner(), next = TestSigner(keyId: "t2")
        let clock = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        let file = TestFiles.folder(self).appendingPathComponent("manifest.json")
        func made() -> (MsgManifestLoader, Locked<[MsgManifest]>) {
            let loader = MsgManifestLoader(server: p.server, queue: p.queue, gate: p.gate, guardian: p.guardian, keys: pinned.keys,
                                           now: { clock.value })
            let got = Locked<[MsgManifest]>([])
            loader.onManifest = { manifest in got.value.append(manifest) }
            loader.restore(from: file)
            return (loader, got)
        }
        func keyList(_ keys: [TestSigner], at: String) throws -> MsgHTTPResponse {
            var listed: [String: String] = [:]
            for key in keys { listed[key.keyId] = key.key.publicKey.rawRepresentation.base64EncodedString() }
            let body = try JSONSerialization.data(withJSONObject: ["object": "inapp_signing_keys", "keys": listed, "current": pinned.keyId,
                                                                   "generated_at": at])
            return MsgHTTPResponse(status: 200, headers: ["clikgate-signature": pinned.header(body)], body: body, host: "sdk.clikgate.com")
        }
        func asked() -> Int { p.server.requests("v1/sdk/inapp/keys").count }
        var manifest = pinned.response(TestManifest.body([TestManifest.card()]))
        manifest.host = "sdk.clikgate.com"
        let unchanged = MsgHTTPResponse(status: 304, host: "sdk.clikgate.com")

        // The first manifest that verifies: the key list is asked for, and it announces the next key
        let (loader, got) = made()
        p.server.queue("v1/sdk/inapp/manifest", manifest)
        p.server.queue("v1/sdk/inapp/keys", try keyList([pinned, next], at: "2027-01-15T10:00:00Z"))
        loader.fetch(facts)
        drain(p.queue)
        XCTAssertEqual(got.value.count, 1)
        XCTAssertEqual(asked(), 1)

        // The same day, however often the manifest is checked (changed or not): not again
        clock.value += 23 * 3_600
        p.server.queue("v1/sdk/inapp/manifest", unchanged)
        loader.fetch(facts)
        drain(p.queue)
        p.server.queue("v1/sdk/inapp/manifest", manifest)
        loader.fetch(facts)
        drain(p.queue)
        XCTAssertEqual(asked(), 1)

        // A day later, also when the manifest hasn't changed
        clock.value += 2 * 3_600
        p.server.queue("v1/sdk/inapp/manifest", unchanged)
        loader.fetch(facts)
        drain(p.queue)
        XCTAssertEqual(asked(), 2, "also on a 304")

        // After a restart the day is still counted, and the announced key is still trusted: a manifest signed with
        // it is read, though this SDK never shipped that key
        let (later, again) = made()
        XCTAssertEqual(again.value.count, 1, "the kept manifest")
        var rotated = next.response(TestManifest.body([TestManifest.card()]), etag: "W/\"2\"")
        rotated.host = "sdk.clikgate.com"
        p.server.queue("v1/sdk/inapp/manifest", rotated)
        later.fetch(facts)
        drain(p.queue)
        XCTAssertEqual(again.value.count, 2, "signed with the next key")
        XCTAssertEqual(asked(), 2, "not asked again within the day, across launches")
        XCTAssertEqual(later.currentETag, "W/\"2\"")
    }

    func testTheNewestKeyListCountsAndAnOlderOneIsIgnored() throws {
        let pinned = TestSigner(), second = TestSigner(keyId: "t2"), old = TestSigner(keyId: "t0")
        func list(_ keys: [TestSigner], at: String?) throws -> Data {
            var listed: [String: String] = [:]
            for key in keys { listed[key.keyId] = key.key.publicKey.rawRepresentation.base64EncodedString() }
            var object: [String: Any] = ["keys": listed]
            object["generated_at"] = at
            return try JSONSerialization.data(withJSONObject: object)
        }
        var keys = pinned.keys
        let march = try list([pinned, second], at: "2027-03-01T00:00:00Z")
        XCTAssertEqual(keys.accept(answer: march, signature: pinned.header(march), ownAPI: true), 1)
        XCTAssertNotNil(keys.key(second.keyId))

        // A list made before the one held (a replayed answer, with a key since retired) changes nothing
        let january = try list([pinned, second, old], at: "2027-01-01T00:00:00Z")
        XCTAssertEqual(keys.accept(answer: january, signature: pinned.header(january), ownAPI: true), 0)
        XCTAssertNil(keys.key(old.keyId), "an old answer can't bring a retired key back")
        XCTAssertNotNil(keys.key(second.keyId))

        // A newer list that no longer names a key retires it; the pinned key stays whatever the list says
        let june = try list([old], at: "2027-06-01T00:00:00Z")
        XCTAssertEqual(keys.accept(answer: june, signature: second.header(june), ownAPI: true), 1)
        XCTAssertNil(keys.key(second.keyId), "no longer listed: retired")
        XCTAssertNotNil(keys.key(old.keyId))
        XCTAssertNotNil(keys.key(pinned.keyId))

        // Lists that can't be right are ignored whole: too many keys, or none that can be read
        var many: [String: String] = [:]
        for index in 0..<9 { many["k\(index)"] = TestSigner().key.publicKey.rawRepresentation.base64EncodedString() }
        let crowd = try JSONSerialization.data(withJSONObject: ["keys": many, "generated_at": "2027-07-01T00:00:00Z"])
        XCTAssertEqual(keys.accept(answer: crowd, signature: pinned.header(crowd), ownAPI: true), 0)
        let empty = try JSONSerialization.data(withJSONObject: ["keys": ["bad": "AAAA"], "generated_at": "2027-08-01T00:00:00Z"])
        XCTAssertEqual(keys.accept(answer: empty, signature: pinned.header(empty), ownAPI: true), 0)
        XCTAssertNotNil(keys.key(old.keyId), "still the June list")
        // A list without a date is taken when none with a date is held
        var fresh = pinned.keys
        let undated = try list([second], at: nil)
        XCTAssertEqual(fresh.accept(answer: undated, signature: pinned.header(undated), ownAPI: true), 1)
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

    func testAManifestKeptFromATestEnvironmentIsUsedOfflineWithTheKeysThatEnvironmentListed() throws {
        let p = parts()
        let signer = TestSigner(keyId: "dev1")
        let file = TestFiles.folder(self).appendingPathComponent("manifest.json")
        let (loader, got) = loader(p, keys: MsgManifestKeys(pinned: [:]))
        loader.restore(from: file)
        var manifest = signer.response(TestManifest.body([TestManifest.card()]))
        manifest.host = "localhost"
        p.server.queue("v1/sdk/inapp/manifest", manifest)
        p.server.queue("v1/sdk/inapp/keys", MsgHTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: [
            "keys": [signer.keyId: signer.key.publicKey.rawRepresentation.base64EncodedString()],
        ]), host: "localhost"))
        loader.fetch(facts)
        drain(p.queue)
        XCTAssertEqual(got.value.count, 1, "the test environment's own key verifies its manifest")

        // A later launch, offline: the kept manifest comes with where it came from and the keys listed there
        let (offline, again) = self.loader(parts(), keys: MsgManifestKeys(pinned: [:]))
        offline.restore(from: file)
        XCTAssertEqual(again.value.first?.entries.first?.id, TestIds.make("iam_", "C"))

        // The same file with its origin changed to Clikgate's own API (or removed) is refused: a listed key never
        // counts there
        for host in ["sdk.clikgate.com", nil] as [String?] {
            var saved = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
            XCTAssertEqual(saved["host"] as? String, "localhost")
            saved["host"] = host
            let moved = TestFiles.folder(self).appendingPathComponent("moved-\(host ?? "none").json")
            try JSONSerialization.data(withJSONObject: saved).write(to: moved)
            let (strict, none) = self.loader(parts(), keys: MsgManifestKeys(pinned: [:]))
            strict.restore(from: moved)
            XCTAssertTrue(none.value.isEmpty, "host \(host ?? "unknown")")
        }
    }
}

