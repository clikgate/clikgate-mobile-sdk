import UIKit
import XCTest
@testable import ClikgateEngageBlocks
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The Question and Reveal blocks in an app, from the manifest to the events: what a tap does in every state, what
/// is sent and when, what the phone remembers, what a screen reader is told, and that an app without the add-on is
/// as it was.
@MainActor
final class BlocksFlowTests: XCTestCase {
    private let id = TestIds.make("iam_", "Q")

    struct Rig {
        let stage: Stage
        let server: FakeServer
        let presenter: MsgPresenter
        let place: MsgPlaceView
        let slot: MsgSlot
    }

    override func tearDown() {
        MsgBlockHost.installed = nil
        super.tearDown()
    }

    private static func suiteCase(_ name: String) throws -> [String: Any] {
        let cases = try XCTUnwrap((TestFiles.json("layout_conformance.json") as? [String: Any])?["cases"] as? [[String: Any]])
        return try XCTUnwrap(cases.first { $0["name"] as? String == name }, "no case \(name) in the suite")
    }

    /// A card from one of the suite's cases, with its words.
    private func card(_ name: String, change: (inout [String: Any]) -> Void = { _ in }, extra: [String: Any] = [:]) throws -> [String: Any] {
        let item = try Self.suiteCase(name)
        var layout = try XCTUnwrap(item["layout"] as? [String: Any])
        change(&layout)
        var message = TestManifest.card(id, content: layout, extra: extra)
        message["schema_version"] = 3
        message["translations"] = ["en": item["texts"] as Any]
        return message
    }

    /// The suite's card with a Reveal: a cover, and under it a reward with a code; a button beside it that waits.
    private func reveal(_ animation: String = "flip") throws -> [String: Any] {
        try card("reveal_card_closed") { layout in
            var root = layout["root"] as? [String: Any] ?? [:]
            var children = root["children"] as? [[String: Any]] ?? []
            children[1]["animation"] = animation
            root["children"] = children
            layout["root"] = root
        }
    }

    /// The suite's three questions (up to two of four options; a rating and a short answer that may be skipped).
    private func question(extra: [String: Any] = [:]) throws -> [String: Any] {
        try card("question_steps_question_1", extra: extra)
    }

    private func rig(_ messages: [[String: Any]], install: Bool = true, on stage: Stage? = nil) -> Rig {
        if install { XCTAssertTrue(ClikgateEngageBlocks.install()) }
        let stage = stage ?? Stage(self)
        stage.services.gate.setRemote(.unknown)
        let server = FakeServer(), signer = TestSigner()
        // (Limits that would let the message show again: only the blocks' own rules keep it away)
        let settings: [String: Any] = ["limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 5], "default_language": "en",
                                       "text_scale_cap": 1.3]
        server.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body(messages, extra: ["settings": settings])))
        let presenter = MsgPresenter(runtime: stage.runtime, server: server, links: PresenterTests.FakeLinks(),
                                     stateRoot: stage.folder.appendingPathComponent("state"))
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
        return Rig(stage: stage, server: server, presenter: presenter, place: place, slot: slot)
    }

    private func shown(_ rig: Rig) -> MsgSurfaceView? {
        var queue: [UIView] = rig.place.content.map { [$0] } ?? []
        while !queue.isEmpty {
            let next = queue.removeFirst()
            if let surface = next as? MsgSurfaceView { return surface }
            queue += next.subviews
        }
        return nil
    }

    private func surface(_ rig: Rig) throws -> MsgSurfaceView { try XCTUnwrap(shown(rig), "no message on show") }

    private func view(_ rig: Rig, _ id: String) -> UIView? {
        guard let surface = shown(rig) else { return nil }
        let boxes = surface.surface.boxes
        for (index, view) in surface.blockViews.enumerated() where index < boxes.count && boxes[index].block.word(0) == id { return view }
        return nil
    }

    /// A finger on `id`: nothing happens on what can't be used now.
    private func tap(_ rig: Rig, _ id: String) throws {
        let control = try XCTUnwrap(view(rig, id) as? UIControl, "no control \(id)")
        if control.isEnabled, control.isUserInteractionEnabled { control.fire() }
    }

    /// Types `words` into the field as a keyboard (or a paste) would.
    private func type(_ rig: Rig, _ words: String) throws {
        let field = try XCTUnwrap(view(rig, "poll$field") as? Field)
        let text = field.text
        let all = NSRange(location: 0, length: (text.text as NSString).length)
        if field.textView(text, shouldChangeTextIn: all, replacementText: words) {
            text.text = words
            field.textViewDidChange(text)
        }
    }

    private func events(_ rig: Rig, _ type: String) -> [[String: Any]] {
        rig.presenter.events.waiting.filter { $0["type"] as? String == type }
    }

    private func answers(_ rig: Rig) -> [[String: Any]] { events(rig, "inapp_question_answered") }

    // MARK: The manifest request

    func testTheBlocksAreDeclaredOnlyWhenTheAddOnIsInstalled() throws {
        let rig = rig([TestManifest.card(id)], install: false)
        wait(5, "the card", until: { rig.place.content != nil })
        let first = try XCTUnwrap(rig.server.requests("v1/sdk/inapp/manifest").first)
        XCTAssertNil(first.headers["Clikgate-Layout-Blocks"])
        XCTAssertEqual(first.headers["Clikgate-Layout-Schema"], "3")
        // Installed while the app runs: the messages are asked for again, now with the blocks
        let before = rig.server.requests("v1/sdk/inapp/manifest").count
        XCTAssertTrue(ClikgateEngageBlocks.install())
        wait(5, "the manifest, asked for again", until: { rig.server.requests("v1/sdk/inapp/manifest").count > before })
        XCTAssertEqual(rig.server.requests("v1/sdk/inapp/manifest").last?.headers["Clikgate-Layout-Blocks"], "question,reveal")
        // A second call changes nothing; an add-on made for another Clikgate Engage is never installed
        XCTAssertTrue(ClikgateEngageBlocks.install())
        XCTAssertFalse(MsgBlockHost.install(AddOn.shared, builtFor: "0.9.0"))
    }

    func testWithoutTheAddOnAMessageWithABlockIsNotShownAndTheBlockIsNamed() throws {
        let rig = rig([try reveal()], install: false)
        wait(5, "the report", until: { !self.events(rig, "inapp_render_skipped").isEmpty })
        let report = try XCTUnwrap(events(rig, "inapp_render_skipped").first)
        XCTAssertEqual(report["reason"] as? String, "block_not_drawn")
        XCTAssertEqual(report["detail"] as? String, "reveal")
        XCTAssertNil(rig.place.content)
        XCTAssertNil(MsgBlockHost.installed)
    }

    // MARK: A Question

    func testAQuestionIsAnsweredStepByStepAndNothingIsSentBeforeTheFinalSubmit() throws {
        let grant = "fgr_0000000000000000000000001"
        let rig = rig([try question(extra: ["grant": ["id": grant, "ends_at": "2027-06-01T00:00:00Z"]])])
        wait(5, "the question", until: { self.view(rig, "poll$submit") != nil })
        // Step 1: up to two of four. Next waits for an answer
        XCTAssertEqual((view(rig, "poll$submit") as? UIControl)?.isEnabled, false)
        XCTAssertEqual(view(rig, "poll$submit")?.alpha ?? 0, 0.4, accuracy: 0.001)
        try tap(rig, "poll$o$cards")
        XCTAssertEqual((view(rig, "poll$submit") as? UIControl)?.isEnabled, true)
        try tap(rig, "poll$o$savings")
        // With two chosen the others wait, and a tap on one changes nothing
        XCTAssertEqual((view(rig, "poll$o$bills") as? UIControl)?.isEnabled, false)
        try tap(rig, "poll$o$bills")
        // One is taken back and another chosen
        try tap(rig, "poll$o$cards")
        try tap(rig, "poll$o$loans")
        try tap(rig, "poll$submit")
        spin(0.3)
        XCTAssertEqual(answers(rig).count, 0)
        // Step 2: a rating, which may be skipped
        XCTAssertNil(view(rig, "poll$o$cards"))
        XCTAssertNotNil(view(rig, "poll$skip"))
        try tap(rig, "poll$r$4")
        try tap(rig, "poll$submit")
        spin(0.3)
        XCTAssertEqual(answers(rig).count, 0)
        // Step 3: a short answer; a line break becomes a space, and no more than the limit gets in
        let field = try XCTUnwrap(view(rig, "poll$field") as? Field)
        try type(rig, "More\ncards " + String(repeating: "x", count: 200))
        XCTAssertEqual(field.text.text.unicodeScalars.count, 140)
        XCTAssertFalse(field.text.text.contains("\n"))
        try type(rig, "  Faster transfers, please  ")
        try tap(rig, "poll$submit")
        wait(5, "the three answers", until: { self.answers(rig).count == 3 })
        let sent = answers(rig)
        XCTAssertEqual(sent.map { $0["question_id"] as? String }, ["add", "rate", "why"])
        XCTAssertEqual(sent[0]["option_ids"] as? [String], ["savings", "loans"])
        XCTAssertEqual(sent[1]["rating"] as? Int, 4)
        XCTAssertEqual(sent[2]["text"] as? String, "Faster transfers, please")
        for event in sent {
            XCTAssertEqual(event["grant_id"] as? String, grant)
            XCTAssertEqual(event["message_id"] as? String, id)
        }
        // The thank-you, with its button
        spin(0.3)
        XCTAssertNotNil(view(rig, "thanks_title"))
        XCTAssertNotNil(view(rig, "more"))
        XCTAssertNil(view(rig, "poll$submit"))
        // Asked once: the phone remembers the grant's question as answered, and nothing of the answers
        XCTAssertTrue(rig.presenter.ledger.hasSeen("q:" + id + grant))
    }

    func testASkippedQuestionIsSentAsSkippedAndARequiredOneCannotBeSkipped() throws {
        let rig = rig([try question()])
        wait(5, "the question", until: { self.view(rig, "poll$submit") != nil })
        // The first question is required: no Skip
        XCTAssertNil(view(rig, "poll$skip"))
        (view(rig, "poll$submit") as? UIControl)?.fire()
        XCTAssertNotNil(view(rig, "poll$o$cards"), "Next without an answer does nothing")
        try tap(rig, "poll$o$bills")
        try tap(rig, "poll$submit")
        spin(0.3)
        try tap(rig, "poll$r$2")
        try tap(rig, "poll$skip")
        spin(0.3)
        try tap(rig, "poll$skip")
        wait(5, "the three answers", until: { self.answers(rig).count == 3 })
        let sent = answers(rig)
        XCTAssertEqual(sent[0]["option_ids"] as? [String], ["bills"])
        XCTAssertEqual(sent[1]["skipped"] as? Bool, true)
        XCTAssertNil(sent[1]["rating"])
        XCTAssertEqual(sent[2]["skipped"] as? Bool, true)
        XCTAssertNil(sent[0]["grant_id"])
        XCTAssertTrue(rig.presenter.ledger.hasSeen("q:" + id))
    }

    func testWhatIsTypedIsNeverKeptAndAQuestionAnsweredIsNotAskedAgain() throws {
        let rig = rig([try question()])
        wait(5, "the question", until: { self.view(rig, "poll$submit") != nil })
        try tap(rig, "poll$o$cards")
        try tap(rig, "poll$submit")
        spin(0.3)
        try tap(rig, "poll$skip")
        spin(0.3)
        try type(rig, "zebra crossing 0803")
        // Return in the field is Submit, and never a new line
        let field = try XCTUnwrap(view(rig, "poll$field") as? Field)
        XCTAssertFalse(field.textView(field.text, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: "\n"))
        wait(5, "the answers", until: { self.answers(rig).count == 3 })
        XCTAssertEqual(answers(rig)[2]["text"] as? String, "zebra crossing 0803")
        // Never in the debug log; and once it is sent, nowhere on the phone: not in the module's files
        XCTAssertFalse(MsgDebugLog.recent.joined().contains("zebra"))
        rig.server.always("v1/sdk/inapp/events", MsgHTTPResponse(status: 200))
        rig.presenter.events.flush()
        wait(5, "the answers sent", until: { rig.presenter.events.waiting.isEmpty })
        XCTAssertTrue(rig.server.requests("v1/sdk/inapp/events").contains { String(data: $0.body ?? Data(), encoding: .utf8)?.contains("zebra") == true })
        rig.presenter.events.save()
        rig.presenter.saveLedger()
        rig.stage.drain(self)
        var kept = Data()
        let files = FileManager.default.enumerator(at: rig.stage.folder, includingPropertiesForKeys: nil)
        while let url = files?.nextObject() as? URL { if let data = try? Data(contentsOf: url) { kept.append(data) } }
        XCTAssertNil(kept.range(of: Data("zebra".utf8)))
        // The app is opened again: the question was answered, so the message isn't shown
        rig.presenter.runtime.hideAll()
        let again = self.rig([try question()], on: rig.stage)
        wait(5, "the manifest", until: { !again.server.requests("v1/sdk/inapp/manifest").isEmpty })
        spin(0.5)
        XCTAssertNil(again.place.content)
    }

    func testAScreenReaderIsToldWhatAQuestionIs() throws {
        let rig = rig([try question()])
        wait(5, "the question", until: { self.view(rig, "poll$submit") != nil })
        // The question by its words, with its step and what it asks for
        let words = view(rig, "poll$text")?.accessibilityLabel ?? ""
        XCTAssertTrue(words.hasPrefix("Question 1 of 3, What should we add next?"), words)
        XCTAssertTrue(words.contains("Required") && words.contains("Choose up to 2"), words)
        // An option is one thing to read, with its place among the others, and whether it is chosen
        let option = try XCTUnwrap(view(rig, "poll$o$cards"))
        XCTAssertEqual(option.accessibilityLabel, "Virtual cards, 1 of 4")
        XCTAssertFalse(option.accessibilityTraits.contains(.selected))
        try tap(rig, "poll$o$cards")
        XCTAssertTrue(option.accessibilityTraits.contains(.selected))
        XCTAssertFalse(view(rig, "poll$o$cards$label")?.isAccessibilityElement ?? true)
        try tap(rig, "poll$submit")
        spin(0.3)
        // A rating is a slider from 1 to 5 that says its value
        let rating = try XCTUnwrap(view(rig, "poll$rating"))
        XCTAssertTrue(rating.accessibilityTraits.contains(.adjustable))
        XCTAssertEqual(rating.accessibilityLabel, "How was your experience?")
        rating.accessibilityIncrement()
        rating.accessibilityIncrement()
        XCTAssertEqual(rating.accessibilityValue, "2 of 5")
        try tap(rig, "poll$submit")
        spin(0.3)
        // The field is named by its question, its placeholder and its limit
        let field = try XCTUnwrap(view(rig, "poll$field") as? Field)
        XCTAssertEqual(field.text.accessibilityLabel, "Anything we should change?, Tell us in a few words, 140 characters at most")
        XCTAssertNil(field.text.textContentType)
    }

    func testTheWordsAScreenReaderSaysAreInTheAppsLanguage() {
        XCTAssertEqual(Board.fill(Board.words("fr")[0], 1, 3), "Question 1 sur 3")
        XCTAssertEqual(Board.words("pcm-NG")[1], "You must answer")
        XCTAssertEqual(Board.words("yo").count, Board.words("en").count)
        XCTAssertEqual(Board.words("en")[8], "Very happy")
    }

    // MARK: A Reveal

    func testARevealOpensOnceTellsOnceAndIsRememberedAndItsCodeIsCopied() throws {
        var pasted: [String] = []
        let paste = Board.paste
        Board.paste = { pasted.append($0) }
        defer { Board.paste = paste }
        let rig = rig([try reveal()])
        wait(5, "the reveal", until: { self.view(rig, "gift") != nil })
        // Closed: the cover is one thing to tap, named by its label; the button beside it waits
        XCTAssertEqual(view(rig, "gift")?.accessibilityLabel, "Reveal your reward")
        XCTAssertEqual((view(rig, "shop") as? UIControl)?.isEnabled, false)
        XCTAssertEqual(view(rig, "shop")?.alpha ?? 0, 0.4, accuracy: 0.001)
        XCTAssertEqual(events(rig, "inapp_reveal").count, 0)
        try tap(rig, "gift")
        // While it turns, the button still waits; then it can be used
        XCTAssertEqual((view(rig, "shop") as? UIControl)?.isEnabled, false)
        wait(2, "the reward", until: { (self.view(rig, "shop") as? UIControl)?.isEnabled == true })
        XCTAssertNil(view(rig, "cover_text"))
        XCTAssertNotNil(view(rig, "reward_title"))
        XCTAssertEqual(events(rig, "inapp_reveal").count, 1)
        XCTAssertTrue(rig.presenter.ledger.hasSeen("r:" + id))
        // The code: its words are copied, its control says "Copied" for two seconds, the event is sent once
        try tap(rig, "code")
        XCTAssertEqual(pasted, ["THANKS10"])
        XCTAssertEqual((view(rig, "code$copy") as? Copy)?.copied, true)
        try tap(rig, "code")
        spin(2.1)
        XCTAssertEqual((view(rig, "code$copy") as? Copy)?.copied, false)
        let copied = events(rig, "inapp_code_copied")
        XCTAssertEqual(copied.count, 1)
        XCTAssertEqual(copied.first?["block_id"] as? String, "code")
        // Opened again, the message is revealed from the start, and no second reveal is told
        rig.presenter.saveLedger()
        rig.presenter.runtime.hideAll()
        let again = self.rig([try reveal()], on: rig.stage)
        wait(5, "the message", until: { self.view(again, "reward_title") != nil })
        XCTAssertNil(view(again, "cover_text"))
        XCTAssertEqual((view(again, "shop") as? UIControl)?.isEnabled, true)
        spin(0.3)
        // (the first one is still waiting to be sent: no second one is added)
        XCTAssertEqual(events(again, "inapp_reveal").count, 1)
    }

    func testEveryAnimationEndsOnTimeWithoutBlockingTheApp() throws {
        for (index, animation) in ["flip", "open", "shine", "burst"].enumerated() {
            MsgBlockHost.installed = nil
            let rig = rig([try reveal(animation)])
            wait(5, "the reveal", until: { self.view(rig, "gift") != nil })
            let monitor = StallMonitor()
            let started = Date()
            try tap(rig, "gift")
            wait(3, "\(animation) to end", until: { (self.view(rig, "shop") as? UIControl)?.isEnabled == true })
            let took = Date().timeIntervalSince(started)
            monitor.stop()
            XCTAssertGreaterThanOrEqual(took, Times.lengths[index] - 0.05, animation)
            XCTAssertLessThan(took, Times.lengths[index] + 0.5, animation)
            XCTAssertLessThan(monitor.longestMilliseconds, MsgLimits.mainThreadMilliseconds, animation)
            // Every view back in the message, in the order of its boxes
            let surface = try self.surface(rig)
            XCTAssertEqual(surface.content.subviews.filter { surface.blockViews.contains($0) }, Array(surface.blockViews), animation)
            rig.presenter.runtime.hideAll()
        }
    }

    func testAQuestionsStepChangesWithoutBlockingTheApp() throws {
        let rig = rig([try question()])
        wait(5, "the question", until: { self.view(rig, "poll$submit") != nil })
        try tap(rig, "poll$o$cards")
        let monitor = StallMonitor()
        try tap(rig, "poll$submit")
        spin(0.4)
        monitor.stop()
        XCTAssertLessThan(monitor.longestMilliseconds, MsgLimits.mainThreadMilliseconds)
        XCTAssertNotNil(view(rig, "poll$r$1"))
    }
}
