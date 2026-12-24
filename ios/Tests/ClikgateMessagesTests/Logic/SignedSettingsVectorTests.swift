import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The shared vectors of the signed settings and of withdrawal notices (`shared/signing/settings.json`,
/// `withdrawals.json` and `manifests.json`, the same files every app SDK and every server SDK is held to), read from
/// the repository as they are.
///
/// On iOS the signed settings decide the limits (a day, a week, pop-ups in a session) and whether the built-in
/// quiet words apply, with the quiet words on top. The list of quiet screens and the list of web domains are
/// **not** taken from the signed settings in this release: both are the unsigned ones, as before. What the
/// vectors say about those two is listed once, in ``notOnIOS``, and held to the unsigned lists here.
final class SignedSettingsVectorTests: XCTestCase {
    /// The vector cases that say something this release of the iOS SDK doesn't do, each with its file and group:
    ///
    /// - `settings.json/cases`: the settings in force name quiet screens or web domains that come from the signed
    ///   settings (or web domains narrowed by them). Everything else of these cases is checked (the result, the
    ///   limits, the built-in quiet words, the quiet words on top, what the phone remembers and keeps); their
    ///   quiet screens and web domains are checked to be the unsigned ones.
    /// - `settings.json/invalid_documents`: the only thing wrong is inside the list of quiet screens, of quiet
    ///   words or of web domains (how many entries, or what one entry is). The phone checks that each is a list
    ///   (web domains: a list or `null`) and leaves its entries to the organisation's signer, which refuses them
    ///   before it signs. These documents are checked to be accepted, so the list stays what the code does.
    static let notOnIOS: [String: [String]] = [
        "settings.json/cases": [
            "accepted.first_settings",
            "accepted.quiet_defaults_off",
            "accepted.the_same_version_again",
            "accepted.a_newer_version",
            "accepted.one_second_before_the_end",
            "accepted.main_key_revoked_backup_signature_counts",
            "accepted.test_settings_in_a_test_app",
            "accepted.p256",
            "accepted.signature_is_the_eighth",
            "kept.an_older_version",
            "kept.nothing_signed_arrives",
            "kept.the_text_was_changed",
            "floor.the_held_settings_ended",
            "floor.the_held_settings_end_this_second",
            "floor.the_held_settings_ended_and_no_unsigned_list",
            "floor.ended_settings_arrive_again",
        ],
        "settings.json/invalid_documents": [
            "two_hundred_and_one_quiet_screens",
            "a_quiet_screen_that_is_empty",
            "a_quiet_screen_of_a_hundred_and_one_characters",
            "a_quiet_screen_of_a_hundred_and_one_code_points",
            "a_quiet_screen_with_a_line_break",
            "a_quiet_screen_that_is_a_number",
            "fifty_one_quiet_words",
            "a_quiet_word_with_a_capital",
            "a_quiet_word_of_forty_one_characters",
            "a_quiet_word_that_is_empty",
            "a_quiet_word_with_a_tab",
            "two_hundred_and_one_web_domains",
            "a_web_domain_in_capitals",
            "a_web_domain_with_a_wildcard",
            "a_web_domain_that_is_an_address",
            "a_web_domain_of_one_label",
            "a_web_domain_not_in_punycode",
        ],
    ]

    private static let builtIn = ["login", "pin", "otp", "password", "payment"]
    private static let settingsKept = MsgSigning.settingsKept

    private static let folder: URL = {
        // ios/Tests/ClikgateMessagesTests/Logic/SignedSettingsVectorTests.swift -> the repository's root
        var url = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("shared/signing", isDirectory: true)
    }()

    private func vectors(_ name: String) throws -> [String: Any] {
        let file = Self.folder.appendingPathComponent(name + ".json")
        return try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any], file.path)
    }

    private func list(_ vectors: [String: Any], _ name: String) throws -> [[String: Any]] {
        try XCTUnwrap(vectors[name] as? [[String: Any]], name)
    }

    private func at(_ seconds: Any?) -> Date {
        Date(timeIntervalSince1970: (seconds as? NSNumber)?.doubleValue ?? 1_796_083_260)
    }

    /// The app of a vector (an Android app called com.payease.app, as the vectors' messages are for), with what it
    /// remembers and holds so far.
    private func app(keys: Any?, mode: Any?, state: [String: Any]? = nil, file: URL) throws -> MsgSigning {
        let signing = MsgSigning(identifier: "com.payease.app", isAndroid: true)
        signing.setKeys(try XCTUnwrap(keys as? [String]))
        var kept: [String: Any] = [:]
        for id in state?["revoked_key_ids"] as? [String] ?? [] { kept["#" + id] = true }
        for (id, version) in state?["versions"] as? [String: Any] ?? [:] { kept[id] = version }
        if let held = (state?["held"] ?? state?["signed_settings"]) as? [String: Any] { kept[Self.settingsKept] = held }
        if !kept.isEmpty { try JSONSerialization.data(withJSONObject: kept).write(to: file) }
        signing.use(file: file, test: mode as? String == "test")
        return signing
    }

    /// The form a phone holds signed settings in: their signed text and the first eight signatures that have a
    /// signature's shape, each as its two texts. (The vectors give what arrived.)
    private static func heldForm(_ arrived: Any?, by signing: MsgSigning) -> NSDictionary? {
        guard let entry = arrived as? [String: Any], let text = entry["signed"] as? String else { return nil }
        var signatures: [[String: String]] = []
        for raw in entry["signatures"] as? [Any] ?? [] where signatures.count < 8 {
            let signature = raw as? [String: Any]
            if let id = signature?["kid"] as? String, let made = signature?["sig"] as? String,
               id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil,
               MsgSigning.signature(made) != nil { signatures.append(["kid": id, "sig": made]) }
        }
        return ["signed": text, "signatures": signatures] as NSDictionary
    }

    /// What the app remembers, as it wrote it: the revoked keys, the newest versions and the signed settings it holds.
    private func remembered(_ signing: MsgSigning, _ file: URL) throws -> (revoked: [String], versions: [String: Int], held: NSDictionary?) {
        XCTAssertTrue(signing.save())
        guard FileManager.default.fileExists(atPath: file.path) else { return ([], [:], nil) }
        let kept = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var revoked: [String] = [], versions: [String: Int] = [:]
        // (`#` alone, and `#+`, is where the phone's pairing is kept, for the app of a vector, which has no SDK key)
        for (name, value) in kept where name != "#" && name != "#+" && name != Self.settingsKept {
            if name.hasPrefix("#") { revoked.append(String(name.dropFirst())) } else { versions[name] = (value as? NSNumber)?.intValue }
        }
        return (revoked.sorted(), versions, kept[Self.settingsKept] as? NSDictionary)
    }

    /// A manifest with nothing in it but the unsigned settings of a vector and the signed settings that arrive.
    private func manifest(unsigned: [String: Any]?, signed: Any?) throws -> Data {
        var settings: [String: Any] = ["quiet": ["screens": unsigned?["quiet_screens"] ?? [String](), "words": unsigned?["quiet_words"] ?? [String]()]]
        if let limits = unsigned?["limits"] as? [String: Any] { settings["limits"] = limits }
        if let domains = unsigned?["web_domains"] as? [String] { settings["action_policy"] = ["allowed_web_domains": domains] }
        var body: [String: Any] = ["schema_version": MsgLimits.manifestSchemaVersion, "active": true, "settings": settings, "messages": [Any]()]
        if let signed = signed, !(signed is NSNull) { body["signed_settings"] = signed }
        return try JSONSerialization.data(withJSONObject: body)
    }

    // MARK: settings.json

    func testEveryCaseOfTheSettingsVectorsGivesTheSettingsInForceTheySay() throws {
        let cases = try list(try vectors("settings"), "cases")
        XCTAssertGreaterThanOrEqual(cases.count, 38)
        let apart = Self.notOnIOS["settings.json/cases"] ?? []
        let folder = TestFiles.folder(self)
        var checkedWhole = 0, checkedApart = 0
        for (index, item) in cases.enumerated() {
            let name = item["name"] as? String ?? "?"
            let trust = try XCTUnwrap(item["app"] as? [String: Any], name), file = folder.appendingPathComponent("case-\(index).json")
            let signing = try app(keys: trust["signing_keys"], mode: trust["mode"], state: item["state"] as? [String: Any], file: file)
            let now = at(item["now"]), unsigned = item["unsigned"] as? [String: Any]
            let read = try MsgManifest.parse(try manifest(unsigned: unsigned, signed: item["signed_settings"]), signing: signing, now: now)
            let force = try XCTUnwrap(item["in_force"] as? [String: Any], name), limits = try XCTUnwrap(force["limits"] as? [String: Int], name)

            // The limits, and whether the built-in quiet words apply, with the words on top
            XCTAssertEqual(read.settings.perDay, limits["per_day"], name)
            XCTAssertEqual(read.settings.perWeek, limits["per_week"], name)
            XCTAssertEqual(read.settings.overlaysPerSession, limits["overlays_per_session"], name)
            let defaults = try XCTUnwrap(force["quiet_defaults"] as? Bool, name)
            let onTop = try XCTUnwrap(force["quiet_words"] as? [String], name)
            XCTAssertEqual(read.settings.quietWords, (defaults ? Self.builtIn : []) + onTop, name)
            // (With the built-in words off, a screen named after one is quiet again once the signed settings have
            // ended, by the phone's own clock: that is checked beside the vectors, whose times are fixed)
            if defaults { XCTAssertTrue(MsgRules.isQuiet("Login", settings: read.settings), name) }

            // The quiet screens and the web domains: the vectors', but for the cases listed, where they are the unsigned ones
            let screens = unsigned?["quiet_screens"] as? [String] ?? [], domains = unsigned?["web_domains"] as? [String]
            XCTAssertEqual(read.settings.quietScreens, screens, name)
            XCTAssertEqual(read.settings.allowedWebDomains, domains, name)
            let same = (force["quiet_screens"] as? [String] ?? []).sorted() == screens.sorted() && force["web_domains"] as? [String] == domains
            XCTAssertEqual(same, !apart.contains(name), "\(name): listed in notOnIOS exactly when the vector differs from the unsigned lists")
            if same { checkedWhole += 1 } else { checkedApart += 1 }

            // What taking them in answered: the key that signed them and their version, or nothing
            if let result = item["result"] as? [String: Any] {
                let again = try app(keys: trust["signing_keys"], mode: trust["mode"], state: item["state"] as? [String: Any],
                                    file: folder.appendingPathComponent("again-\(index).json"))
                let got = again.check(item["signed_settings"] as? [String: Any], showNow: nil, now: now, notice: 3)
                XCTAssertEqual(got.signed != nil, result["ok"] as? Bool, name)
                if got.signed != nil {
                    XCTAssertEqual(again.lastKeyId, result["key_id"] as? String, name)
                    XCTAssertEqual(got.signed?["version"] as? Int, result["version"] as? Int, name)
                }
            }

            // What the phone remembers and holds afterwards
            let after = try remembered(signing, file), meant = try XCTUnwrap(item["state_after"] as? [String: Any], name)
            XCTAssertEqual(after.versions, meant["versions"] as? [String: Int] ?? [:], name)
            XCTAssertEqual(after.held, Self.heldForm(meant["held"], by: signing), name)
        }
        XCTAssertEqual(checkedApart, apart.count)
        XCTAssertGreaterThanOrEqual(checkedWhole, 22)
    }

    func testAMessagesOwnLimitOnlyNarrowsTheOrganisations() throws {
        let cases = try list(try vectors("settings"), "message_limits")
        XCTAssertGreaterThanOrEqual(cases.count, 7)
        let folder = TestFiles.folder(self), now = Date()
        for (index, item) in cases.enumerated() {
            let organisation = try XCTUnwrap(item["organisation"] as? Int), limit = try XCTUnwrap(item["limit"] as? Int)
            // Once as the limit of a day (counted over the last day), once as the limit of a week (two days ago)
            for (name, ago, reason) in [("per_day", 3_600.0, "daily_limit_reached"), ("per_week", 172_800.0, "weekly_limit_reached")] {
                var limits: [String: Any] = ["per_day": 50, "per_week": 200, "overlays_per_session": 1]
                limits[name] = organisation
                var own: [String: Any] = [:]
                if let value = item["own"] as? Int { own = ["limits": [name: value]] }
                let manifest = try TestManifest.parsed([TestManifest.card(TestIds.make("iam_", "A")), TestManifest.card(TestIds.make("iam_", "B"), extra: own)],
                                                       extra: ["settings": ["limits": limits]])
                let a = manifest.entries[0], b = manifest.entries[1]
                let ledger = MsgLedger(file: folder.appendingPathComponent("ledger-\(index)-\(name).json"))
                ledger.load()
                for view in 0..<limit - 1 { ledger.recordView(a.id, at: now.addingTimeInterval(-ago - Double(view))) }
                XCTAssertNil(ledger.block(b, settings: manifest.settings, now: now, overlay: false), "\(item): one under the \(name) limit")
                ledger.recordView(a.id, at: now.addingTimeInterval(-ago))
                XCTAssertEqual(ledger.block(b, settings: manifest.settings, now: now, overlay: false), reason, "\(item)")
            }
        }
    }

    func testASignedTextIsTakenAsSettingsOnlyInTheShapeOfASettingsDocument() throws {
        let vectors = try vectors("settings"), signer = TestSigner(), folder = TestFiles.folder(self)
        var count = 0
        func taken(_ text: String, mode: String, now: Double) throws -> Bool {
            count += 1
            let signing = try app(keys: signer.keys, mode: mode, file: folder.appendingPathComponent("document-\(count).json"))
            let key = mode == "test" ? signer.test : signer.live
            let entry: [String: Any] = ["signed": text, "signatures": [key.signed(Data(text.utf8), purpose: "inapp-settings")]]
            return signing.check(entry, showNow: nil, now: Date(timeIntervalSince1970: now), notice: 3).signed != nil
        }

        let good = try list(vectors, "documents")
        XCTAssertGreaterThanOrEqual(good.count, 12)
        for item in good {
            let name = item["name"] as? String ?? "?", text = try XCTUnwrap(item["text"] as? String)
            XCTAssertEqual(MsgDigest.sha256Hex(Data(text.utf8)), item["sha256"] as? String, name)
            let document = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], name)
            let mode = try XCTUnwrap(document["mode"] as? String, name), end = try XCTUnwrap((document["not_after"] as? NSNumber)?.doubleValue, name)
            // One second before its end, in an app of its mode; at its end, and in an app of the other mode, never
            XCTAssertTrue(try taken(text, mode: mode, now: end - 1), name)
            XCTAssertFalse(try taken(text, mode: mode, now: end), name)
            XCTAssertFalse(try taken(text, mode: mode == "test" ? "live" : "test", now: end - 1), name)
        }

        let bad = try list(vectors, "invalid_documents"), entries = Self.notOnIOS["settings.json/invalid_documents"] ?? []
        XCTAssertGreaterThanOrEqual(bad.count, 54)
        var refused = 0, left = 0
        for item in bad {
            // The app checks the bytes it was given, whatever their form: a text that only isn't written the
            // canonical way is its signer's to refuse
            if (item["problem"] as? [String: Any])?["code"] as? String == "not_canonical" { continue }
            let name = item["name"] as? String ?? "?", text = try XCTUnwrap(item["text"] as? String)
            // Signed with the organisation's own key all the same: it is the shape that is wrong
            for mode in ["live", "test"] {
                let accepted = try taken(text, mode: mode, now: 1_796_083_260)
                if entries.contains(name) {
                    // (What is wrong is an entry of a list this phone leaves to the signer: a Live document all of them)
                    if mode == "live" { XCTAssertTrue(accepted, "\(name): listed in notOnIOS") }
                } else {
                    XCTAssertFalse(accepted, "\(name) in a \(mode) app")
                }
            }
            if entries.contains(name) { left += 1 } else { refused += 1 }
        }
        XCTAssertEqual(left, entries.count)
        XCTAssertGreaterThanOrEqual(refused, 35)
    }

    // MARK: withdrawals.json

    func testASignedTextIsTakenAsAWithdrawalOnlyInTheShapeOfANotice() throws {
        let notices = try list(try vectors("withdrawals"), "notices"), signer = TestSigner(), folder = TestFiles.folder(self)
        XCTAssertGreaterThanOrEqual(notices.count, 20)
        var count = 0, read = 0
        for item in notices {
            let problem = item["problem"] as? [String: Any]
            if problem?["code"] as? String == "not_canonical" { continue }
            let name = item["name"] as? String ?? "?", text = try XCTUnwrap(item["text"] as? String)
            let document = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
            for mode in ["live", "test"] {
                count += 1
                let file = folder.appendingPathComponent("notice-\(count).json")
                let signing = try app(keys: signer.keys, mode: mode, file: file)
                let key = mode == "test" ? signer.test : signer.live
                _ = signing.check(["signed": text, "signatures": [key.signed(Data(text.utf8), purpose: "withdrawal")]], showNow: nil, now: Date(), notice: 2)
                // A notice that reads withdraws in the app of its mode, and nowhere else; one that doesn't, nowhere
                let counts = problem == nil && document?["mode"] as? String == mode
                XCTAssertEqual(try remembered(signing, file).versions.isEmpty, !counts, "\(name) in a \(mode) app")
                if counts { read += 1 }
            }
        }
        XCTAssertGreaterThanOrEqual(read, 3)
    }

    func testEveryNoticeOfTheVectorsWithdrawsOrIsIgnoredAsTheySay() throws {
        let cases = try list(try vectors("withdrawals"), "accept"), folder = TestFiles.folder(self)
        XCTAssertGreaterThanOrEqual(cases.count, 28)
        var withdrawn = 0
        for (index, item) in cases.enumerated() {
            let name = item["name"] as? String ?? "?", trust = try XCTUnwrap(item["app"] as? [String: Any], name)
            let file = folder.appendingPathComponent("accept-\(index).json")
            let signing = try app(keys: trust["signing_keys"], mode: trust["mode"], state: item["state"] as? [String: Any], file: file)
            let got = signing.check(item["notice"] as? [String: Any], showNow: nil, now: at(item["now"]), notice: 2)
            XCTAssertNil(got.signed, name)
            XCTAssertEqual(try remembered(signing, file).versions, item["versions_after"] as? [String: Int] ?? [:], name)
            if item["withdrawn"] as? [String: Any] != nil { withdrawn += 1 }
        }
        XCTAssertGreaterThanOrEqual(withdrawn, 13)
    }

    func testAfterAWithdrawalEveryVersionUpToItIsRefusedForGood() throws {
        let vectors = try vectors("withdrawals"), cases = try list(vectors, "after"), folder = TestFiles.folder(self)
        XCTAssertGreaterThanOrEqual(cases.count, 6)
        let keys = try list(try self.vectors("keys"), "keys").prefix(3).compactMap { $0["public"] as? String }
        for (index, item) in cases.enumerated() {
            let name = item["name"] as? String ?? "?", file = folder.appendingPathComponent("after-\(index).json")
            var signing = try app(keys: keys, mode: "live", file: file)
            _ = signing.check(vectors["example"] as? [String: Any], showNow: nil, now: at(vectors["now"]), notice: 2)
            // (Checked after a restart, without the notice: what the phone remembers is what it wrote)
            XCTAssertTrue(signing.save())
            signing = try app(keys: keys, mode: "live", file: file)
            if let device = item["preview_id"] as? String { signing.setPaired(true, id: device, now: at(item["now"] ?? vectors["now"])) }
            let entry = try XCTUnwrap(item["entry"] as? [String: Any], name), wanted = try XCTUnwrap(item["result"] as? [String: Any], name)
            let (signed, failure) = signing.check(entry, showNow: nil, now: at(item["now"] ?? vectors["now"]))
            XCTAssertEqual(signed != nil, wanted["ok"] as? Bool, name)
            if signed != nil {
                XCTAssertEqual(signing.lastKeyId, wanted["key_id"] as? String, name)
            } else {
                XCTAssertEqual(MsgWords.word(failure, in: MsgSigning.details), wanted["failure"] as? String, name)
            }
        }
    }

    // MARK: verification.json and manifests.json

    /// One phone through every manifest of the vectors, in order: the ones of `verification.json`, then the ones
    /// that carry withdrawal notices and signed settings. Each is taken in as the app reads a manifest: its
    /// revocations, its withdrawals, its signed settings, then its messages.
    func testTheManifestsWithWithdrawalsAndSignedSettingsInOrderKeepingWhatIsRemembered() throws {
        let first = try list(try vectors("verification"), "manifests"), rest = try list(try vectors("manifests"), "manifests")
        XCTAssertGreaterThanOrEqual(rest.count, 11)
        let keys = try list(try self.vectors("keys"), "keys").prefix(3).compactMap { $0["public"] as? String }
        let file = TestFiles.folder(self).appendingPathComponent("signing-live.json")
        var signing = try app(keys: keys, mode: "live", file: file)
        var held = 0
        for item in first + rest {
            let name = item["name"] as? String ?? "?", now = at(item["now"])
            let manifest = try XCTUnwrap(item["manifest"] as? [String: Any], name)
            for kind in 1...2 {
                for raw in manifest[kind == 1 ? "revocations" : "withdrawals"] as? [Any] ?? [] {
                    _ = signing.check(raw as? [String: Any], showNow: nil, now: now, notice: kind)
                }
            }
            // (The ones that arrive when they count, else the ones the phone holds when they still do)
            let listed = manifest["signed_settings"] as? [String: Any]
            var settings = signing.check(listed, showNow: nil, now: now, stored: listed == nil, notice: 3).signed
            if settings == nil, listed != nil { settings = signing.check(nil, showNow: nil, now: now, stored: true, notice: 3).signed }
            var results: [String] = [], signers: [String?] = []
            for entry in manifest["messages"] as? [[String: Any]] ?? [] {
                let (signed, failure) = signing.check(entry, showNow: nil, now: now)
                results.append(signed != nil ? "ok" : MsgWords.word(failure, in: MsgSigning.details))
                signers.append(signed != nil ? signing.lastKeyId : nil)
            }
            let wanted = try list(item, "results")
            XCTAssertEqual(results, wanted.map { $0["ok"] as? Bool == true ? "ok" : $0["failure"] as? String ?? "?" }, name)
            XCTAssertEqual(signers, wanted.map { $0["key_id"] as? String }, name)
            let after = try remembered(signing, file), meant = try XCTUnwrap(item["state_after"] as? [String: Any], name)
            XCTAssertEqual(after.revoked, (meant["revoked_key_ids"] as? [String] ?? []).sorted(), name)
            XCTAssertEqual(after.versions, (meant["versions"] as? [String: Int]) ?? [:], name)
            XCTAssertEqual(after.held, Self.heldForm(meant["signed_settings"], by: signing), name)
            _ = signing.check(nil, showNow: nil, now: now, stored: true, notice: 3)
            XCTAssertEqual(signing.settingsSeen, after.versions[MsgSigning.settingsId] != nil, name)
            if after.held != nil {
                held += 1
                // The ones the phone holds are in force: they haven't ended at the time of these manifests
                XCTAssertEqual((settings?["settings"] as? [String: Any])?["limits"] as? [String: Int],
                               ["per_day": 1, "per_week": 3, "overlays_per_session": 1], name)
            } else {
                XCTAssertNil(settings, name)
            }
            // The next manifest reaches the app after a restart: what it remembers is what it wrote
            signing = try app(keys: keys, mode: "live", file: file)
        }
        XCTAssertGreaterThanOrEqual(held, 3)
    }

    // MARK: Beside the vectors

    func testAWithdrawalAndSignedSettingsOfAManifestThisPhoneKeptCountWhenItIsReadBack() throws {
        let signer = TestSigner(), folder = TestFiles.folder(self), file = folder.appendingPathComponent("signing.json")
        let signing = try app(keys: signer.keys, mode: "live", file: file)
        // (By the phone's own clock: the signed settings end in an hour)
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down)), end = now.addingTimeInterval(3_600)
        func signed(_ document: [String: Any], _ purpose: String) throws -> [String: Any] {
            let text = String(decoding: try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys]), as: UTF8.self)
            return ["signed": text, "signatures": [signer.live.signed(Data(text.utf8), purpose: purpose)]]
        }
        let settings: [String: Any] = ["limits": ["overlays_per_session": 2, "per_day": 4, "per_week": 9],
                                       "quiet": ["defaults": false, "screens": ["checkout"], "words": ["cvv"]], "web_domains": NSNull()]
        let document: [String: Any] = ["mode": "live", "not_after": Int(end.timeIntervalSince1970), "org": "org_1", "settings": settings, "type": "inapp_settings",
                                       "v": 1, "version": 3]
        let body: [String: Any] = ["schema_version": MsgLimits.manifestSchemaVersion, "active": true, "messages": [Any](),
                                   "settings": ["limits": ["per_day": 50, "per_week": 200, "overlays_per_session": 5],
                                                "quiet": ["screens": ["home"], "words": ["promo"]], "action_policy": ["allowed_web_domains": ["payease.com"]]],
                                   "signed_settings": try signed(document, "inapp-settings")]
        let data = try JSONSerialization.data(withJSONObject: body)
        let read = try MsgManifest.parse(data, signing: signing, now: now)
        XCTAssertEqual([read.settings.perDay, read.settings.perWeek, read.settings.overlaysPerSession], [4, 9, 2])
        // The built-in words are off by the organisation's signature, and the signed word counts
        XCTAssertEqual(read.settings.quietWords, ["cvv"])
        XCTAssertFalse(MsgRules.isQuiet("login", settings: read.settings))
        XCTAssertTrue(MsgRules.isQuiet("Enter CVV", settings: read.settings))
        // The quiet screens and the web domains stay the unsigned ones
        XCTAssertEqual(read.settings.quietScreens, ["home"])
        XCTAssertEqual(read.settings.allowedWebDomains, ["payease.com"])
        XCTAssertTrue(signing.save())

        // A manifest without signed settings: the ones the phone holds go on counting, until their end
        var bare = body
        bare["signed_settings"] = nil
        let later = try MsgManifest.parse(try JSONSerialization.data(withJSONObject: bare), signing: signing, now: end.addingTimeInterval(-1), stored: true)
        XCTAssertEqual([later.settings.perDay, later.settings.perWeek, later.settings.overlaysPerSession], [4, 9, 2])
        XCTAssertEqual(later.settings.quietWords, ["cvv"])
        // From their end on: the built-in limits and words, never the unsigned limits again
        let ended = try MsgManifest.parse(try JSONSerialization.data(withJSONObject: bare), signing: signing, now: end, stored: true)
        XCTAssertEqual([ended.settings.perDay, ended.settings.perWeek, ended.settings.overlaysPerSession], [1, 3, 1])
        XCTAssertEqual(ended.settings.quietWords, Self.builtIn + ["promo"])
        XCTAssertTrue(MsgRules.isQuiet("login", settings: ended.settings))
        // (Settings that aren't from signed ones never end)
        XCTAssertEqual(ended.settings.signedEnd, .infinity)

        // The same without a manifest being read in between: settings that were read while they counted stop
        // counting at their signed end, for the limits and for the built-in quiet words
        XCTAssertEqual(read.settings.signedEnd, end.timeIntervalSince1970)
        let card = try TestManifest.parsed([TestManifest.card(TestIds.make("iam_", "A"))]).entries[0]
        let ledger = MsgLedger(file: folder.appendingPathComponent("ledger.json"))
        ledger.load()
        ledger.recordView(card.id, at: end.addingTimeInterval(-600))
        XCTAssertNil(ledger.block(card, settings: read.settings, now: end.addingTimeInterval(-1), overlay: false), "4 a day until the end")
        XCTAssertEqual(ledger.block(card, settings: read.settings, now: end, overlay: false), "daily_limit_reached", "1 a day from the end on")
        read.settings.signedEnd = Date().timeIntervalSince1970
        XCTAssertTrue(MsgRules.isQuiet("login", settings: read.settings), "the built-in words are back at the end")
        XCTAssertTrue(MsgRules.isQuiet("home", settings: read.settings), "a listed quiet screen stays one")
        XCTAssertTrue(MsgRules.isQuiet("Enter CVV", settings: read.settings))

        // Unsigned settings can't turn the built-in words off, on any phone
        let fresh = try app(keys: signer.keys, mode: "live", file: folder.appendingPathComponent("fresh.json"))
        var loose = bare
        loose["settings"] = ["quiet": ["defaults": false, "words": [String]()], "limits": ["per_day": 0, "per_week": 900, "overlays_per_session": 9]]
        let unsigned = try MsgManifest.parse(try JSONSerialization.data(withJSONObject: loose), signing: fresh, now: now)
        XCTAssertEqual(unsigned.settings.quietWords, Self.builtIn)
        XCTAssertEqual([unsigned.settings.perDay, unsigned.settings.perWeek, unsigned.settings.overlaysPerSession], [1, 200, 5])

        // A withdrawal in a manifest the phone kept is taken in when the manifest is read back
        let id = TestIds.make("iam_", "W")
        let notice: [String: Any] = ["issued_at": 1_796_083_200, "message_id": id, "mode": "live", "org": "org_1", "through_version": 6,
                                     "type": "withdrawal", "v": 1]
        var kept = bare
        kept["withdrawals"] = [try signed(notice, "withdrawal")]
        _ = try MsgManifest.parse(try JSONSerialization.data(withJSONObject: kept), signing: fresh, now: now, stored: true)
        XCTAssertEqual(try remembered(fresh, folder.appendingPathComponent("fresh.json")).versions, [id: 7])
        // And one the organisation's backup key signed counts as much (it signs Live messages too)
        let other = TestIds.make("iam_", "X")
        var second = notice
        second["message_id"] = other
        let text = String(decoding: try JSONSerialization.data(withJSONObject: second, options: [.sortedKeys]), as: UTF8.self)
        _ = fresh.check(["signed": text, "signatures": [signer.backup.signed(Data(text.utf8), purpose: "withdrawal")]], showNow: nil, now: now, notice: 2)
        XCTAssertEqual(try remembered(fresh, folder.appendingPathComponent("fresh.json")).versions, [id: 7, other: 7])
    }

    /// One signed settings document of `signer`'s organisation, as a manifest lists it.
    private func settingsEntry(_ signer: TestSigner, end: Date, version: Int = 3, screens: [String] = ["checkout"]) throws -> [String: Any] {
        let settings: [String: Any] = ["limits": ["overlays_per_session": 2, "per_day": 4, "per_week": 9],
                                       "quiet": ["defaults": true, "screens": screens, "words": [String]()], "web_domains": NSNull()]
        let document: [String: Any] = ["mode": "live", "not_after": Int(end.timeIntervalSince1970), "org": "org_1", "settings": settings,
                                       "type": "inapp_settings", "v": 1, "version": version]
        let text = String(decoding: try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys]), as: UTF8.self)
        return ["signed": text, "signatures": [signer.live.signed(Data(text.utf8), purpose: "inapp-settings")]]
    }

    func testThePhoneHoldsTheSignedTextAndItsOwnKeysSignaturesAndNothingElseThatArrived() throws {
        let signer = TestSigner(), file = TestFiles.folder(self).appendingPathComponent("signing.json")
        let signing = try app(keys: signer.keys, mode: "live", file: file)
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        var entry = try settingsEntry(signer, end: now.addingTimeInterval(3_600))
        let own = try XCTUnwrap((entry["signatures"] as? [[String: Any]])?.first)
        // What a server could send along: a megabyte beside the signed text, and signatures with a name or a
        // signature that can't be one, that aren't objects, or that carry more than their two texts
        let filler = String(repeating: "/", count: 1_000_000)
        entry["x"] = filler
        var extra = own
        extra["more"] = filler
        entry["signatures"] = [["kid": filler, "sig": own["sig"] ?? ""], ["kid": own["kid"] ?? "", "sig": filler], 7, extra,
                               own, own, own, own, own, own, own, own, own]
        XCTAssertNotNil(signing.check(entry, showNow: nil, now: now, notice: 3).signed)
        let held = try XCTUnwrap(try remembered(signing, file).held)
        XCTAssertEqual(held["signed"] as? String, entry["signed"] as? String)
        // Eight at most, each as its two texts: the ones with a name or a signature that can't be one are left out
        XCTAssertEqual(held["signatures"] as? [[String: String]], Array(repeating: ["kid": own["kid"] as? String ?? "", "sig": own["sig"] as? String ?? ""], count: 8))
        XCTAssertEqual(held.count, 2)
        XCTAssertLessThan(try Data(contentsOf: file).count, 4_096, "what is written is what was signed, not what arrived with it")
        // After a restart the phone reads its file, and the settings it holds count
        let again = try app(keys: signer.keys, mode: "live", file: file)
        XCTAssertFalse(again.isDamaged)
        XCTAssertNotNil(again.check(nil, showNow: nil, now: now, stored: true, notice: 3).signed)
    }

    func testAManifestThisPhoneKeptCannotEndTheGuardOfALostMemoryWithItsNotices() throws {
        let signer = TestSigner(), file = TestFiles.folder(self).appendingPathComponent("signing.json")
        // The file is there and can't be read: what the phone remembered is lost
        try Data("not what the phone wrote".utf8).write(to: file)
        let signing = MsgSigning(identifier: "com.payease.app", isAndroid: true)
        signing.setKeys(signer.keys)
        signing.use(file: file, test: false)
        XCTAssertTrue(signing.isDamaged)
        let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
        func notice(_ document: [String: Any], _ purpose: String, by key: TestKey) throws -> [String: Any] {
            let text = String(decoding: try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys]), as: UTF8.self)
            return ["signed": text, "signatures": [key.signed(Data(text.utf8), purpose: purpose)]]
        }
        let withdrawal: [String: Any] = ["issued_at": 1_796_083_200, "message_id": TestIds.make("iam_", "W"), "mode": "live", "org": "org_1",
                                         "through_version": 6, "type": "withdrawal", "v": 1]
        let body: [String: Any] = ["schema_version": MsgLimits.manifestSchemaVersion, "active": true, "messages": [Any](),
                                   "withdrawals": [try notice(withdrawal, "withdrawal", by: signer.live)]]
        let data = try JSONSerialization.data(withJSONObject: body)
        // Read back from what the phone kept: its notices are taken in, and the guard stays
        _ = try MsgManifest.parse(data, signing: signing, now: now, stored: true)
        XCTAssertTrue(signing.save())
        XCTAssertTrue(signing.isDamaged, "only a manifest from the network ends it")
        XCTAssertEqual(try Data(contentsOf: file), Data("not what the phone wrote".utf8), "and nothing is written meanwhile")
        // The same manifest from the network ends it, and what it brought is written
        _ = try MsgManifest.parse(data, signing: signing, now: now)
        XCTAssertTrue(signing.save())
        XCTAssertFalse(signing.isDamaged)
        XCTAssertEqual(try remembered(signing, file).versions, [TestIds.make("iam_", "W"): 7])
    }
}
