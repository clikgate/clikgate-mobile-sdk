import UIKit
import XCTest
@testable import ClikgateMessages

/// Pairing a phone with the dashboard, and ending a pairing. Nothing pairs a phone but its user: whether the code
/// was typed, scanned or came as a link, the phone asks first, and pairs on yes. The dashboard's pairing link is a
/// Clikgate link, which the add-on hears of from the Clikgate SDK: it is asked about once, across launches. A
/// phone that was unpaired keeps no preview ID and shows no preview.
@MainActor
final class PairingTests: XCTestCase {
    /// A pairing link and its click, as the Clikgate SDK names them once it has resolved the link.
    private static let link = "lnk_PAIR0123456789ABCDEFGHJKMN"
    private static let click = "clk_00000000000123456789ABCDEF"
    private static let byClick = "v1/sdk/inapp/pair-by-click"
    private static let manifest = "v1/sdk/inapp/manifest"
    private let card = TestIds.make("iam_", "C"), draft = TestIds.make("iam_", "D")

    @MainActor
    private struct Rig {
        let stage: Stage
        let server: FakeServer
        let signer: TestSigner
        let links: PresenterTests.FakeLinks
        let presenter: MsgPresenter
        let slot: MsgSlot
        let place: MsgPlaceView
        /// Where the app keeps what it remembers from launch to launch.
        let state: URL
        /// What the signing check remembers for a test key, as it is on the disk.
        var kept: [String: Any] { MsgFile.read(state.appendingPathComponent("signing-test.json")) as? [String: Any] ?? [:] }

        func start() {
            presenter.start()
            presenter.register(slot)
        }

        /// The Clikgate SDK names a pairing link as the one that opened the app. `pairs`: what the phone's user
        /// answers when asked (nil: no screen of the app is in front to ask on).
        func open(_ link: String = PairingTests.link, _ click: String = PairingTests.click, pairs: Bool?) {
            links.link = link
            links.click = click
            links.pairs = pairs
        }
    }

    /// An app with one card published (`published` false: with nothing published, so the add-on is asleep), not
    /// started yet. `state`: an earlier launch of the app kept its state there.
    private func rig(_ messages: [[String: Any]]? = nil, published: Bool = true, state: URL? = nil) -> Rig {
        let stage = Stage(self)
        stage.host.set(MsgGate.featureKey, published)
        stage.services.gate.setRemote(.unknown)
        let server = FakeServer(), signer = TestSigner(), links = PresenterTests.FakeLinks()
        server.always(Self.manifest, signer.response(TestManifest.body(messages ?? [TestManifest.card()])))
        let state = state ?? stage.folder.appendingPathComponent("state")
        let presenter = MsgPresenter(runtime: stage.runtime, server: server, links: links, stateRoot: state)
        presenter.assetFetcher = PresenterTests.FakeFetcher([])
        presenter.languageOverride = "en"
        presenter.events.flushDelay = 60
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 80, width: 358, height: 0))
        stage.root.view.addSubview(place)
        place.onHeightChange = { [weak place] height, _ in place?.frame.size.height = height }
        let slot = MsgSlot(key: "home_top")
        slot.place = place
        addTeardownBlock { @MainActor in presenter.runtime.hideAll() }
        return Rig(stage: stage, server: server, signer: signer, links: links, presenter: presenter, slot: slot, place: place, state: state)
    }

    /// The dashboard's side of a pairing through `path`: it takes what the phone sent, answers as the API does
    /// (with `status`), and from then on the manifest holds `messages(phone)`, made for the preview ID the phone
    /// sent, with the instruction to show the draft.
    private func dashboard(_ rig: Rig, _ path: String = PairingTests.byClick, status: Int = 200, messages: ((String) -> [[String: Any]])? = nil) {
        let server = rig.server, signer = rig.signer, draft = self.draft
        server.always(path, MsgHTTPResponse(status: status))
        server.onRequest = { [weak server] request in
            guard request.path == path, let phone = (request.json as? [String: Any])?["preview_id"] as? String else { return }
            let answer: [String: Any] = ["paired": false, "status": "waiting_for_confirmation", "device_id": "dev_1", "preview_id": phone]
            server?.always(path, MsgHTTPResponse(status: status, body: (try? JSONSerialization.data(withJSONObject: answer)) ?? Data()))
            guard let messages = messages else { return }
            let ask: [String: Any] = ["show_now": ["message_id": draft, "mode": "preview", "honour_rules": false]]
            server?.always(Self.manifest, signer.response(TestManifest.body(messages(phone), extra: ask), etag: "W/\"2\""))
        }
    }

    /// The published card and a draft in the same place, signed for the phone `phone`.
    private func cardAndDraft(_ phone: String) -> [[String: Any]] {
        [TestManifest.card(), TestManifest.card(draft, extra: ["preview": phone])]
    }

    /// What an asleep module asked of Clikgate in one launch, besides the one small version check it may make at
    /// the launch to learn whether anything was published (a GET of the version, once). Anything else, a second
    /// version check included, stays in the list.
    private func besidesWakeCheck(_ server: FakeServer) -> [FakeServer.Request] {
        var rest = server.requests
        if let first = rest.firstIndex(where: { $0.path == MsgVersionCheck.path && $0.method == "GET" }) { rest.remove(at: first) }
        return rest
    }

    // MARK: The dashboard's pairing link

    func testTheDashboardsPairingLinkAsksThePhonesUserAndPairsOnYes() throws {
        let rig = rig()
        rig.open(pairs: true)
        dashboard(rig, messages: cardAndDraft)
        rig.start()
        wait(6, "the click sent", until: { !rig.server.requests(Self.byClick).isEmpty })
        XCTAssertEqual(rig.links.asked, 1, "asked on the phone first")
        // The click and its link, a preview ID the phone made for this pairing, and its model: nothing else
        let sent = try XCTUnwrap(rig.server.requests(Self.byClick).first?.json as? [String: Any])
        XCTAssertEqual(sent["click_id"] as? String, Self.click)
        XCTAssertEqual(sent["link_id"] as? String, Self.link)
        XCTAssertEqual(sent["device_model"] as? String, MsgPairCode.model())
        let phone = try XCTUnwrap(sent["preview_id"] as? String)
        XCTAssertTrue(phone.hasPrefix("pvw_") && MsgSigning.isPreviewId(phone), phone)
        XCTAssertEqual(sent.count, 4)
        // A preview phone from now on: it is shown the draft that was signed for the ID it made
        wait(6, "the draft", until: { rig.slot.showing == self.draft })
        XCTAssertEqual(rig.stage.services.signing.pairing, 2)
        // The click has its answer, which is remembered at once: every later look, and the app coming back to the
        // front, ask nothing more
        wait(5, "the click remembered", until: { rig.kept["#" + Self.click] != nil })
        rig.presenter.watchPairing()
        spin(0.9)
        XCTAssertEqual(rig.links.asked, 1)
        XCTAssertEqual(rig.server.requests(Self.byClick).count, 1)
        // A pairing link brings no message of its own
        XCTAssertFalse(rig.presenter.isOverlayShowing)
    }

    func testNotNowIsAnAnswerAndAClickIsAskedAboutOnceAcrossLaunches() throws {
        let rig = rig()
        rig.open(pairs: false)
        dashboard(rig)
        rig.start()
        wait(4, "the question", until: { rig.links.asked == 1 })
        wait(5, "the answer remembered", until: { rig.kept["#" + Self.click] != nil })
        XCTAssertTrue(rig.server.requests(Self.byClick).isEmpty, "nothing is sent for a no")
        XCTAssertEqual(rig.stage.services.signing.pairing, 0)
        rig.presenter.watchPairing()
        spin(0.9)
        XCTAssertEqual(rig.links.asked, 1)

        // The app is opened again another day. The Clikgate SDK still names the same link: nobody is asked
        rig.presenter.runtime.hideAll()
        let again = self.rig(state: rig.state)
        again.open(pairs: true)
        dashboard(again)
        again.start()
        wait(5, "the manifest", until: { again.presenter.manifest != nil })
        spin(1)
        XCTAssertEqual(again.links.asked, 0)
        XCTAssertTrue(again.server.requests(Self.byClick).isEmpty)
        // A new code in the dashboard is a new click: asked about, once
        let newer = "clk_0000000000ZZZZZZZZZZZZZZZZ"
        again.open(Self.link, newer, pairs: true)
        again.presenter.watchPairing()
        wait(4, "the new click sent", until: { again.server.requests(Self.byClick).count == 1 })
        XCTAssertEqual((again.server.requests(Self.byClick).first?.json as? [String: Any])?["click_id"] as? String, newer)
        XCTAssertEqual(again.links.asked, 1)
    }

    /// The dashboard's answer to a click the person said yes to: whether the phone is paired, and whether the
    /// click is remembered (so that it isn't asked about again in a later launch).
    private func outcome(_ status: Int?) -> (paired: Bool, remembered: Bool, Rig) {
        let rig = rig()
        rig.open(pairs: true)
        if let status = status { rig.server.always(Self.byClick, MsgHTTPResponse(status: status)) }
        rig.start()
        wait(6, "the click sent", until: { rig.server.requests(Self.byClick).count == 1 })
        // (The answer, and what is written for it)
        spin(0.6)
        // In this launch the click has had its turn, whatever came of it
        rig.presenter.watchPairing()
        spin(0.9)
        XCTAssertEqual(rig.links.asked, 1, "\(status ?? 0)")
        XCTAssertEqual(rig.server.requests(Self.byClick).count, 1, "\(status ?? 0)")
        return (rig.stage.services.signing.isPaired, rig.kept["#" + Self.click] != nil, rig)
    }

    func testARefusedClickIsRememberedAndOneWithoutAnAnswerIsAskedAboutAgainAtTheNextStart() throws {
        // Clikgate refused the click (it was used, its ten minutes are over, it isn't one): never asked about again
        for status in [404, 422, 409] {
            let refused = outcome(status)
            XCTAssertFalse(refused.paired, "\(status)")
            XCTAssertTrue(refused.remembered, "\(status)")
            refused.2.presenter.runtime.hideAll()
        }
        // No answer (no network), or one that says "later": nothing is known about the click
        for status in [nil, 500, 503, 429, 408] as [Int?] {
            let unanswered = outcome(status)
            XCTAssertFalse(unanswered.paired, "\(status ?? 0)")
            XCTAssertFalse(unanswered.remembered, "\(status ?? 0)")
            unanswered.2.presenter.runtime.hideAll()
            guard status == nil else { continue }
            // The next start asks about it again
            let again = rig(state: unanswered.2.state)
            again.open(pairs: false)
            again.start()
            wait(4, "the question again", until: { again.links.asked == 1 })
            again.presenter.runtime.hideAll()
        }
        // An answer that names another preview ID than the phone's own is no pairing (and is an answer)
        let rig = rig()
        rig.open(pairs: true)
        let other: [String: Any] = ["paired": false, "preview_id": TestSigner.phone]
        rig.server.always(Self.byClick, MsgHTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: other)))
        rig.start()
        wait(6, "the answer remembered", until: { rig.kept["#" + Self.click] != nil })
        XCTAssertEqual(rig.stage.services.signing.pairing, 0, "the phone's own ID is never chosen for it")
    }

    func testAPhoneWithNothingPublishedIsAskedAndWakesForItsPreviews() throws {
        let rig = rig(published: false)
        // (Nobody in front to ask yet)
        rig.open(pairs: nil)
        dashboard(rig, messages: cardAndDraft)
        rig.start()
        spin(1)
        XCTAssertTrue(besidesWakeCheck(rig.server).isEmpty, "asleep: nothing is asked of Clikgate but the launch's one version check, and a look at the link is a read")
        XCTAssertEqual(rig.links.asked, 0)
        rig.links.pairs = true
        rig.presenter.watchPairing()
        wait(4, "the click sent", until: { rig.server.requests(Self.byClick).count == 1 })
        // Awake for its previews from now on
        wait(6, "the manifest asked for", until: { !rig.server.requests(Self.manifest).isEmpty })
        wait(6, "the draft", until: { rig.slot.showing == self.draft })
    }

    func testOnlyAPairingLinkIsAskedAboutAndOnlyWhereAPreviewCouldShow() throws {
        func looks(_ rig: Rig, _ why: String, line: UInt = #line) {
            rig.presenter.watchPairing()
            spin(0.9)
            XCTAssertEqual(rig.links.asked, 0, why, line: line)
            XCTAssertTrue(rig.server.requests(Self.byClick).isEmpty, why, line: line)
        }
        // No link opened the app; an ordinary link did; ids that only look like a pairing link's
        let rig = rig()
        rig.links.pairs = true
        rig.start()
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        looks(rig, "no link")
        rig.open(TestIds.make("lnk_"), "clk_01JE0000000000000000000000", pairs: true)
        looks(rig, "an ordinary link")
        XCTAssertTrue(rig.kept.keys.filter { $0.hasPrefix("#clk") }.isEmpty, "nothing is kept for another link")
        rig.open(Self.link, "clk_01JE0000000000000000000000", pairs: true)
        looks(rig, "not a pairing link's click")
        rig.open(TestIds.make("lnk_"), Self.click, pairs: true)
        looks(rig, "not a pairing link")
        rig.open(String(Self.link.dropLast()), Self.click, pairs: true)
        looks(rig, "too short")
        rig.open(Self.link + "0", Self.click, pairs: true)
        looks(rig, "too long")
        rig.open(String(Self.link.dropLast()), Self.click + "0", pairs: true)
        looks(rig, "a letter of the link in the click")
        rig.open(String(Self.link.dropLast()) + "!", Self.click, pairs: true)
        looks(rig, "another character")
        rig.open(Self.link, String(Self.click.dropLast()) + " ", pairs: true)
        looks(rig, "another character in the click")

        // An app that switched messages off, and one without signing keys, show no preview: nobody is asked
        let off = self.rig()
        off.stage.services.gate.setEnabledInApp(false)
        off.open(pairs: true)
        off.start()
        looks(off, "messages switched off in the app")
        let keyless = self.rig()
        keyless.stage.services.signing.setKeys([])
        keyless.open(pairs: true)
        keyless.start()
        looks(keyless, "no signing keys")
    }

    func testTheQuestionWaitsForAScreenInFrontAndForAPopUpToLeave() throws {
        // A pop-up message is up when the link is noticed
        let sheet = TestIds.make("iam_", "O")
        let rig = rig([TestManifest.overlay(sheet)])
        dashboard(rig)
        rig.start()
        wait(6, "the pop-up", until: { rig.presenter.isOverlayShowing })
        rig.open(pairs: true)
        rig.presenter.watchPairing()
        spin(0.9)
        XCTAssertEqual(rig.links.asked, 0, "not over a message")
        try XCTUnwrap(rig.stage.runtime.overlayHost(near: rig.place)).dismiss(.closeButton, animated: false)
        wait(4, "the pop-up gone", until: { !rig.presenter.isOverlayShowing })
        // The next look asks
        rig.presenter.watchPairing()
        wait(4, "the question", until: { rig.links.asked == 1 })
        wait(4, "the click sent", until: { rig.server.requests(Self.byClick).count == 1 })

        // No screen of the app in front (the app is still coming up): the click keeps its turn for a later look
        let early = self.rig()
        dashboard(early)
        early.open(pairs: nil)
        early.start()
        spin(1)
        XCTAssertEqual(early.links.asked, 0)
        XCTAssertNil(early.kept["#" + Self.click])
        early.links.pairs = true
        wait(4, "asked at the next look", until: { early.links.asked == 1 })
    }

    func testNothingClikgateSendsMakesAPhoneAPreviewPhone() throws {
        // A manifest that says the phone is paired, names a preview ID for it, holds a draft signed for a phone
        // and asks for it to be shown; and an answer to a link's arrival that says the same
        let ask: [String: Any] = ["show_now": ["message_id": draft, "mode": "preview", "honour_rules": false], "paired": true,
                                  "preview_id": TestSigner.phone, "pairing": ["paired": true, "preview_id": TestSigner.phone, "device_id": "dev_1"]]
        let rig = rig()
        rig.server.always(Self.manifest, rig.signer.response(TestManifest.body(cardAndDraft(TestSigner.phone), extra: ask)))
        let said: [String: Any] = ["message_ids": [draft], "values": [:], "expires_in_seconds": 30, "paired": true, "preview_id": TestSigner.phone]
        rig.server.always("v1/sdk/inapp/arrival", MsgHTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: said)))
        rig.links.click = "clk_01JE0000000000000000000000"
        rig.start()
        wait(5, "the card", until: { rig.slot.showing == self.card })
        wait(5, "the link's arrival asked about", until: { !rig.server.requests("v1/sdk/inapp/arrival").isEmpty })
        spin(1)
        XCTAssertEqual(rig.stage.services.signing.pairing, 0)
        XCTAssertNil(rig.stage.services.signing.pairedId)
        XCTAssertTrue(rig.kept.keys.filter { $0.hasPrefix("#") }.isEmpty, "nothing is kept for a pairing")
        XCTAssertEqual(rig.slot.showing, card, "a draft is nothing on a phone its user didn't pair")
        XCTAssertEqual(rig.links.asked, 0)
        XCTAssertTrue(rig.server.requests(Self.byClick).isEmpty)
        // The next launch, told the same things: the same. (The card had its one view of the day in the first
        // launch, so nothing shows now: a draft least of all)
        rig.presenter.runtime.hideAll()
        let again = self.rig(state: rig.state)
        again.server.always(Self.manifest, again.signer.response(TestManifest.body(cardAndDraft(TestSigner.phone), extra: ask)))
        again.start()
        wait(5, "the manifest", until: { again.presenter.manifest != nil })
        spin(1)
        XCTAssertEqual(again.stage.services.signing.pairing, 0)
        XCTAssertNil(again.stage.services.signing.pairedId)
        XCTAssertEqual(again.presenter.manifest?.entries.map { $0.id }, [card], "the draft is for another phone")
        XCTAssertNotEqual(again.slot.showing, draft)
        XCTAssertFalse(again.presenter.isOverlayShowing)
    }

    // MARK: A pairing code, typed, scanned or as a link

    func testACodePairsOnlyAfterAYesOnThePhoneHoweverItCame() throws {
        let rig = rig()
        dashboard(rig, "v1/sdk/inapp/pair", messages: cardAndDraft)
        rig.start()
        wait(5, "the card", until: { rig.slot.showing == self.card })
        // "Not now": nothing is sent, and the app hears no
        var answers: [Bool] = []
        rig.links.pairs = false
        XCTAssertTrue(rig.presenter.pair(link: "clikgate-pair:abc123") { answers.append($0) })
        XCTAssertEqual(answers, [false])
        XCTAssertEqual(rig.links.asked, 1)
        XCTAssertTrue(rig.server.requests("v1/sdk/inapp/pair").isEmpty)
        XCTAssertTrue(rig.kept.keys.filter { $0.hasPrefix("#") }.isEmpty, "a code is no click: nothing is remembered for it")
        // "Pair": the code is sent as a typed one is, with a preview ID made then
        rig.links.pairs = true
        XCTAssertTrue(rig.presenter.pair(link: "CLIKGATE-PAIR:abc123") { answers.append($0) })
        wait(5, "the answer", until: { answers.count == 2 })
        XCTAssertEqual(answers, [false, true])
        XCTAssertEqual(rig.links.asked, 2)
        let sent = try XCTUnwrap(rig.server.requests("v1/sdk/inapp/pair").first?.json as? [String: Any])
        XCTAssertEqual(sent["code"] as? String, "ABC123")
        XCTAssertTrue(MsgSigning.isPreviewId(sent["preview_id"] as? String))
        XCTAssertEqual(sent["device_model"] as? String, MsgPairCode.model())
        XCTAssertEqual(sent.count, 3)
        wait(6, "the draft", until: { rig.slot.showing == self.draft })

        // Any other link is the app's: nothing is asked and nothing is answered
        for other in ["https://pay.example.com/wallet", "payease://wallet", "ABC123", "clikgate-pair:", "clikgate-pair:not a code", "clikgate-pair://ABC123", ""] {
            XCTAssertFalse(rig.presenter.pair(link: other) { answers.append($0) }, other)
        }
        XCTAssertEqual(rig.links.asked, 2)
        XCTAssertEqual(answers.count, 2)
        XCTAssertEqual(rig.server.requests("v1/sdk/inapp/pair").count, 1)

        // A code typed or scanned on a screen of the app is asked about in the same way. "Not now": nothing is sent
        rig.links.pairs = false
        rig.presenter.pair("ABC123") { answers.append($0) }
        XCTAssertEqual(answers, [false, true, false])
        XCTAssertEqual(rig.links.asked, 3)
        XCTAssertEqual(rig.server.requests("v1/sdk/inapp/pair").count, 1)
        XCTAssertTrue(rig.kept.keys.filter { $0.hasPrefix("#clk") }.isEmpty, "a code is no click: nothing is remembered for it")
        // "Pair": sent as the link's code was
        rig.links.pairs = true
        rig.presenter.pair(" abc123\n") { answers.append($0) }
        wait(5, "the answer", until: { answers.count == 4 })
        XCTAssertEqual(answers.last, true)
        XCTAssertEqual(rig.links.asked, 4)
        XCTAssertEqual(rig.server.requests("v1/sdk/inapp/pair").count, 2)
        XCTAssertEqual((rig.server.requests("v1/sdk/inapp/pair").last?.json as? [String: Any])?["code"] as? String, "ABC123")
        // What isn't a code is answered at once, and nobody is asked about it
        rig.presenter.pair("https://example.com/not-a-code") { answers.append($0) }
        XCTAssertEqual(answers.count, 5)
        XCTAssertEqual(answers.last, false)
        XCTAssertEqual(rig.links.asked, 4)
        XCTAssertEqual(rig.server.requests("v1/sdk/inapp/pair").count, 2)
    }

    func testTheQuestionAboutACodeWaitsForTheAppsFirstScreenAndForAPopUpToLeave() throws {
        // The link opened the app: no screen is in front yet
        let rig = rig()
        dashboard(rig, "v1/sdk/inapp/pair")
        rig.links.pairs = nil
        var answer: Bool?
        XCTAssertTrue(rig.presenter.pair(link: "clikgate-pair:ABC123") { answer = $0 })
        spin(0.8)
        XCTAssertEqual(rig.links.asked, 0)
        XCTAssertNil(answer)
        XCTAssertTrue(rig.server.requests("v1/sdk/inapp/pair").isEmpty)
        // The screen is up: asked within half a second
        rig.links.pairs = true
        wait(2, "the question", until: { rig.links.asked == 1 })
        wait(5, "the answer", until: { answer != nil })
        XCTAssertEqual(answer, true)

        // A code typed while a pop-up message is up: the question isn't put over the message
        let sheet = TestIds.make("iam_", "O")
        let other = self.rig([TestManifest.overlay(sheet)])
        dashboard(other, "v1/sdk/inapp/pair")
        other.start()
        wait(6, "the pop-up", until: { other.presenter.isOverlayShowing })
        var typed: Bool?
        other.presenter.pair("ABC123") { typed = $0 }
        spin(0.8)
        XCTAssertEqual(other.links.asked, 0, "not over a message")
        XCTAssertNil(typed)
        XCTAssertTrue(other.server.requests("v1/sdk/inapp/pair").isEmpty)
        try XCTUnwrap(other.stage.runtime.overlayHost(near: other.place)).dismiss(.closeButton, animated: false)
        wait(4, "the question", until: { other.links.asked == 1 })
        wait(5, "the answer", until: { typed != nil })
        XCTAssertEqual(typed, true)
    }

    func testAPairingIsOnTheDiskAtOnceWhateverComesOfTheNextManifest() throws {
        // Clikgate takes the code, and then doesn't answer the manifest call (and the app may end any moment)
        let rig = rig()
        dashboard(rig, "v1/sdk/inapp/pair")
        rig.start()
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        rig.server.always(Self.manifest, MsgHTTPResponse(status: 503))
        var paired: Bool?
        rig.presenter.pair("ABC123") { paired = $0 }
        wait(5, "pairing", until: { paired != nil })
        XCTAssertEqual(paired, true)
        let phone = try XCTUnwrap((rig.server.requests("v1/sdk/inapp/pair").first?.json as? [String: Any])?["preview_id"] as? String)
        wait(3, "the pairing kept", until: { rig.kept["#test-abc123"] as? String == phone })
        // The next launch is a preview phone
        rig.presenter.runtime.hideAll()
        let again = self.rig(state: rig.state)
        again.start()
        wait(5, "the manifest", until: { again.presenter.manifest != nil })
        XCTAssertEqual(again.stage.services.signing.pairedId, phone)
    }

    func testNothingPairsInAnAppThatSwitchedMessagesOffOrHasNoSigningKeys() throws {
        for keyless in [false, true] {
            let rig = rig()
            dashboard(rig, "v1/sdk/inapp/pair")
            if keyless { rig.stage.services.signing.setKeys([]) } else { rig.stage.services.gate.setEnabledInApp(false) }
            rig.start()
            var answers: [Bool] = []
            rig.presenter.pair("ABC123") { answers.append($0) }
            // (The link is the add-on's all the same: the app has nothing to do with it)
            XCTAssertTrue(rig.presenter.pair(link: "clikgate-pair:ABC123") { answers.append($0) })
            XCTAssertEqual(answers, [false, false], keyless ? "no signing keys" : "switched off in the app")
            spin(0.8)
            XCTAssertEqual(rig.links.asked, 0, "no preview could show here: nobody is asked")
            XCTAssertTrue(rig.server.requests("v1/sdk/inapp/pair").isEmpty)
            XCTAssertEqual(rig.stage.services.signing.pairing, 0)
            rig.presenter.runtime.hideAll()
        }
    }

    func testATapOnAPreviewIsNotKeptInTheLimitsOfThePublishedMessage() throws {
        func button(_ rig: Rig) -> MsgBoxView? {
            guard let view = rig.place.content else { return nil }
            return ([view] + view.subviews.flatMap { [$0] + $0.subviews }).compactMap { $0 as? MsgBoxView }.first { $0.box.kind == .button }
        }
        func taps(_ rig: Rig) -> [String] {
            rig.presenter.events.waiting.filter { $0["type"] as? String == "inapp_tap" }.compactMap { $0["message_id"] as? String }
        }
        // A draft of a card, previewed on this phone, in a place that showed nothing before
        let rig = rig([])
        let card = self.card
        _ = try pairedPhone(rig) { phone in [TestManifest.card(card, extra: ["preview": phone, "version": 2, "limits": ["stop_after_tap": true]])] }
        wait(6, "the preview", until: { rig.slot.showing == card })
        XCTAssertEqual(rig.place.content?.previewMarks.count, 0, "a preview carries no mark")
        rig.presenter.pathHandler = { _, _ in true }
        try XCTUnwrap(button(rig)).fire()
        wait(3, "the tap sent on", until: { taps(rig) == [card] })
        XCTAssertFalse(rig.presenter.ledger.wasTapped(card), "a preview's tap stops nothing")
        // The published message's own tap is kept, as before
        let previewed = rig.place.content
        rig.presenter.unpair()
        rig.server.always(Self.manifest, rig.signer.response(TestManifest.body([TestManifest.card(card, extra: ["limits": ["stop_after_tap": true]])]), etag: "W/\"3\""))
        rig.presenter.fetch()
        wait(6, "the published card", until: { rig.slot.showing == card && rig.place.content != nil && rig.place.content !== previewed })
        try XCTUnwrap(button(rig)).fire()
        wait(3, "the tap sent on", until: { taps(rig).count == 2 })
        XCTAssertTrue(rig.presenter.ledger.wasTapped(card))
    }

    // MARK: Unpairing

    /// A paired phone that shows the draft in its place: the preview ID it made.
    private func pairedPhone(_ rig: Rig, messages: @escaping (String) -> [[String: Any]]) throws -> String {
        dashboard(rig, "v1/sdk/inapp/pair", messages: messages)
        rig.start()
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        var paired: Bool?
        rig.presenter.pair("ABC123") { paired = $0 }
        wait(5, "pairing", until: { paired != nil })
        XCTAssertEqual(paired, true)
        let phone = try XCTUnwrap((rig.server.requests("v1/sdk/inapp/pair").first?.json as? [String: Any])?["preview_id"] as? String)
        wait(5, "the pairing kept", until: { rig.kept["#test-abc123"] as? String == phone })
        return phone
    }

    func testUnpairForgetsThePhonesPreviewIdAndTakesItsPreviewsOffTheScreen() throws {
        let rig = rig()
        let phone = try pairedPhone(rig, messages: cardAndDraft)
        wait(6, "the draft", until: { rig.slot.showing == self.draft })
        XCTAssertEqual(rig.place.content?.previewMarks.count, 0, "a preview carries no mark")

        rig.presenter.unpair()
        // At once, whatever comes of telling the dashboard (it doesn't answer here)
        XCTAssertEqual(rig.stage.services.signing.pairing, 0)
        XCTAssertNil(rig.stage.services.signing.pairedId)
        wait(5, "the published card in its place again", until: { rig.slot.showing == self.card })
        XCTAssertEqual(rig.place.content?.previewMarks.count, 0)
        wait(5, "the dashboard told", until: { !rig.server.requests("v1/sdk/inapp/unpair").isEmpty })
        let told = try XCTUnwrap(rig.server.requests("v1/sdk/inapp/unpair").first?.json as? [String: Any])
        XCTAssertEqual(told["preview_id"] as? String, phone)
        XCTAssertEqual(told.count, 1)
        wait(5, "forgotten on the disk", until: { rig.kept["#test-abc123"] == nil })

        // The dashboard heard nothing yet and still lists the draft: on this phone it is nothing now
        rig.presenter.fetch()
        spin(1.2)
        XCTAssertEqual(rig.slot.showing, card)
        XCTAssertEqual(rig.presenter.manifest?.entries.count, 1)
        // A phone that isn't paired has nothing to end
        rig.presenter.unpair()
        spin(0.3)
        XCTAssertEqual(rig.server.requests("v1/sdk/inapp/unpair").count, 1)

        // The next launch: no preview phone, and asleep again if nothing is published
        rig.presenter.runtime.hideAll()
        let again = self.rig(published: false, state: rig.state)
        again.start()
        spin(1)
        XCTAssertEqual(again.stage.services.signing.pairing, 0)
        XCTAssertTrue(besidesWakeCheck(again.server).isEmpty)
    }

    func testAPreviewPopUpLeavesWhenThePhoneIsUnpaired() throws {
        let rig = rig()
        let draft = self.draft
        _ = try pairedPhone(rig) { phone in
            [TestManifest.card(), TestManifest.overlay(draft, format: "dialog", trigger: ["type": "screen_view", "screen": "nowhere"], extra: ["preview": phone])]
        }
        wait(6, "the preview", until: { rig.presenter.isOverlayShowing })
        XCTAssertEqual(rig.stage.runtime.overlayHost(near: rig.place)?.currentMessage?.id, draft)
        rig.presenter.unpair()
        wait(4, "the preview gone", until: { !rig.presenter.isOverlayShowing })
        wait(5, "the published card stays", until: { rig.slot.showing == self.card })
    }

    func testAPhoneWithNothingPublishedSleepsAgainOnceItIsUnpaired() throws {
        let rig = rig(published: false)
        _ = try pairedPhoneAsleep(rig)
        XCTAssertTrue(rig.stage.services.gate.mayUseNetwork, "awake for its previews")
        rig.presenter.unpair()
        XCTAssertFalse(rig.stage.services.gate.mayUseNetwork)
        wait(5, "the draft gone", until: { rig.slot.showing == nil })
        let asked = rig.server.requests(Self.manifest).count
        rig.presenter.fetch()
        spin(0.5)
        XCTAssertEqual(rig.server.requests(Self.manifest).count, asked, "nothing more is asked for")
    }

    /// The same for an app with nothing published, which wakes for the pairing.
    private func pairedPhoneAsleep(_ rig: Rig) throws -> String {
        dashboard(rig, "v1/sdk/inapp/pair", messages: cardAndDraft)
        rig.start()
        spin(0.3)
        var paired: Bool?
        rig.presenter.pair("ABC123") { paired = $0 }
        wait(5, "pairing", until: { paired != nil })
        wait(6, "the draft", until: { rig.slot.showing == self.draft })
        return try XCTUnwrap((rig.server.requests("v1/sdk/inapp/pair").first?.json as? [String: Any])?["preview_id"] as? String)
    }

    // MARK: The SDK key

    func testAKeyThatIsNotKnownYetIsAskedForOnceAndAgainOnlyWhenTheModuleIsWoken() throws {
        // Nothing published, and the Clikgate SDK can't say its key yet (not set up, or it may not call out)
        let rig = rig(published: false)
        rig.server.modeName = nil
        rig.open(pairs: true)
        rig.presenter.start()
        spin(1)
        XCTAssertEqual(rig.server.modeAsked, 1, "asked once: not again and again")
        XCTAssertEqual(rig.links.asked, 0, "a phone whose SDK may not call out is asked nothing")
        rig.presenter.wake()
        spin(0.3)
        XCTAssertEqual(rig.server.modeAsked, 2, "and once more each time the module is woken")
        // The key is known now: what it kept is looked at once
        rig.links.link = nil
        rig.server.modeName = "test-abc123"
        rig.presenter.wake()
        spin(0.3)
        rig.presenter.wake()
        spin(0.3)
        XCTAssertEqual(rig.server.modeAsked, 3)
        XCTAssertTrue(besidesWakeCheck(rig.server).isEmpty, "nothing is published and the phone isn't paired: asleep (the launch's one version check aside)")

        // With messages published: nothing starts before the key is known, then everything does
        let other = self.rig()
        other.server.modeName = nil
        other.presenter.start()
        spin(0.6)
        XCTAssertEqual(other.server.modeAsked, 1)
        XCTAssertTrue(other.server.requests.isEmpty)
        other.server.modeName = "test-abc123"
        other.start()
        wait(5, "the card", until: { other.slot.showing == self.card })
        XCTAssertEqual(other.server.modeAsked, 2)
    }

    // MARK: What the person sees

    func testTheQuestionNamesTheAppAndSaysWhatPairingDoes() throws {
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        /// Presses a button of an alert, as a tap does.
        func press(_ action: UIAlertAction) throws {
            let block = try XCTUnwrap(action.value(forKey: "handler"), "an alert's button without anything to do")
            unsafeBitCast(block as AnyObject, to: Handler.self)(action)
        }
        var answers: [Bool] = []
        var values: [Bool] = []
        let question = MsgLiveLinks.question { answers.append($0); values.append($1) }
        XCTAssertEqual(question.preferredStyle, .alert)
        XCTAssertEqual(question.title, "Pair this phone to preview drafts?")
        let name = try XCTUnwrap((Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName")) as? String ?? "This app")
        XCTAssertFalse(name.isEmpty)
        XCTAssertEqual(question.message, name + " will show drafts of in-app messages on this phone when its team sends them here from Clikgate. "
                       + "Nothing else changes. Pair only if you asked for this.")
        XCTAssertEqual(question.actions.map(\.title), ["Not now", "Pair", "Pair and show my values"])
        XCTAssertEqual(question.actions.map(\.style), [.cancel, .default, .default])
        try press(question.actions[1])
        try press(question.actions[0])
        try press(question.actions[2])
        XCTAssertEqual(answers, [true, false, true], "only \"Pair\" and \"Pair and show my values\" are a yes")
        XCTAssertEqual(values, [false, false, true], "only the last lets pictures show the app's own values")
    }
}
