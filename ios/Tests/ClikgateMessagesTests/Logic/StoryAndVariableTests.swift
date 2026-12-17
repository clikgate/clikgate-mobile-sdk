import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// Stories as they are signed and read, the app's own variables as a message names them, Clikgate's values in
/// double braces, the device condition and the seen state.
final class StoryAndVariableTests: XCTestCase {
    static func part(_ id: String, seconds: Any? = nil, buttons: Int = 1, extra: [String: Any] = [:]) -> [String: Any] {
        var children: [[String: Any]] = [["id": "h_" + id, "type": "heading", "text": "t_title"]]
        for index in 0..<buttons {
            children.append(["id": "b\(index)_" + id, "type": "button", "text": "t_go", "action": ["type": "deep_link", "path": "/offers"]])
        }
        var part: [String: Any] = ["id": id, "design_mode": "custom",
                                   "root": ["id": "r_" + id, "type": "container", "style": ["background": "#102030", "padding": 16], "children": children]]
        if let seconds = seconds { part["duration_seconds"] = seconds }
        for (key, value) in extra { part[key] = value }
        return part
    }

    static func story(_ parts: [[String: Any]] = [part("a"), part("b")], thumbnail: Any? = nil, extra: [String: Any] = [:]) -> [String: Any] {
        var about: [String: Any] = ["label": "t_label"]
        if let thumbnail = thumbnail { about["thumbnail"] = thumbnail }
        var content: [String: Any] = ["schema_version": 2, "story": about, "parts": parts]
        for (key, value) in extra { content[key] = value }
        return content
    }

    /// A story message as the manifest lists it, in place `home_stories`.
    static func message(_ name: String = "S", content: [String: Any] = story(), extra: [String: Any] = [:]) -> [String: Any] {
        var message = TestManifest.card(TestIds.make("iam_", name), place: "home_stories", format: "story", content: content)
        message["schema_version"] = 2
        message["translations"] = ["en": ["t_title": "Fund your wallet", "t_go": "Fund now", "t_label": "Offers"]]
        for (key, value) in extra { message[key] = value }
        return message
    }

    private func refused(_ content: [String: Any], _ reason: MsgSkipReason, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try MsgStoryParser.read(content), file: file, line: line) { error in
            XCTAssertEqual(error as? MsgSkipReason, reason, file: file, line: line)
        }
    }

    // MARK: Reading

    func testAStoryIsReadWithItsLabelPartsTimesAndColours() throws {
        let (story, whole) = try MsgStoryParser.read(Self.story([Self.part("a", seconds: 7, extra: ["background": "#FF0000"]), Self.part("b")]))
        XCTAssertEqual(story.labelId, "t_label")
        XCTAssertEqual(story.parts.map(\.id), ["a", "b"])
        XCTAssertEqual(story.parts.map(\.milliseconds), [7_000, 0], "no time: the player's usual five seconds")
        let red = try XCTUnwrap(story.parts[0].layout.background)
        XCTAssertEqual([red.red, red.green, red.blue], [255, 0, 0])
        XCTAssertNil(story.parts[1].layout.background)
        XCTAssertEqual(story.parts[0].layout.format, .fullScreen)
        XCTAssertEqual(whole.schemaVersion, 2)
        XCTAssertEqual(whole.actions.count, 2, "every part's button goes through the action check")
        XCTAssertTrue(whole.textIds.contains("t_title"))
    }

    func testAThumbnailIsAPictureOrOneOfTheStorysOwnParts() throws {
        let asset = TestIds.make("ias_", "T")
        let (own, whole) = try MsgStoryParser.read(Self.story(thumbnail: ["asset_id": asset]))
        XCTAssertEqual(own.thumbnail, asset)
        XCTAssertTrue(whole.assetIds.contains(asset), "the circle's picture is downloaded and checked like the parts'")
        let picture = TestIds.make("ias_", "P")
        var b = Self.part("b")
        b["root"] = ["id": "r_b", "type": "container", "children": [["id": "img", "type": "image", "asset_id": picture, "alt": "t_title"]]]
        let (fromPart, _) = try MsgStoryParser.read(Self.story([Self.part("a"), b], thumbnail: ["part": "b"]))
        XCTAssertEqual(fromPart.thumbnail, picture)
        let (none, _) = try MsgStoryParser.read(Self.story())
        XCTAssertNil(none.thumbnail, "no picture: the circle shows the label's first letter")
        refused(Self.story(thumbnail: ["part": "zz"]), .invalidLayout)
        refused(Self.story(thumbnail: ["asset_id": asset, "part": "a"]), .invalidLayout)
    }

    func testAnythingUnknownOrOutsideTheLimitsRefusesTheWholeStory() {
        refused(Self.story(extra: ["video": true]), .unknownField)
        refused(Self.story([Self.part("a", extra: ["video_url": "https://x"])]), .unknownField)
        refused(Self.story([]), .invalidLayout)
        refused(Self.story((0..<11).map { Self.part("p\($0)") }), .limitExceeded)
        refused(Self.story([Self.part("a", seconds: 2)]), .invalidLayout)
        refused(Self.story([Self.part("a", seconds: 16)]), .invalidLayout)
        refused(Self.story([Self.part("a", seconds: 4.5)]), .invalidLayout)
        refused(Self.story([Self.part("a"), Self.part("a")]), .invalidLayout)
        refused(Self.story([Self.part("a", extra: ["background": "red"])]), .invalidLayout)
        var old = Self.story()
        old["schema_version"] = 1
        refused(old, .schemaVersionUnsupported)
    }

    func testAPartHasOneButtonAtMostAndTenPartsAreAllowed() throws {
        refused(Self.story([Self.part("a", buttons: 2)]), .limitExceeded)
        let (story, _) = try MsgStoryParser.read(Self.story((0..<10).map { Self.part("p\($0)", seconds: 3) }))
        XCTAssertEqual(story.parts.count, 10)
    }

    // MARK: Signed whole

    func testAStoryIsShownOnlyWhenTheSignatureCoversEveryPart() throws {
        let manifest = try TestManifest.parsed([Self.message()])
        let entry = try XCTUnwrap(manifest.entries.first)
        XCTAssertEqual(entry.story?.parts.count, 2)
        XCTAssertNil(entry.ref.placeKey, "a story shows over the screen: its circles' place isn't its own")
        XCTAssertEqual(entry.placeKey, "home_stories")

        // Anything of the second part changed after signing: the whole story is left out
        let signer = TestSigner()
        var listed = signer.entry(Self.message())
        let signed = try XCTUnwrap(listed["signed"] as? String)
        XCTAssertTrue(signed.contains("/offers"))
        listed["signed"] = signed.replacingOccurrences(of: "\"b0_b\"", with: "\"b9_b\"")
        let tampered = try MsgManifest.parse(signer.body(TestManifest.body([listed])), signing: signer.signing())
        XCTAssertTrue(tampered.entries.isEmpty)
        XCTAssertEqual(tampered.skipped.first?.1, .signatureInvalid)
    }

    // MARK: The app's own variables

    func testTheAppsNamesAndFallbacksComeFromTheSignedMessage() throws {
        var card = TestManifest.card()
        card["variables"] = ["first_name": ["source": "app", "fallback": "there"], "balance": ["source": "app"],
                             "rate": ["source": "server", "fallback": "1"], "9bad": ["source": "app"]]
        let manifest = try TestManifest.parsed([card], extra: ["settings": ["variable_max_length": 12]])
        let entry = try XCTUnwrap(manifest.entries.first)
        XCTAssertEqual(entry.local.names, ["balance", "first_name"])
        XCTAssertEqual(entry.local.fallbacks, ["first_name": "there"])
        XCTAssertEqual(entry.local.limit, 12)
        XCTAssertEqual(try TestManifest.parsed([TestManifest.card()]).entries.first?.local.names, [], "a message naming none asks the app for nothing")
    }

    func testClikgatesValuesInDoubleBracesTakeTheValueThenTheUsesFallbackThenTheMessages() throws {
        let given = ["campaign_name": "\u{2068}Black Friday\u{2069}", "partner_display_name": ""]
        XCTAssertEqual(try MsgLanguages.fill("Hi {{campaign_name}}!", values: given, listed: nil), "Hi \u{2068}Black Friday\u{2069}!")
        XCTAssertEqual(try MsgLanguages.fill("By {{ partner_display_name | us }}", values: given, listed: nil), "By  us ")
        let listed: [String: Any] = ["partner_display_name": ["source": "clikgate", "fallback": "our partner"]]
        XCTAssertEqual(try MsgLanguages.fill("By {{partner_display_name}}", values: given, listed: listed), "By our partner")
        XCTAssertThrowsError(try MsgLanguages.fill("By {{partner_display_name}}", values: given, listed: nil), "no value, no fallback: not shown")
        // The app's own names stay for the phone; single braces still work; a value is never read again
        XCTAssertEqual(try MsgLanguages.fill("{{first_name|there}}, {campaign_name}", values: given, listed: nil),
                       "{{first_name|there}}, \u{2068}Black Friday\u{2069}")
        let tricky = ["campaign_name": "\u{2068}{campaign_name}\u{2069}"]
        XCTAssertEqual(try MsgLanguages.fill("{{campaign_name}}", values: tricky, listed: nil), "\u{2068}{campaign_name}\u{2069}")
    }

    func testAUseIsReadWithItsNameAndItsOwnFallback() {
        let text = Array("a {{ first_name | friend }} b".unicodeScalars)
        let use = MsgVariables.use(text, at: 2)
        XCTAssertEqual(use?.name, "first_name")
        XCTAssertEqual(use?.own, " friend ")
        XCTAssertEqual(use?.end, text.count - 2)
        XCTAssertNil(MsgVariables.use(Array("{{a{b}}".unicodeScalars), at: 0))
        XCTAssertNil(MsgVariables.use(Array("{{name}".unicodeScalars), at: 0))
    }

    // MARK: Phones and tablets

    func testATabletIsAScreenWhoseShorterSideIsAtLeast600Points() {
        XCTAssertEqual(MsgVariables.deviceType(width: 390, height: 844), "phone")
        XCTAssertEqual(MsgVariables.deviceType(width: 932, height: 430), "phone")
        XCTAssertEqual(MsgVariables.deviceType(width: 744, height: 1_133), "tablet")
        XCTAssertEqual(MsgVariables.deviceType(width: 1_366, height: 600), "tablet")
    }

    func testADeviceConditionPicksPhonesOrTablets() {
        let tablets = MsgConditions(matchAll: true, items: [MsgCondition(type: "device", values: ["tablet"])])
        XCTAssertTrue(MsgRules.conditionsAllow(tablets, appVersion: "1.0", appLanguage: "en", phoneLanguage: "en", device: "tablet"))
        XCTAssertFalse(MsgRules.conditionsAllow(tablets, appVersion: "1.0", appLanguage: "en", phoneLanguage: "en", device: "phone"))
        let notTablets = MsgConditions(matchAll: true, items: [MsgCondition(type: "device", values: ["tablet"], negate: true)])
        XCTAssertTrue(MsgRules.conditionsAllow(notTablets, appVersion: "1.0", appLanguage: "en", phoneLanguage: "en", device: "phone"))
    }

    // MARK: Seen

    func testASeenStoryIsKeptByIdAndVersionAcrossLaunches() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("cg-ledger-\(UUID().uuidString).json")
        let ledger = MsgLedger(file: file)
        ledger.load()
        ledger.saw("iam_x:1")
        ledger.save()
        let again = MsgLedger(file: file)
        again.load()
        XCTAssertTrue(again.hasSeen("iam_x:1"))
        XCTAssertFalse(again.hasSeen("iam_x:2"), "a new version is new again")
        for index in 0..<210 { again.saw("iam_\(index):1") }
        XCTAssertFalse(again.hasSeen("iam_x:1"), "200 at most, the oldest out")
        XCTAssertTrue(again.hasSeen("iam_209:1"))
    }
}
