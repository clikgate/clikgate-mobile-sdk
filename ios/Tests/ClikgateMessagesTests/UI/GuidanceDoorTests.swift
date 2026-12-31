import UIKit
import XCTest
@_spi(ClikgateBlocks) @_spi(ClikgateGuidance) @testable import ClikgateMessages

/// A message the guidance add-on hands in: checked, read and drawn like any other in-app message, in a place of
/// its own, and its view counted the way every view is (a second on screen, at least half of it visible).
@MainActor
final class GuidanceDoorTests: XCTestCase {
    override func tearDown() async throws {
        MsgBlockHost.lock.lock()
        MsgDoor.listed = []
        MsgDoor.turn = nil
        MsgBlockHost.lock.unlock()
    }

    func testAMessageOfTheAddOnIsDrawnInItsOwnPlaceAndItsViewIsCountedLikeAnyOther() throws {
        let stage = Stage(self)
        stage.services.gate.setRemote(.unknown)
        let server = FakeServer(), signer = TestSigner()
        // Clikgate's own manifest has no message: the only one comes from the add-on's list
        server.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body([])))
        let id = TestIds.make("iam_", "G"), key = "cg_g_" + id.lowercased()
        let entry = signer.entry(TestManifest.card(id, place: "home_top", format: "tooltip"))
        MsgDoor.set([entry]) { Self.turn($0) }
        let presenter = MsgPresenter(runtime: stage.runtime, server: server, links: PresenterTests.FakeLinks(),
                                     stateRoot: stage.folder.appendingPathComponent("state"))
        presenter.assetFetcher = PresenterTests.FakeFetcher([])
        presenter.languageOverride = "en"
        presenter.events.flushDelay = 60
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 80, width: 320, height: 0))
        stage.root.view.addSubview(place)
        place.onHeightChange = { [weak place] height, _ in place?.frame.size.height = height }
        let slot = MsgSlot(key: key)
        slot.place = place
        addTeardownBlock { @MainActor in presenter.runtime.hideAll() }
        presenter.start()
        presenter.register(slot)

        wait(5, "the message in its place", until: { place.content != nil })
        XCTAssertEqual(slot.showing, id)
        XCTAssertFalse(presenter.placeKeys.contains(key), "not one of the app's places: the dashboard isn't told of it")

        wait(3, "a view after a second on screen", until: { presenter.events.waiting.contains { $0["type"] as? String == "inapp_view" } })
        let view = try XCTUnwrap(presenter.events.waiting.first { $0["type"] as? String == "inapp_view" })
        XCTAssertGreaterThanOrEqual(view["visible_ms"] as? Int ?? 0, 1_000)
        XCTAssertGreaterThanOrEqual(view["visible_percent"] as? Int ?? 0, 50)
        XCTAssertLessThanOrEqual(view["visible_percent"] as? Int ?? 101, 100)
        XCTAssertEqual(view["place_key"] as? String, key)
        XCTAssertEqual(presenter.events.waiting.filter { $0["type"] as? String == "inapp_view" }.count, 1, "once")
    }

    /// What the add-on does with a checked guidance document, in short: a message for a place of its own, with the
    /// blocks of the tooltip, or of the step its tour is at.
    nonisolated static func turn(_ signed: [String: Any]) -> [String: Any]? {
        guard var message = signed["message"] as? [String: Any], let id = signed["message_id"] as? String,
              ["tooltip", "spotlight", "coach_marks"].contains((message["format"] as? String) ?? ""),
              var content = message["content"] as? [String: Any] else { return nil }
        if let steps = content["steps"] as? [[String: Any]] { content["root"] = steps[min(step.value, steps.count - 1)]["root"] }
        if step.value > 0, var root = content["root"] as? [String: Any], var children = root["children"] as? [[String: Any]], !children.isEmpty,
           content["steps"] == nil {
            // (A tour's second step, for a test's own card: its heading says something else)
            children[0]["text"] = "t_go"
            root["children"] = children
            content["root"] = root
        }
        for key in ["steps", "anchor", "dismiss", "controls", "auto_dismiss_seconds"] { content[key] = nil }
        message["content"] = content
        message["format"] = "inline_card"
        message["place_key"] = "cg_g_" + id.lowercased()
        var turned = signed
        turned["message"] = message
        turns.value += 1
        return turned
    }

    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var held = 0
        var value: Int {
            get { lock.lock(); defer { lock.unlock() }; return held }
            set { lock.lock(); held = newValue; lock.unlock() }
        }
    }

    static let step = Box(), turns = Box()

    override func setUp() async throws {
        Self.step.value = 0
        Self.turns.value = 0
    }

    private func hand(_ entries: [Any]) {
        MsgBlockHost.lock.lock()
        MsgDoor.listed = entries
        MsgDoor.turn = { Self.turn($0) }
        MsgBlockHost.lock.unlock()
    }

    // MARK: The manifest's own limit

    func testTheAddOnsEntriesNeverMakeEngageRefuseItsOwnManifest() throws {
        let signer = TestSigner(mode: "live"), signing = signer.signing()
        var own: [[String: Any]] = []
        for index in 0..<200 { own.append(TestManifest.card(TestIds.make("iam_", String(format: "%03d", index)))) }
        let guide = TestIds.make("iam_", "G")
        hand([signer.entry(TestManifest.card(guide, format: "tooltip")), signer.entry(TestManifest.card(TestIds.make("iam_", "H"), format: "tooltip"))])
        let now = Date()
        // 200 of its own: read whole, and no room for the add-on's
        let full = try MsgManifest.parse(signer.body(TestManifest.body(own)), signing: signing, now: now)
        XCTAssertEqual(full.entries.count, 200)
        XCTAssertNil(full.entry(guide))
        // 199: one of the add-on's fits, the other doesn't
        let nearly = try MsgManifest.parse(signer.body(TestManifest.body(Array(own.dropLast()))), signing: signing, now: now)
        XCTAssertEqual(nearly.entries.count, 200)
        XCTAssertEqual(nearly.entry(guide)?.placeKey, "cg_g_" + guide.lowercased())
        // More than 200 of its own is refused as before, with or without the add-on
        XCTAssertThrowsError(try MsgManifest.parse(signer.body(TestManifest.body(own + [TestManifest.card(TestIds.make("iam_", "X"))])), signing: signing, now: now))
        // And a full manifest still takes a revoked key in: what that key signed is used no more
        let revoking = try MsgManifest.parse(signer.body(TestManifest.body(own, extra: ["revocations": [signer.notice(revoking: signer.live)]])),
                                             signing: signing, now: now)
        XCTAssertTrue(revoking.revokes)
        XCTAssertEqual(revoking.entries.count, 0)
        XCTAssertEqual(try MsgManifest.parse(signer.body(TestManifest.body(own)), signing: signing, now: now).entries.count, 0, "remembered")
    }

    // MARK: Real guidance messages

    func testTheApisOwnGuidanceMessagesPassEngagesCheckThroughTheDoor() throws {
        // shared/guidance-fixtures: the list the API answered, each message signed by the organisation's signer
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("shared/guidance-fixtures/index.json")
        let index = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: root)) as? [String: Any])
        func body(_ name: String) throws -> Data { Data(try XCTUnwrap((index[name] as? [String: Any])?["body_text"] as? String).utf8) }
        let list = try XCTUnwrap(try JSONSerialization.jsonObject(with: body("manifest")) as? [String: Any])
        let listed = try XCTUnwrap(list["messages"] as? [[String: Any]])
        let cases = try XCTUnwrap(index["messages"] as? [String: [String: Any]])
        XCTAssertEqual(Set(listed.compactMap { $0["id"] as? String }), Set(cases.values.compactMap { $0["id"] as? String }))
        XCTAssertEqual(cases.count, 4)
        let now = Date(timeIntervalSince1970: try XCTUnwrap((index["generated_at"] as? NSNumber)?.doubleValue))
        let signing = MsgSigning(identifier: try XCTUnwrap(index["ios_bundle_id"] as? String))
        signing.setKeys(TestSigner().keys)
        signing.use(file: FileManager.default.temporaryDirectory.appendingPathComponent("cg-signing-\(UUID().uuidString).json"), test: false)
        // Without the add-on Engage reads its own manifest and none of them
        let alone = try MsgManifest.parse(try body("engage_manifest"), signing: signing, now: now)
        XCTAssertEqual(alone.entries.count, 1)
        // With it, each is checked like any message and read as a message for its own place
        hand(listed)
        let read = try MsgManifest.parse(try body("engage_manifest"), signing: signing, now: now)
        XCTAssertEqual(read.entries.count, 5)
        XCTAssertEqual(read.skipped.count, 0)
        for (name, one) in cases {
            let id = try XCTUnwrap(one["id"] as? String), entry = try XCTUnwrap(read.entry(id), name)
            XCTAssertEqual(entry.placeKey, "cg_g_" + id.lowercased(), name)
            XCTAssertTrue(entry.format.isInline, name)
            XCTAssertEqual(entry.ref.version, one["version"] as? Int, name)
        }
        // A list entry whose signed text was changed is left out, and the rest stays
        var changed = listed
        changed[0]["signed"] = ((changed[0]["signed"] as? String) ?? "").replacingOccurrences(of: "wallet", with: "wallat")
        hand(changed)
        let rest = try MsgManifest.parse(try body("engage_manifest"), signing: signing, now: now)
        XCTAssertEqual(rest.entries.count, 4)
        XCTAssertNil(rest.entry((listed[0]["id"] as? String) ?? ""))
    }

    // MARK: A tour's step, and the moment to show

    private func started(_ entries: [Any], own: [[String: Any]] = []) -> (MsgPresenter, Stage) {
        let stage = Stage(self)
        stage.services.gate.setRemote(.unknown)
        let server = FakeServer(), signer = TestSigner()
        server.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body(own)))
        hand(entries)
        let presenter = MsgPresenter(runtime: stage.runtime, server: server, links: PresenterTests.FakeLinks(),
                                     stateRoot: stage.folder.appendingPathComponent("state"))
        presenter.assetFetcher = PresenterTests.FakeFetcher([])
        presenter.languageOverride = "en"
        presenter.events.flushDelay = 60
        addTeardownBlock { @MainActor in presenter.runtime.hideAll() }
        presenter.start()
        return (presenter, stage)
    }

    func testOneMessageIsReadAgainAloneAndDrawnAgainInItsPlace() throws {
        let signer = TestSigner()
        let id = TestIds.make("iam_", "G"), other = TestIds.make("iam_", "C"), key = "cg_g_" + id.lowercased()
        let listed = signer.entry(TestManifest.card(id, format: "tooltip"))
        let (presenter, stage) = started([listed], own: [TestManifest.card(other)])
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 80, width: 320, height: 0))
        stage.root.view.addSubview(place)
        let slot = MsgSlot(key: key)
        slot.place = place
        presenter.register(slot)
        wait(5, "the message in its place", until: { place.content != nil })
        let manifest = try XCTUnwrap(presenter.manifest), first = try XCTUnwrap(manifest.entry(id)), beside = try XCTUnwrap(manifest.entry(other))
        let turns = Self.turns.value
        // The tour went to its next step: that one message is read again, and nothing else of the manifest is
        Self.step.value = 1
        XCTAssertTrue(MsgDoor.again(listed))
        wait(5, "the step drawn again", until: { presenter.manifest?.entry(id) != nil && presenter.manifest?.entry(id) !== first && place.content != nil })
        XCTAssertEqual(Self.turns.value, turns + 1, "one document was read, not the manifest")
        XCTAssertTrue(presenter.manifest === manifest, "the manifest in use stays")
        XCTAssertTrue(manifest.entry(other) === beside)
        XCTAssertEqual(manifest.entries.count, 2)
        XCTAssertEqual(slot.showing, id, "the same showing, in the same place")
        // One that doesn't pass its check changes nothing, and the add-on is told
        let now = manifest.entry(id)
        var changed = listed
        changed["signed"] = ((listed["signed"] as? String) ?? "") + " "
        XCTAssertFalse(MsgDoor.again(changed))
        XCTAssertFalse(MsgDoor.again(signer.entry(TestManifest.card(TestIds.make("iam_", "Q"), format: "tooltip"))), "not one Engage holds")
        XCTAssertTrue(manifest.entry(id) === now)
        XCTAssertNotNil(manifest.entry(other))
    }

    func testGuidanceMayShowOnlyWhenAPopUpMay() throws {
        let signer = TestSigner()
        let id = TestIds.make("iam_", "G")
        let (presenter, _) = started([signer.entry(TestManifest.card(id, format: "tooltip"))])
        wait(5, "the manifest", until: { presenter.manifest?.entry(id) != nil })
        XCTAssertTrue(MsgPresenter.live === presenter)
        XCTAssertTrue(MsgDoor.mayShow(id, begin: false))
        // A pop-up is being made ready (its pictures are on their way): not on top of it a moment later
        presenter.overlayBusy = true
        XCTAssertFalse(MsgDoor.mayShow(id, begin: false))
        presenter.overlayBusy = false
        XCTAssertTrue(MsgDoor.mayShow(id, begin: false))
        XCTAssertFalse(MsgDoor.mayShow(TestIds.make("iam_", "Z"), begin: false), "a message Engage doesn't hold")
        XCTAssertNotNil(MsgDoor.checked, "Engage's manifest call was answered")
        // Counted as one of the session's pop-ups when it comes up: the organisation's limit (1 here) then holds
        XCTAssertTrue(MsgDoor.mayShow(id, begin: true))
        XCTAssertFalse(MsgDoor.mayShow(id, begin: false))
    }

    func testWithoutTheAddOnAGuidanceFormatIsNotShown() throws {
        let stage = Stage(self)
        stage.services.gate.setRemote(.unknown)
        let server = FakeServer(), signer = TestSigner()
        let id = TestIds.make("iam_", "G")
        server.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body([TestManifest.card(id, place: "home_top", format: "tooltip")])))
        let presenter = MsgPresenter(runtime: stage.runtime, server: server, links: PresenterTests.FakeLinks(),
                                     stateRoot: stage.folder.appendingPathComponent("state"))
        presenter.assetFetcher = PresenterTests.FakeFetcher([])
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 80, width: 320, height: 0))
        stage.root.view.addSubview(place)
        let slot = MsgSlot(key: "home_top")
        slot.place = place
        addTeardownBlock { @MainActor in presenter.runtime.hideAll() }
        presenter.start()
        presenter.register(slot)
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertNil(presenter.manifest?.entry(id))
        XCTAssertNil(place.content)
    }
}
