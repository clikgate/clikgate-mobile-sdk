import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// Stories end to end with a scripted server: a row of circles in a place, each opening its story over the app,
/// the header, what is counted and sent, triggers, the pop-up switch, phone previews and the device condition.
@MainActor
final class StoriesFeatureTests: XCTestCase {
    struct Rig {
        let stage: Stage
        let server: FakeServer
        let presenter: MsgPresenter
        let slot: MsgSlot
        let place: MsgPlaceView
    }

    typealias S = StoryAndVariableTests

    private func rig(_ messages: [[String: Any]], extra: [String: Any] = [:], picture: Data? = nil, device: String = "phone",
                     moves: Bool = false, links: MsgLinkSource = PresenterTests.FakeLinks(), pictures: [Data] = []) -> Rig {
        let stage = Stage(self)
        stage.services.gate.setRemote(.unknown)
        let server = FakeServer(), signer = TestSigner()
        server.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body(messages, extra: extra)))
        let presenter = MsgPresenter(runtime: stage.runtime, server: server, links: links, stateRoot: stage.folder.appendingPathComponent("state"))
        presenter.assetFetcher = PresenterTests.FakeFetcher(picture.map { [$0] } ?? pictures)
        presenter.languageOverride = "en"
        presenter.events.flushDelay = 60
        presenter.deviceType = device
        stage.runtime.stories.moves = { moves }
        let place = MsgPlaceView(frame: CGRect(x: 0, y: 80, width: 390, height: 0))
        stage.root.view.addSubview(place)
        place.onHeightChange = { [weak place] height, _ in place?.frame.size.height = height }
        let slot = MsgSlot(key: "home_stories")
        slot.place = place
        addTeardownBlock { @MainActor in presenter.runtime.hideAll() }
        presenter.start()
        presenter.register(slot)
        return Rig(stage: stage, server: server, presenter: presenter, slot: slot, place: place)
    }

    private func events(_ rig: Rig, _ type: String) -> [[String: Any]] {
        rig.presenter.events.waiting.filter { $0["type"] as? String == type }
    }

    private func circles(_ rig: Rig) -> MsgStoryCirclesView? { rig.place.content as? MsgStoryCirclesView }

    private func host(_ rig: Rig) -> MsgStoryHost { rig.presenter.runtime.stories }

    private func chrome(_ rig: Rig) -> MsgStoryChromeView? {
        host(rig).controller?.chromeView.subviews.compactMap { $0 as? MsgStoryChromeView }.first
    }

    private func openFirst(_ rig: Rig) {
        wait(5, "the circles", until: { self.circles(rig) != nil })
        circles(rig)?.cells.first?.fire()
        wait(10, "the story", until: { self.host(rig).isOpen })
    }

    // MARK: Circles

    func testAPlaceShowsItsStoriesAsCirclesNamedForScreenReadersAndShowingThemCountsNoView() throws {
        let rig = rig([S.message()])
        wait(5, "the circles", until: { self.circles(rig) != nil })
        let row = try XCTUnwrap(circles(rig))
        XCTAssertEqual(row.cells.count, 1)
        let circle = try XCTUnwrap(row.cells.first)
        XCTAssertEqual(circle.accessibilityLabel, "Story: Offers, not seen")
        XCTAssertTrue(circle.accessibilityTraits.contains(.button))
        rig.place.layoutIfNeeded()
        row.layoutIfNeeded()
        XCTAssertGreaterThanOrEqual(circle.bounds.width, 44)
        XCTAssertGreaterThanOrEqual(circle.bounds.height, 44)
        XCTAssertGreaterThan(rig.place.currentHeight, 0)
        spin(1.6)
        XCTAssertTrue(events(rig, "inapp_view").isEmpty, "showing the circles is no view")
    }

    func testUnseenStoriesComeFirstThenTheMoreImportantAndEightAtMost() throws {
        var list: [[String: Any]] = []
        for index in 1...9 {
            var message = S.message("S\(index)", extra: ["priority": index == 5 ? "high" : "normal"])
            message["translations"] = ["en": ["t_title": "Title", "t_go": "Go", "t_label": "Story \(index)"]]
            list.append(message)
        }
        let rig = rig(list)
        wait(5, "the circles", until: { self.circles(rig) != nil })
        var names = try XCTUnwrap(circles(rig)).cells.map { $0.accessibilityLabel ?? "" }
        XCTAssertEqual(names.count, 8)
        XCTAssertEqual(names[0], "Story: Story 5, not seen")
        XCTAssertEqual(names[1], "Story: Story 1, not seen")
        // Story 5 opened: it goes after the eight not seen, so out of the row
        rig.presenter.ledger.saw(TestIds.make("iam_", "S5") + ":1")
        rig.presenter.refreshAll()
        wait(5, "the row again", until: { self.circles(rig)?.cells.first?.accessibilityLabel == "Story: Story 1, not seen" })
        names = try XCTUnwrap(circles(rig)).cells.map { $0.accessibilityLabel ?? "" }
        XCTAssertEqual(names.count, 8)
        XCTAssertFalse(names.contains { $0.contains("Story 5") })
        // Story 1 opened too: now Story 5 and Story 1 are the seen ones, Story 5 first (more important)
        rig.presenter.ledger.saw(TestIds.make("iam_", "S1") + ":1")
        rig.presenter.refreshAll()
        wait(5, "the row with a seen story", until: { self.circles(rig)?.cells.last?.accessibilityLabel?.hasSuffix(", seen") == true })
        names = try XCTUnwrap(circles(rig)).cells.map { $0.accessibilityLabel ?? "" }
        XCTAssertEqual(names.last, "Story: Story 5, seen", "seen stories come after the ones not seen, then by priority")
    }

    func testACircleShowsOnlyWhenEveryPartsPictureIsStoredAndAnEmptyPlaceTakesNoRoom() throws {
        let picture = TestImages.data(width: 720, height: 360)
        let sha = MsgDigest.sha256Hex(picture), asset = TestIds.make("ias_", "P")
        var b = S.part("b")
        b["root"] = ["id": "r_b", "type": "container", "children": [["id": "img", "type": "image", "asset_id": asset, "alt": "t_title"]]]
        let message = S.message(content: S.story([S.part("a"), b]), extra: ["assets": [["asset_id": asset, "width": 360, "height": 180, "variants": [
            "1x": ["sha256": sha, "bytes": picture.count], "2x": ["sha256": sha, "bytes": picture.count], "3x": ["sha256": sha, "bytes": picture.count],
        ]]]])
        let missing = rig([message])
        wait(5, "the manifest", until: { missing.presenter.manifest != nil })
        spin(1)
        XCTAssertNil(missing.place.content, "a picture of the second part isn't stored: no circle")
        XCTAssertEqual(missing.place.currentHeight, 0)
        XCTAssertTrue(missing.place.isHidden)
        let ready = rig([message], picture: picture)
        wait(5, "the circle once every picture is stored", until: { self.circles(ready) != nil })
    }

    func testAStoryForTabletsShowsOnlyOnATablet() throws {
        let conditions: [String: Any] = ["match": "all", "conditions": [["type": "device", "values": ["tablet"]]]]
        let phone = rig([S.message(extra: ["device_conditions": conditions])], device: "phone")
        wait(5, "the manifest", until: { phone.presenter.manifest != nil })
        spin(0.5)
        XCTAssertNil(circles(phone))
        let tablet = rig([S.message(extra: ["device_conditions": conditions])], device: "tablet")
        wait(5, "the circles on a tablet", until: { self.circles(tablet) != nil })
    }

    // MARK: Opening

    func testATapOnACircleOpensTheStoryCountsOneViewAndClosingSaysWhere() throws {
        let rig = rig([S.message()])
        openFirst(rig)
        let header = try XCTUnwrap(chrome(rig), "the header and the bars")
        XCTAssertEqual(header.barCount, 2)
        XCTAssertTrue(header.title.attributedText?.string.contains("Offers") == true, "the story's label in the header")
        // Parts don't move on by themselves here: next and back buttons, named, 44 points
        XCTAssertFalse(header.nextButton.isHidden)
        XCTAssertEqual(header.nextButton.accessibilityLabel, "Next")
        XCTAssertEqual(header.backButton.accessibilityLabel, "Back")
        header.layoutIfNeeded()
        XCTAssertEqual(header.nextButton.bounds.width, 44)
        XCTAssertGreaterThanOrEqual(host(rig).controller?.closeButton.bounds.width ?? 0, 32)
        wait(5, "the first part", until: { !self.events(rig, "inapp_story_part_view").isEmpty })
        XCTAssertEqual(events(rig, "inapp_story_part_view").first?["slide_id"] as? String, "a")
        XCTAssertNil(events(rig, "inapp_story_part_view").first?["place_key"], "a story shows over the screen")
        wait(4, "one view", until: { self.events(rig, "inapp_view").count == 1 })
        XCTAssertEqual(rig.presenter.ledger.overlaysShown, 0, "a story the person opened counts no pop-up limit")
        // Next with the button
        header.nextButton.fire()
        wait(5, "the second part", until: { self.events(rig, "inapp_story_part_view").count == 2 })
        XCTAssertEqual(events(rig, "inapp_story_part_view").last?["slide_id"] as? String, "b")
        host(rig).close()
        wait(5, "where it was closed", until: { !self.events(rig, "inapp_story_close").isEmpty })
        XCTAssertEqual(events(rig, "inapp_story_close").first?["slide_id"] as? String, "b")
        spin(0.4)
        XCTAssertTrue(events(rig, "inapp_dismiss").isEmpty, "a story says where it was closed in its own event")
        XCTAssertTrue(events(rig, "inapp_story_complete").isEmpty)
        XCTAssertEqual(events(rig, "inapp_view").count, 1, "one view for one story opened, however many parts")
        wait(5, "the seen circle", until: { self.circles(rig)?.cells.first?.accessibilityLabel == "Story: Offers, seen" })
    }

    func testAStoryWatchedToTheEndIsComplete() throws {
        let rig = rig([S.message()])
        openFirst(rig)
        host(rig).next()
        wait(5, "the second part", until: { self.events(rig, "inapp_story_part_view").count == 2 })
        host(rig).next()
        wait(5, "the end", until: { !self.events(rig, "inapp_story_complete").isEmpty })
        wait(5, "the story to close", until: { !self.host(rig).isBusy })
        XCTAssertTrue(events(rig, "inapp_story_close").isEmpty)
    }

    func testAPartsButtonIsATapOfThatButtonOnThatPart() throws {
        let rig = rig([S.message()])
        var opened: [String] = []
        rig.presenter.pathHandler = { path, _ in opened.append(path); return true }
        openFirst(rig)
        wait(5, "the part", until: { self.host(rig).currentSurface != nil })
        let button = try XCTUnwrap(host(rig).currentSurface?.subviews.flatMap { [$0] + $0.subviews }.compactMap { $0 as? MsgBoxView }
            .first { $0.box.kind == .button })
        button.tapped()
        XCTAssertEqual(opened, ["/offers"])
        let tap = try XCTUnwrap(events(rig, "inapp_tap").first)
        XCTAssertEqual(tap["button_id"] as? String, "b0_a")
        XCTAssertEqual(tap["slide_id"] as? String, "a")
        wait(5, "the story to close", until: { !self.host(rig).isBusy })
    }

    // MARK: Memory

    func testAStoryOfFullScreenPicturesHoldsThePicturesOfTwoPartsAtMostToItsLastPart() throws {
        var parts: [[String: Any]] = [], assets: [[String: Any]] = [], pictures: [Data] = []
        for index in 0..<5 {
            // (Each part its own picture: no two parts share a decoded one)
            let picture = TestImages.data(width: 720 + index * 16, height: 1_280)
            let sha = MsgDigest.sha256Hex(picture), asset = TestIds.make("ias_", "P\(index)")
            var part = S.part("p\(index)")
            part["root"] = ["id": "r\(index)", "type": "container", "children": [["id": "img\(index)", "type": "image", "asset_id": asset, "alt": "t_title"]]]
            parts.append(part)
            pictures.append(picture)
            assets.append(["asset_id": asset, "width": 360, "height": 640, "variants": [
                "1x": ["sha256": sha, "bytes": picture.count], "2x": ["sha256": sha, "bytes": picture.count], "3x": ["sha256": sha, "bytes": picture.count],
            ]])
        }
        let rig = rig([S.message(content: S.story(parts), extra: ["assets": assets])], pictures: pictures)
        let budget = rig.stage.services.budget, decoder = rig.stage.services.decoder
        XCTAssertFalse(host(rig).lean)
        autoreleasepool { openFirst(rig) }
        wait(10, "the second part made ready ahead", until: { self.host(rig).holdsAhead })
        // What the part that is up and the next one take together (the decoder's own spare copies let go of)
        decoder.dropRecent()
        let two = budget.usedBytes
        XCTAssertGreaterThan(two, 0)
        for index in 1..<5 {
            autoreleasepool {
                host(rig).next()
                wait(10, "part \(index)", until: { self.host(rig).position?.part == index })
            }
            if index < 4 { wait(10, "part \(index + 1) made ready ahead", until: { self.host(rig).holdsAhead }) }
            wait(5, "the parts gone by to give their pictures back at part \(index)", until: {
                decoder.dropRecent()
                return budget.usedBytes <= two + two / 8
            })
        }
        XCTAssertEqual(host(rig).position?.part, 4, "the last part came up")
        XCTAssertTrue(host(rig).isOpen)
        XCTAssertEqual(rig.stage.reports.count, 0)
    }

    // MARK: By itself

    func testAStoryWithATriggerOpensByItselfUnderThePopUpLimitsAndThePopUpSwitchClosesIt() throws {
        let rig = rig([S.message(extra: ["trigger": ["type": "app_open"], "place_key": NSNull()])])
        wait(8, "the story to open by itself", until: { self.host(rig).isOpen })
        XCTAssertEqual(rig.presenter.ledger.overlaysShown, 1, "a story a trigger opened counts like any pop-up")
        // The host allows no pop-ups now: the story goes at once
        rig.presenter.popUpsAllowed = false
        rig.presenter.runtime.hideOverlays()
        wait(3, "the story to go", until: { !self.host(rig).isBusy })
        XCTAssertFalse(host(rig).canOpen, "and none opens while pop-ups aren't allowed")
        rig.presenter.popUpsAllowed = true
    }

    func testAStoryWithATriggerWaitsOnAQuietScreenAndOneWithoutATriggerNeverOpensByItself() throws {
        let quiet = rig([S.message(extra: ["trigger": ["type": "screen_view", "screen": "checkout"], "place_key": NSNull()])])
        wait(5, "the manifest", until: { quiet.presenter.manifest != nil })
        quiet.presenter.setScreen("checkout")
        spin(1.5)
        XCTAssertFalse(host(quiet).isBusy, "checkout is a quiet screen")
        let circlesOnly = rig([S.message()])
        wait(5, "the circles", until: { self.circles(circlesOnly) != nil })
        spin(1.6)
        XCTAssertFalse(host(circlesOnly).isBusy, "no trigger: only a tap on its circle opens it")
    }

    // MARK: Tappable messages

    func testAMessageTappedAsAWholeIsOneButtonNamedByItsLabel() throws {
        var card = TestManifest.card(content: [
            "schema_version": 2, "design_mode": "custom", "tap_action": ["type": "deep_link", "path": "/offers"], "tap_label": "t_tap",
            "root": ["id": "root", "type": "container", "style": ["padding": 16], "children": [["id": "h", "type": "heading", "text": "t_title"]]],
        ])
        card["schema_version"] = 2
        card["translations"] = ["en": ["t_title": "Fund your wallet", "t_tap": "Open the wallet offer"]]
        let rig = rig([card])
        let place = MsgPlaceView(frame: CGRect(x: 0, y: 300, width: 390, height: 0))
        rig.stage.root.view.addSubview(place)
        place.onHeightChange = { [weak place] height, _ in place?.frame.size.height = height }
        let slot = MsgSlot(key: "home_top")
        slot.place = place
        rig.presenter.register(slot)
        wait(5, "the card", until: { place.content != nil })
        let surface = try XCTUnwrap(place.content as? MsgSurfaceView)
        let whole = try XCTUnwrap(surface.accessibilityElements?.first as? MsgWholeTap)
        XCTAssertEqual(whole.accessibilityLabel, "Open the wallet offer")
        XCTAssertTrue(whole.accessibilityTraits.contains(.button))
        var opened: [String] = []
        rig.presenter.pathHandler = { path, _ in opened.append(path); return true }
        XCTAssertTrue(whole.accessibilityActivate())
        XCTAssertEqual(opened, ["/offers"])
        XCTAssertEqual(events(rig, "inapp_tap").first?["button_id"] as? String, "message", "a whole-message tap is named")
    }

    func testAStoryThatIsUpClosesWhenItsMessageIsWithdrawnAndAtItsSignedEnd() throws {
        // Parts of fifteen seconds: within this test nothing moves on by itself
        let long = S.story([S.part("a", seconds: 15), S.part("b", seconds: 15)])
        let rig = rig([S.message(content: long)])
        openFirst(rig)
        spin(0.5)
        // The story is withdrawn in the dashboard: the next manifest no longer lists it
        rig.server.always("v1/sdk/inapp/manifest", TestSigner().response(TestManifest.body([]), etag: "W/\"2\""))
        rig.presenter.fetch()
        wait(4, "the withdrawn story closed", until: { !self.host(rig).isOpen })
        XCTAssertEqual(events(rig, "inapp_story_part_view").count, 1, "its next part never came up")
        rig.presenter.runtime.hideAll()
        // A story open when its signed end comes
        let end = Int(Date().timeIntervalSince1970) + 4
        let ending = self.rig([S.message(content: long, extra: ["not_after": end])])
        openFirst(ending)
        XCTAssertLessThan(Date().timeIntervalSince1970, Double(end), "it opened before its end")
        wait(8, "the story closed at its end", until: { !self.host(ending).isOpen })
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince1970, Double(end))
        XCTAssertLessThan(Date().timeIntervalSince1970, Double(end) + 3, "at its end, not at its next part")
    }

    // MARK: Preview on my phone

    func testAStoryPreviewedOnAPairedPhoneSendsThePhonesKindItsOrientationAndEachPartsChecks() throws {
        let stage = Stage(self)
        stage.services.gate.setRemote(.unknown)
        let server = FakeServer(), signer = TestSigner()
        let mark = String(repeating: "b", count: 64)
        server.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body([])))
        server.always("v1/sdk/inapp/pair", MsgHTTPResponse(status: 200))
        server.always("v1/sdk/inapp/previews", MsgHTTPResponse(status: 201))
        server.onRequest = { [weak server] request in
            guard request.path == "v1/sdk/inapp/pair", let phone = (request.json as? [String: Any])?["preview_id"] as? String else { return }
            let draft = S.message("V", extra: ["preview": phone, "fingerprint": mark])
            server?.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body([draft]), etag: "W/\"2\""))
        }
        let presenter = MsgPresenter(runtime: stage.runtime, server: server, links: PresenterTests.FakeLinks(),
                                     stateRoot: stage.folder.appendingPathComponent("state"))
        presenter.assetFetcher = PresenterTests.FakeFetcher([])
        presenter.languageOverride = "en"
        presenter.events.flushDelay = 60
        presenter.deviceType = "phone"
        stage.runtime.stories.moves = { false }
        let place = MsgPlaceView(frame: CGRect(x: 0, y: 80, width: 390, height: 0))
        stage.root.view.addSubview(place)
        place.onHeightChange = { [weak place] height, _ in place?.frame.size.height = height }
        let slot = MsgSlot(key: "home_stories")
        slot.place = place
        addTeardownBlock { @MainActor in presenter.runtime.hideAll() }
        presenter.start()
        presenter.register(slot)
        wait(5, "the manifest", until: { presenter.manifest != nil })
        var paired: Bool?
        presenter.pair("clikgate-pair:ABC123") { paired = $0 }
        wait(5, "pairing", until: { paired != nil })
        presenter.fetch()
        wait(8, "the draft's circle", until: { place.content is MsgStoryCirclesView })
        (place.content as? MsgStoryCirclesView)?.cells.first?.fire()
        let host = stage.runtime.stories
        wait(10, "the story", until: { host.isOpen })
        spin(1.2)
        host.next()
        wait(15, "the story's preview", until: { !server.requests("v1/sdk/inapp/previews").isEmpty })
        let body = try XCTUnwrap(server.requests("v1/sdk/inapp/previews").first?.body)
        let text = String(decoding: body, as: UTF8.self)
        let start = try XCTUnwrap(text.range(of: "name=\"details\"\r\n\r\n")).upperBound
        let end = try XCTUnwrap(text.range(of: "\r\n--", range: start..<text.endIndex)).lowerBound
        let details = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text[start..<end].utf8)) as? [String: Any])
        let device = try XCTUnwrap(details["device"] as? [String: Any])
        XCTAssertEqual(device["device_type"] as? String, "phone")
        XCTAssertTrue(["portrait", "landscape"].contains(device["orientation"] as? String ?? ""))
        let parts = try XCTUnwrap(details["parts"] as? [[String: Any]])
        XCTAssertEqual(parts.map { $0["part_id"] as? String }, ["a", "b"])
        XCTAssertNotNil(parts[1]["checks"] as? [String: Any])
        XCTAssertNotNil(details["checks"] as? [String: Any])
    }
}
