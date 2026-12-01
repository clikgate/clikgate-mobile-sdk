import UIKit
import XCTest
@testable import ClikgateMessages

/// "Preview on my phone": a paired phone sends the dashboard a picture of the previewed message alone, with its
/// checks and what the phone is; once per look, only when the dashboard is paired with the phone (a test build or
/// the store's app), and not again for a message changed since.
@MainActor
final class PhonePreviewTests: XCTestCase {
    private struct Rig {
        let stage: Stage
        let server: FakeServer
        let presenter: MsgPresenter
        let slot: MsgSlot
        let place: MsgPlaceView
    }

    private let fingerprint = String(repeating: "a", count: 64)
    private let previewId = TestIds.make("iam_", "P")
    private let path = "v1/sdk/inapp/previews"

    /// A draft previewed from the dashboard on this phone, which pairs: it shows in its place.
    private func previewed(preview: Bool = true, answer: MsgHTTPResponse = MsgHTTPResponse(status: 201),
                           beforeShown: ((Rig) -> Void)? = nil) -> Rig {
        let stage = Stage(self)
        stage.services.gate.setRemote(.unknown)
        let server = FakeServer(), signer = TestSigner()
        // Until the phone pairs, the draft is signed for another phone; from then on for the preview ID it sent
        let id = previewId, mark = fingerprint
        let card = TestManifest.card(id, extra: ["preview": preview, "fingerprint": mark])
        server.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body([card])))
        server.always("v1/sdk/inapp/pair", MsgHTTPResponse(status: 200))
        server.onRequest = { [weak server] request in
            guard request.path == "v1/sdk/inapp/pair", let phone = (request.json as? [String: Any])?["preview_id"] as? String else { return }
            let draft = TestManifest.card(id, extra: ["preview": preview ? phone as Any : false, "fingerprint": mark])
            server?.always("v1/sdk/inapp/manifest", signer.response(TestManifest.body([draft]), etag: "W/\"2\""))
        }
        server.always(path, answer)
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
        let rig = Rig(stage: stage, server: server, presenter: presenter, slot: slot, place: place)
        wait(5, "the manifest", until: { presenter.manifest != nil })
        var paired: Bool?
        presenter.pair("clikgate-pair:ABC123") { paired = $0 }
        wait(5, "pairing", until: { paired != nil })
        XCTAssertEqual(paired, true)
        beforeShown?(rig)
        wait(6, "the message", until: { slot.showing == self.previewId })
        return rig
    }

    /// The parts of a multipart form by name, and the boundary its content type names.
    private func form(_ request: FakeServer.Request) throws -> [String: Data] {
        let type = try XCTUnwrap(request.headers["Content-Type"])
        XCTAssertTrue(type.hasPrefix("multipart/form-data; boundary="), type)
        let boundary = Data(("--" + type.dropFirst("multipart/form-data; boundary=".count)).utf8)
        let body = try XCTUnwrap(request.body)
        XCTAssertTrue(body.starts(with: boundary), "the form starts with its boundary")
        XCTAssertTrue(body.suffix(boundary.count + 4) == boundary + Data("--\r\n".utf8), "and ends with it")
        var parts: [String: Data] = [:]
        var rest = body[...]
        while let start = rest.range(of: boundary) {
            rest = rest[start.upperBound...]
            guard let end = rest.range(of: Data("\r\n".utf8) + boundary), let split = rest.range(of: Data("\r\n\r\n".utf8)) else { break }
            let head = String(decoding: rest[rest.startIndex..<split.lowerBound], as: UTF8.self)
            let name = try XCTUnwrap(head.components(separatedBy: "name=\"").dropFirst().first?.components(separatedBy: "\"").first)
            parts[name] = Data(rest[split.upperBound..<end.lowerBound])
            rest = rest[end.lowerBound...].dropFirst(2)
        }
        return parts
    }

    private func details(_ request: FakeServer.Request) throws -> [String: Any] {
        let data = try XCTUnwrap(form(request)["details"])
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testAPreviewOnAPairedTestPhoneSendsAPictureOfTheMessageAloneWithItsChecksOnce() throws {
        let rig = previewed()
        let started = Date()
        wait(10, "the phone preview", until: { !rig.server.requests(self.path).isEmpty })
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.5, "once the message has settled, not at once")
        let sent = try XCTUnwrap(rig.server.requests(path).first)
        XCTAssertEqual(sent.method, "POST")
        let parts = try form(sent)
        XCTAssertEqual(Set(parts.keys), ["details", "picture"])
        let details = try details(sent)
        // Only what the API reads, nothing else
        XCTAssertEqual(Set(details.keys), ["message_id", "fingerprint", "framework", "device", "checks"])
        XCTAssertEqual(details["message_id"] as? String, previewId)
        XCTAssertEqual(details["fingerprint"] as? String, fingerprint)
        XCTAssertEqual(details["framework"] as? String, "ios")
        let device = try XCTUnwrap(details["device"] as? [String: Any])
        XCTAssertEqual(Set(device.keys), ["model", "os_version", "screen_width", "appearance", "text_scale", "language"])
        XCTAssertEqual(device["screen_width"] as? Int, Int(min(max(rig.place.window?.bounds.width ?? 0, 200), 3_000).rounded()))
        XCTAssertEqual(device["appearance"] as? String, "light")
        XCTAssertEqual(device["language"] as? String, "en")
        XCTAssertEqual(device["os_version"] as? String, UIDevice.current.systemVersion)
        let model = try XCTUnwrap(device["model"] as? String)
        XCTAssertNotNil(model.range(of: "^[\\w .,()+/-]{1,80}$", options: .regularExpression), "the API's shape: \(model)")
        let scale = try XCTUnwrap(device["text_scale"] as? Double)
        XCTAssertTrue((0.5...4).contains(scale))
        XCTAssertEqual(details["checks"] as? [String: Bool], ["fits": true, "text_not_cut_off": true, "images_loaded": true])
        // A PNG of the message itself, at the screen's sharpness
        let png = try XCTUnwrap(parts["picture"])
        XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47], "a PNG")
        let image = try XCTUnwrap(UIImage(data: png))
        let content = try XCTUnwrap(rig.place.content)
        XCTAssertEqual(image.size.width * image.scale, content.bounds.width * UIScreen.main.scale, accuracy: 1.5)
        XCTAssertEqual(image.size.height * image.scale, content.bounds.height * UIScreen.main.scale, accuracy: 1.5)
        // Drawn again in the same look: not sent twice
        rig.presenter.update(rig.slot, force: true)
        spin(1.5)
        XCTAssertEqual(rig.server.requests(path).count, 1)
    }

    func testAPreviewInAnAppMadeWithAnotherFrameworkSaysWhichOneDrewIt() throws {
        addTeardownBlock { MsgAddOn.wrapper.value = [] }
        MsgAddOn.wrapper.value = ["react-native/3.0.0", "2.1.8", "react_native"]
        let rig = previewed()
        wait(8, "the picture sent", until: { !rig.server.requests(self.path).isEmpty })
        let details = try details(try XCTUnwrap(rig.server.requests(path).first))
        XCTAssertEqual(details["framework"] as? String, "react_native")
    }

    func testANewLookOfThePreviewIsSentToo() throws {
        let rig = previewed()
        wait(10, "the first phone preview", until: { !rig.server.requests(self.path).isEmpty })
        var theme = rig.presenter.theme
        theme.appearance = .dark
        rig.presenter.theme = theme
        wait(10, "the preview in dark colours", until: { rig.server.requests(self.path).count == 2 })
        let device = try XCTUnwrap(try details(rig.server.requests(path)[1])["device"] as? [String: Any])
        XCTAssertEqual(device["appearance"] as? String, "dark")
        spin(1.5)
        XCTAssertEqual(rig.server.requests(path).count, 2, "each look once")
    }

    func testAPreviewOfAMessageChangedSinceIsOutOfDateAndTheManifestIsAskedAgain() throws {
        let rig = previewed(answer: MsgHTTPResponse(status: 409, body: Data(#"{"error":{"code":"preview_out_of_date"}}"#.utf8)))
        // Counted while the message settles, before its picture goes
        let calls = rig.server.requests("v1/sdk/inapp/manifest").count
        wait(10, "the phone preview", until: { !rig.server.requests(self.path).isEmpty })
        wait(5, "the manifest asked again", until: { rig.server.requests("v1/sdk/inapp/manifest").count > calls })
        // Drawn again in another look: nothing more is sent with the fingerprint the server called out of date
        var theme = rig.presenter.theme
        theme.appearance = .dark
        rig.presenter.theme = theme
        spin(2.5)
        XCTAssertEqual(rig.server.requests(path).count, 1)
    }

    func testAPhoneTheServerRefusesSendsNoMorePreviewsThisLaunch() throws {
        let rig = previewed(answer: MsgHTTPResponse(status: 403, body: Data(#"{"error":{"code":"device_not_paired"}}"#.utf8)))
        wait(10, "the phone preview", until: { !rig.server.requests(self.path).isEmpty })
        var theme = rig.presenter.theme
        theme.appearance = .dark
        rig.presenter.theme = theme
        spin(2.5)
        XCTAssertEqual(rig.server.requests(path).count, 1)
    }

    func testAPreviewThatCouldNotBeSentGoesAtItsNextDrawing() throws {
        let rig = previewed(answer: MsgHTTPResponse(status: 500))
        wait(10, "the phone preview", until: { !rig.server.requests(self.path).isEmpty })
        spin(0.3)
        rig.server.always(path, MsgHTTPResponse(status: 201))
        rig.presenter.update(rig.slot, force: true)
        wait(10, "the same look again", until: { rig.server.requests(self.path).count == 2 })
    }

    func testNoPictureIsSentForAMessageThatIsNotAPreview() {
        let rig = previewed(preview: false)
        spin(2)
        XCTAssertTrue(rig.server.requests(path).isEmpty, "a published message on a paired test phone")
    }

    /// The upload asked for a preview as it shows in a place, on a phone with a live or a test key that the
    /// dashboard is paired with or not: the calls it made.
    private func uploads(live: Bool, paired: Bool) throws -> [FakeServer.Request] {
        let stage = Stage(self)
        stage.storeImage()
        let server = FakeServer()
        server.modeName = live ? "live-abc123" : "test-abc123"
        server.always(path, MsgHTTPResponse(status: 201))
        let presenter = MsgPresenter(runtime: stage.runtime, server: server, links: PresenterTests.FakeLinks(),
                                     stateRoot: stage.folder.appendingPathComponent("state"))
        let place = MsgPlaceView(frame: CGRect(x: 16, y: 80, width: 358, height: 0))
        stage.root.view.addSubview(place)
        place.onHeightChange = { [weak place] height, _ in place?.frame.size.height = height }
        let prepared = try XCTUnwrap(stage.prepare(self, stage.cardContent(), format: "inline_card", width: 358))
        XCTAssertTrue(stage.runtime.show(prepared, in: place, animated: false))
        let entry = try XCTUnwrap(TestManifest.parsed([TestManifest.card(previewId, extra: ["preview": true, "fingerprint": fingerprint])],
                                                      signing: TestSigner().signing(paired: true)).entries.first)
        XCTAssertTrue(entry.isPreview)
        stage.services.signing.use(file: stage.folder.appendingPathComponent("signing.json"), test: !live)
        stage.services.signing.setPaired(paired)
        presenter.askPreview(entry, try XCTUnwrap(place.content), prepared, language: "en")
        spin(2.5)
        return server.requests(path)
    }

    func testAPairedPhoneSendsItsPictureWhateverItsKey() throws {
        // The store's app (a live key) as much as a test build
        for live in [true, false] {
            let sent = try uploads(live: live, paired: true)
            XCTAssertEqual(sent.count, 1, "live \(live)")
            let details = try details(try XCTUnwrap(sent.first))
            XCTAssertEqual(details["fingerprint"] as? String, fingerprint)
            XCTAssertEqual(Array(try XCTUnwrap(form(try XCTUnwrap(sent.first))["picture"]).prefix(4)), [0x89, 0x50, 0x4E, 0x47], "live \(live)")
        }
    }

    func testAPhoneNobodyPairedSendsNoPicture() throws {
        for live in [true, false] { XCTAssertTrue(try uploads(live: live, paired: false).isEmpty, "live \(live)") }
    }

    // MARK: The SDK's own words

    func testTheSDKsOwnWordsAreInTheSameSixLanguagesAsOnAndroid() {
        let expected: [String: [String]] = [
            "fr": ["Fermer", "Diapositive", "sur", "Aperçu"], "ha": ["Rufe", "Shafi", "cikin", "Samfoti"],
            "ig": ["Mechie", "Ihe ngosi", "n'ime", "Nlele"], "yo": ["Padé", "Àwòrán", "nínú", "Àwòtẹ́lẹ̀"],
            "pcm": ["Close am", "Slide", "for", "Preview"],
        ]
        for (language, words) in expected {
            XCTAssertEqual((1...4).map { MsgLanguages.word($0, in: language) }, words, language)
            XCTAssertEqual(MsgLanguages.word(2, in: language + "-NG"), words[1], "a regional variant: \(language)")
        }
        for language in ["en", "en-GB", "de", "zz"] {
            XCTAssertNil(MsgLanguages.word(1, in: language), "English and the rest: \(language)")
        }
        // In English (the app's language here)
        XCTAssertEqual(MsgCarouselIndicator.slideLabel(page: 1, count: 4), "Slide 2 of 4")
        XCTAssertEqual(MsgPreviewMark().accessibilityLabel, "Preview")
        XCTAssertEqual(MsgPreviewMark().text, "Preview")
    }
}
