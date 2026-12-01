import CryptoKit
import XCTest
@testable import ClikgateMessages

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
        for (name, value) in kept {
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
        XCTAssertGreaterThanOrEqual(broken.count, 8)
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
        XCTAssertGreaterThanOrEqual(cases.count, 15)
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
        XCTAssertGreaterThanOrEqual(cases.count, 39)
        let folder = TestFiles.folder(self)
        for (index, item) in cases.enumerated() {
            let name = item["name"] as? String ?? "?"
            let file = folder.appendingPathComponent("case-\(index).json")
            let signing = try app(try XCTUnwrap(item["app"] as? [String: Any]), state: item["state"] as? [String: Any], file: file)
            let paired = item["paired"] as? Bool == true
            signing.setPaired(paired)
            let got = outcome(signing, try XCTUnwrap(item["entry"] as? [String: Any]), now: try XCTUnwrap((item["now"] as? NSNumber)?.doubleValue),
                              asked: paired)
            let want = expected(try XCTUnwrap(item["result"] as? [String: Any]))
            XCTAssertEqual(got.0, want.0, name)
            XCTAssertEqual(got.1, want.1, name)
            let after = try remembered(signing, file), meant = try XCTUnwrap(item["state_after"] as? [String: Any])
            XCTAssertEqual(after.revoked, (meant["revoked_key_ids"] as? [String] ?? []).sorted(), name)
            XCTAssertEqual(after.versions, (meant["versions"] as? [String: Int]) ?? [:], name)
        }
    }

    func testTheManifestsOfTheVectorsInOrderKeepingWhatIsRemembered() throws {
        let vectors = try vectors("verification")
        let manifests = try list(vectors, "manifests")
        XCTAssertGreaterThanOrEqual(manifests.count, 5)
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
        XCTAssertGreaterThanOrEqual(values.count, 34)
        for item in values {
            let name = try XCTUnwrap(item["name"] as? String), value = try XCTUnwrap(item["value"] as? String)
            XCTAssertEqual(MsgActionSafety.fits(name, value), item["accepted"] as? Bool, "\(name): \(value)")
            XCTAssertEqual(MsgActionSafety.accepted([name: value])[name] != nil, item["accepted"] as? Bool, "\(name): \(value)")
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
        XCTAssertGreaterThanOrEqual(good.count, 7)
        for item in good {
            let name = item["name"] as? String ?? "?", text = try XCTUnwrap(item["text"] as? String)
            XCTAssertEqual(MsgDigest.sha256Hex(Data(text.utf8)), item["sha256"] as? String, name)
            let document = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any], name)
            let mode = try XCTUnwrap(document["mode"] as? String, name), first = (document["apps"] as? [[String: Any]])?.first
            // An app the document is for, at a moment inside its window; a preview is for a paired test phone
            let (signing, _) = try app(mode: mode, platform: first?["platform"] as? String ?? "android",
                                       identifier: first?["identifier"] as? String ?? "com.payease.app")
            signing.setPaired(document["preview"] as? Bool == true)
            let now = ((document["not_after"] as? NSNumber)?.doubleValue).map { $0 - 1 } ?? 1_796_083_260
            let (signed, failure) = signing.check(entry(for: text, by: mode == "test" ? signer.test : signer.live), showNow: nil,
                                                  now: Date(timeIntervalSince1970: now))
            XCTAssertEqual(MsgWords.word(failure, in: MsgSigning.details + " ok"), "ok", name)
            XCTAssertEqual(signed?["version"] as? NSNumber, document["version"] as? NSNumber, name)
            XCTAssertEqual(signed?["variant"] as? String, document["variant"] as? String, name)
        }

        let bad = try list(vectors, "invalid_messages")
        XCTAssertGreaterThanOrEqual(bad.count, 32)
        var refused = 0
        for item in bad {
            // The app checks the bytes it was given, whatever their form: a text that only isn't written the
            // canonical way is its signer's to refuse
            if (item["problem"] as? [String: Any])?["code"] as? String == "not_canonical" { continue }
            let name = item["name"] as? String ?? "?", text = try XCTUnwrap(item["text"] as? String)
            // Signed with the organisation's own key all the same: it is the shape that is wrong
            for (mode, key) in [("live", signer.live), ("test", signer.test)] {
                let (signing, _) = try app(mode: mode)
                signing.setPaired(true)
                let (signed, failure) = signing.check(entry(for: text, by: key), showNow: nil, now: Date(timeIntervalSince1970: 1_796_083_260))
                XCTAssertNil(signed, "\(name) in a \(mode) app")
                XCTAssertEqual(MsgWords.word(failure, in: MsgSigning.details), "malformed", "\(name) in a \(mode) app")
            }
            refused += 1
        }
        XCTAssertGreaterThanOrEqual(refused, 30)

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
        XCTAssertGreaterThanOrEqual(notices.count, 11)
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
