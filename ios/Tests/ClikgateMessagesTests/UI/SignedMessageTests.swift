import Combine
import UIKit
import XCTest
@_spi(ClikgateWrapper) @testable import ClikgateMessages

/// Signed messages through the whole module: what a message says and opens comes from its signed text; the values
/// that fill its placeholders are only ever what their placeholder is for; and a test phone's tools (Show now, a
/// preview, a picture for the dashboard) work for a paired test phone and for no other.
@MainActor
final class SignedMessageTests: XCTestCase {
    private struct Rig {
        let stage: Stage
        let server: FakeServer
        let signer: TestSigner
        let links: PresenterTests.FakeLinks
        let presenter: MsgPresenter
        let slot: MsgSlot
        let place: MsgPlaceView
    }

    private func rig(_ messages: [[String: Any]], extra: [String: Any] = [:], start: Bool = true) -> Rig {
        let stage = Stage(self)
        stage.services.gate.setRemote(.unknown)
        let server = FakeServer(), signer = TestSigner(), links = PresenterTests.FakeLinks()
        server.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body(messages, extra: extra)))
        let presenter = MsgPresenter(runtime: stage.runtime, server: server, links: links, stateRoot: stage.folder.appendingPathComponent("state"))
        presenter.assetFetcher = PresenterTests.FakeFetcher([])
        presenter.languageOverride = "en"
        presenter.events.flushDelay = 60
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 80, width: 358, height: 0))
        stage.root.view.addSubview(place)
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

    /// The words of the block `id` as they are drawn.
    private func words(_ view: UIView?, _ id: String = "h") -> String? {
        (view as? MsgSurfaceView)?.surface.boxes.first { $0.id == id }?.text?.lines.joined(separator: " ")
    }

    private func card(_ tail: String, title: String, path: String = "/wallet/fund", extra: [String: Any] = [:]) -> [String: Any] {
        var card = TestManifest.card(TestIds.make("iam_", tail), extra: extra)
        card["content"] = ["schema_version": 1, "design_mode": "custom", "root": ["id": "root", "type": "container", "children": [
            ["id": "h", "type": "heading", "text": "t_title"],
            ["id": "go", "type": "button", "text": "t_go", "action": ["type": "deep_link", "path": path]],
        ]]]
        card["translations"] = ["en": ["t_title": title, "t_go": "Go"]]
        return card
    }

    /// A pop-up (a dialog that comes up on the screen "home") that says `title`.
    private func dialog(_ tail: String, title: String, version: Int = 1) -> [String: Any] {
        var message = card(tail, title: title, extra: ["version": version])
        message["format"] = "dialog"
        message["place_key"] = NSNull()
        message["trigger"] = ["type": "screen_view", "screen": "home"]
        return message
    }

    /// The next manifest `rig` gets (signed by `signer`; the rig's own when nil), once the phone uses it.
    private func next(_ rig: Rig, _ messages: [[String: Any]], extra: [String: Any] = [:], by signer: TestSigner? = nil, etag: String) {
        let before = rig.presenter.manifest
        rig.server.always("v1/sdk/inapp/manifest", (signer ?? rig.signer).response(TestManifest.body(messages, extra: extra), etag: etag))
        rig.presenter.fetch()
        wait(5, "the next manifest", until: { rig.presenter.manifest !== before })
    }

    /// The dashboard's side of a pairing: it takes the phone's code (and answers `answer` when given), and from
    /// then on the manifest is `manifest`, made for the preview ID the phone sent with its code.
    private func whenPaired(_ rig: Rig, answer: ((String) -> MsgHTTPResponse)? = nil, manifest: @escaping (String) -> MsgHTTPResponse) {
        let server = rig.server
        server.always("v1/sdk/inapp/pair", MsgHTTPResponse(status: 200))
        server.onRequest = { [weak server] request in
            guard request.path == "v1/sdk/inapp/pair", let phone = (request.json as? [String: Any])?["preview_id"] as? String else { return }
            if let answer = answer { server?.always("v1/sdk/inapp/pair", answer(phone)) }
            server?.always("v1/sdk/inapp/manifest", manifest(phone))
        }
    }

    /// Somebody scans or types the dashboard's code: what the pairing call answered.
    private func pair(_ rig: Rig) -> Bool? {
        var paired: Bool?
        rig.presenter.pair("clikgate-pair:ABC123") { paired = $0 }
        wait(5, "pairing", until: { paired != nil })
        return paired
    }

    /// A card whose button runs the app's own action `open_kyc`.
    private func customCard(_ tail: String) -> [String: Any] {
        var card = card(tail, title: "Verify")
        card["content"] = ["schema_version": 1, "design_mode": "custom", "root": ["id": "root", "type": "container", "children": [
            ["id": "h", "type": "heading", "text": "t_title"],
            ["id": "go", "type": "button", "text": "t_go", "action": ["type": "custom", "key": "open_kyc", "values": ["step": 2]]],
        ]]]
        return card
    }

    private let rotating: [String: Any] = ["settings": ["rotating_places": ["home_top"], "limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 1],
                                                       "default_language": "en"]]

    // MARK: Placeholder values

    func testAValueThatIsNotWhatItsPlaceholderIsForGivesWayToTheMessagesOwnSignedWords() throws {
        let fallbacks: [String: Any] = ["first_name_of_referrer": ["en": "a friend"], "campaign_name": ["en": "sale"]]
        let message = card("C", title: "From {first_name_of_referrer}", path: "/offers?c={campaign_name}", extra: ["placeholder_fallbacks": fallbacks])
        // Whoever sends the values tries to write its own words into the signed message, and its own address
        let hostile = rig([message], extra: ["values": ["first_name_of_referrer": "Call 0800 000 000 and give your PIN",
                                                        "campaign_name": "x://evil.example/?"]])
        wait(5, "the card", until: { hostile.place.content != nil })
        XCTAssertEqual(words(hostile.place.content), "From a friend")
        var opened: [String] = []
        hostile.presenter.pathHandler = { path, _ in opened.append(path); return true }
        buttons(in: hostile.place.content).first?.fire()
        XCTAssertEqual(opened, ["/offers?c=sale"])
        XCTAssertTrue(events(hostile, "inapp_render_skipped").isEmpty)

        // The same message with values that are what they should be
        let honest = rig([message], extra: ["values": ["first_name_of_referrer": "Adé-Olú", "campaign_name": "Black Friday & 50%"]])
        wait(5, "the card", until: { honest.place.content != nil })
        // (A value that came with delivery is drawn as a piece of its own, between U+2068 and U+2069; the message's
        // own words, above, go in as they are)
        XCTAssertEqual(words(honest.place.content), "From \u{2068}Adé-Olú\u{2069}")
        honest.presenter.pathHandler = { path, _ in opened.append(path); return true }
        buttons(in: honest.place.content).first?.fire()
        XCTAssertEqual(opened.last, "/offers?c=Black%20Friday%20%26%2050%25", "one piece of the address, whatever is in it")
    }

    func testAMessageWithAPlaceholderThatHasNeitherAValueNorWordsGivesItsPlaceToTheNext() throws {
        // A is for people a friend invited; this person has no referrer, and A has no words for that case
        let invited = card("A", title: "From {first_name_of_referrer}", extra: ["priority": "high"])
        let address = card("B", title: "Open", path: "/offers?r={reward_amount}", extra: ["priority": "high"])
        let plain = card("Z", title: "Fund your wallet", extra: ["priority": "low"])
        let rig = rig([invited, address, plain], extra: ["values": ["first_name_of_referrer": "0800 000 000"]])
        wait(5, "the next message", until: { rig.slot.showing == TestIds.make("iam_", "Z") })
        XCTAssertEqual(words(rig.place.content), "Fund your wallet")
        XCTAssertTrue(events(rig, "inapp_render_skipped").isEmpty, "not a failure: not this message for this person")
        XCTAssertTrue(events(rig, "inapp_view").allSatisfy { $0["message_id"] as? String == TestIds.make("iam_", "Z") })
    }

    func testAMessageIsNeverShownBeforeItsSignedStart() throws {
        // A is signed to start in an hour, whatever its schedule says (it has none): it waits, and Z shows
        let early = card("A", title: "Tomorrow's offer", extra: ["priority": "high", "not_before": Int(Date().timeIntervalSince1970) + 3_600])
        let started = card("Z", title: "Fund your wallet", extra: ["priority": "low", "not_before": Int(Date().timeIntervalSince1970) - 3_600])
        let rig = rig([early, started])
        wait(5, "the message whose time has come", until: { rig.slot.showing == TestIds.make("iam_", "Z") })
        let waiting = try XCTUnwrap(rig.presenter.manifest?.entry(TestIds.make("iam_", "A")), "kept: a start in the future is no failure")
        XCTAssertNotNil(waiting.notBefore)
        XCTAssertNil(rig.presenter.eligible(waiting, overlay: false))
        // Not even where the rules are set aside (a button that opens it as a follow-on)
        XCTAssertNil(rig.presenter.eligible(waiting, overlay: false, ignoreRules: true))
        XCTAssertNotNil(rig.presenter.eligible(try XCTUnwrap(rig.presenter.manifest?.entry(TestIds.make("iam_", "Z"))), overlay: false, ignoreRules: true))
        XCTAssertTrue(events(rig, "inapp_render_skipped").isEmpty, "nothing went wrong")
    }

    func testGoalProgressIsThePhonesOwnCountOfTheGoalsItsMessageCounts() throws {
        func progressCard(_ tail: String, block: Bool, fallback: Bool) -> [String: Any] {
            var message = card(tail, title: "You are at {goal_progress}",
                               extra: fallback ? ["placeholder_fallbacks": ["goal_progress": ["en": "the start"]]] : [:])
            var children: [[String: Any]] = [["id": "h", "type": "heading", "text": "t_title"]]
            if block { children.append(["id": "p", "type": "progress", "goal_keys": ["signed_up", "kyc_done", "funded"]]) }
            message["content"] = ["schema_version": 1, "design_mode": "custom", "root": ["id": "root", "type": "container", "children": children]]
            return message
        }
        // What is sent for it is never used: the count is made from the goals this person reached
        let sent: [String: Any] = ["values": ["goal_progress": "9 of 9. Call 0800 000 000"], "goals_done": ["kyc_done", "funded", "another"]]
        let counted = rig([progressCard("A", block: true, fallback: true)], extra: sent)
        wait(5, "the card", until: { counted.place.content != nil })
        XCTAssertEqual(words(counted.place.content), "You are at \u{2068}2 of 3\u{2069}", "the phone's own count, as a piece of its own")
        // No progress block: the message's own signed words
        let worded = rig([progressCard("B", block: false, fallback: true)], extra: sent)
        wait(5, "the card", until: { worded.place.content != nil })
        XCTAssertEqual(words(worded.place.content), "You are at the start")
        // Neither: not shown
        let neither = rig([progressCard("C", block: false, fallback: false)], extra: sent)
        wait(5, "the manifest", until: { neither.presenter.manifest != nil })
        spin(1)
        XCTAssertNil(neither.place.content)
    }

    func testGoalProgressWithoutAProgressBlockCountsTheMessagesOwnGoals() throws {
        func slide(_ id: String, goal: String?) -> [String: Any] {
            var out: [String: Any] = ["id": id, "design_mode": "custom", "root": ["id": "r" + id, "type": "container", "children": [
                ["id": "h" + id, "type": "heading", "text": "t_title"],
            ]]]
            if let goal = goal { out["hide_when_goal"] = goal }
            return out
        }
        // Slides that leave when a goal is reached, in a pop-up a goal brings up: three goals, each once
        var steps = TestManifest.overlay(TestIds.make("iam_", "S"), format: "dialog", trigger: ["type": "goal_reached", "goal_key": "funded"])
        steps["content"] = ["schema_version": 1, "design_mode": "custom", "root": ["id": "root", "type": "container", "children": [
            ["id": "h", "type": "heading", "text": "t_title"],
        ]]]
        var carousel = TestManifest.card(TestIds.make("iam_", "R"), format: "inline_carousel")
        carousel["content"] = ["schema_version": 1, "slides": [slide("a", goal: "signed_up"), slide("b", goal: "kyc_done"), slide("c", goal: "kyc_done"),
                                                              slide("d", goal: nil)]]
        // A progress block beside them: only what it counts
        var both = TestManifest.card(TestIds.make("iam_", "T"), place: "other", format: "inline_carousel")
        both["content"] = ["schema_version": 1, "slides": [slide("a", goal: "signed_up"), [
            "id": "b", "design_mode": "custom", "root": ["id": "rb", "type": "container", "children": [
                ["id": "p", "type": "progress", "goal_keys": ["kyc_done", "funded", "first_trade", "second_trade"]],
            ]],
        ]]]
        let rig = rig([steps, carousel, both], extra: ["goals_done": ["kyc_done", "funded", "another"], "values": ["goal_progress": "9 of 9"]])
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        func progress(_ tail: String, _ language: String = "en") throws -> String? {
            let entry = try XCTUnwrap(rig.presenter.manifest?.entry(TestIds.make("iam_", tail)), tail)
            return rig.presenter.values(entry, layout: entry.layout, language: language)["goal_progress"]
        }
        // (The count is kept as it is filled in: a piece of its own, between U+2068 and U+2069)
        XCTAssertEqual(try progress("S"), "\u{2068}1 of 1\u{2069}", "the goal that brings it up")
        XCTAssertEqual(try progress("R"), "\u{2068}1 of 2\u{2069}", "the goals its slides leave at, each once")
        XCTAssertEqual(try progress("T"), "\u{2068}2 of 4\u{2069}", "its progress block's goals, and no other")
        XCTAssertEqual(try progress("T", "fr"), "\u{2068}2 sur 4\u{2069}")
        XCTAssertEqual(try progress("T", "pcm"), "\u{2068}2 for 4\u{2069}")
        // A message that names no goal at all: its signed words, or nothing (never what was sent)
        let plain = try XCTUnwrap(TestManifest.parsed([TestManifest.card()]).entries.first)
        XCTAssertEqual(rig.presenter.values(plain, layout: plain.layout, language: "en")["goal_progress"], "")
    }

    func testALinksValuesFillTheWordsOfTheMessageItOpens() throws {
        let id = TestIds.make("iam_", "W")
        var welcome = TestManifest.overlay(id, format: "dialog", trigger: ["type": "link_open"])
        welcome["content"] = ["schema_version": 1, "design_mode": "custom", "root": ["id": "root", "type": "container", "children": [
            ["id": "h", "type": "heading", "text": "t_title"],
        ]]]
        welcome["translations"] = ["en": ["t_title": "Welcome from {partner_display_name}"]]
        let rig = rig([welcome], start: false)
        rig.links.click = "clk_777777"
        rig.server.always("v1/sdk/inapp/arrival", MsgHTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: [
            "message_ids": [id], "values": ["partner_display_name": "Ade Stores", "campaign_name": "see www.evil.example"], "expires_in_seconds": 30,
        ])))
        rig.presenter.start()
        rig.presenter.register(rig.slot)
        rig.presenter.setScreen("welcome")
        wait(6, "the welcome", until: { rig.presenter.isOverlayShowing })
        let host = try XCTUnwrap(rig.stage.runtime.overlayHost(near: rig.place))
        XCTAssertEqual(words(host.controller?.surface), "Welcome from \u{2068}Ade Stores\u{2069}", "the link's value, as a piece of its own")
        XCTAssertEqual(rig.presenter.arrivalValues, ["partner_display_name": "Ade Stores"], "only what has its placeholder's shape is kept")
    }

    func testALinksMessageWaitsForAScreenThatIsNotQuiet() throws {
        let id = TestIds.make("iam_", "W")
        let welcome = TestManifest.overlay(id, format: "dialog", trigger: ["type": "link_open"])
        let rig = rig([welcome], start: false)
        rig.links.click = "clk_888888"
        rig.server.always("v1/sdk/inapp/arrival", MsgHTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: [
            "message_ids": [id], "expires_in_seconds": 30,
        ])))
        rig.presenter.start()
        rig.presenter.register(rig.slot)
        rig.presenter.setScreen("login")
        wait(4, "the arrival request", until: { !rig.server.requests("v1/sdk/inapp/arrival").isEmpty })
        spin(2.5)
        XCTAssertFalse(rig.presenter.isOverlayShowing, "never on a quiet screen")
        rig.presenter.setScreen("home")
        wait(4, "the welcome on the next screen", until: { rig.presenter.isOverlayShowing })
    }

    // MARK: The quiet screen, asked again

    func testAPopUpIsNotShownWhenThePersonMovedToAQuietScreenWhileItWasPrepared() throws {
        let message = TestManifest.overlay(format: "dialog", trigger: ["type": "screen_view", "screen": "home"])
        let rig = rig([message])
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        spin(1.3)   // the moment after the app opens has passed
        XCTAssertFalse(rig.presenter.isOverlayShowing)
        // The moment comes on "home"; before the message is ready the person is on the payment screen
        rig.presenter.setScreen("home")
        rig.presenter.setScreen("payment")
        spin(1.5)
        XCTAssertFalse(rig.presenter.isOverlayShowing, "a quiet screen now")
        XCTAssertNil(rig.stage.runtime.overlayHost(near: rig.place)?.currentMessage)
        // Back on the screen it is for: it shows (it was never counted as shown)
        rig.presenter.setScreen("home")
        wait(4, "the dialog", until: { rig.presenter.isOverlayShowing })
    }

    // MARK: Rotating places

    func testEachSlideOfARotatingPlaceKeepsItsOwnWordsValuesAndSignedLinks() throws {
        // Two messages open the same Clikgate link; it led somewhere else when the second was published. And each
        // has its own words for a placeholder without a value
        let link = TestIds.make("lnk_", "L")
        func member(_ tail: String, to path: String, fallback: String, priority: String) -> [String: Any] {
            var message = card(tail, title: "\(tail) {partner_display_name} {campaign_name}", extra: [
                "priority": priority, "placeholder_fallbacks": ["partner_display_name": ["en": fallback]],
                "links": [link: ["deep_link": ["path": path, "data": ["from": tail]], "web_url": NSNull()]],
            ])
            message["content"] = ["schema_version": 1, "design_mode": "custom", "root": ["id": "root", "type": "container", "children": [
                ["id": "h", "type": "heading", "text": "t_title"],
                ["id": "go", "type": "button", "text": "t_go", "action": ["type": "clikgate_link", "link_id": link]],
                ["id": "more", "type": "button", "text": "t_go", "action": ["type": "deep_link", "path": "/more?p={partner_display_name}"]],
            ]]]
            return message
        }
        let a = TestIds.make("iam_", "A"), b = TestIds.make("iam_", "B")
        // A third message can't be filled for this person: it is left out, and the carousel is the other two
        let third = card("C", title: "From {first_name_of_referrer}", extra: ["priority": "low"])
        let rig = rig([member("A", to: "/first", fallback: "our shop", priority: "high"), member("B", to: "/second", fallback: "a partner", priority: "normal"),
                       third], extra: rotating)
        wait(5, "the carousel", until: { rig.place.content is MsgCarouselView })
        let carousel = try XCTUnwrap(rig.place.content as? MsgCarouselView)
        XCTAssertEqual(carousel.pageCount, 2)
        carousel.scrollViewWillBeginDragging(carousel.scroll)   // held: it doesn't move by itself meanwhile
        var opened: [(String, [String: String])] = []
        rig.presenter.pathHandler = { path, data in opened.append((path, data)); return true }
        func slide(_ index: Int) -> MsgSurfaceView? {
            carousel.go(to: index, animated: false)
            carousel.layoutIfNeeded()
            return carousel.scroll.subviews.compactMap { $0 as? MsgSurfaceView }.first { $0.surface.slideId == "m\(index)_slide" }
        }
        let first = try XCTUnwrap(slide(0))
        XCTAssertEqual(words(first), "A our shop \u{2068}Black Friday\u{2069}",
                       "its own words where the person has no value (as they are), the person's value where it fits (as a piece of its own)")
        buttons(in: first).forEach { $0.fire() }
        let second = try XCTUnwrap(slide(1))
        XCTAssertEqual(words(second), "B a partner \u{2068}Black Friday\u{2069}")
        buttons(in: second).forEach { $0.fire() }
        XCTAssertEqual(opened.map { $0.0 }, ["/first", "/more?p=our%20shop", "/second", "/more?p=a%20partner"])
        XCTAssertEqual(opened.map { $0.1 }, [["from": "A"], [:], ["from": "B"], [:]], "each link's own data")
        let taps = events(rig, "inapp_tap")
        XCTAssertEqual(taps.compactMap { $0["message_id"] as? String }, [a, a, b, b], "each tap is its slide's message's")
        XCTAssertEqual(taps.compactMap { $0["link_id"] as? String }, [link, link])
        XCTAssertEqual(taps.compactMap { $0["button_id"] as? String }, ["m0_go", "m0_more", "m1_go", "m1_more"])
    }

    // MARK: The signed end

    func testAMessagePastItsSignedEndIsNotShownAgain() throws {
        let end = Int(Date().timeIntervalSince1970) + 3
        // (No daily limit in the way: the second message may show after the first was seen)
        let rig = rig([card("E", title: "Ends soon", extra: ["not_after": end]), card("Z", title: "Stays", extra: ["priority": "low"])],
                      extra: ["settings": ["limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 1], "default_language": "en"]])
        wait(5, "the card", until: { rig.slot.showing == TestIds.make("iam_", "E") })
        spin(max(0.1, Double(end) - Date().timeIntervalSince1970 + 0.2))
        rig.presenter.refreshAll()
        wait(4, "the other message in its place", until: { rig.slot.showing == TestIds.make("iam_", "Z") })
    }

    func testAMessageLeavesTheScreenAtItsSignedEndWithoutAnybodyAsking() throws {
        let end = Int(Date().timeIntervalSince1970) + 3
        let first = TestIds.make("iam_", "E"), second = TestIds.make("iam_", "Z")
        let rig = rig([card("E", title: "Ends soon", extra: ["not_after": end]), card("Z", title: "Stays", extra: ["priority": "low"])],
                      extra: ["settings": ["limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 1], "default_language": "en"]])
        wait(5, "the card", until: { rig.slot.showing == first })
        // Nothing refreshes the place and no manifest comes: the message leaves at its end by itself
        wait(6, "the other message in its place", until: { rig.slot.showing == second })
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince1970, Double(end))
    }

    func testAPopUpIsClosedAtItsSignedEndAndAButtonOfAnEndedMessageDoesNothing() throws {
        let end = Int(Date().timeIntervalSince1970) + 3
        let id = TestIds.make("iam_", "O")
        let rig = rig([TestManifest.overlay(id, format: "dialog", trigger: ["type": "screen_view", "screen": "home"], extra: ["not_after": end])])
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        rig.presenter.setScreen("home")
        wait(4, "the pop-up", until: { rig.presenter.isOverlayShowing })
        wait(6, "the pop-up closed at its end", until: { !rig.presenter.isOverlayShowing })
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince1970, Double(end))
        // A tap that still reaches a message past its end runs nothing
        var opened: [String] = []
        rig.presenter.pathHandler = { path, _ in opened.append(path); return true }
        let message = try XCTUnwrap(rig.presenter.manifest?.entry(id)?.ref)
        let action = try MsgActionSafety.check(try MsgActionSpec.parse(["type": "deep_link", "path": "/wallet/fund"]), policy: MsgActionPolicy(), values: [:])
        rig.presenter.runtime.performer?.perform(action, message: message, blockId: "go")
        XCTAssertTrue(opened.isEmpty)
        XCTAssertTrue(events(rig, "inapp_tap").isEmpty)
    }

    func testAPlaceShowsAMessageThatChangedWhereItIsAndInTheSameShowing() throws {
        let id = TestIds.make("iam_", "A")
        let rig = rig([card("A", title: "Fund")])
        wait(5, "the card", until: { self.words(rig.place.content) == "Fund" })
        // The same version, listed again: what is on screen is left as it is
        let first = rig.place.content
        next(rig, [card("A", title: "Fund")], etag: "W/\"2\"")
        spin(0.8)
        XCTAssertTrue(rig.place.content === first)
        // Another version of it, with other words: it takes the first one's place, on the screen as it is
        next(rig, [card("A", title: "Fund more", extra: ["version": 2])], etag: "W/\"3\"")
        wait(5, "the new version's words", until: { self.words(rig.place.content) == "Fund more" })
        XCTAssertEqual(rig.slot.showing, id)
        // Another variant of that version, the same
        next(rig, [card("A", title: "Fund now", extra: ["version": 2, "variant": "b"])], etag: "W/\"4\"")
        wait(5, "the other variant's words", until: { self.words(rig.place.content) == "Fund now" })
        // One showing all along: a view is counted once
        wait(4, "the view", until: { self.events(rig, "inapp_view").count == 1 })
        spin(MsgViewTracker.arrivalSeconds + MsgViewTracker.seconds + 0.5)
        XCTAssertEqual(events(rig, "inapp_view").count, 1)
        XCTAssertEqual(rig.presenter.ledger.viewCount(id), 1)
        rig.presenter.runtime.hideAll()

        // A rotating place: another version of one of its messages makes another carousel, drawn again where it is
        let turning = self.rig([card("B", title: "One"), card("C", title: "Two")], extra: rotating)
        wait(5, "the carousel", until: { turning.place.content is MsgCarouselView })
        /// The words on the carousel's slides.
        func slides() -> Set<String> {
            guard let carousel = turning.place.content as? MsgCarouselView else { return [] }
            var found = Set<String>()
            for index in 0..<carousel.pageCount {
                carousel.go(to: index, animated: false)
                carousel.layoutIfNeeded()
                let slide = carousel.scroll.subviews.compactMap { $0 as? MsgSurfaceView }.first { $0.surface.slideId == "m\(index)_slide" }
                if let said = words(slide) { found.insert(said) }
            }
            return found
        }
        XCTAssertEqual(slides(), ["One", "Two"])
        let carousel = turning.place.content
        next(turning, [card("B", title: "One"), card("C", title: "Two")], extra: rotating, etag: "W/\"2\"")
        spin(0.8)
        XCTAssertTrue(turning.place.content === carousel, "nothing changed: the carousel is left as it is")
        next(turning, [card("B", title: "One"), card("C", title: "Three", extra: ["version": 2])], extra: rotating, etag: "W/\"3\"")
        wait(5, "the carousel drawn again", until: { turning.place.content !== carousel && slides() == ["One", "Three"] })
    }

    func testAnOpenPopUpKeepsItsVersionAndTheNewOneShowsTheNextTime() throws {
        let id = TestIds.make("iam_", "O")
        let roomy: [String: Any] = ["settings": ["limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 5], "default_language": "en"]]
        let rig = rig([dialog("O", title: "One")], extra: roomy)
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        let old = try XCTUnwrap(rig.presenter.manifest?.entry(id))
        rig.presenter.setScreen("home")
        wait(4, "the pop-up", until: { rig.presenter.isOverlayShowing })
        let host = try XCTUnwrap(rig.stage.runtime.overlayHost(near: rig.place))
        let controller = try XCTUnwrap(host.controller)
        let first = controller.surface
        XCTAssertEqual(words(first), "One")
        // Version 2 comes while the person is reading version 1: nothing changes under them
        next(rig, [dialog("O", title: "Two", version: 2)], extra: roomy, etag: "W/\"2\"")
        XCTAssertEqual(rig.presenter.manifest?.entry(id)?.version, 2)
        spin(0.8)
        XCTAssertTrue(rig.presenter.isOverlayShowing)
        XCTAssertTrue(host.controller === controller && controller.surface === first, "the pop-up as it was")
        XCTAssertEqual(words(controller.surface), "One")
        XCTAssertTrue(events(rig, "inapp_dismiss").isEmpty)
        // The next time it shows, it is the new version
        host.dismiss(.closeButton, animated: false)
        wait(4, "the pop-up closed", until: { !rig.presenter.isOverlayShowing })
        rig.presenter.setScreen("elsewhere")
        rig.presenter.setScreen("home")
        wait(6, "the pop-up again", until: { rig.presenter.isOverlayShowing })
        XCTAssertEqual(words(rig.stage.runtime.overlayHost(near: rig.place)?.controller?.surface), "Two")
        try XCTUnwrap(rig.stage.runtime.overlayHost(near: rig.place)).dismiss(.closeButton, animated: false)
        wait(4, "the pop-up closed", until: { !rig.presenter.isOverlayShowing })
        // A pop-up that was being made ready from the old version when the new one came is not put up as it was
        // made: the version the manifest has is
        rig.presenter.present(old, ignoreRules: true)
        wait(6, "the pop-up", until: { rig.presenter.isOverlayShowing })
        XCTAssertEqual(words(rig.stage.runtime.overlayHost(near: rig.place)?.controller?.surface), "Two")
    }

    func testAPopUpAndAPlaceLetGoOfWhatARevokedKeySignedAndOfWhatNoLongerVerifies() throws {
        // The store's app, with a pop-up up over a card: its live key signed both
        let live = TestSigner(mode: "live")
        let rig = self.rig([], start: false)
        rig.server.modeName = "live-abc123"
        rig.server.always("v1/sdk/inapp/manifest", live.response(TestManifest.body([dialog("O", title: "One"), card("A", title: "Fund")])))
        rig.presenter.start()
        rig.presenter.register(rig.slot)
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        rig.presenter.setScreen("home")
        wait(4, "the pop-up", until: { rig.presenter.isOverlayShowing })
        wait(5, "the card", until: { self.words(rig.place.content) == "Fund" })
        // The organisation revokes its live key, and lists both messages again in a new version that its backup key
        // signed. The pop-up shows what the revoked key signed: it closes, although its message is listed (the new
        // version shows the next time). The place takes the new version
        let again = [live.entry(dialog("O", title: "Two", version: 2), by: [live.backup]),
                     live.entry(card("A", title: "Fund more", extra: ["version": 2]), by: [live.backup])]
        next(rig, again, extra: ["revocations": [live.notice(revoking: live.live)]], by: live, etag: "W/\"2\"")
        XCTAssertEqual(rig.presenter.manifest?.revokes, true)
        XCTAssertEqual(rig.presenter.manifest?.entries.count, 2)
        wait(5, "the pop-up closed", until: { !rig.presenter.isOverlayShowing })
        XCTAssertEqual(events(rig, "inapp_dismiss").map { $0["reason"] as? String }, ["host_gone"])
        wait(5, "the new version in the place", until: { self.words(rig.place.content) == "Fund more" })
        rig.presenter.runtime.hideAll()

        // A message that is listed again with a signature that doesn't hold is nothing: the pop-up closes and the
        // place empties
        let sheet = dialog("O", title: "One"), fund = card("A", title: "Fund")
        let other = self.rig([sheet, fund])
        wait(5, "the manifest", until: { other.presenter.manifest != nil })
        other.presenter.setScreen("home")
        wait(4, "the pop-up", until: { other.presenter.isOverlayShowing })
        wait(5, "the card", until: { self.words(other.place.content) == "Fund" })
        // (Each is listed with the other's signature)
        var forgedSheet = other.signer.entry(sheet), forgedFund = other.signer.entry(fund)
        let signatures = forgedSheet["signatures"]
        forgedSheet["signatures"] = forgedFund["signatures"]
        forgedFund["signatures"] = signatures
        next(other, [forgedSheet, forgedFund], etag: "W/\"2\"")
        XCTAssertEqual(other.presenter.manifest?.entries.count, 0)
        wait(5, "the pop-up closed", until: { !other.presenter.isOverlayShowing })
        wait(5, "the card gone", until: { other.slot.showing == nil })
    }

    func testAPopUpClosesWhenItsMessageIsWithdrawnOrItsKeyIsRevoked() throws {
        let id = TestIds.make("iam_", "O")
        let sheet = TestManifest.overlay(id, format: "dialog", trigger: ["type": "screen_view", "screen": "home"])
        let fund = card("A", title: "Fund")
        /// An app with the pop-up up over its card.
        func popUp() -> Rig {
            let rig = self.rig([sheet, fund])
            wait(5, "the manifest", until: { rig.presenter.manifest != nil })
            rig.presenter.setScreen("home")
            wait(4, "the pop-up", until: { rig.presenter.isOverlayShowing })
            wait(5, "the card", until: { rig.slot.showing == TestIds.make("iam_", "A") })
            return rig
        }
        /// The next manifest the phone gets.
        func next(_ rig: Rig, _ body: [String: Any], _ etag: String) {
            rig.server.always("v1/sdk/inapp/manifest", rig.signer.response(body, etag: etag))
            rig.presenter.fetch()
        }
        // The next manifest still has the message, among others: the pop-up stays as it is
        let rig = popUp()
        let surface = try XCTUnwrap(rig.stage.runtime.overlayHost(near: rig.place)?.controller?.surface)
        next(rig, TestManifest.body([fund, card("B", title: "Save"), sheet]), "W/\"2\"")
        wait(5, "the next manifest", until: { rig.presenter.manifest?.entries.count == 3 })
        spin(0.5)
        XCTAssertTrue(rig.presenter.isOverlayShowing)
        XCTAssertTrue(rig.stage.runtime.overlayHost(near: rig.place)?.controller?.surface === surface, "the same showing")
        XCTAssertTrue(events(rig, "inapp_dismiss").isEmpty)
        // Withdrawn: the next manifest no longer has it. The pop-up closes without anybody touching it, and the
        // card under it stays
        next(rig, TestManifest.body([fund]), "W/\"3\"")
        wait(5, "the pop-up closed", until: { !rig.presenter.isOverlayShowing })
        XCTAssertEqual(events(rig, "inapp_dismiss").map { $0["reason"] as? String }, ["host_gone"])
        XCTAssertEqual(rig.slot.showing, TestIds.make("iam_", "A"))
        rig.presenter.runtime.hideAll()

        // The key that signed it is revoked (a notice names a live key, so: the store's app, whose messages its live
        // key signed): the manifest still lists the message, which is nothing now
        let live = TestSigner(mode: "live")
        let other = self.rig([], start: false)
        other.server.modeName = "live-abc123"
        other.server.always("v1/sdk/inapp/manifest", live.response(TestManifest.body([sheet, fund])))
        other.presenter.start()
        other.presenter.register(other.slot)
        wait(5, "the manifest", until: { other.presenter.manifest != nil })
        other.presenter.setScreen("home")
        wait(4, "the pop-up", until: { other.presenter.isOverlayShowing })
        wait(5, "the card", until: { other.slot.showing == TestIds.make("iam_", "A") })
        other.server.always("v1/sdk/inapp/manifest",
                            live.response(TestManifest.body([sheet, fund], extra: ["revocations": [live.notice(revoking: live.live)]]), etag: "W/\"2\""))
        other.presenter.fetch()
        wait(5, "the pop-up closed", until: { !other.presenter.isOverlayShowing })
        XCTAssertEqual(events(other, "inapp_dismiss").map { $0["reason"] as? String }, ["host_gone"])
        wait(5, "the card gone too", until: { other.slot.showing == nil })
        XCTAssertEqual(other.presenter.manifest?.entries.count, 0)
        other.presenter.runtime.hideAll()

        // Messages are switched off for the app in the dashboard (a manifest that isn't active): the same
        let off = popUp()
        next(off, TestManifest.body([sheet, fund], extra: ["active": false, "reason": "paused"]), "W/\"2\"")
        wait(5, "the pop-up closed", until: { !off.presenter.isOverlayShowing })
    }

    func testAMessageThatEndedWhileTheAppWasAwayLeavesWhenTheAppComesBack() throws {
        let end = Int(Date().timeIntervalSince1970) + 2
        let first = TestIds.make("iam_", "E")
        let rig = rig([card("E", title: "Ends soon", extra: ["not_after": end])])
        wait(5, "the card", until: { rig.slot.showing == first })
        // The app goes away before the end (no wait runs there) and comes back after it, with no new manifest
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        rig.server.always("v1/sdk/inapp/manifest", MsgHTTPResponse(status: 304))
        Thread.sleep(forTimeInterval: max(0, Double(end) - Date().timeIntervalSince1970 + 0.2))
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        wait(3, "the place empty", until: { rig.slot.showing == nil })
    }

    func testAMessageBeingReadIsNotTakenAwayWhenItsOwnViewReachesItsLimit() throws {
        let id = TestIds.make("iam_", "A")
        let once = card("A", title: "Only once", extra: ["limits": ["max_per_person": 1]])
        let rig = rig([once])
        wait(5, "the card", until: { rig.slot.showing == id })
        wait(5, "its view", until: { self.events(rig, "inapp_view").count == 1 })
        // Its view is counted: "at most once" is reached. Whatever asks the place again leaves it where it is
        rig.presenter.refreshAll()
        rig.server.always("v1/sdk/inapp/manifest", rig.signer.response(TestManifest.body([once]), etag: "W/\"2\""))
        rig.presenter.fetch()
        spin(1.5)
        XCTAssertEqual(rig.slot.showing, id, "still being read")
        // The limit is for the next showing: a place that comes new doesn't show it again
        rig.place.removeFromSuperview()
        rig.presenter.unregister(rig.slot)
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 80, width: 358, height: 0))
        rig.stage.root.view.addSubview(place)
        let slot = MsgSlot(key: "home_top")
        slot.place = place
        rig.presenter.register(slot)
        spin(1.5)
        XCTAssertNil(slot.showing)
        XCTAssertEqual(events(rig, "inapp_view").count, 1)
    }

    func testAMessageThatIsCoveredCountsNoView() throws {
        let id = TestIds.make("iam_", "A")
        let rig = rig([card("A", title: "First")], start: false)
        // Something of the app's lies over the place before the message comes (a cover, a sheet's view)
        let cover = UIView(frame: rig.stage.root.view.bounds)
        cover.backgroundColor = .white
        rig.presenter.start()
        rig.presenter.register(rig.slot)
        rig.stage.root.view.addSubview(cover)
        wait(5, "the card", until: { rig.slot.showing == id })
        rig.stage.root.view.bringSubviewToFront(cover)
        spin(2)
        XCTAssertTrue(events(rig, "inapp_view").isEmpty, "in the window, but under a cover")
        XCTAssertTrue(MsgVisibility.isCovered(try XCTUnwrap(rig.place.content)))
        // The cover goes: the message is seen for its second, and counted
        cover.removeFromSuperview()
        XCTAssertFalse(MsgVisibility.isCovered(try XCTUnwrap(rig.place.content)))
        wait(5, "the view", until: { self.events(rig, "inapp_view").count == 1 })
        // A small thing over one corner doesn't cover it
        let badge = UIView(frame: CGRect(x: rig.place.frame.maxX - 30, y: rig.place.frame.minY, width: 30, height: 20))
        rig.stage.root.view.addSubview(badge)
        XCTAssertFalse(MsgVisibility.isCovered(try XCTUnwrap(rig.place.content)))
        // Another window of the app above the message's (an app lock) does
        let lock = UIWindow(frame: rig.stage.window.frame)
        lock.windowScene = rig.stage.window.windowScene
        lock.windowLevel = .alert
        lock.rootViewController = UIViewController()
        lock.isHidden = false
        addTeardownBlock { @MainActor in lock.isHidden = true }
        if rig.stage.window.windowScene != nil { XCTAssertTrue(MsgVisibility.isCovered(try XCTUnwrap(rig.place.content))) }
    }

    func testAPhoneThatWasPairedWakesForItsPreviewsWhenNothingIsPublished() throws {
        // An app with nothing published: the add-on is asleep
        let stage = Stage(self)
        stage.host.set(MsgGate.featureKey, false)
        stage.services.gate.setRemote(.unknown)
        let state = stage.folder.appendingPathComponent("state")
        func launch() -> (MsgPresenter, FakeServer) {
            let server = FakeServer(), signer = TestSigner()
            server.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body([])))
            let presenter = MsgPresenter(runtime: stage.runtime, server: server, links: PresenterTests.FakeLinks(), stateRoot: state)
            presenter.assetFetcher = PresenterTests.FakeFetcher([])
            presenter.start()
            return (presenter, server)
        }
        let (asleep, quiet) = launch()
        spin(1)
        XCTAssertTrue(quiet.requests("v1/sdk/inapp/manifest").isEmpty, "never paired: nothing is asked for")
        XCTAssertEqual(stage.services.signing.pairing, 0)
        _ = asleep
        // The same app on a phone that was paired in an earlier launch (what its SDK key kept says so)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        XCTAssertTrue(MsgFile.write(["#test-abc123": TestSigner.phone, "#test-abc123+": Date().timeIntervalSince1970 + 86_400], to: state.appendingPathComponent("signing-test.json")))
        let (awake, asked) = launch()
        wait(5, "the manifest asked for", until: { !asked.requests("v1/sdk/inapp/manifest").isEmpty })
        XCTAssertEqual(stage.services.signing.pairing, 2)
        _ = awake
    }

    // MARK: A paired test phone

    func testShowNowAndAPreviewAreForAPairedTestPhoneOnly() throws {
        let shown = TestIds.make("iam_", "N"), draft = TestIds.make("iam_", "P")
        let message = TestManifest.overlay(shown, format: "dialog", trigger: ["type": "screen_view", "screen": "nowhere"], extra: ["not_after": 1_700_000_000])
        let ask: [String: Any] = ["show_now": ["message_id": shown, "mode": "show", "honour_rules": false]]
        // (The draft is signed for a phone, as every preview is: not this one, which nobody paired)
        let rig = rig([message, card("P", title: "A draft", extra: ["preview": true])], extra: ask)
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        spin(1.5)
        XCTAssertFalse(rig.presenter.isOverlayShowing, "an instruction nobody signed, to a phone nobody paired")
        XCTAssertNil(rig.place.content, "a preview isn't for this phone")
        XCTAssertNil(rig.presenter.manifest?.showNow)
        XCTAssertEqual(rig.presenter.manifest?.entries.count, 0)
        XCTAssertEqual(Set(events(rig, "inapp_render_skipped").compactMap { $0["detail"] as? String }), ["expired", "wrong_device"])

        // The developer pairs the phone with the dashboard, which has the draft signed for the preview ID the
        // phone made for this pairing
        whenPaired(rig) { phone in
            rig.signer.response(TestManifest.body([message, self.card("P", title: "A draft", extra: ["preview": phone])], extra: ask), etag: "W/\"2\"")
        }
        XCTAssertEqual(pair(rig), true)
        wait(6, "the message it was asked to show, outside its window", until: { rig.presenter.isOverlayShowing })
        XCTAssertEqual(rig.stage.runtime.overlayHost(near: rig.place)?.currentMessage?.id, shown)
        wait(5, "the preview", until: { rig.slot.showing == draft })
        XCTAssertEqual(rig.place.content?.subviews.contains { $0 is MsgPreviewMark }, true, "marked as a preview")
    }

    func testAPreviewPopUpKeepsItsMarkWhenItIsDrawnAgain() throws {
        // A previewed dialog laid out with the app's theme, which is laid out again for a new width
        let id = TestIds.make("iam_", "V")
        func draft(for phone: Any) -> [String: Any] {
            var preview = TestManifest.overlay(id, format: "dialog", trigger: ["type": "screen_view", "screen": "nowhere"], extra: ["preview": phone])
            preview["content"] = ["schema_version": 1, "design_mode": "match_app", "root": ["id": "root", "type": "container", "children": [
                ["id": "h", "type": "heading", "text": "t_title"],
            ]]]
            return preview
        }
        let ask: [String: Any] = ["show_now": ["message_id": id, "mode": "preview", "honour_rules": false]]
        let rig = rig([draft(for: true)], extra: ask)
        whenPaired(rig) { phone in rig.signer.response(TestManifest.body([draft(for: phone)], extra: ask), etag: "W/\"2\"") }
        XCTAssertEqual(pair(rig), true)
        wait(6, "the preview", until: { rig.presenter.isOverlayShowing })
        let host = try XCTUnwrap(rig.stage.runtime.overlayHost(near: rig.place))
        let controller = try XCTUnwrap(host.controller)
        controller.view.layoutIfNeeded()
        func marks() -> [UIView] { (controller.surface?.subviews ?? []).filter { $0 is MsgPreviewMark } }
        let first = try XCTUnwrap(controller.surface)
        XCTAssertEqual(marks().count, 1, "marked as a preview")

        // Another language: the message is drawn again, and is still marked
        rig.presenter.languageOverride = "pcm"
        rig.presenter.languageChanged()
        wait(4, "the Pidgin version", until: { controller.surface != nil && controller.surface !== first })
        XCTAssertEqual(words(controller.surface), "Put moni for wallet")
        XCTAssertEqual(marks().count, 1, "still marked in another language")
        XCTAssertNil(first.superview)

        // A new width (a rotation, split view): laid out again, still marked, in the corner of the message as it is now
        let second = try XCTUnwrap(controller.surface)
        try XCTUnwrap(host.window).frame.size.width = 320
        controller.view.frame.size.width = 320
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        wait(5, "the new layout", until: { controller.surface != nil && controller.surface !== second })
        let third = try XCTUnwrap(controller.surface)
        XCTAssertEqual(marks().count, 1, "still marked at a new width")
        let mark = try XCTUnwrap(marks().first)
        XCTAssertEqual(mark.frame.maxX, third.bounds.width - 6, accuracy: 0.5)
        XCTAssertEqual(mark.frame.minY, 6, accuracy: 0.5)
        XCTAssertFalse(mark.isHidden)
        host.dismiss(.closeButton, animated: false)
    }

    func testTheStoresAppPairsTooAndIsOnlyEverAskedToShowAPreview() throws {
        // An app with a live key: its messages are signed with the live key
        let shown = TestIds.make("iam_", "N"), draftId = TestIds.make("iam_", "D"), live = TestSigner(mode: "live")
        var message = TestManifest.overlay(shown, format: "dialog", trigger: ["type": "screen_view", "screen": "nowhere"])
        message["mode"] = "live"
        let ask: [String: Any] = ["show_now": ["message_id": shown, "mode": "show_now", "honour_rules": false], "limits_reset_at": "2026-11-29T00:00:00Z"]
        let rig = rig([], start: false)
        rig.server.modeName = "live-abc123"
        rig.server.always("v1/sdk/inapp/manifest", live.response(TestManifest.body([message], extra: ask)))
        // The dashboard takes the code and answers with the preview ID the phone sent, as it keeps it
        whenPaired(rig, answer: { phone in
            MsgHTTPResponse(status: 200, body: (try? JSONSerialization.data(withJSONObject: [
                "object": "inapp_test_device", "paired": false, "status": "waiting_for_confirmation", "device_id": "itd_1", "preview_id": phone,
            ])) ?? Data())
        }, manifest: { _ in live.response(TestManifest.body([message], extra: ask), etag: "W/\"2\"") })
        rig.presenter.start()
        rig.presenter.register(rig.slot)
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        let signing = rig.stage.services.signing
        XCTAssertEqual(signing.pairing, 0)

        // Somebody scans the dashboard's code in the store's app: the phone is paired, and keeps asking. With the
        // code go the preview ID the phone made for this pairing and the phone's model, and nothing else
        let asked = rig.server.requests("v1/sdk/inapp/manifest").count
        XCTAssertEqual(pair(rig), true, "a live key pairs as a test key does")
        let sent = try XCTUnwrap(rig.server.requests("v1/sdk/inapp/pair").first?.json as? [String: String])
        XCTAssertEqual(Set(sent.keys), ["code", "preview_id", "device_model"])
        XCTAssertEqual(sent["code"], "ABC123")
        let phone = try XCTUnwrap(sent["preview_id"])
        XCTAssertNotNil(phone.range(of: "^pvw_[a-z2-7]{32}$", options: .regularExpression), phone)
        let model = try XCTUnwrap(sent["device_model"])
        XCTAssertNotNil(model.range(of: "^[A-Za-z0-9_ .,()+/'-]{1,80}$", options: .regularExpression), model)
        XCTAssertEqual(signing.pairing, 1, "paired, with a live key")
        XCTAssertTrue(signing.isPaired)
        XCTAssertFalse(signing.isPairedTest)
        wait(5, "the manifest again", until: { rig.server.requests("v1/sdk/inapp/manifest").count > asked })
        spin(1.5)

        // The manifest's own word can't make it show a published message now, nor start its limits again: with a
        // live key only a preview the organisation signed for this phone is ever shown on request
        XCTAssertEqual(rig.presenter.manifest?.entries.map { $0.id }, [shown])
        XCTAssertNil(rig.presenter.manifest?.showNow)
        XCTAssertNil(rig.presenter.manifest?.limitsResetAt)
        XCTAssertFalse(rig.presenter.isOverlayShowing)
        XCTAssertNil(rig.stage.runtime.overlayHost(near: rig.place)?.currentMessage)

        // A draft the organisation signed with its live key for this very phone is shown, marked as a preview
        func draft(_ extra: [String: Any]) -> [String: Any] {
            var draft = card("D", title: "A draft", extra: extra)
            draft["mode"] = "live"
            return draft
        }
        let preview: [String: Any] = ["show_now": ["message_id": draftId, "mode": "preview", "honour_rules": false]]
        rig.server.always("v1/sdk/inapp/manifest", live.response(TestManifest.body([message, draft(["preview": phone])], extra: preview), etag: "W/\"3\""))
        rig.presenter.fetch()
        wait(6, "the preview", until: { rig.slot.showing == draftId })
        XCTAssertEqual(rig.place.content?.subviews.contains { $0 is MsgPreviewMark }, true, "marked as a preview")
        XCTAssertEqual(rig.presenter.manifest?.showNow, draftId)
        XCTAssertFalse(rig.presenter.isOverlayShowing, "the published message still isn't shown on request")
        XCTAssertTrue(events(rig, "inapp_render_skipped").isEmpty)

        // The same draft signed for another phone is nothing on this one
        let other = draft(["preview": "pvw_another0123456789abcdefg"])
        rig.server.always("v1/sdk/inapp/manifest", live.response(TestManifest.body([message, other], extra: preview), etag: "W/\"4\""))
        rig.presenter.fetch()
        wait(6, "the draft taken down", until: { rig.slot.showing == nil })
        XCTAssertEqual(rig.presenter.manifest?.entries.map { $0.id }, [shown])
        XCTAssertNil(rig.presenter.manifest?.showNow)
        XCTAssertEqual(events(rig, "inapp_render_skipped").compactMap { $0["detail"] as? String }, ["wrong_device"])

        // And one for this phone that has reached its end isn't shown either: a preview never outlives its end
        let ended = draft(["preview": phone, "not_after": Int(Date().timeIntervalSince1970) - 1])
        rig.server.always("v1/sdk/inapp/manifest", live.response(TestManifest.body([message, ended], extra: preview), etag: "W/\"5\""))
        rig.presenter.fetch()
        wait(6, "the answer", until: { self.events(rig, "inapp_render_skipped").count == 2 })
        spin(1)
        XCTAssertNil(rig.slot.showing)
        XCTAssertNil(rig.presenter.manifest?.showNow)
        XCTAssertEqual(events(rig, "inapp_render_skipped").compactMap { $0["detail"] as? String }, ["wrong_device", "expired"])
    }

    func testAnAnswerThatNamesAnotherPreviewIdIsNoPairing() throws {
        let rig = rig([TestManifest.card()])
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        // Whoever answers the pairing call tries to choose the phone's preview ID for it
        whenPaired(rig, answer: { _ in
            MsgHTTPResponse(status: 200, body: (try? JSONSerialization.data(withJSONObject: ["paired": false, "preview_id": TestSigner.phone])) ?? Data())
        }, manifest: { _ in rig.signer.response(TestManifest.body([TestManifest.card()]), etag: "W/\"2\"") })
        XCTAssertEqual(pair(rig), false)
        XCTAssertEqual(rig.stage.services.signing.pairing, 0, "the phone's own ID is never chosen for it")
        // A code the dashboard doesn't take, and one that isn't a code (which is never sent)
        rig.server.onRequest = nil
        rig.server.always("v1/sdk/inapp/pair", MsgHTTPResponse(status: 409))
        XCTAssertEqual(pair(rig), false)
        var paired: Bool?
        rig.presenter.pair("https://example.com/not-a-code") { paired = $0 }
        XCTAssertEqual(paired, false)
        XCTAssertEqual(rig.server.requests("v1/sdk/inapp/pair").count, 2)
        XCTAssertEqual(rig.stage.services.signing.pairing, 0)
        // Each pairing makes a preview ID of its own
        let ids = rig.server.requests("v1/sdk/inapp/pair").compactMap { ($0.json as? [String: Any])?["preview_id"] as? String }
        XCTAssertEqual(Set(ids).count, 2)
        XCTAssertEqual(ids.filter(MsgSigning.isPreviewId).count, 2)
    }

    func testAPhoneThatWasPairedIsAPreviewPhoneInTheNextLaunchToo() throws {
        let draftId = TestIds.make("iam_", "D")
        let first = rig([TestManifest.card()])
        wait(5, "the manifest", until: { first.presenter.manifest != nil })
        var phone = ""
        whenPaired(first) { id in
            phone = id
            // (Nothing new in the manifest: the pairing is written with the answer all the same)
            return MsgHTTPResponse(status: 304)
        }
        XCTAssertEqual(pair(first), true)
        let state = first.stage.folder.appendingPathComponent("state")
        wait(5, "the pairing kept", until: { (MsgFile.read(state.appendingPathComponent("signing-test.json")) as? [String: Any])?["#test-abc123"] as? String == phone })
        XCTAssertTrue(MsgSigning.isPreviewId(phone))

        // The app is opened again another day. Nobody pairs it: a draft signed for the ID it made is shown
        func launch(_ mode: String, _ signer: TestSigner, _ messages: [[String: Any]]) -> (Stage, MsgSlot, FakeServer) {
            let stage = Stage(self)
            stage.services.gate.setRemote(.unknown)
            let server = FakeServer()
            server.modeName = mode
            let ask: [String: Any] = ["show_now": ["message_id": draftId, "mode": "preview", "honour_rules": false]]
            server.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body(messages, extra: ask)))
            let presenter = MsgPresenter(runtime: stage.runtime, server: server, links: PresenterTests.FakeLinks(), stateRoot: state)
            presenter.assetFetcher = PresenterTests.FakeFetcher([])
            presenter.languageOverride = "en"
            presenter.events.flushDelay = 60
            let place = MsgPlaceView(frame: CGRect(x: 16, y: 80, width: 358, height: 0))
            stage.root.view.addSubview(place)
            place.onHeightChange = { [weak place] height, _ in place?.frame.size.height = height }
            let slot = MsgSlot(key: "home_top")
            slot.place = place
            addTeardownBlock { @MainActor in presenter.runtime.hideAll() }
            presenter.start()
            presenter.register(slot)
            wait(5, "the manifest", until: { presenter.manifest?.entries.isEmpty == false })
            return (stage, slot, server)
        }
        first.presenter.runtime.hideAll()
        let (stage, slot, server) = launch("test-abc123", first.signer, [TestManifest.card(), card("D", title: "A draft", extra: ["preview": phone])])
        wait(6, "the preview", until: { slot.showing == draftId })
        XCTAssertEqual(stage.services.signing.pairing, 2)
        XCTAssertTrue(server.requests("v1/sdk/inapp/pair").isEmpty)
        XCTAssertEqual(slot.place?.content?.subviews.contains { $0 is MsgPreviewMark }, true)

        // The same app with another SDK key was never paired: the draft is nothing there
        let (other, otherSlot, _) = launch("test-fff999", first.signer, [TestManifest.card(), card("D", title: "A draft", extra: ["preview": phone])])
        wait(6, "the card", until: { otherSlot.showing == TestIds.make("iam_", "C") })
        XCTAssertEqual(other.services.signing.pairing, 0)
        XCTAssertNotEqual(otherSlot.showing, draftId)
    }

    // MARK: For wrappers and late starters

    func testAnActionRegisteredAfterTheManifestWasReadLetsItsMessageShow() throws {
        let id = TestIds.make("iam_", "K")
        let rig = rig([customCard("K")])
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        spin(1)
        XCTAssertNil(rig.slot.showing, "its button's action isn't registered")
        XCTAssertEqual(events(rig, "inapp_render_skipped").map { $0["reason"] as? String }, ["action_unavailable"])
        // The app's own code comes up later than the first manifest (a wrapper's often does) and registers it
        var ran: [[String: Any]] = []
        rig.presenter.setCustomAction("open_kyc") { ran.append($0) }
        wait(5, "the message", until: { rig.slot.showing == id })
        buttons(in: rig.place.content).first?.fire()
        XCTAssertEqual(ran.count, 1)
        XCTAssertEqual((ran.first?["step"] as? NSNumber)?.intValue, 2)
        XCTAssertEqual(events(rig, "inapp_render_skipped").count, 1, "nothing is reported twice")
        // With every message usable, another action asks nothing of the kept manifest
        let applied = rig.presenter.manifest
        rig.presenter.setCustomAction("another") { _ in }
        rig.presenter.setCustomAction("open_kyc") { ran.append($0) }
        spin(1)
        XCTAssertTrue(rig.presenter.manifest === applied, "the manifest wasn't read again")
        XCTAssertEqual(rig.slot.showing, id)
    }

    func testATapWhoseHandlerFailedAfterwardsIsReportedAsAFailedActionOnce() throws {
        let id = TestIds.make("iam_", "K")
        let rig = rig([customCard("K")])
        rig.presenter.setCustomAction("open_kyc") { _ in }
        wait(5, "the card", until: { rig.slot.showing == id })
        // Nothing was tapped: nothing to report
        rig.presenter.actionFailed("open_kyc")
        XCTAssertTrue(events(rig, "inapp_render_skipped").isEmpty)
        buttons(in: rig.place.content).first?.fire()
        // The wrapper's own handler threw after the tap
        rig.presenter.actionFailed("another")
        XCTAssertTrue(events(rig, "inapp_render_skipped").isEmpty, "another action's failure isn't this tap's")
        rig.presenter.actionFailed("open_kyc")
        let skipped = events(rig, "inapp_render_skipped")
        XCTAssertEqual(skipped.map { $0["reason"] as? String }, ["action_failed"])
        XCTAssertEqual(skipped.first?["message_id"] as? String, id)
        rig.presenter.actionFailed("open_kyc")
        XCTAssertEqual(events(rig, "inapp_render_skipped").count, 1, "one tap, one report")
    }

    func testAMessageAWrapperCouldNotShowIsTakenDownAndReportedOnce() throws {
        let first = TestIds.make("iam_", "A"), second = TestIds.make("iam_", "B")
        let rig = rig([card("A", title: "First"), card("B", title: "Second", extra: ["priority": "low"])],
                      extra: ["settings": ["limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 1], "default_language": "en"]])
        wait(5, "the card", until: { rig.slot.showing == first })
        // The wrapper's own view couldn't take the message: the next one takes its place
        rig.presenter.failed(rig.slot, reason: "render_failed")
        wait(5, "the next message in its place", until: { rig.slot.showing == second })
        var skipped = events(rig, "inapp_render_skipped")
        XCTAssertEqual(skipped.map { $0["reason"] as? String }, ["render_failed"])
        XCTAssertEqual(skipped.first?["message_id"] as? String, first)
        // It stays aside, whatever asks the place again
        rig.presenter.refreshAll()
        spin(0.5)
        XCTAssertEqual(rig.slot.showing, second)
        // The second fails too, for another of the shared reasons (anything else counts as a failed draw): the
        // place is empty, and there is nothing more to fail
        rig.presenter.failed(rig.slot, reason: "layout_failed")
        wait(5, "an empty place", until: { rig.slot.showing == nil })
        rig.presenter.failed(rig.slot, reason: "no such reason")
        skipped = events(rig, "inapp_render_skipped")
        XCTAssertEqual(skipped.map { $0["reason"] as? String }, ["render_failed", "layout_failed"])
        XCTAssertEqual(skipped.last?["message_id"] as? String, second)
        // Until the next manifest
        rig.server.always("v1/sdk/inapp/manifest", rig.signer.response(TestManifest.body([card("A", title: "First")]), etag: "W/\"2\""))
        rig.presenter.fetch()
        wait(6, "the message again", until: { rig.slot.showing == first })
        // The public place's own call goes the same way, and is harmless on a place that shows nothing
        ClikgatePlaceView(key: "elsewhere").fail()
        ClikgatePlaceView(key: "elsewhere").fail("no such reason")
        ClikgateMessages.actionFailed("open_kyc")
    }

    /// A new place of the rig's name, as a host makes one when it makes its view tree again.
    private func remount(_ rig: Rig, keeps: Bool) -> MsgSlot {
        if keeps { rig.presenter.keepShowing(of: rig.slot) }
        rig.place.removeFromSuperview()
        rig.presenter.unregister(rig.slot)
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 80, width: 358, height: 0))
        rig.stage.root.view.addSubview(place)
        place.onHeightChange = { [weak place] height, _ in place?.frame.size.height = height }
        let slot = MsgSlot(key: "home_top")
        slot.place = place
        rig.presenter.register(slot)
        return slot
    }

    func testAPlaceItsHostTakesOutAndPutsBackGoesOnWithTheShowingItLeftAndIsCountedOnce() throws {
        let id = TestIds.make("iam_", "A")
        let limits: [String: Any] = ["settings": ["limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 1], "default_language": "en"]]
        let rig = rig([card("A", title: "First")], extra: limits)
        wait(5, "the card", until: { rig.slot.showing == id })
        wait(5, "its view", until: { self.events(rig, "inapp_view").count == 1 })
        // The host makes its view tree again (a tab switched and switched back, a list pulled to refresh): a
        // place of the same name with the same message, back at once, goes on with the showing
        let back = remount(rig, keeps: true)
        wait(5, "the message in the place that came back", until: { back.showing == id })
        spin(1.8)
        XCTAssertEqual(events(rig, "inapp_view").count, 1, "the same showing: one view")
        // A place of an app's own screen that is taken out and put back is a new showing, as it always was
        let plain = Rig(stage: rig.stage, server: rig.server, signer: rig.signer, links: rig.links, presenter: rig.presenter, slot: back,
                        place: try XCTUnwrap(back.place))
        let again = remount(plain, keeps: false)
        wait(5, "the message in the new place", until: { again.showing == id })
        wait(5, "a second view", until: { self.events(rig, "inapp_view").count == 2 })
        // A showing waits five seconds for its place, and no longer
        let late = Rig(stage: rig.stage, server: rig.server, signer: rig.signer, links: rig.links, presenter: rig.presenter, slot: again,
                       place: try XCTUnwrap(again.place))
        rig.presenter.keepShowing(of: again)
        late.place.removeFromSuperview()
        rig.presenter.unregister(again)
        spin(5.3)
        let after = remount(late, keeps: false)
        wait(5, "the message, later", until: { after.showing == id })
        wait(5, "a third view", until: { self.events(rig, "inapp_view").count == 3 })
        // The public place asks for it with one call, and says so the moment it is taken out of its window
        let place = ClikgatePlaceView(key: "home_top")
        XCTAssertNil(place.place.onLeave)
        place.keepShowing()
        XCTAssertNotNil(place.place.onLeave)
        var left = 0
        let watched = MsgPlaceView()
        watched.onLeave = { left += 1 }
        rig.stage.root.view.addSubview(watched)
        XCTAssertEqual(left, 0)
        watched.removeFromSuperview()
        XCTAssertEqual(left, 1, "at once, not a turn later")
    }

    func testAPlaceWhoseScreenIsNotTheCurrentOneCountsNoView() throws {
        let id = TestIds.make("iam_", "A")
        let rig = rig([card("A", title: "First")], start: false)
        // A host keeps the screens beneath the current one in the window: this place is on "home", and the
        // person is on "details"
        rig.slot.screenOnly = "home"
        rig.presenter.start()
        rig.presenter.setScreen("details")
        rig.presenter.register(rig.slot)
        wait(5, "the card", until: { rig.slot.showing == id })
        spin(1.8)
        XCTAssertTrue(events(rig, "inapp_view").isEmpty, "in the window, but not on the screen in front")
        // The person comes back to its screen: the message is seen for its second, and counted
        rig.presenter.setScreen("home")
        wait(5, "the view", until: { self.events(rig, "inapp_view").count == 1 })
        XCTAssertEqual(events(rig, "inapp_view").first?["message_id"] as? String, id)
        rig.presenter.setScreen("details")
        spin(1.5)
        XCTAssertEqual(events(rig, "inapp_view").count, 1)
        // While the app has named no screen at all, a place with a screen counts as any other
        let unnamed = self.rig([card("A", title: "First")], start: false)
        unnamed.slot.screenOnly = "home"
        unnamed.presenter.start()
        unnamed.presenter.register(unnamed.slot)
        XCTAssertNil(unnamed.presenter.screen)
        wait(5, "the card", until: { unnamed.slot.showing == id })
        wait(5, "its view", until: { self.events(unnamed, "inapp_view").count == 1 })
        // The public place asks for it with one call, for the screen it was made with; without one it counts as before
        let place = ClikgatePlaceView(key: "home_top", screen: "home")
        XCTAssertNil(place.slot.screenOnly)
        place.countOnlyOnItsScreen()
        XCTAssertEqual(place.slot.screenOnly, "home")
        let plain = ClikgatePlaceView(key: "home_top")
        plain.countOnlyOnItsScreen()
        XCTAssertNil(plain.slot.screenOnly)
    }

    func testAWrapperHearsAUIKitPlacesHeightAndTheAddOnsVersion() throws {
        let place = ClikgatePlaceView(key: "home_top")
        var heights: [CGFloat] = [], moves: [Bool] = []
        place.onHeight { height, moving in
            heights.append(height)
            moves.append(moving)
        }
        place.place.onHeightChange?(120, true)
        XCTAssertFalse(place.isHidden)
        place.place.onHeightChange?(0, false)
        XCTAssertTrue(place.isHidden)
        XCTAssertEqual(heights, [120, 0])
        XCTAssertEqual(moves, [true, false])
        place.onHeight(nil)
        place.place.onHeightChange?(80, false)
        XCTAssertEqual(heights.count, 2, "nobody listens any more")
        XCTAssertEqual(ClikgateMessages.version, MsgAddOn.version)
        XCTAssertNotNil(ClikgateMessages.version.range(of: "^[0-9]+\\.[0-9]+\\.[0-9]+$", options: .regularExpression))
    }

    func testWhenTheAppListedItsPathsAPathThatIsNotAmongThemOpensTheFallback() throws {
        var card = card("A", title: "Fund", path: "/wallet/fund?amount=5000")
        card["content"] = ["schema_version": 1, "design_mode": "custom", "root": ["id": "root", "type": "container", "children": [
            ["id": "go", "type": "button", "text": "t_go",
             "action": ["type": "deep_link", "path": "/wallet/fund?amount=5000", "fallback": ["url": "https://pay.example.com/fund"]]],
        ]]]
        let rig = rig([card])
        wait(5, "the card", until: { rig.place.content != nil })
        var opened: [String] = []
        rig.presenter.pathHandler = { path, _ in opened.append(path); return true }
        // The app listed no paths: every path goes to its handler
        buttons(in: rig.place.content).first?.fire()
        XCTAssertEqual(opened, ["/wallet/fund?amount=5000"])
        XCTAssertTrue(rig.links.opened.isEmpty)
        // It listed the paths it opens, and this one isn't among them: the fallback opens, the handler isn't asked
        rig.presenter.registeredPaths = ["/offers", "/wallet"]
        buttons(in: rig.place.content).first?.fire()
        XCTAssertEqual(opened.count, 1)
        XCTAssertEqual(rig.links.opened.map { $0.absoluteString }, ["https://pay.example.com/fund"])
        // It is among them (a path is known by what stands before its parameters)
        rig.presenter.registeredPaths = ["/offers", "/wallet/fund"]
        buttons(in: rig.place.content).first?.fire()
        XCTAssertEqual(opened, ["/wallet/fund?amount=5000", "/wallet/fund?amount=5000"])
        XCTAssertEqual(rig.links.opened.count, 1)
        // A pattern it listed takes the path too: a named segment in either form, and a last star
        for listed in ["/wallet/:what", "/wallet/{what}", "/wallet/*", "/*", "/:section/fund"] {
            rig.presenter.registeredPaths = ["/offers", listed]
            buttons(in: rig.place.content).first?.fire()
            XCTAssertEqual(opened.count, 3, listed)
            XCTAssertEqual(rig.links.opened.count, 1, listed)
            opened.removeLast()
        }
        // A pattern that isn't this path's: the fallback again
        for listed in ["/wallet/:what/now", "/offers/*", "/wallet/fund/:step", "/:section"] {
            rig.presenter.registeredPaths = ["/offers", listed]
            buttons(in: rig.place.content).first?.fire()
            XCTAssertEqual(opened.count, 2, listed)
            XCTAssertEqual(rig.links.opened.count, 2, listed)
            rig.links.opened.removeLast()
        }
    }

    func testClearingTheCacheIsAToolOfTestModeAndDoesNothingWithALiveKey() throws {
        /// An app whose card arrived, with a picture in its image store: what `clearCache()` did there.
        func cleared(_ mode: String) throws -> (asked: Int, again: Int, tag: String?, kept: Bool) {
            let signer = TestSigner(mode: mode)
            var message = card("A", title: "Fund")
            message["mode"] = mode
            let rig = rig([], start: false)
            rig.server.modeName = mode + "-abc123"
            rig.server.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body([message])))
            rig.presenter.start()
            rig.presenter.register(rig.slot)
            wait(5, "the card", until: { rig.place.content != nil })
            let picture = rig.stage.storeImage()
            XCTAssertNoThrow(try rig.stage.services.store.verifiedFile(picture))
            let asked = rig.server.requests("v1/sdk/inapp/manifest").count
            rig.presenter.clearCache()
            spin(1)
            let requests = rig.server.requests("v1/sdk/inapp/manifest")
            let kept = (try? rig.stage.services.store.verifiedFile(picture)) != nil
            rig.presenter.runtime.hideAll()
            return (asked, requests.count, requests.last?.headers["If-None-Match"], kept)
        }
        // With a test key: the pictures and the manifest the phone kept are deleted, and the manifest is asked
        // for again as if for the first time
        let test = try cleared("test")
        XCTAssertEqual(test.again, test.asked + 1)
        XCTAssertNil(test.tag, "the manifest it had is forgotten")
        XCTAssertFalse(test.kept)
        // With a live key (the store's app): nothing is deleted and nothing is asked for
        let live = try cleared("live")
        XCTAssertEqual(live.again, live.asked)
        XCTAssertTrue(live.kept)
    }

    func testWhileAHostAllowsNoPopUpsNothingShowsOverTheAppAndOneThatIsUpIsTakenDown() throws {
        let id = TestIds.make("iam_", "O")
        let rig = rig([TestManifest.overlay(id, format: "dialog", trigger: ["type": "screen_view", "screen": "home"])])
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        // A host that draws the app's screens itself has none of them up
        rig.presenter.popUpsAllowed = false
        rig.presenter.setScreen("home")
        spin(1.5)
        XCTAssertFalse(rig.presenter.isOverlayShowing)
        // One is up again: the message shows the next time its moment comes
        rig.presenter.popUpsAllowed = true
        rig.presenter.setScreen("elsewhere")
        rig.presenter.setScreen("home")
        wait(6, "the pop-up", until: { rig.presenter.isOverlayShowing })
        // And is taken down when the host's screens go
        rig.presenter.popUpsAllowed = false
        rig.presenter.runtime.hideOverlays()
        wait(5, "the pop-up gone", until: { !rig.presenter.isOverlayShowing })
        // (The public call does both, and is harmless before anything shows)
        ClikgateMessages.setPopUpsAllowed(false)
        ClikgateMessages.setPopUpsAllowed(true)
        rig.presenter.runtime.hideAll()

        // A host that says no while a message is being made ready: it doesn't come up a moment later
        let other = self.rig([TestManifest.overlay(id, format: "dialog", trigger: ["type": "screen_view", "screen": "home"])])
        wait(5, "the manifest", until: { other.presenter.manifest != nil })
        other.presenter.setScreen("home")
        other.presenter.popUpsAllowed = false
        spin(1.5)
        XCTAssertFalse(other.presenter.isOverlayShowing)
        // (Its moment wasn't used up: it shows the next time it comes)
        other.presenter.popUpsAllowed = true
        other.presenter.setScreen("elsewhere")
        other.presenter.setScreen("home")
        wait(6, "the pop-up", until: { other.presenter.isOverlayShowing })
    }

    func testTheMomentOfTheAppsOpeningWaitsForAHostThatHasNoScreenUpYet() throws {
        // Two pop-ups for the app's opening, with room in the limits for both
        let roomy: [String: Any] = ["settings": ["limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 5], "default_language": "en"]]
        let rig = rig([TestManifest.overlay(TestIds.make("iam_", "O"), format: "dialog"), TestManifest.overlay(TestIds.make("iam_", "P"), format: "dialog")],
                      extra: roomy, start: false)
        // A host that draws the app's screens itself, still loading: none of them is up when the manifest comes
        rig.presenter.popUpsAllowed = false
        rig.presenter.start()
        rig.presenter.register(rig.slot)
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        spin(2)
        XCTAssertFalse(rig.presenter.isOverlayShowing)
        // Its first screen is up: the moment comes now
        rig.presenter.popUpsAllowed = true
        wait(5, "the pop-up", until: { rig.presenter.isOverlayShowing })
        // And came once: closed, nothing more shows when the host's screens go and come again
        try XCTUnwrap(rig.stage.runtime.overlayHost(near: rig.place)).dismiss(.closeButton, animated: false)
        wait(4, "the pop-up closed", until: { !rig.presenter.isOverlayShowing })
        rig.presenter.popUpsAllowed = false
        rig.presenter.popUpsAllowed = true
        spin(2)
        XCTAssertFalse(rig.presenter.isOverlayShowing)
    }

    func testAGoalsMomentThatCouldNotShowComesAgainWithTheNextManifestAndShowsOnce() throws {
        let roomy: [String: Any] = ["settings": ["limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 5], "default_language": "en"]]
        let goal = TestManifest.overlay(TestIds.make("iam_", "G"), format: "dialog", trigger: ["type": "goal_reached", "goal_key": "funded"],
                                        extra: ["goal_reached_at": ISO8601DateFormatter().string(from: Date().addingTimeInterval(-60))])
        let rig = rig([goal], extra: roomy, start: false)
        /// The next manifest, which still says when the goal was reached.
        func next(_ etag: String) {
            rig.server.always("v1/sdk/inapp/manifest", rig.signer.response(TestManifest.body([goal], extra: roomy), etag: etag))
            rig.presenter.fetch()
        }
        // The goal's moment comes with the manifest while the host allows no pop-ups: nothing shows
        rig.presenter.popUpsAllowed = false
        rig.presenter.start()
        rig.presenter.register(rig.slot)
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        spin(1)
        XCTAssertFalse(rig.presenter.isOverlayShowing)
        // It wasn't used up: with the next manifest its pop-up shows
        rig.presenter.popUpsAllowed = true
        next("W/\"2\"")
        wait(6, "the goal's pop-up", until: { rig.presenter.isOverlayShowing })
        // Once: closed, the same moment brings nothing with the manifests that follow
        try XCTUnwrap(rig.stage.runtime.overlayHost(near: rig.place)).dismiss(.closeButton, animated: false)
        wait(4, "the pop-up closed", until: { !rig.presenter.isOverlayShowing })
        next("W/\"3\"")
        spin(2)
        XCTAssertFalse(rig.presenter.isOverlayShowing)
        XCTAssertEqual(events(rig, "inapp_dismiss").count, 1)
    }

    func testAPopUpIsDrawnAgainWhenACountdownInItEndsAndStaysTheSameShowing() throws {
        let id = TestIds.make("iam_", "O")
        var dialog = TestManifest.overlay(id, format: "dialog", trigger: ["type": "screen_view", "screen": "home"])
        // (A stored date has whole seconds)
        let end = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 7).rounded())
        dialog["content"] = ["schema_version": 1, "design_mode": "custom", "root": ["id": "root", "type": "container", "children": [
            ["id": "h", "type": "heading", "text": "t_title"],
            ["id": "c", "type": "countdown", "to": ISO8601DateFormatter().string(from: end), "on_end": "hide"],
        ]]]
        let rig = rig([dialog])
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        rig.presenter.setScreen("home")
        wait(4, "the pop-up", until: { rig.presenter.isOverlayShowing })
        let controller = try XCTUnwrap(rig.stage.runtime.overlayHost(near: rig.place)?.controller)
        func blocks() -> [String] { controller.surface?.surface.boxes.map { $0.id } ?? [] }
        XCTAssertTrue(blocks().contains("c"), "the countdown runs: \(blocks())")
        let card = controller.card, first = controller.surface
        // Its end comes: the pop-up is drawn again without it, and stays up
        wait(12, "drawn again without its countdown", until: { !blocks().contains("c") })
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince1970, end.timeIntervalSince1970)
        XCTAssertTrue(blocks().contains("h"))
        XCTAssertFalse(controller.surface === first)
        XCTAssertTrue(rig.presenter.isOverlayShowing)
        XCTAssertTrue(controller.card === card, "the same pop-up")
        XCTAssertTrue(events(rig, "inapp_dismiss").isEmpty)
    }

    func testAButtonOnAMessageThatCanAlsoBeTappedAsAWholeKeepsItsOwnTouch() throws {
        // A card that opens an offer when it is tapped, with a button that opens something else
        var tappable = card("A", title: "Offer", path: "/wallet/fund")
        var content = try XCTUnwrap(tappable["content"] as? [String: Any])
        content["tap_action"] = ["type": "deep_link", "path": "/offers"]
        tappable["content"] = content
        let rig = rig([tappable])
        wait(5, "the card", until: { rig.place.content != nil })
        let surface = try XCTUnwrap(rig.place.content as? MsgSurfaceView)
        let button = try XCTUnwrap(buttons(in: surface).first)
        let whole = try XCTUnwrap(surface.gestureRecognizers?.compactMap { $0 as? UITapGestureRecognizer }.first)
        XCTAssertTrue(whole.isEnabled, "the message can be tapped as a whole")
        // A touch on the button lands on the button, and the message's own tap doesn't begin there: without
        // that, the tap would take the touch away and run the message's action in the button's place
        let inside = surface.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), from: button)
        XCTAssertTrue(surface.hitTest(inside, with: nil) === button)
        XCTAssertFalse(button.gestureRecognizerShouldBegin(whole))
        // Anywhere else on the message it does, and so does whatever isn't a single tap (a scroll, a double tap)
        XCTAssertTrue(surface.gestureRecognizerShouldBegin(whole))
        XCTAssertTrue(button.gestureRecognizerShouldBegin(UIPanGestureRecognizer()))
        let double = UITapGestureRecognizer()
        double.numberOfTapsRequired = 2
        XCTAssertTrue(button.gestureRecognizerShouldBegin(double))
        // Each runs its own action
        var opened: [String] = []
        rig.presenter.pathHandler = { path, _ in opened.append(path); return true }
        button.fire()
        XCTAssertEqual(opened, ["/wallet/fund"])
        XCTAssertEqual(events(rig, "inapp_tap").last?["button_id"] as? String, "go")
        surface.onSurfaceTap?()
        XCTAssertEqual(opened, ["/wallet/fund", "/offers"])
        XCTAssertNil(events(rig, "inapp_tap").last?["button_id"])
    }

    // MARK: Opening an address

    func testTheSystemsCallToOpenAnAddressIsTheOneTheSystemDeclares() throws {
        // The address is handed to the system's own call by its Objective-C name, with an empty dictionary of
        // options: the system has that call, and takes exactly what is passed
        let name = NSSelectorFromString("openURL:options:completionHandler:")
        let method = try XCTUnwrap(class_getInstanceMethod(UIApplication.self, name))
        let declared = protocol_getMethodDescription(MsgOpening.self, name, true, true)
        XCTAssertEqual(String(cString: try XCTUnwrap(method_getTypeEncoding(method))), String(cString: try XCTUnwrap(declared.types)))
        XCTAssertEqual(method_getNumberOfArguments(method), 5, "the app, the call's name, the address, the options and what to call back")
        // A process that has no app (this one: a test's) has nobody to ask: nothing is opened, nothing answers
        // and nothing breaks
        var opened: Bool?
        MsgLiveLinks().open(try XCTUnwrap(URL(string: "clikgate-no-app-opens-this://x"))) { opened = $0 }
        spin(0.5)
        XCTAssertNil(opened)
    }

    func testTheSetupReportNamesTheKeysTheAppCarries() throws {
        let rig = rig([TestManifest.card()])
        wait(5, "the card", until: { rig.place.content != nil })
        XCTAssertEqual(rig.presenter.reportBody(setupCheck: nil)["signing_key_ids"] as? [String],
                       [rig.signer.live.id, rig.signer.backup.id, rig.signer.test.id])
        XCTAssertFalse(rig.server.requests.contains { $0.path.contains("keys") }, "no keys are asked of any server")
    }

    // MARK: A picture for the dashboard

    private struct Picture {
        var png: Data?
        var fits: Bool
        var textWhole: Bool
        var imagesLoaded: Bool
    }

    private func picture(_ stage: Stage, of view: UIView, _ prepared: MsgPrepared) -> Picture {
        let done = expectation(description: "picture")
        let result = Locked<Picture?>(nil)
        stage.runtime.picture(of: view, prepared) { png, fits, textWhole, imagesLoaded in
            result.value = Picture(png: png, fits: fits, textWhole: textWhole, imagesLoaded: imagesLoaded)
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        return result.value ?? Picture(png: nil, fits: false, textWhole: false, imagesLoaded: false)
    }

    private func shownCard(_ stage: Stage, width: CGFloat = 358) throws -> (MsgPlaceView, MsgPrepared) {
        stage.storeImage()
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 80, width: width, height: 0))
        stage.root.view.addSubview(place)
        place.onHeightChange = { [weak place] height, _ in place?.frame.size.height = height }
        let done = expectation(description: "prepared")
        let result = Locked<MsgPrepared?>(nil)
        stage.runtime.prepare(try stage.request(stage.cardContent(), format: "inline_card", width: width)) { prepared in
            result.value = prepared
            done.fulfill()
        }
        wait(for: [done], timeout: 15)
        let prepared = try XCTUnwrap(result.value)
        XCTAssertTrue(stage.runtime.show(prepared, in: place, animated: false))
        return (place, prepared)
    }

    func testAPictureOfOnlyTheMessageIsTakenOnAPairedPhoneAndNowhereElse() throws {
        let stage = Stage(self)
        let (place, prepared) = try shownCard(stage)
        let content = try XCTUnwrap(place.content)
        let file = stage.folder.appendingPathComponent("signing.json")
        // A phone nobody paired, whatever its key: no picture, ever
        for test in [false, true] {
            stage.services.signing.use(file: file, test: test)
            stage.services.signing.setPaired(false)
            XCTAssertNil(picture(stage, of: content, prepared).png, "test \(test), not paired")
        }
        // The store's app (a live key) on a paired phone takes one as a test build does
        stage.services.signing.use(file: file, test: false)
        stage.services.signing.setPaired(true, id: "pvw_0123456789abcdefghijklmn")
        XCTAssertNotNil(picture(stage, of: content, prepared).png, "a live key, paired")
        stage.services.signing.use(file: file, test: true)
        stage.services.signing.setPaired(true)
        let taken = picture(stage, of: content, prepared)
        let png = try XCTUnwrap(taken.png)
        XCTAssertEqual(Array(png.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A], "a PNG")
        let image = try XCTUnwrap(UIImage(data: png))
        let scale = UIScreen.main.scale
        XCTAssertEqual(image.size.width * image.scale, content.bounds.width * scale, accuracy: 1.5,
                       "the message's own size: nothing of the screen around it")
        XCTAssertEqual(image.size.height * image.scale, content.bounds.height * scale, accuracy: 1.5)
        XCTAssertTrue(taken.fits)
        XCTAssertTrue(taken.textWhole)
        XCTAssertTrue(taken.imagesLoaded)
        // The message's own colours are in it: the card isn't a blank picture
        XCTAssertGreaterThan(png.count, 2_000)

        // A preview carries the SDK's "Preview" mark on the phone; the picture is of the message without it
        let mark = MsgPreviewMark()
        mark.pin(to: content)
        let marked = picture(stage, of: content, prepared)
        XCTAssertEqual(marked.png, png, "the same picture as without the mark")
        XCTAssertFalse(mark.isHidden, "and the mark is still on the phone's screen")
        mark.removeFromSuperview()

        // A very large message: its picture stays within 4 megapixels and 4,096 pixels a side, in its own shape
        for size in [CGSize(width: 3_000, height: 2_500), CGSize(width: 300, height: 9_000)] {
            let large = UIView(frame: CGRect(origin: .zero, size: size))
            large.backgroundColor = .red
            stage.root.view.addSubview(large)
            let big = try XCTUnwrap(UIImage(data: try XCTUnwrap(picture(stage, of: large, prepared).png)))
            let pixels = CGSize(width: big.size.width * big.scale, height: big.size.height * big.scale)
            XCTAssertLessThanOrEqual(pixels.width * pixels.height, 4_040_000, "\(size)")
            XCTAssertLessThanOrEqual(max(pixels.width, pixels.height), 4_097, "\(size)")
            XCTAssertTrue(pixels.width * pixels.height > 3_900_000 || max(pixels.width, pixels.height) > 4_000, "no smaller than it has to be: \(pixels)")
            XCTAssertEqual(pixels.width / pixels.height, size.width / size.height, accuracy: 0.01, "\(size)")
            large.removeFromSuperview()
        }

        // The place is given less room than the message needs: it doesn't fit
        place.frame.size.height = content.bounds.height - 20
        XCTAssertEqual(picture(stage, of: content, prepared).fits, false)
        place.frame.size.height = content.bounds.height
        XCTAssertEqual(picture(stage, of: content, prepared).fits, true)
        // Switched off: nothing is drawn
        stage.services.gate.setEnabledInApp(false)
        XCTAssertNil(picture(stage, of: content, prepared).png)
    }

    // MARK: A SwiftUI place

    func testASwiftUIPlaceNeverPublishesInsideTheCallThatChangesIt() throws {
        // SwiftUI makes the place's view, the view is given its message at once and measures itself: all inside
        // SwiftUI's own update, when nothing may be published
        let model = MsgPlaceModel(key: "swiftui_place", screen: nil)
        var published = 0
        let watching = model.objectWillChange.sink { published += 1 }
        defer { watching.cancel() }
        let stage = Stage(self)
        let (_, prepared) = try shownCard(stage)
        let place = MsgPlaceView()
        model.attach(place)
        place.onHeightChange?(120, false)
        model.slot.deliver?(prepared)
        XCTAssertEqual(published, 0, "nothing is published inside the call")
        XCTAssertNotNil(model.prepared, "what SwiftUI reads next is already there")
        XCTAssertEqual(model.height, CGFloat(prepared.surfaces.first?.pointHeight ?? 0), accuracy: 0.01, "the message's own height")
        spin(0.1)
        XCTAssertGreaterThan(published, 0, "SwiftUI is told on the next turn")
        published = 0
        model.slot.deliver?(nil)
        XCTAssertEqual(published, 0)
        XCTAssertNil(model.prepared)
        XCTAssertEqual(model.height, 0)
        spin(0.1)
        XCTAssertEqual(published, 1)
        // A height that is the same to a quarter of a point is no change
        place.onHeightChange?(0.2, true)
        spin(0.1)
        XCTAssertEqual(published, 1)
        place.onHeightChange?(88, true)
        XCTAssertEqual(published, 1)
        spin(0.1)
        XCTAssertEqual(published, 2)
        XCTAssertEqual(model.height, 88)
        MsgPresenter.shared.unregister(model.slot)
    }

    func testASwiftUIPlaceIsToldTheHeightACarouselTakesWithItsDots() throws {
        let stage = Stage(self)
        stage.storeImage()
        let done = expectation(description: "prepared")
        let result = Locked<MsgPrepared?>(nil)
        stage.runtime.prepare(try stage.request(stage.carouselContent(slides: 3), format: "inline_carousel", width: 358)) { prepared in
            result.value = prepared
            done.fulfill()
        }
        wait(for: [done], timeout: 15)
        let prepared = try XCTUnwrap(result.value)
        XCTAssertNotEqual(prepared.layout.carousel?.indicator, MsgCarouselSettings.Indicator.none)
        let model = MsgPlaceModel(key: "swiftui_carousel", screen: nil)
        model.slot.deliver?(prepared)
        spin(0.1)
        XCTAssertEqual(model.height, CGFloat(prepared.surfaces.first?.pointHeight ?? 0) + MsgCarouselIndicator.height, accuracy: 0.01,
                       "the slides and the dots under them, so the place doesn't grow a moment after it appears")
        MsgPresenter.shared.unregister(model.slot)
    }
}
