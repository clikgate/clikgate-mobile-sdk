import Clikgate
import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The module end to end with a scripted server: a signed manifest arrives, images download, places fill, pop-up
/// messages show at their moments, taps run their actions, views and taps become events, the language switches.
@MainActor
final class PresenterTests: XCTestCase {
    final class FakeLinks: MsgLinkSource {
        var click: String?
        var opened: [URL] = []
        var shared = 0
        func latestClickId() -> String? { click }
        /// The Clikgate link that opened the app last.
        var link: String?
        func latestLinkId() -> String? { link }
        /// What the phone's user answers when asked whether to pair ("Pair", unless a test says otherwise; nil:
        /// nothing in front to ask on), and how often they were asked.
        var pairs: Bool? = true
        var asked = 0
        func confirmPairing(_ completion: @escaping @MainActor (Bool) -> Void) -> Bool {
            guard let pairs = pairs else { return false }
            asked += 1
            completion(pairs)
            return true
        }
        func shareReferral(programId: String?, completion: @escaping @MainActor (Bool) -> Void) { shared += 1; completion(true) }
        func open(_ url: URL, completion: @escaping @MainActor (Bool) -> Void) { opened.append(url); completion(true) }
        /// False: nothing in front to show the in-app browser from (the phone's browser opens the page instead).
        var canBrowse = false
        var browsed: [URL] = []
        func browse(_ url: URL) -> Bool {
            if canBrowse { browsed.append(url) }
            return canBrowse
        }
    }

    final class FakeFetcher: MsgAssetFetching, @unchecked Sendable {
        let files: [String: Data]
        init(_ files: [Data]) {
            var map: [String: Data] = [:]
            for data in files { map[MsgDigest.sha256Hex(data)] = data }
            self.files = map
        }
        func fetch(_ ref: MsgAssetRef, completion: @escaping @Sendable (Data?) -> Void) {
            let data = files[ref.sha256]
            DispatchQueue.global().async { completion(data) }
        }
    }

    struct Rig {
        let stage: Stage
        let server: FakeServer
        let signer: TestSigner
        let links: FakeLinks
        let presenter: MsgPresenter
        let slot: MsgSlot
        let place: MsgPlaceView
    }

    private func rig(_ messages: [[String: Any]], extra: [String: Any] = [:], picture: Data? = nil, start: Bool = true) -> Rig {
        let stage = Stage(self)
        stage.services.gate.setRemote(.unknown)
        let server = FakeServer(), signer = TestSigner(), links = FakeLinks()
        server.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body(messages, extra: extra)))
        let presenter = MsgPresenter(runtime: stage.runtime, server: server, links: links, stateRoot: stage.folder.appendingPathComponent("state"))
        presenter.assetFetcher = FakeFetcher(picture.map { [$0] } ?? [])
        presenter.languageOverride = "en"
        presenter.events.flushDelay = 60
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 80, width: 358, height: 0))
        stage.root.view.addSubview(place)
        // As Auto Layout would: the place's frame follows the height it asks for
        place.onHeightChange = { [weak place] height, _ in place?.frame.size.height = height }
        let slot = MsgSlot(key: "home_top")
        slot.place = place
        addTeardownBlock { @MainActor in presenter.runtime.hideAll() }
        if start {
            presenter.start()
            presenter.register(slot)
        }
        return Rig(stage: stage, server: server, signer: signer, links: links, presenter: presenter, slot: slot, place: place)
    }

    private func events(_ rig: Rig, _ type: String) -> [[String: Any]] {
        rig.presenter.events.waiting.filter { $0["type"] as? String == type }
    }

    private func buttons(in view: UIView?) -> [MsgBoxView] {
        guard let view = view else { return [] }
        return ([view] + view.subviews.flatMap { [$0] + $0.subviews }).compactMap { $0 as? MsgBoxView }.filter { $0.box.kind == .button }
    }

    func testThePlaceListIsAsLongAsWhatTheDashboardIsToldAndEveryPlaceStillShows() throws {
        // An app that makes a place for each row of a long list
        let rig = rig([TestManifest.card(place: "row_229")], start: false)
        rig.presenter.start()
        var rows: [MsgSlot] = []
        for index in 0..<229 {
            let row = MsgSlot(key: "row_\(index)")
            rows.append(row)
            rig.presenter.register(row)
        }
        XCTAssertEqual(rig.presenter.placeKeys.count, 200)
        XCTAssertEqual(rig.presenter.placeKeys.last, "row_199")
        // A place past the list is a place like any other
        let last = MsgSlot(key: "row_229")
        last.place = rig.place
        rig.presenter.register(last)
        wait(5, "the card in the last row", until: { rig.place.content != nil })
        XCTAssertEqual(rig.presenter.placeKeys.count, 200)
        _ = rows
    }

    // MARK: Inline

    func testAnInlineCardFillsItsPlaceIsCountedAsAViewAndItsButtonOpensTheAppPath() throws {
        let rig = rig([TestManifest.card()])
        wait(5, "the card", until: { rig.place.content != nil })
        XCTAssertGreaterThan(rig.place.currentHeight, 0)
        XCTAssertEqual(rig.slot.showing, TestIds.make("iam_", "C"))
        let request = try XCTUnwrap(rig.server.requests("v1/sdk/inapp/manifest").first)
        XCTAssertEqual(request.headers["Clikgate-App-Language"], "en")

        wait(3, "a view after a second on screen", until: { !self.events(rig, "inapp_view").isEmpty })
        let view = try XCTUnwrap(events(rig, "inapp_view").first)
        XCTAssertEqual(view["visible_ms"] as? Int, 1_000)
        XCTAssertGreaterThanOrEqual(view["visible_percent"] as? Int ?? 0, 50)
        XCTAssertEqual(view["language"] as? String, "en")
        XCTAssertEqual(view["place_key"] as? String, "home_top")

        var opened: [String] = []
        rig.presenter.pathHandler = { path, _ in opened.append(path); return true }
        buttons(in: rig.place.content).first?.fire()
        XCTAssertEqual(opened, ["/wallet/fund"])
        let tap = try XCTUnwrap(events(rig, "inapp_tap").first)
        XCTAssertEqual(tap["button_id"] as? String, "go")
        XCTAssertEqual(tap["action_type"] as? String, "deep_link")
    }

    func testARotatingPlaceShowsItsEligibleMessagesAsOneCarouselAndCountsEachSlidesMessage() throws {
        let a = TestIds.make("iam_", "A"), b = TestIds.make("iam_", "B")
        let rig = rig([TestManifest.card(a, extra: ["priority": "high"]), TestManifest.card(b)],
                      extra: ["settings": ["rotating_places": ["home_top"], "limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 1],
                                           "default_language": "en"]])
        wait(5, "the carousel", until: { rig.place.content is MsgCarouselView })
        let carousel = try XCTUnwrap(rig.place.content as? MsgCarouselView)
        XCTAssertEqual(carousel.pageCount, 2)
        wait(3, "a view of the first slide's message", until: { !self.events(rig, "inapp_view").isEmpty })
        XCTAssertEqual(events(rig, "inapp_view").first?["message_id"] as? String, a, "the higher priority first")
        XCTAssertTrue(events(rig, "inapp_slide_view").isEmpty, "each slide is a message's view, not a slide of one message")
        var opened: [String] = []
        rig.presenter.pathHandler = { path, _ in opened.append(path); return true }
        let slide = carousel.scroll.subviews.compactMap { $0 as? MsgSurfaceView }.first
        buttons(in: slide).first?.fire()
        XCTAssertEqual(opened, ["/wallet/fund"])
        XCTAssertEqual(events(rig, "inapp_tap").first?["message_id"] as? String, a, "the tap is the slide's message's")
    }

    // MARK: One view per showing

    func testARotatingPlaceShowsEachMessagesImageInTheLanguageChosenForIt() throws {
        // A's image has another file in English; only that file can be downloaded
        let english = TestImages.data(width: 720, height: 360), other = TestImages.data(width: 360, height: 360)
        let shown = MsgDigest.sha256Hex(english), hidden = MsgDigest.sha256Hex(other)
        let base = TestIds.make("ias_", "P"), localized = TestIds.make("ias_", "Q")
        func variants(_ sha: String, _ bytes: Int) -> [String: Any] {
            ["1x": ["sha256": sha, "bytes": bytes], "2x": ["sha256": sha, "bytes": bytes], "3x": ["sha256": sha, "bytes": bytes]]
        }
        let a = TestIds.make("iam_", "A"), b = TestIds.make("iam_", "B")
        var first = TestManifest.card(a, extra: ["priority": "high"])
        first["content"] = ["schema_version": 1, "design_mode": "custom", "root": ["id": "root", "type": "container", "children": [
            ["id": "pic", "type": "image", "asset_id": base, "alt": "t_title"],
            ["id": "h", "type": "heading", "text": "t_title"],
        ]]]
        first["assets"] = [["asset_id": base, "width": 360, "height": 360, "variants": variants(hidden, other.count)],
                           ["asset_id": localized, "width": 360, "height": 180, "variants": variants(shown, english.count)]]
        first["image_overrides"] = ["en": [base: localized]]
        let rig = rig([first, TestManifest.card(b)],
                      extra: ["settings": ["rotating_places": ["home_top"], "limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 1],
                                           "default_language": "en"]], picture: english)
        wait(5, "the carousel", until: { rig.place.content is MsgCarouselView })
        XCTAssertEqual((rig.place.content as? MsgCarouselView)?.pageCount, 2, "both messages, A with its English image")
        XCTAssertTrue(rig.stage.services.store.has(shown))
        XCTAssertFalse(rig.stage.services.store.has(hidden))
    }

    func testAMessageDrawnAgainWhereItIsIsStillOneViewAndANewShowingIsANewOne() throws {
        let id = TestIds.make("iam_", "C")
        let rig = rig([TestManifest.card()], extra: ["settings": ["limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 1],
                                                                  "default_language": "en"]])
        wait(5, "the card", until: { rig.place.content != nil })
        wait(3, "the view", until: { self.events(rig, "inapp_view").count == 1 })
        let first = rig.place.content

        // Drawn again in another language, with another theme, after its own content changed, and at another width
        // (a rotation of the phone): each time new views, the same showing
        rig.presenter.languageOverride = "pcm"
        rig.presenter.languageChanged()
        wait(3, "the Pidgin version", until: { rig.place.content != nil && rig.place.content !== first })
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.4)
        var theme = MsgTheme()
        theme.isSet = true
        rig.presenter.theme = theme
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.4)
        let themed = rig.place.content
        rig.presenter.refresh(messageId: id)
        wait(3, "drawn again", until: { rig.place.content != nil && rig.place.content !== themed })
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.4)
        rig.place.frame.size.width = 300
        rig.place.layoutIfNeeded()
        rig.presenter.widthChanged(rig.slot)
        rig.presenter.update(rig.slot, force: true)
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.6)
        XCTAssertNotNil(rig.place.content)
        XCTAssertEqual(events(rig, "inapp_view").count, 1, "however often it is drawn again, a showing is one view")
        XCTAssertEqual(rig.presenter.ledger.viewCount(id), 1, "and one view towards the limits")

        // Its screen is closed and opened again (a new place in a new screen): that is a new showing
        rig.presenter.unregister(rig.slot)
        rig.place.removeFromSuperview()
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 80, width: 358, height: 0))
        rig.stage.root.view.addSubview(place)
        place.onHeightChange = { [weak place] height, _ in place?.frame.size.height = height }
        let slot = MsgSlot(key: "home_top")
        slot.place = place
        rig.presenter.register(slot)
        wait(5, "the card in the new screen", until: { place.content != nil })
        wait(3, "the second showing's view", until: { self.events(rig, "inapp_view").count == 2 })
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.4)
        XCTAssertEqual(events(rig, "inapp_view").count, 2)
        XCTAssertEqual(rig.presenter.ledger.viewCount(id), 2)
    }

    func testSwipingBackToASlideOrDrawingTheCarouselAgainCountsNothingTwice() throws {
        let slides: [[String: Any]] = (0..<3).map { index in
            ["id": "s\(index)", "design_mode": "custom", "root": ["id": "r\(index)", "type": "container", "style": ["padding": 12, "background": "#FFFFFF"],
                                                                   "children": [["id": "h\(index)", "type": "heading", "text": "t_title"]]]]
        }
        let id = TestIds.make("iam_", "K")
        let message = TestManifest.card(id, format: "inline_carousel",
                                        content: ["schema_version": 1, "slides": slides, "carousel": ["movement": "swipe", "indicator": "dots"]])
        let rig = rig([message], extra: ["settings": ["limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 1], "default_language": "en"]])
        wait(5, "the carousel", until: { rig.place.content is MsgCarouselView })
        func carousel() throws -> MsgCarouselView { try XCTUnwrap(rig.place.content as? MsgCarouselView) }
        func slideViews() -> [String] { events(rig, "inapp_slide_view").compactMap { $0["slide_id"] as? String } }
        wait(3, "the carousel's view and its first slide's", until: { self.events(rig, "inapp_view").count == 1 && slideViews() == ["s0"] })

        try carousel().go(to: 1, animated: false)
        wait(3, "the second slide's view", until: { slideViews() == ["s0", "s1"] })
        // Back to the first slide and on to the second again: both were counted in this showing
        try carousel().go(to: 0, animated: false)
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.4)
        try carousel().go(to: 1, animated: false)
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.4)
        XCTAssertEqual(slideViews(), ["s0", "s1"])

        // The whole carousel drawn again (another language): still the same showing, slides included
        let before = try carousel()
        rig.presenter.languageOverride = "pcm"
        rig.presenter.languageChanged()
        wait(3, "the carousel drawn again", until: { rig.place.content is MsgCarouselView && rig.place.content !== before })
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.4)
        XCTAssertEqual(slideViews(), ["s0", "s1"], "the slide it comes back on was counted already")
        try carousel().go(to: 2, animated: false)
        wait(3, "the third slide's view", until: { slideViews() == ["s0", "s1", "s2"] })
        XCTAssertEqual(events(rig, "inapp_view").count, 1, "one view per showing, however many slides are seen")
        XCTAssertEqual(rig.presenter.ledger.viewCount(id), 1)
    }

    func testAMessageOfARotatingPlaceIsCountedOnceHoweverOftenItIsSwipedBackTo() throws {
        let a = TestIds.make("iam_", "A"), b = TestIds.make("iam_", "B")
        let rig = rig([TestManifest.card(a, extra: ["priority": "high"]), TestManifest.card(b)],
                      extra: ["settings": ["rotating_places": ["home_top"], "limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 1],
                                           "default_language": "en"]])
        wait(5, "the carousel", until: { rig.place.content is MsgCarouselView })
        func carousel() throws -> MsgCarouselView { try XCTUnwrap(rig.place.content as? MsgCarouselView) }
        func viewed() -> [String] { events(rig, "inapp_view").compactMap { $0["message_id"] as? String } }
        wait(3, "the first message's view", until: { viewed() == [a] })
        try carousel().go(to: 1, animated: false)
        wait(3, "the second message's view", until: { viewed() == [a, b] })
        try carousel().go(to: 0, animated: false)
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.4)
        try carousel().go(to: 1, animated: false)
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.4)
        XCTAssertEqual(viewed(), [a, b], "swiping back to a message isn't another view of it")
        // Put together again (another language): the same showing of the place's carousel
        let before = try carousel()
        rig.presenter.languageOverride = "pcm"
        rig.presenter.languageChanged()
        wait(3, "the carousel drawn again", until: { rig.place.content is MsgCarouselView && rig.place.content !== before })
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.4)
        try carousel().go(to: 1, animated: false)
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.4)
        XCTAssertEqual(viewed(), [a, b])
        XCTAssertEqual(rig.presenter.ledger.viewCount(a), 1)
        XCTAssertEqual(rig.presenter.ledger.viewCount(b), 1)
    }

    // MARK: What counts as a view

    private func viewed(_ rig: Rig) -> [String] { events(rig, "inapp_view").compactMap { $0["message_id"] as? String } }

    private let roomy: [String: Any] = ["settings": ["limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 5], "default_language": "en"]]

    func testAViewNeedsAFullSecondOnScreenAfterTheMessageHasArrived() throws {
        let id = TestIds.make("iam_", "C")
        let rig = rig([TestManifest.card()])
        wait(5, "the card", until: { rig.place.content != nil })
        let shown = DispatchTime.now().uptimeNanoseconds
        // Taken off the screen well before its second is up: no view, however long it is away
        spin(MsgViewTracker.arrivalSeconds + 0.5)
        rig.place.removeFromSuperview()
        spin(MsgViewTracker.seconds + 0.3)
        XCTAssertEqual(viewed(rig), [], "half a second on screen is not a view")
        // Back on screen: the second starts again from nothing
        rig.stage.root.view.addSubview(rig.place)
        let back = DispatchTime.now().uptimeNanoseconds
        wait(4, "the view", until: { self.viewed(rig) == [id] })
        let now = DispatchTime.now().uptimeNanoseconds
        XCTAssertGreaterThanOrEqual(Double(now - back) / 1e9, MsgViewTracker.seconds - 0.02, "a full second by the clock since it came back")
        XCTAssertGreaterThanOrEqual(Double(now - shown) / 1e9, MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds - 0.02)
        XCTAssertEqual(events(rig, "inapp_view").first?["visible_ms"] as? Int, 1_000)
    }

    func testAMessageIsNotCountedBeforeItHasArrivedAndBeenSeenForASecond() throws {
        let rig = rig([TestManifest.card()])
        wait(5, "the card", until: { rig.place.content != nil })
        let shown = DispatchTime.now().uptimeNanoseconds
        wait(4, "the view", until: { !self.viewed(rig).isEmpty })
        let took = Double(DispatchTime.now().uptimeNanoseconds - shown) / 1e9
        XCTAssertGreaterThanOrEqual(took, MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds - 0.03,
                                    "the place opens first; the second is counted from when the message has arrived")
    }

    func testABannerThatIsNotOnScreenIsNeverCounted() throws {
        let rig = rig([TestManifest.card()], start: false)
        rig.place.frame.origin.y = 3_000   // far below the window: a long screen that hasn't been scrolled to it
        rig.presenter.start()
        rig.presenter.register(rig.slot)
        wait(5, "the card", until: { rig.place.content != nil })
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.5)
        XCTAssertEqual(viewed(rig), [])
        XCTAssertEqual(rig.presenter.ledger.viewCount(TestIds.make("iam_", "C")), 0)
    }

    func testABannerUnderAPopUpIsNotCountedWhileThePopUpIsUpAndEachIsCountedFromItsOwnView() throws {
        let card = TestIds.make("iam_", "C"), sheet = TestIds.make("iam_", "O")
        let rig = rig([TestManifest.card(), TestManifest.overlay(format: "full_screen")], extra: roomy)
        // The banner's place counts on the home screen only, and the app shows another screen until the pop-up is up:
        // the banner can't be counted before then, however long the pop-up takes to be ready on a busy machine
        rig.slot.screenOnly = "home"
        rig.presenter.setScreen("start")
        wait(5, "the banner", until: { rig.place.content != nil })
        wait(5, "the full-screen message over it", until: { rig.presenter.isOverlayShowing })
        XCTAssertEqual(viewed(rig), [], "the test needs both up before either is counted")
        rig.presenter.setScreen("home")
        // The pop-up is counted from its own view. The banner is under it, and isn't, however long
        wait(4, "the pop-up's view", until: { self.viewed(rig) == [sheet] })
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.5)
        XCTAssertEqual(viewed(rig), [sheet], "a banner the person can't see is not a view")
        // The pop-up closes: the banner is seen now, and counted after its own full second
        let host = try XCTUnwrap(rig.stage.runtime.overlayHost(near: rig.place))
        host.dismiss(.closeButton, animated: false)
        let closed = DispatchTime.now().uptimeNanoseconds
        wait(4, "the banner's view", until: { self.viewed(rig) == [sheet, card] })
        XCTAssertGreaterThanOrEqual(Double(DispatchTime.now().uptimeNanoseconds - closed) / 1e9, MsgViewTracker.seconds - 0.02)
        XCTAssertEqual(rig.presenter.ledger.viewCount(card), 1)
        XCTAssertEqual(rig.presenter.ledger.viewCount(sheet), 1)
    }

    func testClosingAPopUpEarlyCountsNothingForItAndTheBannerIsStillCounted() throws {
        let card = TestIds.make("iam_", "C"), sheet = TestIds.make("iam_", "O")
        let rig = rig([TestManifest.card(), TestManifest.overlay(format: "dialog")], extra: roomy)
        rig.presenter.setScreen("home")
        wait(5, "the banner", until: { rig.place.content != nil })
        wait(5, "the dialog over it", until: { rig.presenter.isOverlayShowing })
        XCTAssertEqual(viewed(rig), [], "the test needs both up before either is counted")
        // Closed before its second is up: no view of the dialog, and the banner's own count goes on
        let host = try XCTUnwrap(rig.stage.runtime.overlayHost(near: rig.place))
        host.dismiss(.closeButton, animated: false)
        wait(4, "the banner's view", until: { self.viewed(rig) == [card] })
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.4)
        XCTAssertEqual(viewed(rig), [card])
        XCTAssertEqual(rig.presenter.ledger.viewCount(sheet), 0)
        XCTAssertEqual(events(rig, "inapp_dismiss").count, 1)
    }

    func testAMessageOfARotatingPlaceSwipedPastInUnderASecondIsNotCounted() throws {
        let a = TestIds.make("iam_", "A"), b = TestIds.make("iam_", "B"), c = TestIds.make("iam_", "D")
        var settings = roomy["settings"] as? [String: Any] ?? [:]
        settings["rotating_places"] = ["home_top"]
        let rig = rig([TestManifest.card(a, extra: ["priority": "high"]), TestManifest.card(b), TestManifest.card(c, extra: ["priority": "low"])],
                      extra: ["settings": settings])
        wait(5, "the carousel", until: { (rig.place.content as? MsgCarouselView)?.pageCount == 3 })
        let carousel = try XCTUnwrap(rig.place.content as? MsgCarouselView)
        carousel.scrollViewWillBeginDragging(carousel.scroll)   // the person's finger is on it: it doesn't move by itself
        XCTAssertFalse(carousel.isAutoSwipeScheduled)
        wait(4, "the first message's view", until: { self.viewed(rig) == [a] })
        // On to the second message and, half a second later, on to the third
        carousel.go(to: 1, animated: false)
        spin(0.5)
        carousel.go(to: 2, animated: false)
        wait(4, "the third message's view", until: { self.viewed(rig).contains(c) })
        spin(MsgViewTracker.seconds + 0.4)
        XCTAssertEqual(viewed(rig), [a, c], "the message swiped past was in front for half a second: that is not a view")
        XCTAssertEqual(rig.presenter.ledger.viewCount(b), 0)
        // Seen for a second after all, it is counted then
        carousel.go(to: 1, animated: false)
        wait(4, "the second message's view", until: { self.viewed(rig) == [a, c, b] })
    }

    func testASlideSwipedPastInUnderASecondIsNotReported() throws {
        let slides: [[String: Any]] = (0..<3).map { index in
            ["id": "s\(index)", "design_mode": "custom", "root": ["id": "r\(index)", "type": "container", "style": ["padding": 12, "background": "#FFFFFF"],
                                                                   "children": [["id": "h\(index)", "type": "heading", "text": "t_title"]]]]
        }
        let message = TestManifest.card(TestIds.make("iam_", "K"), format: "inline_carousel",
                                        content: ["schema_version": 1, "slides": slides, "carousel": ["movement": "swipe", "indicator": "dots"]])
        let rig = rig([message], extra: roomy)
        wait(5, "the carousel", until: { rig.place.content is MsgCarouselView })
        let carousel = try XCTUnwrap(rig.place.content as? MsgCarouselView)
        func slideViews() -> [String] { events(rig, "inapp_slide_view").compactMap { $0["slide_id"] as? String } }
        wait(4, "the first slide's view", until: { slideViews() == ["s0"] })
        carousel.go(to: 1, animated: false)
        spin(0.5)
        carousel.go(to: 2, animated: false)
        wait(4, "the third slide's view", until: { slideViews().contains("s2") })
        spin(MsgViewTracker.seconds + 0.4)
        XCTAssertEqual(slideViews(), ["s0", "s2"])
        XCTAssertEqual(events(rig, "inapp_view").count, 1)
    }

    func testAPopUpDrawnAgainInAnotherLanguageIsStillOneView() throws {
        let id = TestIds.make("iam_", "O")
        let rig = rig([TestManifest.overlay()])
        rig.presenter.setScreen("home")
        wait(4, "the sheet", until: { rig.presenter.isOverlayShowing })
        let host = try XCTUnwrap(rig.stage.runtime.overlayHost(near: rig.place))
        let first = host.controller?.surface
        // Before its second on screen is up it is drawn again in another language: it is still counted, once
        rig.presenter.languageOverride = "pcm"
        rig.presenter.languageChanged()
        wait(3, "the Pidgin version", until: { host.controller?.surface != nil && host.controller?.surface !== first })
        wait(3, "the view", until: { self.events(rig, "inapp_view").count == 1 })
        XCTAssertEqual(events(rig, "inapp_view").first?["message_id"] as? String, id)
        let second = host.controller?.surface
        rig.presenter.languageOverride = "en"
        rig.presenter.languageChanged()
        wait(3, "English again", until: { host.controller?.surface != nil && host.controller?.surface !== second })
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.5)
        XCTAssertEqual(events(rig, "inapp_view").count, 1)
        XCTAssertEqual(rig.presenter.ledger.viewCount(id), 1)
        host.dismiss(.closeButton, animated: false)
    }

    func testAPageOpensInsideTheAppByItsHandlerAndOtherwiseTheFallbackOpens() throws {
        var card = TestManifest.card()
        card["content"] = ["schema_version": 1, "design_mode": "custom", "root": ["id": "root", "type": "container", "children": [
            ["id": "go", "type": "button", "text": "t_go",
             "action": ["type": "deep_link", "path": "/offers?c={campaign_name}", "fallback": ["url": "https://pay.example.com/offers"]]],
        ]]]
        let rig = rig([card])
        wait(5, "the card", until: { rig.place.content != nil })
        // Without a handler nothing in the app takes the page. The system is never asked to open it on the
        // app's scheme (another app may have registered the same one): the fallback opens
        XCTAssertNil(rig.presenter.pathHandler)
        buttons(in: rig.place.content).first?.fire()
        XCTAssertEqual(rig.links.opened.map { $0.absoluteString }, ["https://pay.example.com/offers"], "no handler: the fallback")
        // A handler that doesn't know the path: the fallback too
        rig.presenter.pathHandler = { _, _ in false }
        buttons(in: rig.place.content).first?.fire()
        XCTAssertEqual(rig.links.opened.map { $0.absoluteString }, ["https://pay.example.com/offers", "https://pay.example.com/offers"])
        // A handler that takes it: the page, by its path, and nothing else is opened
        var taken: [String] = []
        rig.presenter.pathHandler = { path, _ in taken.append(path); return true }
        buttons(in: rig.place.content).first?.fire()
        XCTAssertEqual(taken, ["/offers?c=Black%20Friday"])
        XCTAssertEqual(rig.links.opened.count, 2)
    }

    func testALinkOnTheAppsOwnSchemeIsHandedToTheAppAsItsPathAndNeverToTheSystem() throws {
        let rig = rig([TestManifest.card()])
        wait(5, "the card", until: { rig.place.content != nil })
        let message = try XCTUnwrap(rig.presenter.manifest?.entries.first?.ref)
        // A button of an app that registered the scheme `payease` (the check of the action, as at a tap)
        let spec = try MsgActionSpec.parse(["type": "deep_link", "path": "payease://wallet/fund?amount=5000"])
        let action = try MsgActionSafety.check(spec, policy: MsgActionPolicy(appSchemes: ["payease"]), values: [:])
        // No handler and no fallback: nothing opens, and the system isn't asked
        rig.presenter.runtime.performer?.perform(action, message: message, blockId: "go")
        XCTAssertTrue(rig.links.opened.isEmpty)
        var taken: [String] = []
        rig.presenter.pathHandler = { path, _ in taken.append(path); return true }
        rig.presenter.runtime.performer?.perform(action, message: message, blockId: "go")
        XCTAssertEqual(taken, ["/wallet/fund?amount=5000"], "the page the link names, as the path it is read as")
        XCTAssertTrue(rig.links.opened.isEmpty)
        // And when the app listed its paths, the link's page is held to the list like any path
        rig.presenter.registeredPaths = ["/offers"]
        rig.presenter.runtime.performer?.perform(action, message: message, blockId: "go")
        XCTAssertEqual(taken.count, 1)
    }

    func testAWebButtonOpensTheInAppBrowserOrThePhonesBrowserAsItSays() throws {
        func card(_ action: [String: Any]) -> [String: Any] {
            var card = TestManifest.card()
            card["content"] = ["schema_version": 1, "design_mode": "custom", "root": ["id": "root", "type": "container", "children": [
                ["id": "go", "type": "button", "text": "t_go", "action": action],
            ]]]
            return card
        }
        // Nothing said: the in-app browser
        var rig = rig([card(["type": "web", "url": "https://pay.example.com/terms"])])
        rig.links.canBrowse = true
        wait(5, "the card", until: { rig.place.content != nil })
        buttons(in: rig.place.content).first?.fire()
        XCTAssertEqual(rig.links.browsed.map { $0.absoluteString }, ["https://pay.example.com/terms"])
        XCTAssertTrue(rig.links.opened.isEmpty)
        XCTAssertEqual(events(rig, "inapp_tap").first?["action_type"] as? String, "web")

        // "In the phone's browser" is never the in-app one
        rig = self.rig([card(["type": "web", "url": "https://pay.example.com/terms", "open_in": "browser"])])
        rig.links.canBrowse = true
        wait(5, "the card", until: { rig.place.content != nil })
        buttons(in: rig.place.content).first?.fire()
        XCTAssertTrue(rig.links.browsed.isEmpty)
        XCTAssertEqual(rig.links.opened.map { $0.absoluteString }, ["https://pay.example.com/terms"])

        // With nothing in front to show the in-app browser from, the phone's browser opens the page
        rig = self.rig([card(["type": "web", "url": "https://pay.example.com/terms", "open_in": "in_app"])])
        wait(5, "the card", until: { rig.place.content != nil })
        buttons(in: rig.place.content).first?.fire()
        XCTAssertTrue(rig.links.browsed.isEmpty)
        XCTAssertEqual(rig.links.opened.map { $0.absoluteString }, ["https://pay.example.com/terms"])

        // The live browser refuses anything but https, and shows nothing when the app has nothing in front
        XCTAssertFalse(MsgLiveLinks().browse(try XCTUnwrap(URL(string: "http://pay.example.com/terms"))))
        XCTAssertFalse(MsgLiveLinks().browse(try XCTUnwrap(URL(string: "payease://wallet"))))
    }

    func testAnImageMessageWaitsForItsImageAndNeverShowsHalfLoaded() throws {
        let picture = TestImages.data(width: 720, height: 360)
        let sha = MsgDigest.sha256Hex(picture), asset = TestIds.make("ias_", "P")
        var card = TestManifest.card()
        card["content"] = ["schema_version": 1, "design_mode": "custom", "root": ["id": "root", "type": "container", "children": [
            ["id": "pic", "type": "image", "asset_id": asset, "alt": "t_title"],
            ["id": "h", "type": "heading", "text": "t_title"],
        ]]]
        card["assets"] = [["asset_id": asset, "width": 360, "height": 180, "variants": [
            "1x": ["sha256": sha, "bytes": picture.count], "2x": ["sha256": sha, "bytes": picture.count], "3x": ["sha256": sha, "bytes": picture.count],
        ]]]
        let missing = rig([card], picture: nil)
        spin(1)
        XCTAssertNil(missing.place.content, "no image, no message")
        XCTAssertEqual(missing.place.currentHeight, 0)
        let ready = rig([card], picture: picture)
        wait(5, "the card once its image is stored", until: { ready.place.content != nil })
        XCTAssertTrue(ready.stage.services.store.has(sha))
        let image = (ready.place.content as? MsgSurfaceView)?.subviews.first?.subviews.compactMap { $0 as? MsgBoxView }.first { $0.box.kind == .image }
        XCTAssertEqual(image?.accessibilityLabel, "Fund your wallet", "screen readers read the image's description")
    }

    func testTheLanguageSwitchRedrawsWithinASecondAndPidginNeverFallsBackToEnglish() throws {
        let rig = rig([TestManifest.card()])
        wait(5, "the card", until: { rig.place.content != nil })
        func heading() -> [String] {
            (rig.place.content as? MsgSurfaceView)?.surface.boxes.first { $0.id == "h" }?.text?.lines ?? []
        }
        XCTAssertEqual(heading(), ["Fund your wallet"])
        rig.presenter.languageOverride = "pcm"
        rig.presenter.languageChanged()
        wait(2, "the Pidgin version", until: { heading() == ["Put moni for wallet"] })
        XCTAssertLessThan(rig.presenter.languageSwitchMilliseconds ?? 9_999, 1_000)
        rig.presenter.languageOverride = "ha"
        rig.presenter.languageChanged()
        wait(2, "the English fallback for Hausa", until: { heading() == ["Fund your wallet"] })
    }

    func testSwitchingMessagesOffEmptiesEveryPlaceAndNothingHappensBeforeActivation() {
        let rig = rig([TestManifest.card()])
        wait(5, "the card", until: { rig.place.content != nil })
        rig.stage.services.gate.setEnabledInApp(false)
        wait(2, "the place collapsed", until: { rig.place.content == nil && rig.place.currentHeight == 0 })

        let asleep = self.rig([TestManifest.card()], start: false)
        asleep.stage.host.set(MsgGate.featureKey, false)
        asleep.presenter.start()
        asleep.presenter.register(asleep.slot)
        asleep.presenter.setScreen("home")
        spin(0.5)
        // Besides the one small version check an asleep module may make at the launch (a GET of the version, once),
        // nothing: anything else, a second version check included, fails
        var rest = asleep.server.requests
        if let first = rest.firstIndex(where: { $0.path == MsgVersionCheck.path && $0.method == "GET" }) { rest.remove(at: first) }
        XCTAssertTrue(rest.isEmpty, "no network call before the first published message, the launch's one version check aside")
        XCTAssertNil(asleep.place.content)
    }

    func testAnAsleepAppStartedInTheBackgroundMakesItsOneCheckTheFirstTimeItIsInFront() {
        let rig = self.rig([TestManifest.card()], start: false)
        rig.stage.host.set(MsgGate.featureKey, false)
        // The system started the app for a silent push: it isn't in front
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        rig.presenter.start()
        rig.presenter.register(rig.slot)
        spin(0.5)
        XCTAssertTrue(rig.server.requests.isEmpty, "nothing is asked in the background")
        // The person opens it
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        wait(5, "the launch's one check", until: { rig.server.requests(MsgVersionCheck.path).count == 1 })
        spin(0.3)
        for _ in 0..<2 {
            NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
            NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
            spin(0.3)
        }
        XCTAssertEqual(rig.server.requests.map { $0.path }, [MsgVersionCheck.path], "one check for the launch, and nothing else while asleep")
    }

    func testAnAsleepAppThatLeftTheFrontWhileItsOneCheckWasOnItsWayWakesWhenItIsBack() {
        let rig = self.rig([TestManifest.card()], start: false)
        rig.stage.host.set(MsgGate.featureKey, false)
        let active = #"{"version":"v1","active":true,"min_interval_seconds":null,"server_time":"2030-01-01T00:00:00Z"}"#
        rig.server.always(MsgVersionCheck.path, MsgHTTPResponse(status: 200, body: Data(active.utf8)))
        rig.server.delays[MsgVersionCheck.path] = 0.5
        rig.presenter.start()
        rig.presenter.register(rig.slot)
        wait(5, "the launch's one check", until: { rig.server.requests(MsgVersionCheck.path).count == 1 })
        // A Face ID question right at the launch: the app isn't active when the answer comes
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        spin(1)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        wait(8, "the first published message", until: { rig.place.content != nil })
    }

    // MARK: Overlays

    func testABottomSheetShowsOnAppOpenOncePerSessionAndNeverOnAQuietScreen() throws {
        let quiet = rig([TestManifest.overlay()])
        quiet.presenter.setScreen("login")
        spin(1.6)
        XCTAssertNil(quiet.stage.runtime.overlayHost(near: quiet.place)?.currentMessage, "a quiet screen")
        quiet.stage.runtime.hideAll()

        let rig = rig([TestManifest.overlay()])
        rig.presenter.setScreen("home")
        wait(4, "the sheet", until: { rig.presenter.isOverlayShowing })
        let host = try XCTUnwrap(rig.stage.runtime.overlayHost(near: rig.place))
        XCTAssertEqual(host.currentMessage?.id, TestIds.make("iam_", "O"))
        host.dismiss(.closeButton, animated: false)
        XCTAssertFalse(rig.presenter.isOverlayShowing)
        XCTAssertEqual(events(rig, "inapp_dismiss").first?["reason"] as? String, "close_button")
        rig.presenter.trigger(MsgTrigger.appOpen)
        spin(0.5)
        XCTAssertFalse(rig.presenter.isOverlayShowing, "one pop-up message a session")
    }

    func testAButtonOpensAFollowOnInPlaceOfTheMessage() throws {
        let next = TestIds.make("iam_", "F")
        var first = TestManifest.overlay(format: "dialog")
        first["content"] = ["schema_version": 1, "design_mode": "custom", "root": ["id": "root", "type": "container", "children": [
            ["id": "more", "type": "button", "text": "t_go", "action": ["type": "message", "message_id": next]],
        ]]]
        let follow = TestManifest.overlay(next, format: "bottom_sheet", trigger: nil, extra: ["follow_on_only": true])
        let rig = rig([first, follow])
        rig.presenter.setScreen("home")
        wait(4, "the dialog", until: { rig.presenter.isOverlayShowing })
        let host = try XCTUnwrap(rig.stage.runtime.overlayHost(near: rig.place))
        buttons(in: host.controller?.surface).first?.fire()
        wait(3, "the follow-on", until: { host.currentMessage?.id == next })
    }

    func testAMessageShowsAfterTheAppIsOpenedFromALink() throws {
        let id = TestIds.make("iam_", "W")
        let welcome = TestManifest.overlay(id, format: "full_screen", trigger: ["type": "link_open", "links": ["link_ids": [TestIds.make("lnk_")]]])
        let rig = rig([welcome], start: false)
        rig.links.click = "clk_123456"
        rig.server.always("v1/sdk/inapp/arrival", MsgHTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: [
            "message_ids": [id], "values": ["partner_display_name": "Ade Stores"], "expires_in_seconds": 30,
        ])))
        rig.presenter.start()
        rig.presenter.register(rig.slot)
        rig.presenter.setScreen("welcome")
        wait(6, "the welcome", until: { rig.presenter.isOverlayShowing })
        XCTAssertEqual(rig.server.requests("v1/sdk/inapp/arrival").count, 1)
        let body = try XCTUnwrap(rig.server.requests("v1/sdk/inapp/arrival").first?.json as? [String: Any])
        XCTAssertEqual(body["click_id"] as? String, "clk_123456")
        // Whole seconds since the app came to the front: the first look is half a second in
        let opened = try XCTUnwrap(body["opened_seconds_ago"] as? NSNumber)
        XCTAssertFalse(CFNumberIsFloatType(opened), "a whole number")
        XCTAssertGreaterThanOrEqual(opened.intValue, 0)
        XCTAssertLessThanOrEqual(opened.intValue, 6)
        XCTAssertEqual(rig.presenter.arrivalValues["partner_display_name"], "Ade Stores")
    }

    /// The link's welcome message with the arrival answer `answer`, the app on screen "welcome" before it arrives.
    private func arrivalRig(_ answer: [String: Any], answerTakes delay: Double = 0) throws -> (Rig, String) {
        let id = TestIds.make("iam_", "W")
        let welcome = TestManifest.overlay(id, format: "full_screen", trigger: ["type": "link_open", "links": ["link_ids": [TestIds.make("lnk_")]]])
        let rig = rig([welcome], start: false)
        rig.links.click = "clk_654321"
        var body = answer
        if body["message_ids"] == nil { body["message_ids"] = [id] }
        rig.server.always("v1/sdk/inapp/arrival", MsgHTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: body)))
        rig.server.delays["v1/sdk/inapp/arrival"] = delay
        rig.presenter.start()
        rig.presenter.register(rig.slot)
        rig.presenter.setScreen("welcome")
        wait(4, "the arrival request", until: { !rig.server.requests("v1/sdk/inapp/arrival").isEmpty })
        return (rig, id)
    }

    func testALinkWhoseTimeIsUpShowsNothing() throws {
        let (rig, _) = try arrivalRig(["expires_in_seconds": 0, "values": ["partner_display_name": "Late"]])
        // A screen report right after the answer would show it at once if any time were left
        spin(0.2)
        rig.presenter.setScreen("welcome")
        spin(2.5)
        rig.presenter.setScreen("welcome")
        spin(0.5)
        XCTAssertFalse(rig.presenter.isOverlayShowing, "0 seconds left: nothing may show")
        XCTAssertNil(rig.presenter.arrivalValues["partner_display_name"])
    }

    func testALinkAnswerWithoutMessagesShowsNothing() throws {
        let (rig, _) = try arrivalRig(["message_ids": [String](), "expires_in_seconds": 30])
        spin(2.5)
        XCTAssertFalse(rig.presenter.isOverlayShowing)
    }

    func testTheTimeLeftIsCountedFromWhenTheAnswerArrived() throws {
        // A slow answer (1.5 seconds) with 2 seconds left: still time when the message shows, 1.5 seconds after it
        let (rig, id) = try arrivalRig(["expires_in_seconds": 2, "values": ["partner_display_name": "Slow"]], answerTakes: 1.5)
        wait(3, "the answer", until: { rig.presenter.arrivalValues["partner_display_name"] == "Slow" })
        wait(3, "the welcome", until: { rig.presenter.isOverlayShowing })
        XCTAssertEqual(rig.stage.runtime.overlayHost(near: rig.place)?.currentMessage?.id, id)
    }

    func testOneSecondLeftIsOverBeforeTheMessageWouldShow() throws {
        // One second left: over by the moment the message would show (1.5 seconds after the answer)
        let (rig, _) = try arrivalRig(["expires_in_seconds": 1, "values": ["partner_display_name": "Soon"]])
        wait(2, "the answer", until: { rig.presenter.arrivalValues["partner_display_name"] == "Soon" })
        spin(2.5)
        rig.presenter.setScreen("welcome")
        spin(0.5)
        XCTAssertFalse(rig.presenter.isOverlayShowing)
    }

    func testALinksMessageIsNotShownAfterTheAppLeftTheFront() throws {
        let (rig, _) = try arrivalRig(["expires_in_seconds": 30, "values": ["partner_display_name": "Now"]])
        wait(2, "the answer", until: { rig.presenter.arrivalValues["partner_display_name"] == "Now" })
        // Before the moment it would show: the app goes to the background and comes back
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        spin(2.5)
        rig.presenter.setScreen("welcome")
        spin(0.5)
        XCTAssertFalse(rig.presenter.isOverlayShowing, "only in the visit the link opened")
        XCTAssertEqual(rig.server.requests("v1/sdk/inapp/arrival").count, 1, "a click id is asked about once")
    }

    // MARK: Setup

    func testTheSetupReportCarriesOnlyTheAppsSetup() throws {
        let rig = rig([TestManifest.card()])
        rig.presenter.setScreen("home")
        rig.presenter.setCustomAction("open_kyc") { _ in }
        rig.presenter.overlayAttached = true
        wait(5, "the card", until: { rig.place.content != nil })
        let body = rig.presenter.reportBody(setupCheck: nil)
        // Clikgate Engage (the add-on), the Clikgate SDK it runs with and the oldest it works with
        XCTAssertEqual(body["engage_version"] as? String, MsgAddOn.version)
        XCTAssertEqual(body["clikgate_sdk_version"] as? String, Clikgate.sdkVersion)
        XCTAssertEqual(body["requires_clikgate_sdk"] as? String, "2.1.8")
        XCTAssertNil(body["package"], "the add-on is its own package: no full or core")
        XCTAssertEqual(body["screens"] as? [String], ["home"])
        XCTAssertEqual(body["custom_actions"] as? [String], ["open_kyc"])
        XCTAssertEqual((body["places"] as? [[String: Any]])?.first?["key"] as? String, "home_top")
        XCTAssertTrue(Set(body.keys).isSubset(of: ["engage_version", "clikgate_sdk_version", "requires_clikgate_sdk", "theme", "places", "screens", "custom_actions", "paths", "languages", "language",
                                                   "app_version", "signing_key_ids"]), "nothing else")
        let steps = Dictionary(uniqueKeysWithValues: rig.presenter.setupCheck().map { ($0.step, $0.passed) })
        XCTAssertEqual(steps["sdk_version"], true)
        XCTAssertEqual(steps["places"], true)
        XCTAssertEqual(steps["screens"], true)
        XCTAssertEqual(steps["overlay_host"], true)
        XCTAssertEqual(steps["theme"], false, "the theme wasn't passed")
    }

    func testAUIKitPlaceIsHiddenAndTakesNoSpaceUntilAMessageShows() {
        let stage = Stage(self)
        let above = UIView(), below = UIView()
        above.heightAnchor.constraint(equalToConstant: 40).isActive = true
        below.heightAnchor.constraint(equalToConstant: 40).isActive = true
        let place = ClikgatePlaceView(key: "home_top")
        let stack = UIStackView(arrangedSubviews: [above, place, below])
        stack.axis = .vertical
        stack.spacing = 10
        stack.frame = CGRect(x: 0, y: 0, width: 390, height: 300)
        stage.root.view.addSubview(stack)
        stack.layoutIfNeeded()
        XCTAssertTrue(place.isHidden)
        XCTAssertEqual(below.frame.minY, above.frame.maxY + 10, accuracy: 0.01, "no gap")
        XCTAssertEqual(place.intrinsicContentSize.height, 0)
    }
}
