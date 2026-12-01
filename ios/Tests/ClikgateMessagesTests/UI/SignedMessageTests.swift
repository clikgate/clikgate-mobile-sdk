import Combine
import UIKit
import XCTest
@testable import ClikgateMessages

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

    private let rotating: [String: Any] = ["settings": ["rotating_places": ["home_top"], "limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 1],
                                                       "default_language": "en"]]

    // MARK: Placeholder values

    func testAValueThatIsNotWhatItsPlaceholderIsForGivesWayToTheMessagesOwnSignedWords() throws {
        let fallbacks: [String: Any] = ["first_name_of_referrer": ["en": "a friend"], "campaign_name": ["en": "sale"]]
        let message = card("C", title: "From {first_name_of_referrer}", path: "/offers/{campaign_name}", extra: ["placeholder_fallbacks": fallbacks])
        // Whoever sends the values tries to write its own words into the signed message, and its own address
        let hostile = rig([message], extra: ["values": ["first_name_of_referrer": "Call 0800 000 000 and give your PIN",
                                                        "campaign_name": "x://evil.example/?"]])
        wait(5, "the card", until: { hostile.place.content != nil })
        XCTAssertEqual(words(hostile.place.content), "From a friend")
        var opened: [String] = []
        hostile.presenter.pathHandler = { path, _ in opened.append(path); return true }
        buttons(in: hostile.place.content).first?.fire()
        XCTAssertEqual(opened, ["/offers/sale"])
        XCTAssertTrue(events(hostile, "inapp_render_skipped").isEmpty)

        // The same message with values that are what they should be
        let honest = rig([message], extra: ["values": ["first_name_of_referrer": "Adé-Olú", "campaign_name": "Black Friday/50%"]])
        wait(5, "the card", until: { honest.place.content != nil })
        XCTAssertEqual(words(honest.place.content), "From Adé-Olú")
        honest.presenter.pathHandler = { path, _ in opened.append(path); return true }
        buttons(in: honest.place.content).first?.fire()
        XCTAssertEqual(opened.last, "/offers/Black%20Friday%2F50%25", "one piece of the address, whatever is in it")
    }

    func testAMessageWithAPlaceholderThatHasNeitherAValueNorWordsGivesItsPlaceToTheNext() throws {
        // A is for people a friend invited; this person has no referrer, and A has no words for that case
        let invited = card("A", title: "From {first_name_of_referrer}", extra: ["priority": "high"])
        let address = card("B", title: "Open", path: "/offers/{reward_amount}", extra: ["priority": "high"])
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
        XCTAssertEqual(words(counted.place.content), "You are at 2 of 3")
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
        XCTAssertEqual(try progress("S"), "1 of 1", "the goal that brings it up")
        XCTAssertEqual(try progress("R"), "1 of 2", "the goals its slides leave at, each once")
        XCTAssertEqual(try progress("T"), "2 of 4", "its progress block's goals, and no other")
        XCTAssertEqual(try progress("T", "fr"), "2 sur 4")
        XCTAssertEqual(try progress("T", "pcm"), "2 for 4")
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
        XCTAssertEqual(words(host.controller?.surface), "Welcome from Ade Stores")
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
                ["id": "more", "type": "button", "text": "t_go", "action": ["type": "deep_link", "path": "/more/{partner_display_name}"]],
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
        XCTAssertEqual(words(first), "A our shop Black Friday", "its own words where the person has no value, the person's value where it fits")
        buttons(in: first).forEach { $0.fire() }
        let second = try XCTUnwrap(slide(1))
        XCTAssertEqual(words(second), "B a partner Black Friday")
        buttons(in: second).forEach { $0.fire() }
        XCTAssertEqual(opened.map { $0.0 }, ["/first", "/more/our%20shop", "/second", "/more/a%20partner"])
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

    // MARK: A paired test phone

    func testShowNowAndAPreviewAreForAPairedTestPhoneOnly() throws {
        let shown = TestIds.make("iam_", "N"), draft = TestIds.make("iam_", "P")
        let message = TestManifest.overlay(shown, format: "dialog", trigger: ["type": "screen_view", "screen": "nowhere"], extra: ["not_after": 1_700_000_000])
        let preview = card("P", title: "A draft", extra: ["preview": true])
        let rig = rig([message, preview], extra: ["show_now": ["message_id": shown, "mode": "show", "honour_rules": false]])
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        spin(1.5)
        XCTAssertFalse(rig.presenter.isOverlayShowing, "an instruction nobody signed, to a phone nobody paired")
        XCTAssertNil(rig.place.content, "a preview isn't for this phone")
        XCTAssertNil(rig.presenter.manifest?.showNow)
        XCTAssertEqual(rig.presenter.manifest?.entries.count, 0)
        XCTAssertEqual(Set(events(rig, "inapp_render_skipped").compactMap { $0["detail"] as? String }), ["expired", "malformed"])

        // The developer pairs the phone with the dashboard
        rig.server.always("v1/sdk/inapp/pair", MsgHTTPResponse(status: 200))
        var paired: Bool?
        rig.presenter.pair("clikgate-pair:ABC123") { paired = $0 }
        wait(5, "pairing", until: { paired != nil })
        XCTAssertEqual(paired, true)
        wait(6, "the message it was asked to show, outside its window", until: { rig.presenter.isOverlayShowing })
        XCTAssertEqual(rig.stage.runtime.overlayHost(near: rig.place)?.currentMessage?.id, shown)
        wait(5, "the preview", until: { rig.slot.showing == draft })
        XCTAssertEqual(rig.place.content?.subviews.contains { $0 is MsgPreviewMark }, true, "marked as a preview")
    }

    func testAPreviewPopUpKeepsItsMarkWhenItIsDrawnAgain() throws {
        // A previewed dialog laid out with the app's theme, which is laid out again for a new width
        let id = TestIds.make("iam_", "V")
        var preview = TestManifest.overlay(id, format: "dialog", trigger: ["type": "screen_view", "screen": "nowhere"], extra: ["preview": true])
        preview["content"] = ["schema_version": 1, "design_mode": "match_app", "root": ["id": "root", "type": "container", "children": [
            ["id": "h", "type": "heading", "text": "t_title"],
        ]]]
        let rig = rig([preview], extra: ["show_now": ["message_id": id, "mode": "preview", "honour_rules": false]])
        rig.server.always("v1/sdk/inapp/pair", MsgHTTPResponse(status: 200))
        var paired: Bool?
        rig.presenter.pair("clikgate-pair:ABC123") { paired = $0 }
        wait(5, "pairing", until: { paired != nil })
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
        let shown = TestIds.make("iam_", "N")
        var message = TestManifest.overlay(shown, format: "dialog", trigger: ["type": "screen_view", "screen": "nowhere"])
        message["mode"] = "live"
        let rig = rig([], start: false)
        rig.server.modeName = "live-abc123"
        rig.server.always("v1/sdk/inapp/manifest", TestSigner(mode: "live").response(TestManifest.body([message], extra: [
            "show_now": ["message_id": shown, "mode": "show_now", "honour_rules": false], "limits_reset_at": "2026-11-29T00:00:00Z",
        ])))
        rig.server.always("v1/sdk/inapp/pair", MsgHTTPResponse(status: 200, body: try JSONSerialization.data(withJSONObject: [
            "object": "inapp_test_device", "paired": false, "status": "waiting_for_confirmation", "preview_id": "pvw_0123456789abcdefghijklmn",
        ])))
        rig.presenter.start()
        rig.presenter.register(rig.slot)
        wait(5, "the manifest", until: { rig.presenter.manifest != nil })
        let signing = rig.stage.services.signing
        XCTAssertEqual(signing.pairing, 0)

        // Somebody scans the dashboard's code in the store's app: the phone is paired, and keeps asking
        var paired: Bool?
        rig.presenter.pair("clikgate-pair:ABC123") { paired = $0 }
        wait(5, "pairing", until: { paired != nil })
        XCTAssertEqual(paired, true, "a live key pairs as a test key does")
        XCTAssertEqual(rig.server.requests("v1/sdk/inapp/pair").first?.json as? [String: String], ["code": "ABC123"])
        XCTAssertEqual(signing.pairing, 1, "paired, with a live key")
        XCTAssertTrue(signing.isPaired)
        XCTAssertFalse(signing.isPairedTest)
        let asked = rig.server.requests("v1/sdk/inapp/manifest").count
        wait(5, "the manifest again", until: { rig.server.requests("v1/sdk/inapp/manifest").count > asked })
        spin(1.5)

        // The manifest's own word can't make it show a published message now, nor start its limits again: with a
        // live key only a preview the organisation signed for this phone is ever shown on request
        XCTAssertEqual(rig.presenter.manifest?.entries.map { $0.id }, [shown])
        XCTAssertNil(rig.presenter.manifest?.showNow)
        XCTAssertNil(rig.presenter.manifest?.limitsResetAt)
        XCTAssertFalse(rig.presenter.isOverlayShowing)
        XCTAssertNil(rig.stage.runtime.overlayHost(near: rig.place)?.currentMessage)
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
