import UIKit
import XCTest
@testable import ClikgateMessages

/// The app's own variables end to end: names and descriptions are reported, values are asked for just before a
/// message is drawn and never leave the phone, fallbacks cover the rest; the pairing's "show my values" choice.
@MainActor
final class AppVariablesTests: XCTestCase {
    /// Pairs, saying "Pair and show my values" when `values`.
    final class ValueLinks: MsgLinkSource {
        let values: Bool
        init(values: Bool) { self.values = values }
        var pairedToShowValues: Bool { values }
        func latestClickId() -> String? { nil }
        func latestLinkId() -> String? { nil }
        func confirmPairing(_ completion: @escaping @MainActor (Bool) -> Void) -> Bool {
            completion(true)
            return true
        }
        func shareReferral(programId: String?, completion: @escaping @MainActor (Bool) -> Void) { completion(true) }
        func open(_ url: URL, completion: @escaping @MainActor (Bool) -> Void) { completion(true) }
        func browse(_ url: URL) -> Bool { false }
    }

    final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [[String]] = []
        func add(_ names: [String]) { lock.lock(); list.append(names); lock.unlock() }
        var all: [[String]] { lock.lock(); defer { lock.unlock() }; return list }
    }

    struct Rig {
        let stage: Stage
        let server: FakeServer
        let presenter: MsgPresenter
        let place: MsgPlaceView
        let slot: MsgSlot
    }

    /// A card whose heading says "Hi {{first_name|there}}, {{balance}}".
    static func card(variables: Bool = true) -> [String: Any] {
        var card = TestManifest.card(content: [
            "schema_version": 2, "design_mode": "custom",
            "root": ["id": "root", "type": "container", "style": ["padding": 16], "children": [
                ["id": "h", "type": "heading", "text": "t_title"],
                ["id": "go", "type": "button", "text": "t_go", "action": ["type": "deep_link", "path": "/wallet/fund"]],
            ]],
        ])
        card["schema_version"] = 2
        card["translations"] = ["en": ["t_title": variables ? "Hi {{first_name|there}}, {{balance}}" : "Fund your wallet", "t_go": "Fund now"]]
        if variables {
            card["variables"] = ["first_name": ["source": "app"], "balance": ["source": "app", "fallback": "your balance"]]
        }
        return card
    }

    private func rig(_ messages: [[String: Any]], links: MsgLinkSource = PresenterTests.FakeLinks(), start: ((MsgPresenter) -> Void)? = nil) -> Rig {
        let stage = Stage(self)
        stage.services.gate.setRemote(.unknown)
        let server = FakeServer(), signer = TestSigner()
        server.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body(messages)))
        server.always("v1/sdk/inapp/variables", MsgHTTPResponse(status: 200))
        server.always("v1/sdk/inapp/report", MsgHTTPResponse(status: 200))
        server.always("v1/sdk/inapp/pair", MsgHTTPResponse(status: 200))
        let presenter = MsgPresenter(runtime: stage.runtime, server: server, links: links, stateRoot: stage.folder.appendingPathComponent("state"))
        presenter.assetFetcher = PresenterTests.FakeFetcher([])
        presenter.languageOverride = "en"
        presenter.events.flushDelay = 60
        let place = MsgPlaceView(frame: CGRect(x: 0, y: 80, width: 390, height: 0))
        stage.root.view.addSubview(place)
        place.onHeightChange = { [weak place] height, _ in place?.frame.size.height = height }
        let slot = MsgSlot(key: "home_top")
        slot.place = place
        addTeardownBlock { @MainActor in presenter.runtime.hideAll() }
        start?(presenter)
        presenter.start()
        presenter.register(slot)
        return Rig(stage: stage, server: server, presenter: presenter, place: place, slot: slot)
    }

    private func heading(_ rig: Rig) -> String? {
        (rig.place.content as? MsgSurfaceView)?.subviews.flatMap { [$0] + $0.subviews }.compactMap { $0 as? MsgBoxView }
            .first { $0.box.kind == .heading }?.accessibilityLabel
    }

    /// Everything the phone sent, as one text.
    private func sent(_ rig: Rig) -> String {
        var out = ""
        for request in rig.server.requests {
            out += request.path + String(describing: request.query) + String(describing: request.headers)
            if let json = request.json, let data = try? JSONSerialization.data(withJSONObject: json) { out += String(decoding: data, as: UTF8.self) }
            if let body = request.body { out += String(decoding: body, as: UTF8.self) }
        }
        if let data = try? JSONSerialization.data(withJSONObject: rig.presenter.events.waiting) { out += String(decoding: data, as: UTF8.self) }
        return out
    }

    func testTheManifestIsAskedForWithTheLayoutVersionThisSdkDraws() throws {
        let rig = rig([TestManifest.card()])
        wait(5, "the manifest call", until: { !rig.server.requests("v1/sdk/inapp/manifest").isEmpty })
        XCTAssertEqual(rig.server.requests("v1/sdk/inapp/manifest").first?.headers["Clikgate-Layout-Schema"], "2")
    }

    func testTheAppsValuesFillTheWordsJustBeforeDrawingAndNeverLeaveThePhone() throws {
        let asked = Asked()
        MsgDebugLog.isEnabled = true
        let rig = rig([Self.card(), TestManifest.card(TestIds.make("iam_", "X"), place: "other")]) { presenter in
            presenter.setLocalVariables([("first_name", "Customer first name"), ("balance", " Wallet balance "), ("9bad", nil), ("first_name", "again")])
            presenter.setValueSource { needed, reply in
                asked.add(needed)
                reply(["first_name": "Ada", "balance": "₦12,400", "tier": "Gold"])
            }
        }
        wait(5, "the card", until: { rig.place.content != nil })
        let words = try XCTUnwrap(heading(rig))
        XCTAssertTrue(words.contains("Ada") && words.contains("₦12,400"), words)
        XCTAssertEqual(asked.all.map { $0.sorted() }, [["balance", "first_name"]], "asked only for the names this message uses, once")
        XCTAssertTrue(rig.stage.runtime.ambient.appIsActive)

        // Names and descriptions are reported once, with the setup report too; values never
        wait(6, "the names", until: { !rig.server.requests("v1/sdk/inapp/variables").isEmpty })
        let report = try XCTUnwrap(rig.server.requests("v1/sdk/inapp/variables").first?.json as? [String: Any])
        let listed = try XCTUnwrap(report["variables"] as? [[String: Any]])
        XCTAssertEqual(listed.map { $0["name"] as? String }, ["first_name", "balance"])
        XCTAssertEqual(listed.map { $0["description"] as? String }, ["Customer first name", "Wallet balance"])
        wait(6, "the setup report", until: { !rig.server.requests("v1/sdk/inapp/report").isEmpty })
        XCTAssertNotNil((rig.server.requests("v1/sdk/inapp/report").first?.json as? [String: Any])?["variables"])
        // What was sent is remembered when Clikgate's answer arrives, a moment after the call went out: the next
        // report is made once it is, and the phone has then decided (on its work queue) whether to send them again
        let remembered = rig.stage.folder.appendingPathComponent("state").appendingPathComponent(try XCTUnwrap(rig.server.modeName))
            .appendingPathComponent("variables.json")
        wait(6, "the names remembered as sent", until: { FileManager.default.fileExists(atPath: remembered.path) })
        rig.presenter.report(setupCheck: nil, completion: nil)
        let decided = expectation(description: "the work queue has taken the report")
        rig.stage.services.queue.async { decided.fulfill() }
        wait(for: [decided], timeout: 10)
        spin(1)
        XCTAssertEqual(rig.server.requests("v1/sdk/inapp/variables").count, 1, "sent again only when they change")

        // Taps and views go out too: no value in any of them
        (rig.place.content as? MsgSurfaceView)?.subviews.flatMap { [$0] + $0.subviews }.compactMap { $0 as? MsgBoxView }
            .first { $0.box.kind == .button }?.tapped()
        wait(3, "a view", until: { rig.presenter.events.waiting.contains { $0["type"] as? String == "inapp_view" } })
        rig.presenter.events.flush()
        spin(0.5)
        let all = sent(rig)
        XCTAssertFalse(all.contains("Ada"), "a value never leaves the phone")
        XCTAssertFalse(all.contains("12,400"))
        XCTAssertFalse(all.contains("Gold"))
        #if DEBUG
        XCTAssertTrue(MsgDebugLog.recent.contains("Local variables: names reported, values never sent"))
        XCTAssertTrue(MsgDebugLog.recent.contains { $0.hasPrefix("values asked: ") && $0.hasSuffix("(2 given, 0 fallback)") })
        XCTAssertFalse(MsgDebugLog.recent.joined().contains("Ada"))
        #endif
        MsgDebugLog.isEnabled = false
    }

    func testFallbacksCoverAnAppThatGivesNothingOrIsTooSlow() throws {
        let slow = rig([Self.card()]) { presenter in
            presenter.setLocalVariables([("first_name", nil), ("balance", nil)])
            presenter.setValueSource { _, _ in }   // never answers
        }
        wait(5, "the card after 300 ms", until: { slow.place.content != nil })
        XCTAssertEqual(heading(slow), "Hi there, your balance")
        let undeclared = rig([Self.card()])
        wait(5, "the card", until: { undeclared.place.content != nil })
        XCTAssertEqual(heading(undeclared), "Hi there, your balance", "no names declared: nothing is asked")
    }

    func testAPhonePairedToShowItsValuesKeepsTheChoiceUntilItIsUnpaired() throws {
        let plain = rig([TestManifest.card()], links: ValueLinks(values: false))
        wait(5, "the manifest", until: { plain.presenter.manifest != nil })
        var paired: Bool?
        plain.presenter.pair("clikgate-pair:ABC123") { paired = $0 }
        wait(5, "pairing", until: { paired != nil })
        XCTAssertFalse(plain.stage.runtime.showsLocalValues, "pictures cover the app's values")

        let shown = rig([TestManifest.card()], links: ValueLinks(values: true))
        wait(5, "the manifest", until: { shown.presenter.manifest != nil })
        paired = nil
        shown.presenter.pair("clikgate-pair:ABC123") { paired = $0 }
        wait(5, "pairing", until: { paired != nil })
        XCTAssertEqual(paired, true)
        XCTAssertTrue(shown.stage.runtime.showsLocalValues)
        XCTAssertTrue(shown.stage.services.signing.showsValues, "kept with the pairing")
        shown.presenter.unpair()
        XCTAssertFalse(shown.stage.runtime.showsLocalValues)
        XCTAssertFalse(shown.stage.services.signing.showsValues, "and forgotten with it")
    }
}
