import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The event queue (offline, sent once, 7-day drop) and the manifest loader (ETag, every message's own signature,
/// languages in headers, kept for offline use).
final class EventsAndManifestLoaderTests: XCTestCase {
    private func parts(activated: Bool = true) -> (server: FakeServer, guardian: MsgGuard, queue: MsgWorkQueue, gate: MsgGate, host: FakeHost) {
        let breaker = MsgBreaker()
        let guardian = MsgGuard(breaker: breaker)
        let host = FakeHost(activated: activated)
        return (FakeServer(), guardian, MsgWorkQueue(guardian: guardian), MsgGate(host: host, breaker: breaker), host)
    }

    /// Lets the work queue run for a moment, and on until no answer of `server` is still on its way and the work
    /// queue has taken in the last of them: on a busy machine an answer can arrive after any fixed moment.
    private func drain(_ queue: MsgWorkQueue, _ server: FakeServer, _ seconds: Double = 0.3) {
        func turn() {
            let done = expectation(description: "drained")
            queue.async { done.fulfill() }
            wait(for: [done], timeout: 5)
        }
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            turn()
            Thread.sleep(forTimeInterval: 0.02)
        }
        let latest = Date().addingTimeInterval(10)
        while server.answering > 0, Date() < latest {
            turn()
            Thread.sleep(forTimeInterval: 0.005)
        }
        XCTAssertEqual(server.answering, 0, "an answer still on its way after 10 s")
        // (An answer hands its work to the queue before it counts as given)
        turn()
    }

    /// Drains until `server` was sent at least `batches` batches of events and `skipped` skipped renders. Events go
    /// out a moment after they are added, from a timer on another thread, which a drain alone doesn't wait for.
    private func drainUntilSent(_ server: FakeServer, _ queue: MsgWorkQueue, batches: Int = 0, skipped: Int = 0) {
        func skips() -> Int {
            server.requests("v1/sdk/inapp/events").flatMap { (($0.json as? [String: Any])?["events"] as? [[String: Any]]) ?? [] }
                .filter { $0["type"] as? String == "inapp_render_skipped" }.count
        }
        let latest = Date().addingTimeInterval(10)
        while server.requests("v1/sdk/inapp/events").count < batches || skips() < skipped, Date() < latest {
            drain(queue, server, 0.02)
        }
        drain(queue, server)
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
        drainUntilSent(p.server, p.queue, batches: 1)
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
        drain(p.queue, p.server)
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
        drain(p.queue, p.server)
        events.save()
        fresh.use(file: file)
        drain(p.queue, p.server)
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
        drainUntilSent(p.server, p.queue, batches: 1)
        XCTAssertEqual(p.server.requests("v1/sdk/inapp/events").count, 1, "once per message, version and reason")
        XCTAssertEqual(events.count, 0, "a refused batch is never sent again")
        let sent = ((p.server.requests.first?.json as? [String: Any])?["events"] as? [[String: Any]])?.first
        XCTAssertEqual(sent?["type"] as? String, "inapp_render_skipped")
        XCTAssertEqual(sent?["reason"] as? String, "asset_missing")
    }

    // MARK: Manifest loader

    private typealias Parts = (server: FakeServer, guardian: MsgGuard, queue: MsgWorkQueue, gate: MsgGate, host: FakeHost)

    private func loader(_ p: Parts, signing: MsgSigning, now: @escaping @Sendable () -> Date = { Date() }) -> (MsgManifestLoader, Locked<[MsgManifest]>) {
        let loader = MsgManifestLoader(server: p.server, queue: p.queue, gate: p.gate, guardian: p.guardian, signing: signing, now: now)
        let got = Locked<[MsgManifest]>([])
        loader.onManifest = { manifest in got.value.append(manifest) }
        return (loader, got)
    }

    private let facts = MsgAppFacts(appVersion: "3.4.0", language: "yo-NG", languages: ["en", "yo", "pcm"], phoneLanguage: "en-NG")

    /// Lets the work queue run for `seconds` only, while answers may still be on their way (what is checked while a
    /// request is).
    private func running(_ queue: MsgWorkQueue, _ seconds: Double) { drain(queue, FakeServer(), seconds) }

    /// The skipped renders the server was sent (reason and detail of each).
    private func skips(_ p: Parts) -> [[String: Any]] {
        p.server.requests("v1/sdk/inapp/events").flatMap { (($0.json as? [String: Any])?["events"] as? [[String: Any]]) ?? [] }
            .filter { $0["type"] as? String == "inapp_render_skipped" }
    }

    func testAManifestOfSignedMessagesIsUsedAndTheNextCheckAsksWithItsETag() throws {
        let p = parts()
        let signer = TestSigner()
        let (loader, got) = loader(p, signing: signer.signing())
        p.server.queue("v1/sdk/inapp/manifest", signer.response(TestManifest.body([TestManifest.card()]), etag: "W/\"abc\""))
        p.server.queue("v1/sdk/inapp/manifest", MsgHTTPResponse(status: 304))
        loader.fetch(facts)
        drain(p.queue, p.server)
        XCTAssertEqual(got.value.count, 1)
        XCTAssertEqual(got.value.first?.entries.count, 1)
        XCTAssertTrue(p.gate.mayDraw, "an active manifest opens the gate")
        loader.fetch(facts)
        drain(p.queue, p.server)
        XCTAssertEqual(got.value.count, 1, "304: nothing new")
        let requests = p.server.requests("v1/sdk/inapp/manifest")
        XCTAssertEqual(requests.count, 2)
        XCTAssertNil(requests[0].headers["If-None-Match"])
        XCTAssertEqual(requests[1].headers["If-None-Match"], "W/\"abc\"")
        XCTAssertEqual(requests[0].headers["Clikgate-App-Language"], "yo-NG")
        XCTAssertEqual(requests[0].headers["Clikgate-App-Languages"], "en,yo,pcm")
        XCTAssertEqual(requests[0].headers["Clikgate-Phone-Language"], "en-NG")
        XCTAssertEqual(requests[0].query, ["app_version": "3.4.0"], "languages never in the address")
        XCTAssertEqual(Set(p.server.requests.map { $0.path }), ["v1/sdk/inapp/manifest"], "no keys are ever asked for")
    }

    /// A check asked for while one is on its way (a phone that just paired, say) isn't lost: the one on its way may
    /// have been answered before what changed, so the manifest is asked for once more when it is back.
    func testACheckAskedForWhileOneIsOnItsWayIsMadeWhenItIsBack() throws {
        let p = parts()
        let signer = TestSigner()
        let (loader, got) = loader(p, signing: signer.signing())
        p.server.hold("v1/sdk/inapp/manifest")
        p.server.queue("v1/sdk/inapp/manifest", signer.response(TestManifest.body([]), etag: "W/\"1\""))
        p.server.queue("v1/sdk/inapp/manifest", signer.response(TestManifest.body([TestManifest.card()]), etag: "W/\"2\""))
        loader.fetch(facts)
        running(p.queue, 0.1)
        XCTAssertEqual(p.server.requests("v1/sdk/inapp/manifest").count, 1, "the first is on its way")
        loader.fetch(facts)
        loader.fetch(facts)
        running(p.queue, 0)   // both asked for; only now is the first answered
        p.server.release("v1/sdk/inapp/manifest")
        let latest = Date().addingTimeInterval(10)
        while p.server.requests("v1/sdk/inapp/manifest").count < 2, Date() < latest { running(p.queue, 0.02) }
        drain(p.queue, p.server, 1.2)
        XCTAssertEqual(p.server.requests("v1/sdk/inapp/manifest").count, 2, "asked once more, once")
        XCTAssertEqual(got.value.last?.entries.count, 1, "what changed meanwhile arrives")
    }

    /// After a request that failed, the one asked for meanwhile isn't made at once: the version check's wait after a
    /// failure comes first (the manifest is still owed there).
    func testAfterAFailedRequestTheOneAskedForMeanwhileWaits() throws {
        let p = parts()
        let (loader, got) = loader(p, signing: TestSigner().signing())
        p.server.hold("v1/sdk/inapp/manifest")
        p.server.queue("v1/sdk/inapp/manifest", MsgHTTPResponse(status: 503))
        loader.fetch(facts)
        running(p.queue, 0.1)
        loader.fetch(facts)
        running(p.queue, 0)   // asked for; only now does the first fail
        p.server.release("v1/sdk/inapp/manifest")
        drain(p.queue, p.server, 1.2)
        XCTAssertEqual(p.server.requests("v1/sdk/inapp/manifest").count, 1, "not again at once")
        XCTAssertTrue(got.value.isEmpty)
    }

    /// A kept file whose manifest is valid JSON but not an object (damaged) never raises an Objective-C exception at
    /// launch: it is deleted, and the manifest is asked for whole.
    func testAKeptManifestThatIsNotAnObjectIsDeletedWithoutACrash() throws {
        for value in ["\"x\"", "5", "null", "true", "[1]"] {
            let folder = TestFiles.folder(self), url = folder.appendingPathComponent("manifest.json")
            try Data("{\"etag\": \"W/1\", \"manifest\": \(value)}".utf8).write(to: url)
            let (loader, got) = loader(parts(), signing: TestSigner().signing())
            loader.restore(from: url)
            XCTAssertTrue(got.value.isEmpty, value)
            XCTAssertNil(loader.currentETag, value)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), value)
        }
        for value in ["x", 5, NSNull(), true] as [Any] { XCTAssertNil(MsgFile.data(value), "\(value)") }
        XCTAssertNotNil(MsgFile.data(["a": 1]))
        XCTAssertNotNil(MsgFile.data([1]))
    }

    func testTheManifestItselfIsTrustedForNothingAMessageSays() throws {
        // Whoever serves the manifest can change anything in it. What a message is, says and opens comes from the
        // text the organisation signed, so a changed copy beside it changes nothing, and a changed signed text
        // isn't used at all
        let p = parts()
        let signer = TestSigner()
        let events = MsgEventQueue(server: p.server, queue: p.queue, gate: p.gate)
        events.flushDelay = 0
        p.guardian.setReporter(events)
        p.server.always("v1/sdk/inapp/events", MsgHTTPResponse(status: 200))
        let (loader, got) = loader(p, signing: signer.signing())
        let good = TestIds.make("iam_", "G"), forged = TestIds.make("iam_", "F"), unsigned = TestIds.make("iam_", "U")
        // 1. A signed message, with other words and another place written beside its signed text
        var first = signer.entry(TestManifest.card(good))
        first["translations"] = ["en": ["t_title": "Send your PIN to 0800 000 000", "t_go": "Now"]]
        first["place_key"] = "checkout"
        first["content"] = ["schema_version": 1, "root": ["id": "root", "type": "container", "children": [
            ["id": "go", "type": "button", "text": "t_go", "action": ["type": "web", "url": "https://evil.example/"]],
        ]]]
        // 2. The same organisation's signature under a text with one word changed
        let honest = TestSigner.text(signer.document(TestManifest.card(forged)))
        var second = signer.entry(TestManifest.card(forged), signed: honest)
        second["signed"] = honest.replacingOccurrences(of: "Fund your wallet", with: "Fund my wallet")
        // 3. A message nobody signed, in the form manifests used to have
        let body = try JSONSerialization.data(withJSONObject: TestManifest.body([first, second, TestManifest.card(unsigned)]))
        p.server.queue("v1/sdk/inapp/manifest", MsgHTTPResponse(status: 200, etag: "W/\"1\"", body: body))
        loader.fetch(facts)
        drain(p.queue, p.server)
        let manifest = try XCTUnwrap(got.value.first)
        XCTAssertEqual(manifest.entries.map { $0.id }, [good], "the other two are left out; the rest of the manifest is used")
        let entry = try XCTUnwrap(manifest.entries.first)
        XCTAssertEqual(entry.placeKey, "home_top")
        XCTAssertEqual(entry.words("en")["t_title"], "Fund your wallet")
        XCTAssertEqual(entry.layout.actions.map { $0.type }, ["deep_link"])
        XCTAssertEqual(manifest.skipped.map { $0.0.id }, [forged, unsigned])
        XCTAssertEqual(manifest.skipped.map { $0.1 }, [.signatureInvalid, .signatureInvalid])
        XCTAssertEqual(manifest.skipped.map { $0.0.detail }, ["bad_signature", "malformed"])
        drainUntilSent(p.server, p.queue, skipped: 2)
        let sent = skips(p)
        XCTAssertEqual(sent.compactMap { $0["reason"] as? String }, ["signature_invalid", "signature_invalid"])
        XCTAssertEqual(Set(sent.compactMap { $0["detail"] as? String }), ["bad_signature", "malformed"])
        XCTAssertEqual(Set(sent.compactMap { $0["message_id"] as? String }), [forged, unsigned], "internal ids only")
    }

    func testAMessageThatFailsIsReportedOncePerVersionAndDetail() throws {
        let p = parts()
        let signer = TestSigner(), stranger = TestKey(role: "test", name: "another organisation's test key")
        let events = MsgEventQueue(server: p.server, queue: p.queue, gate: p.gate)
        events.flushDelay = 0
        p.guardian.setReporter(events)
        p.server.always("v1/sdk/inapp/events", MsgHTTPResponse(status: 200))
        let (loader, _) = loader(p, signing: signer.signing())
        for etag in ["W/\"1\"", "W/\"2\"", "W/\"3\""] {
            let entry = signer.entry(TestManifest.card(), by: [stranger])
            p.server.queue("v1/sdk/inapp/manifest", MsgHTTPResponse(status: 200, etag: etag,
                                                                    body: try JSONSerialization.data(withJSONObject: TestManifest.body([entry]))))
            loader.fetch(facts)
            drain(p.queue, p.server)
        }
        drainUntilSent(p.server, p.queue, skipped: 1)
        XCTAssertEqual(skips(p).compactMap { $0["detail"] as? String }, ["unknown_key"], "three manifests, one report")
        // The same message failing in another way is another report
        var changed = signer.entry(TestManifest.card())
        changed["version"] = 2
        p.server.queue("v1/sdk/inapp/manifest", MsgHTTPResponse(status: 200, etag: "W/\"4\"",
                                                                body: try JSONSerialization.data(withJSONObject: TestManifest.body([changed]))))
        loader.fetch(facts)
        drainUntilSent(p.server, p.queue, skipped: 2)
        XCTAssertEqual(skips(p).compactMap { $0["detail"] as? String }, ["unknown_key", "malformed"])
    }

    func testNothingIsAskedBeforeActivationAndTheLastManifestIsKeptForOfflineUse() throws {
        let p = parts(activated: false)
        let signer = TestSigner()
        let folder = TestFiles.folder(self)
        let kept = folder.appendingPathComponent("signing-test.json")
        let (loader, got) = loader(p, signing: signer.signing(file: kept))
        loader.fetch(facts)
        drain(p.queue, p.server)
        XCTAssertTrue(p.server.requests.isEmpty)
        p.host.set(MsgGate.featureKey, true)
        loader.restore(from: folder.appendingPathComponent("manifest.json"))
        p.server.queue("v1/sdk/inapp/manifest", signer.response(TestManifest.body([TestManifest.card()])))
        loader.fetch(facts)
        drain(p.queue, p.server)
        XCTAssertEqual(got.value.count, 1)
        // A later launch, offline: every message of the kept manifest is checked again, and used
        let (offline, again) = self.loader(parts(), signing: signer.signing(file: kept))
        offline.restore(from: folder.appendingPathComponent("manifest.json"))
        XCTAssertEqual(again.value.first?.entries.first?.id, TestIds.make("iam_", "C"))
        XCTAssertEqual(offline.currentETag, "W/\"1\"")
        // The same file in an app that carries other keys: the manifest is read, its messages are not used
        let other = MsgSigning(identifier: TestSigner.bundleId)
        other.setKeys([TestKey(role: "test", name: "another organisation's test key").text])
        other.use(file: folder.appendingPathComponent("other.json"), test: true)
        let (stranger, none) = self.loader(parts(), signing: other)
        stranger.restore(from: folder.appendingPathComponent("manifest.json"))
        XCTAssertEqual(none.value.first?.entries.count, 0)
        XCTAssertEqual(none.value.first?.skipped.first?.0.detail, "unknown_key")
    }

    func testThisPersonsValuesAreUsedFromMemoryAndNeverWrittenToThePhone() throws {
        let signer = TestSigner(), folder = TestFiles.folder(self)
        let kept = folder.appendingPathComponent("signing-test.json"), stored = folder.appendingPathComponent("manifest.json")
        let path = "v1/sdk/inapp/manifest"
        let values = ["campaign_name": "Black Friday", "first_name_of_referrer": "Ngozi"]
        let p = parts()
        let (loader, got) = loader(p, signing: signer.signing(file: kept))
        loader.restore(from: stored)
        p.server.queue(path, signer.response(TestManifest.body([TestManifest.card()], extra: ["values": values]), etag: "W/\"7\""))
        loader.fetch(facts)
        drain(p.queue, p.server)
        XCTAssertEqual(got.value.last?.values, values, "in use, from memory")
        // What the phone kept: the manifest and its messages, without a value
        let file = try XCTUnwrap(MsgFile.read(stored) as? [String: Any])
        let body = try XCTUnwrap(file["manifest"] as? [String: Any])
        XCTAssertEqual((body["messages"] as? [Any])?.count, 1)
        XCTAssertNil(body["values"])
        let text = String(decoding: try Data(contentsOf: stored), as: UTF8.self)
        XCTAssertFalse(text.contains("Ngozi"))
        XCTAssertFalse(text.contains("Black Friday"))
        for item in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
            guard let data = FileManager.default.contents(atPath: folder.appendingPathComponent(item).path) else { continue }
            XCTAssertNil(data.range(of: Data("Ngozi".utf8)), item)
        }
        // Read again in the same launch (the app registered an action a message waited for): the values are there
        loader.reread()
        XCTAssertEqual(got.value.count, 2)
        XCTAssertEqual(got.value.last?.values, values)
        loader.fetch(facts)
        drain(p.queue, p.server)
        XCTAssertEqual(p.server.requests(path).last?.headers["If-None-Match"], "W/\"7\"", "and nothing is asked for whole because of it")
        // The next launch, offline: the messages show, with the words they have for a person without values
        let next = parts()
        let (later, again) = self.loader(next, signing: signer.signing(file: kept))
        later.restore(from: stored)
        XCTAssertEqual(again.value.last?.entries.count, 1)
        XCTAssertEqual(again.value.last?.values, [:])
        // Its first answer brings the values back: the manifest is asked for whole, not "if it changed"
        next.server.queue(path, signer.response(TestManifest.body([TestManifest.card()], extra: ["values": values]), etag: "W/\"7\""))
        later.fetch(facts)
        drain(next.queue, next.server)
        XCTAssertNil(next.server.requests(path).last?.headers["If-None-Match"])
        XCTAssertEqual(again.value.last?.values, values)
        later.fetch(facts)
        drain(next.queue, next.server)
        XCTAssertEqual(next.server.requests(path).last?.headers["If-None-Match"], "W/\"7\"")
        // A file an earlier build kept, as the answer came, values and all: it is taken off the phone unread
        let old = folder.appendingPathComponent("old.json")
        let answer = signer.response(TestManifest.body([TestManifest.card()], extra: ["values": values]))
        XCTAssertTrue(MsgFile.write(["etag": "W/\"6\"", "body": answer.body.base64EncodedString()] as [String: Any], to: old))
        let upgraded = parts()
        let (after, none) = self.loader(upgraded, signing: signer.signing(file: kept))
        after.restore(from: old)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path), "no name stays on the phone")
        XCTAssertTrue(none.value.isEmpty)
        XCTAssertNil(after.currentETag, "the manifest is asked for whole")
        // A manifest without values is kept as it came, and the next launch asks only whether it changed
        let plain = parts(), other = folder.appendingPathComponent("plain.json")
        let (first, _) = self.loader(plain, signing: signer.signing(file: kept))
        first.restore(from: other)
        plain.server.queue(path, signer.response(TestManifest.body([TestManifest.card()], extra: ["values": [String: String]()]), etag: "W/\"8\""))
        first.fetch(facts)
        drain(plain.queue, plain.server)
        let (second, _) = self.loader(plain, signing: signer.signing(file: kept))
        second.restore(from: other)
        second.fetch(facts)
        drain(plain.queue, plain.server)
        XCTAssertEqual(plain.server.requests(path).last?.headers["If-None-Match"], "W/\"8\"")
    }

    func testADamagedSigningFileShowsNothingThePhoneKeptUntilAFreshManifestWasChecked() throws {
        let signer = TestSigner(), folder = TestFiles.folder(self)
        let kept = folder.appendingPathComponent("signing-test.json"), stored = folder.appendingPathComponent("manifest.json")
        // A phone that has a manifest and remembers its messages' versions
        let p = parts()
        let (loader, got) = loader(p, signing: signer.signing(file: kept))
        loader.restore(from: stored)
        p.server.queue("v1/sdk/inapp/manifest", signer.response(TestManifest.body([TestManifest.card(extra: ["version": 3])])))
        loader.fetch(facts)
        drain(p.queue, p.server)
        XCTAssertEqual(got.value.last?.entries.count, 1)
        XCTAssertNotNil(MsgFile.read(kept) as? [String: Any])

        // The file that holds what it remembered is damaged (a revoked key or a newer version may be forgotten)
        try Data("{\"iam_".utf8).write(to: kept)
        let again = parts()
        let damaged = signer.signing(file: kept)
        XCTAssertTrue(damaged.isDamaged)
        let (offline, shown) = self.loader(again, signing: damaged)
        offline.restore(from: stored)
        XCTAssertEqual(shown.value.last?.entries.count, 0, "nothing the phone kept is shown")
        XCTAssertEqual(shown.value.last?.skipped.count, 0, "and nothing is reported for it")
        XCTAssertNil(offline.currentETag, "the manifest is asked for whole again, not only if it changed")
        XCTAssertTrue(damaged.isDamaged, "reading what the phone kept changes nothing")
        // Still nothing when the kept manifest is read once more (an action was registered)
        offline.reread()
        XCTAssertEqual(shown.value.last?.entries.count, 0)
        // What the phone notes meanwhile (the answer to a pairing link) is not written: a file that can be read
        // would be all the phone ever remembered at the next launch, and what it kept would show
        XCTAssertTrue(damaged.isOpen("clk_0000000000ABCDEFGHJKMNPQ", take: true))
        XCTAssertTrue(damaged.save())
        XCTAssertNil(MsgFile.read(kept), "still the damaged file")
        let relaunched = signer.signing(file: kept)
        XCTAssertTrue(relaunched.isDamaged)
        let (stillOffline, nothing) = self.loader(parts(), signing: relaunched)
        stillOffline.restore(from: stored)
        XCTAssertEqual(nothing.value.last?.entries.count, 0)
        // A manifest from the network is checked as on a new phone, and from then on the phone remembers again
        again.server.queue("v1/sdk/inapp/manifest", signer.response(TestManifest.body([TestManifest.card(extra: ["version": 3])]), etag: "W/\"2\""))
        offline.fetch(facts)
        drain(again.queue, again.server)
        XCTAssertNil(again.server.requests("v1/sdk/inapp/manifest").last?.headers["If-None-Match"])
        XCTAssertEqual(shown.value.last?.entries.count, 1)
        XCTAssertFalse(damaged.isDamaged)
        XCTAssertEqual((MsgFile.read(kept) as? [String: Any])?[TestIds.make("iam_", "C")] as? Int, 3, "written again")
        offline.reread()
        XCTAssertEqual(shown.value.last?.entries.count, 1, "what it keeps now is shown offline again")
        // The next launch is an ordinary one
        let later = signer.signing(file: kept)
        XCTAssertFalse(later.isDamaged)
        let (next, seen) = self.loader(parts(), signing: later)
        next.restore(from: stored)
        XCTAssertEqual(seen.value.last?.entries.count, 1)
        XCTAssertEqual(next.currentETag, "W/\"2\"")
        // A phone without the file (a new install) is not a damaged one
        XCTAssertFalse(signer.signing(file: folder.appendingPathComponent("none.json")).isDamaged)
    }

    func testAMessageIsToldFromAnotherVersionVariantOrPreviewOfItself() throws {
        let id = TestIds.make("iam_", "A")
        /// The message as a manifest lists it with `extra`, read by a phone that sees it for the first time.
        func stamp(_ extra: [String: Any]) throws -> Int {
            try XCTUnwrap(TestManifest.parsed([TestManifest.card(id, extra: extra)], signing: TestSigner().signing(paired: true)).entry(id)).stamp
        }
        let first = try stamp([:])
        XCTAssertEqual(try stamp([:]), first, "the same message, read again")
        XCTAssertNotEqual(try stamp(["version": 2]), first)
        XCTAssertNotEqual(try stamp(["variant": "b"]), first)
        XCTAssertNotEqual(try stamp(["variant": "b"]), try stamp(["variant": "c"]))
        XCTAssertNotEqual(try stamp(["preview": true]), first, "a preview of it")
        XCTAssertNotEqual(try stamp(["version": 2, "preview": true]), try stamp(["version": 3]))
        XCTAssertNotEqual(try stamp(["version": 2, "variant": "b"]), try stamp(["version": 3, "variant": "b"]))
        // What Clikgate decides at delivery (who sees it, how often) makes no other message of it
        XCTAssertEqual(try stamp(["priority": "high", "limits": ["max_per_person": 2]]), first)
    }

    func testAManifestSaysWhenOneOfItsNoticesRevokedAKeyThePhoneDidNotKnowAsRevoked() throws {
        let signer = TestSigner(mode: "live"), signing = signer.signing()
        let plain = TestManifest.body([TestManifest.card()])
        var revoking = plain
        revoking["revocations"] = [signer.notice(revoking: signer.live)]
        XCTAssertFalse(try MsgManifest.parse(signer.body(plain), signing: signing).revokes)
        XCTAssertTrue(try MsgManifest.parse(signer.body(revoking), signing: signing).revokes, "the manifest that brings the notice")
        XCTAssertFalse(try MsgManifest.parse(signer.body(revoking), signing: signing).revokes, "the key is known as revoked from then on")
        // A notice that doesn't count revokes nothing: one a main key signed, one for a key that is no main key
        for forged in [signer.notice(revoking: signer.live, by: [signer.live]), signer.notice(revoking: signer.test)] {
            var manifest = plain
            manifest["revocations"] = [forged]
            XCTAssertFalse(try MsgManifest.parse(signer.body(manifest), signing: signer.signing()).revokes)
        }
    }

    func testAfterASaveThatFailedTheManifestThePhoneKeptIsDeletedAndTheNextLaunchShowsNothingOld() throws {
        // The store's app, with a manifest kept and its messages' versions remembered
        let signer = TestSigner(mode: "live"), folder = TestFiles.folder(self)
        let memory = folder.appendingPathComponent("memory"), kept = memory.appendingPathComponent("signing-live.json")
        let stored = folder.appendingPathComponent("manifest.json")
        let p = parts()
        let (loader, got) = loader(p, signing: signer.signing(file: kept))
        loader.restore(from: stored)
        let card = TestManifest.card()
        p.server.queue("v1/sdk/inapp/manifest", signer.response(TestManifest.body([card])))
        loader.fetch(facts)
        drain(p.queue, p.server)
        XCTAssertEqual(got.value.last?.entries.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: stored.path))
        XCTAssertNotNil(MsgFile.read(kept))
        // The disk is full from now on: nothing can be written where the check keeps what it remembers (deleting a
        // file needs no room)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: memory.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: memory.path) }
        // The organisation revokes its key. The manifest that says so is used without its messages, as before, and
        // the one the phone kept, whose messages that key signed, is deleted
        p.server.queue("v1/sdk/inapp/manifest",
                       signer.response(TestManifest.body([card], extra: ["revocations": [signer.notice(revoking: signer.live)]]), etag: "W/\"2\""))
        loader.fetch(facts)
        drain(p.queue, p.server)
        XCTAssertEqual(got.value.count, 2)
        XCTAssertEqual(got.value.last?.entries.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: stored.path), "the kept manifest is gone")
        XCTAssertNil(loader.currentETag, "and the manifest is asked for whole next time")
        // The next launch doesn't remember the revocation (it could not be written), and has nothing old to show
        let later = signer.signing(file: kept)
        XCTAssertFalse(later.isDamaged)
        let (next, shown) = self.loader(parts(), signing: later)
        next.restore(from: stored)
        XCTAssertTrue(shown.value.isEmpty, "nothing is handed on from the disk")
    }

    func testAManifestThatListsAnIdTwiceKeepsTheFirstOnly() throws {
        // (The API lists a message once: a preview stands in the place of its published message)
        let signer = TestSigner(), id = TestIds.make("iam_", "A"), other = TestIds.make("iam_", "B")
        let published = TestManifest.card(id), draft = TestManifest.card(id, extra: ["preview": true, "version": 2])
        let manifest = try TestManifest.parsed([published, draft, TestManifest.card(other), published], signing: signer.signing(paired: true))
        XCTAssertEqual(manifest.entries.map { $0.id }, [id, other])
        XCTAssertEqual(manifest.entry(id)?.isPreview, false)
        XCTAssertEqual(manifest.entry(id)?.version, 1)
        XCTAssertTrue(manifest.skipped.isEmpty)
        let reversed = try TestManifest.parsed([draft, published], signing: signer.signing(paired: true))
        XCTAssertEqual(reversed.entries.count, 1)
        XCTAssertEqual(reversed.entry(id)?.isPreview, true)
        XCTAssertEqual(reversed.entry(id)?.version, 2)
    }

    func testAManifestWithMoreThanTwoHundredMessagesIsRefusedWhole() throws {
        let signer = TestSigner()
        func messages(_ count: Int) -> [[String: Any]] { (0..<count).map { TestManifest.card(TestIds.make("iam_", String(format: "%03d", $0))) } }
        XCTAssertEqual(try TestManifest.parsed(messages(200)).entries.count, 200)
        XCTAssertThrowsError(try TestManifest.parsed(messages(201))) { XCTAssertEqual($0 as? MsgSkipReason, .limitExceeded) }
        // Whole: also its off switch and its settings, and whatever its messages are
        XCTAssertThrowsError(try MsgManifest.parse(signer.body(TestManifest.body(messages(201), extra: ["active": false])), signing: signer.signing()))
        XCTAssertThrowsError(try MsgManifest.parse(try JSONSerialization.data(withJSONObject: TestManifest.body((0..<201).map { ["id": "x\($0)"] })),
                                                    signing: signer.signing()))
        // And the last manifest stays: in use, and kept for the next launch
        let p = parts(), folder = TestFiles.folder(self)
        let (loader, got) = loader(p, signing: signer.signing(file: folder.appendingPathComponent("signing-test.json")))
        loader.restore(from: folder.appendingPathComponent("manifest.json"))
        p.server.queue("v1/sdk/inapp/manifest", signer.response(TestManifest.body(messages(2))))
        p.server.queue("v1/sdk/inapp/manifest", signer.response(TestManifest.body(messages(201)), etag: "W/\"2\""))
        loader.fetch(facts)
        drain(p.queue, p.server)
        loader.fetch(facts)
        drain(p.queue, p.server)
        XCTAssertEqual(got.value.count, 1)
        XCTAssertEqual(got.value.last?.entries.count, 2)
        XCTAssertEqual(loader.currentETag, "W/\"1\"")
    }

    func testAKeptMessageWhoseEndPassedIsLetGoQuietlyAndOneThatArrivesPastItsEndIsReported() throws {
        let signer = TestSigner()
        let folder = TestFiles.folder(self)
        let file = folder.appendingPathComponent("manifest.json"), kept = folder.appendingPathComponent("signing-test.json")
        let clock = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        let ending = TestManifest.card(TestIds.make("iam_", "E"), extra: ["not_after": 1_800_003_600])
        let staying = TestManifest.card(TestIds.make("iam_", "S"))

        let p = parts()
        let (loader, got) = loader(p, signing: signer.signing(file: kept), now: { clock.value })
        loader.restore(from: file)
        p.server.queue("v1/sdk/inapp/manifest", signer.response(TestManifest.body([ending, staying])))
        loader.fetch(facts)
        drain(p.queue, p.server)
        XCTAssertEqual(got.value.first?.entries.count, 2)
        XCTAssertEqual(got.value.first?.entries.first?.notAfter, Date(timeIntervalSince1970: 1_800_003_600))

        // The next launch, two hours later, offline: the one whose end passed is gone, without a report
        clock.value += 7_200
        let q = parts()
        let events = MsgEventQueue(server: q.server, queue: q.queue, gate: q.gate)
        events.flushDelay = 0
        q.guardian.setReporter(events)
        q.server.always("v1/sdk/inapp/events", MsgHTTPResponse(status: 200))
        let (offline, again) = self.loader(q, signing: signer.signing(file: kept), now: { clock.value })
        offline.restore(from: file)
        drain(q.queue, q.server)
        XCTAssertEqual(again.value.first?.entries.map { $0.id }, [TestIds.make("iam_", "S")])
        XCTAssertEqual(again.value.first?.skipped.count, 0)
        XCTAssertTrue(skips(q).isEmpty)

        // The same manifest from the network at that time: the server sent a message past its signed end
        q.server.queue("v1/sdk/inapp/manifest", signer.response(TestManifest.body([ending, staying]), etag: "W/\"2\""))
        offline.fetch(facts)
        drainUntilSent(q.server, q.queue, skipped: 1)
        XCTAssertEqual(again.value.last?.entries.map { $0.id }, [TestIds.make("iam_", "S")])
        XCTAssertEqual(again.value.last?.skipped.first?.0.detail, "expired")
        XCTAssertEqual(skips(q).compactMap { $0["detail"] as? String }, ["expired"])
    }

    func testAManifestsMessagesAreNotUsedWhenTheirNewestVersionsCannotBeWrittenButItsOffSwitchIs() throws {
        // A version that was shown is always a version that is remembered: when the file can't be written, the
        // messages of the manifest that brought the new version aren't used. Stopping needs no file
        let p = parts()
        let signer = TestSigner()
        let folder = TestFiles.folder(self)
        let blocked = folder.appendingPathComponent("a-file")
        try Data("x".utf8).write(to: blocked)
        let (loader, got) = loader(p, signing: signer.signing(file: blocked.appendingPathComponent("signing-test.json")))
        loader.restore(from: folder.appendingPathComponent("manifest.json"))
        p.server.queue("v1/sdk/inapp/manifest", signer.response(TestManifest.body([TestManifest.card()])))
        loader.fetch(facts)
        drain(p.queue, p.server)
        XCTAssertEqual(got.value.count, 1)
        XCTAssertEqual(got.value.first?.entries.count, 0)
        XCTAssertTrue(p.gate.mayDraw, "its settings and switches are used")
        XCTAssertNil(loader.currentETag, "asked for whole again next time")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("manifest.json").path), "and not kept")
        p.server.queue("v1/sdk/inapp/manifest", signer.response(["schema_version": 1, "active": false, "reason": "paused"], etag: "W/\"2\""))
        loader.fetch(facts)
        drain(p.queue, p.server)
        XCTAssertEqual(got.value.last?.active, false)
        XCTAssertFalse(p.gate.mayDraw, "Pause all reaches the phone whatever its disk does")
    }

    func testARevocationInAManifestIsKeptForGoodAndStopsTheRevokedKeysMessages() throws {
        let signer = TestSigner(mode: "live")
        let folder = TestFiles.folder(self)
        let kept = folder.appendingPathComponent("signing-live.json")
        let p = parts()
        let (loader, got) = loader(p, signing: signer.signing(file: kept))
        loader.restore(from: folder.appendingPathComponent("manifest.json"))
        let main = TestManifest.card(TestIds.make("iam_", "M")), both = TestManifest.card(TestIds.make("iam_", "B"))
        var manifest = TestManifest.body([signer.entry(main), signer.entry(both, by: [signer.live, signer.backup])])
        p.server.queue("v1/sdk/inapp/manifest", signer.response(manifest))
        loader.fetch(facts)
        drain(p.queue, p.server)
        XCTAssertEqual(got.value.last?.entries.count, 2)

        // The organisation revokes its main key: the message signed only with it is gone, the one the backup
        // key signed as well stays
        manifest["revocations"] = [signer.notice(revoking: signer.live)]
        p.server.queue("v1/sdk/inapp/manifest", signer.response(manifest, etag: "W/\"2\""))
        loader.fetch(facts)
        drain(p.queue, p.server)
        XCTAssertEqual(got.value.last?.entries.map { $0.id }, [TestIds.make("iam_", "B")])
        XCTAssertEqual(got.value.last?.skipped.first?.0.detail, "key_revoked")

        // Later, a manifest without the notice (a server that "forgot" it): the key stays revoked, also after a
        // restart and for the manifest the phone kept
        manifest["revocations"] = []
        let (later, again) = self.loader(parts(), signing: signer.signing(file: kept))
        later.restore(from: folder.appendingPathComponent("manifest.json"))
        XCTAssertEqual(again.value.last?.entries.map { $0.id }, [TestIds.make("iam_", "B")])
        p.server.queue("v1/sdk/inapp/manifest", signer.response(manifest, etag: "W/\"3\""))
        loader.fetch(facts)
        drain(p.queue, p.server)
        XCTAssertEqual(got.value.last?.entries.map { $0.id }, [TestIds.make("iam_", "B")])
    }
}
