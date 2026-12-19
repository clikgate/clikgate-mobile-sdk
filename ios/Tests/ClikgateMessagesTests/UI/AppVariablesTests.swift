import UIKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The app's own variables end to end: names and descriptions are reported, values are asked for just before a
/// message is drawn and never leave the phone, fallbacks cover the rest; a paired phone's pictures cover them.
@MainActor
final class AppVariablesTests: XCTestCase {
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

    private func rig(_ messages: [[String: Any]], extra: [String: Any] = [:], links: MsgLinkSource = PresenterTests.FakeLinks(),
                     start: ((MsgPresenter) -> Void)? = nil) -> Rig {
        let stage = Stage(self)
        stage.services.gate.setRemote(.unknown)
        let server = FakeServer(), signer = TestSigner()
        server.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body(messages, extra: extra)))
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
        XCTAssertEqual(rig.server.requests("v1/sdk/inapp/manifest").first?.headers["Clikgate-Layout-Schema"], "3")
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

    /// Two reports close together, the first one's names still on their way: the names are sent once, not twice.
    func testNamesOnTheirWayAreNotSentAgain() throws {
        let rig = rig([Self.card()]) { presenter in presenter.setLocalVariables([("first_name", nil)]) }
        wait(6, "the names", until: { !rig.server.requests("v1/sdk/inapp/variables").isEmpty })
        let before = rig.server.requests("v1/sdk/inapp/variables").count
        rig.server.delays["v1/sdk/inapp/variables"] = 1
        rig.presenter.setLocalVariables([("first_name", nil), ("balance", nil)])
        rig.presenter.report(setupCheck: nil, completion: nil)
        rig.presenter.report(setupCheck: nil, completion: nil)
        wait(5, "the new names", until: { rig.server.requests("v1/sdk/inapp/variables").count > before })
        spin(0.3)
        XCTAssertEqual(rig.server.requests("v1/sdk/inapp/variables").count, before + 1, "sent once while on its way")
        spin(1)
        rig.presenter.report(setupCheck: nil, completion: nil)
        spin(0.5)
        XCTAssertEqual(rig.server.requests("v1/sdk/inapp/variables").count, before + 1, "and not again once taken")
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

    func testAPlaceThatShowsItsMessagesAsACarouselFillsTheAppsValuesInEachSlide() throws {
        let rotating: [String: Any] = ["settings": ["rotating_places": ["home_top"], "limits": ["per_day": 10, "per_week": 10, "overlays_per_session": 1],
                                                    "default_language": "en"]]
        var first = Self.card()
        first["priority"] = "high"
        let messages = [first, TestManifest.card(TestIds.make("iam_", "X"))]
        /// The words of the first slide's heading.
        func heading(_ rig: Rig) throws -> String {
            wait(5, "the carousel", until: { rig.place.content is MsgCarouselView })
            let carousel = try XCTUnwrap(rig.place.content as? MsgCarouselView)
            XCTAssertEqual(carousel.pageCount, 2)
            let slide = try XCTUnwrap(carousel.scroll.subviews.compactMap { $0 as? MsgSurfaceView }.first)
            let box = slide.subviews.flatMap { [$0] + $0.subviews }.compactMap { $0 as? MsgBoxView }.first { $0.box.kind == .heading }
            return try XCTUnwrap(box?.accessibilityLabel)
        }
        let rig = rig(messages, extra: rotating) { presenter in
            presenter.setLocalVariables([("first_name", nil), ("balance", nil)])
            presenter.setValueSource { _, reply in reply(["first_name": "Ada", "balance": "12,400"]) }
        }
        let words = try heading(rig)
        XCTAssertTrue(words.contains("Ada") && words.contains("12,400"), words)
        XCTAssertFalse(words.contains("{{"), words)
        rig.presenter.runtime.hideAll()
        // An app that gives no values: each name's own fallback, never the name in braces
        let plain = self.rig(messages, extra: rotating)
        let fallbacks = try heading(plain)
        XCTAssertTrue(fallbacks.contains("Hi there, your balance"), fallbacks)
        XCTAssertFalse(fallbacks.contains("{{"), fallbacks)
    }

    func testAPairedPhonesPreviewPictureNeverHoldsARealValue() throws {
        // The module's own notes, kept for this test only: a draft that never comes says what happened instead
        MsgDebugLog.isEnabled = true
        MsgDebugLog.clear()
        addTeardownBlock { MsgDebugLog.isEnabled = false; MsgDebugLog.clear() }
        let stage = Stage(self)
        stage.services.gate.setRemote(.unknown)
        let server = FakeServer(), signer = TestSigner()
        let mark = String(repeating: "c", count: 64)
        server.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body([])))
        server.always("v1/sdk/inapp/pair", MsgHTTPResponse(status: 200))
        server.always("v1/sdk/inapp/previews", MsgHTTPResponse(status: 201))
        server.onRequest = { [weak server] request in
            guard request.path == "v1/sdk/inapp/pair", let phone = (request.json as? [String: Any])?["preview_id"] as? String else { return }
            var draft = Self.card()
            draft["preview"] = phone
            draft["fingerprint"] = mark
            server?.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body([draft]), etag: "W/\"2\""))
        }
        let presenter = MsgPresenter(runtime: stage.runtime, server: server, links: PresenterTests.FakeLinks(),
                                     stateRoot: stage.folder.appendingPathComponent("state"))
        presenter.assetFetcher = PresenterTests.FakeFetcher([])
        presenter.languageOverride = "en"
        presenter.events.flushDelay = 60
        presenter.setLocalVariables([("first_name", nil), ("balance", nil)])
        presenter.setValueSource { _, reply in reply(["first_name": "Ada", "balance": "12,400"]) }
        let place = MsgPlaceView(frame: CGRect(x: 0, y: 80, width: 390, height: 0))
        stage.root.view.addSubview(place)
        place.onHeightChange = { [weak place] height, _ in place?.frame.size.height = height }
        let slot = MsgSlot(key: "home_top")
        slot.place = place
        addTeardownBlock { @MainActor in presenter.runtime.hideAll() }
        presenter.start()
        presenter.register(slot)
        wait(5, "the manifest", until: { presenter.manifest != nil })
        var paired: Bool?
        presenter.pair("clikgate-pair:ABC123") { paired = $0 }
        wait(5, "pairing", until: { paired != nil })
        XCTAssertEqual(paired, true)
        presenter.fetch()
        wait(8, "the draft", until: { place.content != nil })
        if place.content == nil {
            XCTFail("no draft: requests \(server.requests.map { $0.path }), \(presenter.manifest?.entries.count ?? -1) messages, "
                    + "notes:\n" + MsgDebugLog.recent.joined(separator: "\n"))
        }
        // The person holding the phone reads their own values
        let surface = try XCTUnwrap(place.content as? MsgSurfaceView)
        let heading = try XCTUnwrap(surface.subviews.flatMap { [$0] + $0.subviews }.compactMap { $0 as? MsgBoxView }.first { $0.box.kind == .heading })
        XCTAssertTrue(heading.accessibilityLabel?.contains("Ada") == true)
        wait(15, "the preview's picture", until: { !server.requests("v1/sdk/inapp/previews").isEmpty })
        // The picture that went to Clikgate has the cover's grey over every pixel of the words that hold them
        let body = try XCTUnwrap(server.requests("v1/sdk/inapp/previews").first?.body)
        let start = try XCTUnwrap(body.range(of: Data([0x89, 0x50, 0x4E, 0x47]))).lowerBound
        let end = try XCTUnwrap(body.range(of: Data([0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]), in: start..<body.count)).upperBound
        let image = try XCTUnwrap(UIImage(data: body.subdata(in: start..<end)))
        let shown = UIImageView(image: image)
        shown.frame = CGRect(origin: .zero, size: surface.bounds.size)
        let sent = shown.bitmap()
        let covered = heading.convert(heading.bounds, to: surface)
        var y = covered.minY + 2
        while y < covered.maxY - 2 {
            var x = covered.minX + 2
            while x < covered.maxX - 2 {
                let p = pixel(sent, x: Int(x), y: Int(y))
                XCTAssertTrue(p.r == p.g && p.g == p.b && p.r > 100 && p.r < 160, "(\(x), \(y)): \(p)")
                x += 3
            }
            y += 3
        }
        // And nothing else the phone sent holds one
        let all = self.text(of: server, presenter)
        XCTAssertFalse(all.contains("Ada"))
        XCTAssertFalse(all.contains("12,400"))
        // No way to uncover them is offered, and none is kept
        XCTAssertEqual(MsgLiveLinks.question { _ in }.actions.count, 2)
    }

    private func text(of server: FakeServer, _ presenter: MsgPresenter) -> String {
        var out = ""
        for request in server.requests {
            out += request.path + String(describing: request.query) + String(describing: request.headers)
            if let json = request.json, let data = try? JSONSerialization.data(withJSONObject: json) { out += String(decoding: data, as: UTF8.self) }
            if let body = request.body { out += String(decoding: body, as: UTF8.self) }
        }
        if let data = try? JSONSerialization.data(withJSONObject: presenter.events.waiting) { out += String(decoding: data, as: UTF8.self) }
        return out
    }
}
