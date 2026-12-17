import CryptoKit
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The shared vectors of message signing (`shared/signing` at the root of the repository, one copy for every app
/// SDK): the same files every server SDK's signing code and every app SDK's check is held to, so an organisation's
/// signature means the same thing wherever it is made and wherever it is checked. They are read from the
/// repository as they are, never copied by hand (`scripts/sync_signing_vectors.py` keeps them the published ones).
final class SigningVectorTests: XCTestCase {
    private static let folder: URL = {
        // ios/Tests/ClikgateMessagesTests/Logic/SigningVectorTests.swift -> the repository's root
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

    private func hex(_ text: String) -> Data {
        var out = Data()
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            out.append(UInt8(text[index..<next], radix: 16) ?? 0)
            index = next
        }
        return out
    }

    /// The app of a vector: its keys, its mode, what it runs on and what the system calls it, with what it
    /// remembers so far.
    private func app(_ trust: [String: Any], state: [String: Any]? = nil, file: URL) throws -> MsgSigning {
        let signing = MsgSigning(identifier: try XCTUnwrap(trust["identifier"] as? String), isAndroid: try XCTUnwrap(trust["platform"] as? String) == "android")
        signing.setKeys(try XCTUnwrap(trust["signing_keys"] as? [String]))
        var kept: [String: Any] = [:]
        for id in state?["revoked_key_ids"] as? [String] ?? [] { kept["#" + id] = true }
        for (id, version) in state?["versions"] as? [String: Any] ?? [:] { kept[id] = version }
        if !kept.isEmpty { try JSONSerialization.data(withJSONObject: kept).write(to: file) }
        signing.use(file: file, test: trust["mode"] as? String == "test")
        return signing
    }

    /// What the app remembers, as it wrote it: the revoked keys and the newest versions.
    private func remembered(_ signing: MsgSigning, _ file: URL) throws -> (revoked: [String], versions: [String: Int]) {
        XCTAssertTrue(signing.save())
        guard FileManager.default.fileExists(atPath: file.path) else { return ([], [:]) }
        let kept = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        var revoked: [String] = [], versions: [String: Int] = [:]
        // (`#` alone, and `#+`, is where the phone's pairing is kept, for the app of a vector, which has no SDK key)
        for (name, value) in kept where name != "#" && name != "#+" {
            if name.hasPrefix("#") { revoked.append(String(name.dropFirst())) } else { versions[name] = (value as? NSNumber)?.intValue }
        }
        return (revoked.sorted(), versions)
    }

    /// One entry checked: ("ok", the key that signed it) or (the failure, nil).
    private func outcome(_ signing: MsgSigning, _ entry: [String: Any], now: Double, asked: Bool = false) -> (String, String?) {
        let (signed, failure) = signing.check(entry, showNow: asked ? entry["id"] as? String : nil, now: Date(timeIntervalSince1970: now))
        return signed != nil ? ("ok", signing.lastKeyId) : (MsgWords.word(failure, in: MsgSigning.details), nil)
    }

    private func expected(_ result: [String: Any]) -> (String, String?) {
        result["ok"] as? Bool == true ? ("ok", result["key_id"] as? String) : (result["failure"] as? String ?? "?", nil)
    }

    // MARK: keys.json

    func testEveryVectorKeyIsReadWithItsRoleAndIdAndEveryBrokenOneIsLeftOut() throws {
        let vectors = try vectors("keys")
        let keys = try list(vectors, "keys")
        XCTAssertGreaterThanOrEqual(keys.count, 9)
        for item in keys {
            let name = item["name"] as? String ?? "?"
            let key = try XCTUnwrap(MsgSigningKey(try XCTUnwrap(item["public"] as? String)), name)
            XCTAssertEqual(key.id, item["key_id"] as? String, name)
            XCTAssertEqual(MsgWords.word(key.role, in: MsgSigningKey.roles), item["role"] as? String, name)
            // The text is the published form of these very key bytes
            let bytes = hex(try XCTUnwrap(item["public_hex"] as? String))
            XCTAssertEqual(TestKey.text(role: try XCTUnwrap(item["role"] as? String), algorithm: item["algorithm"] as? String == "p256" ? 2 : 1, key: bytes),
                           item["public"] as? String, name)
            // A secret key is never taken for a public one
            let secret = try XCTUnwrap(item["secret_parts"] as? [String]).joined()
            XCTAssertTrue(secret.hasPrefix("cgsk_"))
            XCTAssertNil(MsgSigningKey(secret), name)
        }
        let broken = try list(vectors, "invalid_public")
        XCTAssertGreaterThanOrEqual(broken.count, 10)
        for item in broken {
            XCTAssertNil(MsgSigningKey(try XCTUnwrap(item["text_parts"] as? [String]).joined()), item["name"] as? String ?? "?")
        }
        // Texts that aren't secret keys: none of those that begin like one is taken for a public key either
        for item in try list(vectors, "invalid_secret") {
            let text = try XCTUnwrap(item["text_parts"] as? [String]).joined()
            if text.hasPrefix("cgsk_") { XCTAssertNil(MsgSigningKey(text), item["name"] as? String ?? "?") }
        }
    }

    // MARK: signatures.json

    func testThePlatformsOwnEd25519AndP256GiveTheKnownAnswers() throws {
        let vectors = try vectors("signatures")
        let ed = try XCTUnwrap(vectors["raw_ed25519"] as? [String: Any])
        let edKey = try Curve25519.Signing.PublicKey(rawRepresentation: hex(try XCTUnwrap(ed["public_hex"] as? String)))
        XCTAssertTrue(edKey.isValidSignature(hex(try XCTUnwrap(ed["signature_hex"] as? String)), for: hex(ed["message_hex"] as? String ?? "")))
        let ec = try XCTUnwrap(vectors["raw_p256"] as? [String: Any])
        let ecKey = try P256.Signing.PublicKey(rawRepresentation: hex(try XCTUnwrap(ec["public_hex"] as? String)))
        let made = try P256.Signing.ECDSASignature(rawRepresentation: hex(try XCTUnwrap(ec["signature_hex"] as? String)))
        XCTAssertTrue(ecKey.isValidSignature(made, for: Data((ec["message"] as? String ?? "").utf8)))
    }

    /// True when `signature` (`{kid, sig}` as it travels) is `key`'s signature of `document` for `purpose`.
    private func verifies(_ key: MsgSigningKey, _ signature: [String: Any]?, purpose: String, document: String) -> Bool {
        guard signature?["kid"] as? String == key.id, let bytes = MsgSigning.signature(signature?["sig"] as? String) else { return false }
        return key.verifies(bytes, purpose: purpose, digest: MsgDigest.sha256Hex(Data(document.utf8)))
    }

    func testEverySignatureOfTheVectorsVerifiesOrNotAsTheySay() throws {
        let vectors = try vectors("signatures")
        // What a key signs: the four lines, with the document's SHA-256
        for item in try list(vectors, "signing_inputs") {
            let document = try XCTUnwrap(item["document"] as? String)
            XCTAssertEqual(MsgDigest.sha256Hex(Data(document.utf8)), item["document_sha256"] as? String)
            XCTAssertEqual(String(decoding: TestKey(role: "live", name: "x").input(try XCTUnwrap(item["purpose"] as? String),
                                                                                   digest: try XCTUnwrap(item["document_sha256"] as? String),
                                                                                   id: try XCTUnwrap(item["key_id"] as? String)), as: UTF8.self),
                           item["signing_input"] as? String, "the tests sign the same lines")
        }
        // Signatures made with the vector keys: each must be accepted
        var byName: [String: String] = [:]
        for item in try list(try self.vectors("keys"), "keys") { byName[item["name"] as? String ?? ""] = item["public"] as? String }
        let signed = try list(vectors, "signed")
        XCTAssertGreaterThanOrEqual(signed.count, 18)
        for item in signed {
            let name = try XCTUnwrap(item["key"] as? String)
            let key = try XCTUnwrap(MsgSigningKey(try XCTUnwrap(byName[name])), name)
            XCTAssertTrue(verifies(key, item["signature"] as? [String: Any], purpose: try XCTUnwrap(item["purpose"] as? String),
                                   document: try XCTUnwrap(item["document"] as? String)), "\(name) \(item["purpose"] ?? "")")
        }
        // And the cases that say which verify and which don't
        let cases = try list(vectors, "verify")
        XCTAssertGreaterThanOrEqual(cases.count, 17)
        for item in cases {
            let name = item["name"] as? String ?? "?"
            let key = try XCTUnwrap(MsgSigningKey(try XCTUnwrap(item["public_key"] as? String)), name)
            XCTAssertEqual(verifies(key, item["signature"] as? [String: Any], purpose: try XCTUnwrap(item["purpose"] as? String),
                                    document: try XCTUnwrap(item["document"] as? String)), item["valid"] as? Bool, name)
        }
    }

    // MARK: verification.json

    func testEveryMessageOfTheVectorsIsAcceptedOrDroppedAsTheySay() throws {
        let cases = try list(try vectors("verification"), "cases")
        XCTAssertGreaterThanOrEqual(cases.count, 64)
        let folder = TestFiles.folder(self)
        var previews = 0, shown = 0
        for (index, item) in cases.enumerated() {
            let name = item["name"] as? String ?? "?"
            let file = folder.appendingPathComponent("case-\(index).json")
            let signing = try app(try XCTUnwrap(item["app"] as? [String: Any]), state: item["state"] as? [String: Any], file: file)
            // `paired`: a paired test phone was asked to show this very message. `preview_id`: the phone's own
            // preview ID, when it has one (a phone that is paired has one; the vectors give each alone)
            let asked = item["paired"] as? Bool == true, phone = item["preview_id"] as? String
            if asked || phone != nil { signing.setPaired(true, id: phone ?? "") }
            if phone != nil { previews += 1 }
            let entry = try XCTUnwrap(item["entry"] as? [String: Any]), now = try XCTUnwrap((item["now"] as? NSNumber)?.doubleValue)
            let (signed, failure) = signing.check(entry, showNow: asked ? entry["id"] as? String : nil, now: Date(timeIntervalSince1970: now))
            let want = expected(try XCTUnwrap(item["result"] as? [String: Any]))
            XCTAssertEqual(signed != nil ? "ok" : MsgWords.word(failure, in: MsgSigning.details), want.0, name)
            XCTAssertEqual(signed != nil ? signing.lastKeyId : nil, want.1, name)
            // Whether it may be on the screen at that moment: checked, and inside the time the check handed on
            // with it (a message is never shown before its start or at or after its end, by the phone's clock;
            // the one a paired test phone was asked to show is handed on without either)
            var mayShow = signed != nil
            if let start = (signed?["not_before"] as? NSNumber)?.doubleValue, now < start { mayShow = false }
            if let end = (signed?["not_after"] as? NSNumber)?.doubleValue, now >= end { mayShow = false }
            XCTAssertEqual(mayShow, item["may_show"] as? Bool, name)
            if mayShow { shown += 1 }
            let after = try remembered(signing, file), meant = try XCTUnwrap(item["state_after"] as? [String: Any])
            XCTAssertEqual(after.revoked, (meant["revoked_key_ids"] as? [String] ?? []).sorted(), name)
            XCTAssertEqual(after.versions, (meant["versions"] as? [String: Int]) ?? [:], name)
        }
        XCTAssertGreaterThanOrEqual(previews, 11, "the cases of a phone with a preview ID")
        XCTAssertGreaterThanOrEqual(shown, 21)
    }

    func testTheManifestsOfTheVectorsInOrderKeepingWhatIsRemembered() throws {
        let vectors = try vectors("verification")
        let manifests = try list(vectors, "manifests")
        XCTAssertGreaterThanOrEqual(manifests.count, 6)
        // One app through all of them: the first three vector keys, Live, Android, com.payease.app
        let keys = try list(try self.vectors("keys"), "keys").prefix(3).compactMap { $0["public"] as? String }
        let file = TestFiles.folder(self).appendingPathComponent("signing-live.json")
        var signing = try app(["signing_keys": keys, "mode": "live", "platform": "android", "identifier": "com.payease.app"], file: file)
        for item in manifests {
            let name = item["name"] as? String ?? "?"
            let manifest = try XCTUnwrap(item["manifest"] as? [String: Any])
            let now = (item["now"] as? NSNumber)?.doubleValue ?? 1_796_083_260
            signing.revoke(manifest["revocations"])
            var results: [String] = [], signers: [String?] = []
            for entry in manifest["messages"] as? [[String: Any]] ?? [] {
                let got = outcome(signing, entry, now: now)
                results.append(got.0)
                signers.append(got.1)
            }
            let wanted = try list(item, "results").map(expected)
            XCTAssertEqual(results, wanted.map { $0.0 }, name)
            XCTAssertEqual(signers, wanted.map { $0.1 }, name)
            let after = try remembered(signing, file), meant = try XCTUnwrap(item["state_after"] as? [String: Any])
            XCTAssertEqual(after.revoked, (meant["revoked_key_ids"] as? [String] ?? []).sorted(), name)
            XCTAssertEqual(after.versions, (meant["versions"] as? [String: Int]) ?? [:], name)
            // The next manifest reaches the app after a restart: what it remembers is what it wrote
            signing = try app(["signing_keys": keys, "mode": "live", "platform": "android", "identifier": "com.payease.app"], file: file)
        }
    }

    func testEveryValueOfTheVectorsIsAcceptedOrNotAsTheySay() throws {
        let values = try list(try vectors("verification"), "placeholder_values")
        XCTAssertGreaterThanOrEqual(values.count, 226)
        for item in values {
            let name = try XCTUnwrap(item["name"] as? String), value = try XCTUnwrap(item["value"] as? String)
            XCTAssertEqual(MsgActionSafety.fits(name, value), item["accepted"] as? Bool, "\(name): \(value)")
            XCTAssertEqual(MsgActionSafety.accepted([name: value])[name] != nil, item["accepted"] as? Bool, "\(name): \(value)")
        }
    }

    /// The values of the signing core's corpus (some three thousand, made by a seeded generator from the word
    /// lists, each with the reference's answer). The corpus is large and isn't kept in this repository: the test
    /// runs when `CLIKGATE_SIGNING_CORPUS` names the file (the server SDKs' `corpus.json`), as a release does.
    func testEveryValueOfTheCorpusIsAcceptedOrNotAsItSays() throws {
        guard let path = ProcessInfo.processInfo.environment["CLIKGATE_SIGNING_CORPUS"], !path.isEmpty else {
            throw XCTSkip("no corpus named")
        }
        let corpus = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any])
        let values = try list(corpus, "values")
        XCTAssertGreaterThanOrEqual(values.count, 3_000)
        var wrong: [String] = []
        for item in values {
            let name = try XCTUnwrap(item["name"] as? String), value = try XCTUnwrap(item["value"] as? String)
            if MsgActionSafety.fits(name, value) != (item["accepted"] as? Bool) { wrong.append("\(name): \(value)") }
        }
        XCTAssertEqual(wrong, [], "\(wrong.count) of \(values.count)")
    }

    /// A preview as its request names it has no end; the signer writes the end, and a phone reads the signed form
    /// only (`signed_previews`): without an end a preview is no document.
    func testASignedPreviewAlwaysHasAnEnd() throws {
        let signer = TestSigner()
        let published = try list(try self.vectors("keys"), "keys").prefix(3).compactMap { $0["public"] as? String }
        let previews = try list(try vectors("documents"), "signed_previews")
        XCTAssertGreaterThanOrEqual(previews.count, 3)
        for (index, item) in previews.enumerated() {
            let asked = try XCTUnwrap(item["text"] as? String), signed = try XCTUnwrap(item["signed"] as? String)
            let end = try XCTUnwrap((item["not_after"] as? NSNumber)?.doubleValue)
            let document = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(signed.utf8)) as? [String: Any])
            XCTAssertEqual((document["not_after"] as? NSNumber)?.doubleValue, end)
            let mode = try XCTUnwrap(document["mode"] as? String), device = try XCTUnwrap((document["preview"] as? [String: Any])?["device"] as? String)
            let signing = try app(["signing_keys": published, "mode": mode, "platform": "android", "identifier": "com.payease.app"],
                                  file: TestFiles.folder(self).appendingPathComponent("preview-\(index).json"))
            // (Paired a moment before the times the preview is looked at)
            signing.setPaired(true, id: device, now: Date(timeIntervalSince1970: end - 2))
            let key = mode == "test" ? signer.test : signer.live
            func check(_ text: String, at now: Double) -> String {
                MsgWords.word(signing.check(entry(for: text, by: key), showNow: nil, now: Date(timeIntervalSince1970: now)).failure, in: MsgSigning.details + " ok")
            }
            XCTAssertEqual(check(signed, at: end - 1), "ok", "\(index)")
            XCTAssertEqual(check(signed, at: end), "expired", "\(index)")
            // The same preview without its end, signed by the organisation's own key all the same
            XCTAssertEqual(check(asked, at: end - 1), "malformed", "\(index)")
        }
    }

    /// What a deep link opens (`deep_links`): a page of the app by its path, a link on the app's own scheme, or
    /// nothing. The same as an action's `path` and as its fallback.
    func testEveryDeepLinkOfTheVectorsOpensWhatTheySay() throws {
        let links = try list(try vectors("verification"), "deep_links")
        XCTAssertGreaterThanOrEqual(links.count, 43)
        var pages = 0, own = 0, nothing = 0
        for item in links {
            let path = try XCTUnwrap(item["path"] as? String), open = item["open"] as? [String: Any]
            let policy = MsgActionPolicy(appSchemes: try XCTUnwrap(item["app_schemes"] as? [String]))
            var expected: TestActionTarget?
            // (Before anybody's values are known, `0` stands in each placeholder's place)
            let written = (open?["path"] as? String ?? open?["address"] as? String ?? "")
                .replacingOccurrences(of: "\\{[a-z_]+\\}", with: "0", options: .regularExpression)
            switch open?["kind"] as? String {
            case "page":
                expected = .appPath(written, data: [:])
                pages += 1
            case "app_link":
                expected = .appURL(try XCTUnwrap(URL(string: written), path))
                own += 1
            default:
                XCTAssertTrue(item["open"] is NSNull, path)
                nothing += 1
            }
            let first = try? MsgActionSafety.check(try MsgActionSpec.parse(["type": "deep_link", "path": path]), policy: policy, values: nil)
            XCTAssertEqual(first.map { TestActionTarget($0.target) }, expected, path)
            let second = try? MsgActionSafety.check(try MsgActionSpec.parse(["type": "deep_link", "path": "/home", "fallback": ["path": path]]), policy: policy,
                                                    values: nil)
            XCTAssertEqual(second?.fallback.map(TestActionTarget.init), expected, "\(path) as a fallback")
            XCTAssertEqual(second == nil, expected == nil, path)
        }
        XCTAssertGreaterThanOrEqual(pages, 11)
        XCTAssertGreaterThanOrEqual(own, 2)
        XCTAssertGreaterThanOrEqual(nothing, 29)
    }

    // MARK: data.json

    /// The module's tables for values (``MsgValueTables``, written by `ios/scripts/make_value_tables.py`) hold
    /// what `data.json` holds, entry by entry: the letters and their scripts and readings, the marks, the limits
    /// of each name, the look-alikes, the secret words and the currencies.
    func testTheValueTablesAreTheSharedTablesEntryByEntry() throws {
        let data = try vectors("data")
        XCTAssertEqual(MsgValueTables.unicode, data["unicode_version"] as? String)
        XCTAssertEqual(MsgValueTables.version, data["table_version"] as? Int)
        XCTAssertEqual(MsgValueTables.maxMarks, data["value_max_marks"] as? Int)
        // Every letter: its script and what it is read as
        let scripts = try list(data, "value_letters")
        XCTAssertEqual(MsgValueTables.scripts, scripts.compactMap { $0["script"] as? String }.joined(separator: " "))
        var marks: [UInt32] = []
        for pair in try XCTUnwrap(data["value_marks"] as? [[Int]]) { marks += [UInt32(pair[0]), UInt32(pair[1]), 0xFF] }
        var letters = 0, read = 0, inRange = Set<UInt32>()
        func reading(_ code: UInt8) -> String {
            if code >= 97 || code == 46 { return String(UnicodeScalar(code)) }
            let many = MsgValueTables.many, at = Int(code - 65) * 2
            guard at + 1 < many.count else { return "?" }
            return String(UnicodeScalar(many[at])) + String(UnicodeScalar(many[at + 1]))
        }
        for (number, script) in scripts.enumerated() {
            for pair in script["marks"] as? [[Int]] ?? [] { marks += [UInt32(pair[0]), UInt32(pair[1]), UInt32(number)] }
            for range in try list(script, "ranges") {
                let from = try XCTUnwrap(range["from"] as? Int), to = try XCTUnwrap(range["to"] as? Int), bases = range["bases"] as? [String]
                XCTAssertTrue(bases == nil || bases?.count == to - from + 1)
                for point in from...to {
                    let found = MsgActionSafety.letter(UInt32(point))
                    let base = bases?[point - from] ?? "."
                    if Int(found.script) != number || reading(found.code) != base {
                        XCTFail("U+\(String(point, radix: 16)) of \(script["script"] ?? "?"): script \(found.script), read as \(reading(found.code)), not \(base)")
                    }
                    inRange.insert(UInt32(point))
                    letters += 1
                    if base != "." { read += 1 }
                }
            }
        }
        XCTAssertGreaterThanOrEqual(letters, 40_000)
        XCTAssertGreaterThanOrEqual(read, 850)
        XCTAssertGreaterThanOrEqual(scripts.count, 15)
        // And nothing else is a letter
        var others = 0
        for point in UInt32(0)...0x2_FFFF where !inRange.contains(point) {
            if MsgActionSafety.letter(point).script != 0xFF { others += 1 }
        }
        XCTAssertEqual(others, 0)
        XCTAssertEqual(MsgValueTables.marks, marks)
        // Each name's limits and punctuation
        let shapes = try XCTUnwrap(data["value_shapes"] as? [String: [String: Any]])
        let names = MsgValueTables.names.components(separatedBy: " ")
        XCTAssertEqual(names.sorted(), shapes.keys.sorted())
        var limits: [UInt8] = [], signs: [UInt32] = []
        for name in names {
            let shape = try XCTUnwrap(shapes[name])
            for key in ["max_characters", "max_words", "max_digits"] { limits.append(UInt8(try XCTUnwrap(shape[key] as? Int))) }
            // (Whether it may hold one year instead of its digits, and whether it is long enough to say something)
            for key in ["year", "phrase"] { limits.append(try XCTUnwrap(shape[key] as? Bool) ? 1 : 0) }
            for sign in try XCTUnwrap(shape["punctuation"] as? [String]) { signs += sign.unicodeScalars.map { $0.value } }
            signs.append(0)
        }
        XCTAssertEqual(MsgValueTables.limits, limits)
        XCTAssertEqual(MsgValueTables.punctuation, signs)
        XCTAssertEqual(MsgValueTables.years, data["value_years"] as? [Int])
        XCTAssertEqual(MsgValueTables.years, [1900, 2100])
        // The look-alikes: each is read as one letter, as two, or as nothing
        var looks: [String: String] = [:]
        XCTAssertEqual(MsgValueTables.looks.count % 3, 0)
        for index in stride(from: 0, to: MsgValueTables.looks.count - 2, by: 3) {
            looks[String(UnicodeScalar(MsgValueTables.looks[index]))] = MsgValueTables.looks[index + 1...index + 2].filter { $0 != 0 }
                .map { String(UnicodeScalar($0)) }.joined()
        }
        XCTAssertEqual(looks, data["skeleton"] as? [String: String])
        XCTAssertEqual(looks["w"], "vv")
        XCTAssertEqual(looks[")"], "")
        // The signs read as letters between two letters or digits, and the short forms a full stop may end
        XCTAssertEqual(MsgValueTables.inner.map { String(UnicodeScalar($0)) }, data["inner_signs"] as? [String])
        let short = try XCTUnwrap(data["value_abbreviations"] as? [String])
        XCTAssertEqual(MsgValueTables.abbreviations, " " + short.joined(separator: " ") + " ")
        for form in short {
            XCTAssertTrue(MsgActionSafety.fits("campaign_name", "Ada \(form.capitalized). Obi"), form)
            XCTAssertTrue(MsgActionSafety.fits("campaign_name", "Ada \(form.uppercased())."), form)
            XCTAssertFalse(MsgActionSafety.fits("campaign_name", "Ada q\(form). Obi"), form)
        }
        // The currencies: each sign and each word names one, before the number and after it
        let currencySigns = try XCTUnwrap(data["currency_signs"] as? [String]), currencyWords = try XCTUnwrap(data["currency_words"] as? [String])
        XCTAssertGreaterThanOrEqual(currencySigns.count, 9)
        XCTAssertGreaterThanOrEqual(currencyWords.count, 55)
        for currency in currencySigns + currencyWords + currencyWords.map({ $0.uppercased() }) {
            XCTAssertTrue(MsgActionSafety.fits("reward_amount", currency + " 5,000"), currency)
            XCTAssertTrue(MsgActionSafety.fits("reward_amount", "5,000 " + currency), currency)
            XCTAssertTrue(MsgActionSafety.fits("reward_amount", currency + " 1234567"), currency)
            XCTAssertFalse(MsgActionSafety.fits("reward_amount", "5,000 " + currency + "q"), currency)
            XCTAssertFalse(MsgActionSafety.fits("reward_amount", currency), currency)
        }
        for prefix in try XCTUnwrap(data["currency_prefixes"] as? [String]) {
            XCTAssertTrue(MsgActionSafety.fits("reward_amount", prefix + "5,000"), prefix)
            XCTAssertTrue(MsgActionSafety.fits("reward_amount", prefix.uppercased() + "1234567"), prefix)
            XCTAssertFalse(MsgActionSafety.fits("reward_amount", prefix + " 5,000"), "a prefix stands straight before the digits")
            XCTAssertFalse(MsgActionSafety.fits("reward_amount", "5,000" + prefix), prefix)
        }
        // The schemes no link is opened on
        XCTAssertEqual(MsgValueTables.unsafeSchemes.components(separatedBy: " "), data["unsafe_schemes"] as? [String])
        XCTAssertGreaterThanOrEqual(MsgValueTables.unsafeSchemes.components(separatedBy: " ").count, 45)
        // The secret words: each is found as it is listed, in capitals, with `s` or `es` after it, with a word
        // before and after it, and (a secret of one word) spelled out or split in two
        let secrets = try XCTUnwrap(data["value_secret_words"] as? [String])
        XCTAssertGreaterThanOrEqual(secrets.count, 68)
        // The words a campaign's or a partner's name may not hold: one that asks, one for a way to reach somebody.
        // Each is found as it is listed, in capitals, with `s` or `es` after it, among other words, spelled out
        // and split in two; a first name is not looked at for them
        let asking = try XCTUnwrap(data["value_request_words"] as? [String]), reaching = try XCTUnwrap(data["value_contact_words"] as? [String])
        XCTAssertGreaterThanOrEqual(asking.count, 86)
        XCTAssertGreaterThanOrEqual(reaching.count, 28)
        let barred = asking + reaching
        for word in barred {
            let spelled: [String] = word.map { String($0) }
            var forms = [word, word.uppercased(), word.capitalized, "\(word)s", "\(word)es", "my \(word)", "\(word) now", "(\(word))",
                         "\(word.prefix(1)) \(word.dropFirst())", "\(word.dropLast()) \(word.suffix(1))"]
            if spelled.count <= 5 { forms.append(spelled.joined(separator: " ")) }
            for form in forms where form.count <= 60 {
                XCTAssertFalse(MsgActionSafety.fits("campaign_name", form), form)
                XCTAssertFalse(MsgActionSafety.fits("partner_display_name", form), form)
            }
            // (With another letter after it a word is another word, unless that one is listed too)
            XCTAssertEqual(MsgActionSafety.fits("campaign_name", "\(word)q"), !(barred + secrets).contains("\(word)q"), word)
            if word.count <= 30, !secrets.contains(word) { XCTAssertTrue(MsgActionSafety.fits("first_name_of_referrer", word), word) }
        }
        for secret in secrets {
            let words = secret.components(separatedBy: " ")
            var forms: [String] = [secret, secret.uppercased(), secret.capitalized, "\(secret)s", "\(secret)es", "my \(secret)", "\(secret) now", "(\(secret))"]
            forms.append(words.map { "\($0)s" }.joined(separator: " "))
            if words.count == 1 {
                let spelled: [String] = secret.map { String($0) }
                forms.append(spelled.joined(separator: " "))
                forms.append(spelled.joined(separator: "."))
                forms.append("\(secret.prefix(1)) \(secret.dropFirst())")
                forms.append("\(secret.dropLast()) \(secret.suffix(1))")
            }
            for form in forms where form.count <= 60 && form.components(separatedBy: " ").count <= 5 {
                XCTAssertFalse(MsgActionSafety.fits("campaign_name", form), form)
            }
            // (Not the words' letters alone: with another letter after it, or before it, a word is another word.
            // What is left may still hold a secret of one word: "one time password" without its "one")
            // (A campaign's name may not hold a word that asks or names a way to reach somebody either: "sms code")
            let others = secrets + barred
            XCTAssertEqual(MsgActionSafety.fits("campaign_name", "\(secret)q"), !words.dropLast().contains { others.contains($0) }, secret)
            XCTAssertEqual(MsgActionSafety.fits("campaign_name", "q\(secret)"), !words.dropFirst().contains { others.contains($0) }, secret)
        }
    }

    // MARK: documents.json

    /// The manifest's entry for a signed `text`, as `key` signs it. What the entry says of itself is the document's own.
    private func entry(for text: String, by key: TestKey) -> [String: Any] {
        let document = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
        return ["id": document?["message_id"] ?? "x", "version": document?["version"] ?? 1, "variant": document?["variant"] ?? NSNull(),
                "signed": text, "signatures": [key.signed(Data(text.utf8))]]
    }

    func testASignedTextIsTakenAsAMessageOnlyInTheExactShapeOfADocument() throws {
        let vectors = try vectors("documents")
        // The keys the tests sign with are the vector keys themselves
        let signer = TestSigner()
        let published = try list(try self.vectors("keys"), "keys").prefix(3).compactMap { $0["public"] as? String }
        XCTAssertEqual(published, signer.keys)
        let folder = TestFiles.folder(self)
        var count = 0
        func app(mode: String, platform: String = "android", identifier: String = "com.payease.app") throws -> (MsgSigning, URL) {
            count += 1
            let file = folder.appendingPathComponent("document-\(count).json")
            return (try self.app(["signing_keys": published, "mode": mode, "platform": platform, "identifier": identifier], file: file), file)
        }

        let good = try list(vectors, "messages")
        XCTAssertGreaterThanOrEqual(good.count, 8)
        var previews = 0
        for item in good {
            let name = item["name"] as? String ?? "?", text = try XCTUnwrap(item["text"] as? String)
            XCTAssertEqual(MsgDigest.sha256Hex(Data(text.utf8)), item["sha256"] as? String, name)
            let document = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], name)
            let mode = try XCTUnwrap(document["mode"] as? String, name), first = (document["apps"] as? [[String: Any]])?.first
            // An app the document is for, at a moment inside its window; a preview is for the phone it names
            let (signing, _) = try app(mode: mode, platform: first?["platform"] as? String ?? "android",
                                       identifier: first?["identifier"] as? String ?? "com.payease.app")
            let device = (document["preview"] as? [String: Any])?["device"] as? String
            if let device = device {
                previews += 1
                let before = signing.check(entry(for: text, by: mode == "test" ? signer.test : signer.live), showNow: nil, now: Date(timeIntervalSince1970: 1_796_083_260))
                XCTAssertNil(before.signed, name)
                XCTAssertEqual(MsgWords.word(before.failure, in: MsgSigning.details), "wrong_device", "\(name), on a phone that isn't paired")
                signing.setPaired(true, id: device)
            } else {
                XCTAssertEqual(document["preview"] as? Bool, false, name)
            }
            let now = ((document["not_after"] as? NSNumber)?.doubleValue).map { $0 - 1 } ?? 1_796_083_260
            let (signed, failure) = signing.check(entry(for: text, by: mode == "test" ? signer.test : signer.live), showNow: nil,
                                                  now: Date(timeIntervalSince1970: now))
            XCTAssertEqual(MsgWords.word(failure, in: MsgSigning.details + " ok"), "ok", name)
            XCTAssertEqual(signed?["version"] as? NSNumber, document["version"] as? NSNumber, name)
            XCTAssertEqual(signed?["variant"] as? String, document["variant"] as? String, name)
        }
        XCTAssertGreaterThanOrEqual(previews, 2, "a Test preview and a Live one")

        let bad = try list(vectors, "invalid_messages")
        XCTAssertGreaterThanOrEqual(bad.count, 41)
        var refused = 0
        for item in bad {
            // The app checks the bytes it was given, whatever their form: a text that only isn't written the
            // canonical way is its signer's to refuse
            if (item["problem"] as? [String: Any])?["code"] as? String == "not_canonical" { continue }
            let name = item["name"] as? String ?? "?", text = try XCTUnwrap(item["text"] as? String)
            // Signed with the organisation's own key all the same: it is the shape that is wrong
            let named = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
            for (mode, key) in [("live", signer.live), ("test", signer.test)] {
                let (signing, _) = try app(mode: mode)
                // (Paired, with the very preview ID the text names when it names one: it is still no document)
                signing.setPaired(true, id: (named?["preview"] as? [String: Any])?["device"] as? String ?? "")
                let (signed, failure) = signing.check(entry(for: text, by: key), showNow: nil, now: Date(timeIntervalSince1970: 1_796_083_260))
                XCTAssertNil(signed, "\(name) in a \(mode) app")
                XCTAssertEqual(MsgWords.word(failure, in: MsgSigning.details), "malformed", "\(name) in a \(mode) app")
            }
            refused += 1
        }
        XCTAssertGreaterThanOrEqual(refused, 39)

        // A revocation notice, the same: only a text in the exact shape of one revokes
        let notices = try list(vectors, "revocations")
        XCTAssertGreaterThanOrEqual(notices.count, 5)
        for item in notices {
            let problem = item["problem"] as? [String: Any]
            if problem?["code"] as? String == "not_canonical" { continue }
            let name = item["name"] as? String ?? "?", text = try XCTUnwrap(item["text"] as? String)
            let (signing, file) = try app(mode: "live")
            signing.revoke([["signed": text, "signatures": [signer.backup.signed(Data(text.utf8), purpose: "revocation")]]])
            XCTAssertEqual(try remembered(signing, file).revoked, problem == nil ? [signer.live.id] : [], name)
        }
    }

    // MARK: revocations.json

    func testEveryNoticeOfTheVectorsRevokesOrIsIgnoredAsTheySay() throws {
        let notices = try list(try vectors("revocations"), "notices")
        XCTAssertGreaterThanOrEqual(notices.count, 17)
        let folder = TestFiles.folder(self)
        for (index, item) in notices.enumerated() {
            let name = item["name"] as? String ?? "?"
            let file = folder.appendingPathComponent("notice-\(index).json")
            let signing = try app(["signing_keys": item["signing_keys"] ?? [String](), "mode": "live", "platform": "ios", "identifier": "com.payease.app"],
                                  file: file)
            signing.revoke([try XCTUnwrap(item["notice"])])
            XCTAssertEqual(try remembered(signing, file).revoked, [item["revoked_key_id"] as? String].compactMap { $0 }, name)
        }
    }
}
