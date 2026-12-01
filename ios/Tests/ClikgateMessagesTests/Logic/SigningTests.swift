import CryptoKit
import XCTest
@testable import ClikgateMessages

/// The check of every message's signature: the organisation's own keys, built into the app, and nothing else.
final class SigningTests: XCTestCase {
    /// The message of the published example: a card for `com.payease.app`, Live, version 4, from 2026-11-27 to
    /// 2027-01-01, signed by "ed25519 live key 1".
    private let exampleId = "iam_01JE0000000000000000000003"
    private let exampleSignature = "LciuR379noJ6x_9Z47T2cbvgcBBm0WhFSdhvCDbCKQd6E3LW6vjLMRpq3crj3aK7Jg3UeB2dbhqWtDHUwCc_AQ"
    /// A moment inside the example's window.
    private let now = Date(timeIntervalSince1970: 1_797_000_000)

    private func exampleText() throws -> String { try XCTUnwrap(String(data: TestFiles.fixture("signed_message.txt"), encoding: .utf8)) }

    private func exampleEntry(_ signatures: [[String: Any]]? = nil) throws -> [String: Any] {
        ["id": exampleId, "version": 4, "variant": NSNull(), "signed": try exampleText(),
         "signatures": signatures ?? [["kid": "njqwrd5z7c3fhqdz", "sig": exampleSignature]], "priority": "high"]
    }

    /// "ok", or the detail the check gave ("quiet" for a message let go without a report).
    private func outcome(_ signing: MsgSigning, _ entry: [String: Any]?, showNow: String? = nil, now: Date? = nil, stored: Bool = false) -> String {
        let (signed, failure) = signing.check(entry, showNow: showNow, now: now ?? self.now, stored: stored)
        if signed != nil { return "ok" }
        return failure < 0 ? "quiet" : MsgWords.word(failure, in: MsgSigning.details)
    }

    private func card(_ tail: String = "C", _ extra: [String: Any] = [:]) -> [String: Any] {
        TestManifest.card(TestIds.make("iam_", tail), extra: extra)
    }

    // MARK: Keys

    func testThePublishedExampleKeysAreWrittenReadAndNamedTheSame() throws {
        let signer = TestSigner()
        XCTAssertEqual(signer.live.text, "cgpk_live_agtu4odsredx3bo54ljijntclfrhie7h5q3lvve7o2vstaiavdfxyjkogipq")
        let live = try XCTUnwrap(MsgSigningKey(signer.live.text))
        XCTAssertEqual(live.id, "njqwrd5z7c3fhqdz")
        XCTAssertEqual(live.role, 0)
        let backup = try XCTUnwrap(MsgSigningKey(signer.backup.text))
        XCTAssertEqual(backup.id, "j4ifijqjvixs2b3h")
        XCTAssertEqual(backup.role, 1)
        XCTAssertEqual(try XCTUnwrap(MsgSigningKey(signer.test.text)).role, 2)
        XCTAssertEqual(MsgSigningKey(signer.test.text)?.id, signer.test.id)
        // The id is the key's own: the same key under another role has the same id
        let relabelled = TestKey(role: "backup", name: "ed25519 live key 1")
        XCTAssertEqual(MsgSigningKey(relabelled.text)?.id, "njqwrd5z7c3fhqdz")
        // P-256: X and Y, 111 characters
        let curve = TestKey(role: "live", name: "p256 live key 1", p256: true)
        XCTAssertEqual(curve.text.count, "cgpk_live_".count + 111)
        XCTAssertEqual(MsgSigningKey(curve.text)?.id, curve.id)
        XCTAssertEqual(curve.id.count, 16)
    }

    func testATextThatIsNotExactlyAPublicKeyIsLeftOut() throws {
        let signer = TestSigner()
        let good = signer.live.text
        let body = String(good.dropFirst("cgpk_live_".count))
        XCTAssertNotNil(MsgSigningKey(good))
        var wrong: [String: String] = [
            "empty": "",
            "no body": "cgpk_live_",
            "a secret key's prefix": "cgsk_live_" + body,
            "another prefix": "cgpx_live_" + body,
            "an unknown role": "cgpk_main_" + body,
            "relabelled by hand (the checksum covers the role)": "cgpk_test_" + body,
            "capital letters": "cgpk_live_" + body.uppercased(),
            "a capital prefix": "CGPK_live_" + body,
            "padding": good + "=",
            "one character short": String(good.dropLast()),
            "one character more": good + "a",
            "a space inside": "cgpk_live_ " + body,
            "another part": good + "_x",
            "a digit outside the alphabet": "cgpk_live_" + "1" + body.dropFirst(),
            "a changed character": "cgpk_live_" + (body.hasPrefix("a") ? "b" : "a") + body.dropFirst(),
        ]
        // The last character's unused bits must be zero
        let last = try XCTUnwrap(body.last)
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
        let index = try XCTUnwrap(alphabet.firstIndex(of: last))
        XCTAssertEqual(index % 16, 0, "296 bits in 60 characters: four bits to spare")
        wrong["stray bits at the end"] = String(good.dropLast()) + String(alphabet[index + 1])
        // The right form around the wrong content
        let raw = try XCTUnwrap(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)
        wrong["an algorithm nobody knows"] = TestKey.text(role: "live", algorithm: 3, key: raw)
        wrong["an Ed25519 key of 64 bytes"] = TestKey.text(role: "live", algorithm: 1, key: raw + raw)
        wrong["a P-256 key of 32 bytes"] = TestKey.text(role: "live", algorithm: 2, key: raw)
        wrong["a P-256 point that isn't on the curve"] = TestKey.text(role: "live", algorithm: 2, key: Data(repeating: 7, count: 64))
        for (what, text) in wrong { XCTAssertNil(MsgSigningKey(text), what) }

        // An app's list: the unreadable ones are left out, the first eight are kept, spaces around a key don't matter
        let signing = MsgSigning(identifier: TestSigner.bundleId)
        signing.setKeys(["nonsense", " " + signer.live.text + "\n", signer.backup.text, signer.live.text,
                         TestKey(role: "test", name: "ed25519 live key 1").text])
        XCTAssertEqual(signing.keyIds, [signer.live.id, signer.backup.id], "each key once, under the role it was first given with")
        XCTAssertTrue(signing.hasKeys)
        let many = (0..<10).map { TestKey(role: "live", name: "extra key \($0)") }
        signing.setKeys(many.map { $0.text })
        XCTAssertEqual(signing.keyIds, many.prefix(8).map { $0.id })
        signing.setKeys([])
        XCTAssertFalse(signing.hasKeys)
    }

    // MARK: The published examples

    func testThePublishedExampleMessageVerifiesAndIsReadFromItsSignedText() throws {
        let signing = TestSigner(mode: "live").signing()
        let (signed, failure) = signing.check(try exampleEntry(), showNow: nil, now: now)
        XCTAssertEqual(failure, 8)
        let entry = try MsgManifest.entry(try XCTUnwrap(signed), try exampleEntry())
        XCTAssertEqual(entry.id, exampleId)
        XCTAssertEqual(entry.version, 4)
        XCTAssertNil(entry.variant)
        XCTAssertFalse(entry.isPreview)
        XCTAssertEqual(entry.format, .inlineCard)
        XCTAssertEqual(entry.placeKey, "home_top")
        XCTAssertEqual(entry.notAfter, Date(timeIntervalSince1970: 1_798_761_600))
        XCTAssertEqual(entry.words("yo")["cta"], "Fi owó kún un")
        XCTAssertEqual(entry.priority, 2, "from beside the signed text")
        // Its image: size and checksum from the signed text
        let image = try XCTUnwrap(entry.asset("ias_01JE0000000000000000000004", scale: 3))
        XCTAssertEqual(image.sha256, "93f7618056883ab9d5a8b26ed898586e705b462edc4e9f599e410bccce370bbd")
        XCTAssertEqual(image.bytes, 48_211)
        // Its Clikgate link: the destination signed with it
        let link = try XCTUnwrap(entry.layout.actions.first { $0.type == "clikgate_link" })
        XCTAssertEqual(link.link?.webURL, "https://payease.example/how-it-works")
        XCTAssertNil(link.link?.path)
    }

    func testOneChangedCharacterAnywhereIsRefused() throws {
        let signing = TestSigner(mode: "live").signing()
        var entry = try exampleEntry()
        let text = try exampleText()
        for (from, to) in [("Fund your wallet", "Fund your wallet!"), ("\"version\":4", "\"version\":5"), ("\"mode\":\"live\"", "\"mode\":\"test\""),
                           ("com.payease.app", "com.payease.apq"), ("1798761600", "1898761600"), ("/wallet/fund?amount=5000", "/wallet/fund?amount=9000"),
                           ("https://payease.example/how-it-works", "https://evil.example/"), ("93f7618056883ab9", "03f7618056883ab9")] {
            XCTAssertTrue(text.contains(from), from)
            entry["signed"] = text.replacingOccurrences(of: from, with: to)
            XCTAssertEqual(outcome(signing, entry), "bad_signature", from)
        }
        entry["signed"] = text + " "
        XCTAssertEqual(outcome(signing, entry), "bad_signature", "the bytes as they were signed, and no others")
        entry["signed"] = text
        XCTAssertEqual(outcome(signing, entry), "ok")
        // The signature is for this purpose, this key and this text: none of the three can be swapped
        let signer = TestSigner(mode: "live")
        let document = Data(text.utf8)
        entry["signatures"] = [["kid": signer.live.id, "sig": TestBase64.url(signer.live.signature(document, purpose: "revocation"))]]
        XCTAssertEqual(outcome(signing, entry), "bad_signature", "signed for another purpose")
        entry["signatures"] = [["kid": signer.backup.id, "sig": exampleSignature]]
        XCTAssertEqual(outcome(signing, entry), "bad_signature", "another key's signature under this key's name")
    }

    func testThePublishedExampleRevocationCountsAndIsKeptForGood() throws {
        let signer = TestSigner(mode: "live")
        let file = TestFiles.folder(self).appendingPathComponent("signing-live.json")
        let signing = signer.signing(file: file)
        XCTAssertEqual(outcome(signing, try exampleEntry()), "ok")
        let notice: [String: Any] = [
            "signed": "{\"issued_at\":1796083200,\"org\":\"org_01JE0000000000000000000000\",\"revoked_kid\":\"njqwrd5z7c3fhqdz\",\"type\":\"revocation\",\"v\":1}",
            "signatures": [["kid": "j4ifijqjvixs2b3h", "sig": "_aI4GUHqkmubhMWQ2aEiWo6dOAvH_DJyuw4LXYnvJWxKV668hnpTwdDRE-FZJBr_3CtTlyZtgJhsWEk6XS6yBw"]],
        ]
        signing.revoke([notice])
        XCTAssertEqual(outcome(signing, try exampleEntry()), "key_revoked")
        XCTAssertTrue(signing.save())
        // After a restart, with no notice in sight
        let later = signer.signing(file: file)
        XCTAssertEqual(outcome(later, try exampleEntry()), "key_revoked")
        // The backup key's own signature on the same text is used from then on
        let both = try exampleEntry([["kid": "njqwrd5z7c3fhqdz", "sig": exampleSignature],
                                     signer.backup.signed(Data(try exampleText().utf8))])
        XCTAssertEqual(outcome(later, both), "ok")
    }

    // MARK: Every way a check can fail

    func testAMessageForAnotherAppModeOrTimeIsRefused() throws {
        let signer = TestSigner(mode: "live")
        // The example names com.payease.app on both platforms
        XCTAssertEqual(outcome(signer.signing(), try exampleEntry()), "ok")
        let other = MsgSigning(identifier: "com.payease.app.beta")
        other.setKeys(signer.keys)
        other.use(file: TestFiles.folder(self).appendingPathComponent("s.json"), test: false)
        XCTAssertEqual(outcome(other, try exampleEntry()), "wrong_app", "the exact bundle identifier")
        // An Android-only message, a message for every app, and a list that has this app among others
        let apps: [(Any, String)] = [
            ([["id": "app_1", "platform": "android", "identifier": TestSigner.bundleId]], "wrong_app"),
            ([["id": "app_1", "platform": "ios", "identifier": "com.other.app"]], "wrong_app"),
            ([["id": "app_1", "platform": "ios", "identifier": TestSigner.bundleId.uppercased()]], "wrong_app"),
            ("all", "ok"),
            ([["id": "app_1", "platform": "android", "identifier": "x"], ["id": "app_2", "platform": "ios", "identifier": TestSigner.bundleId]], "ok"),
            // Not a list of apps at all: not a message's text
            ([[String: Any]](), "malformed"),
            ("every", "malformed"),
            ([["id": "app_1", "platform": "windows", "identifier": TestSigner.bundleId]], "malformed"),
            ([["platform": "ios", "identifier": TestSigner.bundleId]], "malformed"),
            ([["id": "app_1", "platform": "ios", "identifier": TestSigner.bundleId, "team": "x"]], "malformed"),
            ([["id": "app_1", "platform": "ios", "identifier": "com.pay ease.app"]], "malformed"),
            (Array(repeating: ["id": "app_1", "platform": "ios", "identifier": TestSigner.bundleId], count: 51), "malformed"),
            (Array(repeating: ["id": "app_1", "platform": "ios", "identifier": TestSigner.bundleId], count: 50), "ok"),
        ]
        for (index, (list, expected)) in apps.enumerated() {
            XCTAssertEqual(outcome(signer.signing(), signer.entry(card("A\(index)", ["apps": list]))), expected, "\(list)")
        }

        // Mode: a Live phone takes Live messages, a Test phone Test messages, each from its own kind of key
        let test = TestSigner(mode: "test")
        XCTAssertEqual(outcome(test.signing(), test.entry(card())), "ok")
        XCTAssertEqual(outcome(signer.signing(), signer.entry(card())), "ok")
        XCTAssertEqual(outcome(signer.signing(), test.entry(card())), "wrong_mode", "a test key's signature on a Live phone")
        XCTAssertEqual(outcome(test.signing(), signer.entry(card())), "wrong_mode", "a live key's signature on a Test phone")
        XCTAssertEqual(outcome(test.signing(), signer.entry(card(), by: [signer.backup])), "wrong_mode", "nor a backup key's")
        XCTAssertEqual(outcome(signer.signing(), signer.entry(card("T", ["mode": "test"]))), "wrong_mode", "a Test message a live key signed")
        XCTAssertEqual(outcome(test.signing(), test.entry(card("L", ["mode": "live"]))), "wrong_mode", "a Live message a test key signed")
        XCTAssertEqual(outcome(signer.signing(), signer.entry(card("B"), by: [signer.backup])), "ok", "a backup key signs Live messages at any time")

        // Time: never at or after its signed end; a start in the future is no failure
        let end = 1_800_000_000.0
        let ending = signer.entry(card("E", ["not_after": Int(end), "not_before": Int(end) - 60]))
        XCTAssertEqual(outcome(signer.signing(), ending, now: Date(timeIntervalSince1970: end - 3_600)), "ok", "before its start")
        XCTAssertEqual(outcome(signer.signing(), ending, now: Date(timeIntervalSince1970: end - 1)), "ok")
        XCTAssertEqual(outcome(signer.signing(), ending, now: Date(timeIntervalSince1970: end)), "expired")
        XCTAssertEqual(outcome(signer.signing(), ending, now: Date(timeIntervalSince1970: end + 86_400)), "expired")
        XCTAssertEqual(outcome(signer.signing(), ending, now: Date(timeIntervalSince1970: end), stored: true), "quiet",
                       "one whose end passed while it was kept is let go without a report")
        XCTAssertEqual(outcome(signer.signing(), signer.entry(card("N")), now: Date(timeIntervalSince1970: end * 2)), "ok", "no end date")
    }

    func testOnlyTheSignedTextOfAMessageCounts() throws {
        let signer = TestSigner()
        let signing = signer.signing()
        let good = signer.entry(card())
        XCTAssertEqual(outcome(signing, good), "ok")
        func changed(_ change: (inout [String: Any]) -> Void) -> [String: Any] {
            var entry = good
            change(&entry)
            return entry
        }
        // What the manifest lists a message under is only an index: it must say what was signed
        XCTAssertEqual(outcome(signing, changed { $0["id"] = TestIds.make("iam_", "X") }), "malformed")
        XCTAssertEqual(outcome(signing, changed { $0["version"] = 2 }), "malformed")
        XCTAssertEqual(outcome(signing, changed { $0["variant"] = "b" }), "malformed")
        XCTAssertEqual(outcome(signing, changed { $0["id"] = nil }), "malformed")
        XCTAssertEqual(outcome(signing, changed { $0["version"] = "1" }), "malformed")
        // No signed text, one that is too long, no signatures
        XCTAssertEqual(outcome(signing, nil), "malformed")
        XCTAssertEqual(outcome(signing, [:]), "malformed")
        XCTAssertEqual(outcome(signing, changed { $0["signed"] = nil }), "malformed")
        XCTAssertEqual(outcome(signing, changed { $0["signed"] = ["v": 1] }), "malformed")
        XCTAssertEqual(outcome(signing, changed { $0["signatures"] = nil }), "malformed")
        XCTAssertEqual(outcome(signing, changed { $0["signatures"] = "none" }), "malformed")
        XCTAssertEqual(outcome(signing, changed { $0["signatures"] = [[String: Any]]() }), "unknown_key")
        let long = String(repeating: " ", count: MsgSigning.maxBytes + 1)
        XCTAssertEqual(outcome(signing, signer.entry(card(), signed: long)), "malformed", "over 1 MB")
        // Signed by the organisation, but not a message: not JSON, another kind of document, a key more or less,
        // another header version
        for text in ["", "not json", "[]", "\"text\"", "{}"] {
            XCTAssertEqual(outcome(signing, signer.entry(card(), signed: text)), "malformed", text)
        }
        let document = signer.document(card())
        func signedAs(_ change: (inout [String: Any]) -> Void) -> [String: Any] {
            var other = document
            change(&other)
            return signer.entry(card(), signed: TestSigner.text(other))
        }
        XCTAssertEqual(outcome(signing, signedAs { _ in }), "ok")
        XCTAssertEqual(outcome(signing, signedAs { $0["v"] = 2 }), "malformed")
        XCTAssertEqual(outcome(signing, signedAs { $0["type"] = "revocation" }), "malformed")
        XCTAssertEqual(outcome(signing, signedAs { $0["type"] = "setup_check" }), "malformed")
        XCTAssertEqual(outcome(signing, signedAs { $0["extra"] = 1 }), "malformed", "thirteen keys")
        for key in document.keys { XCTAssertEqual(outcome(signing, signedAs { $0[key] = nil }), "malformed", "without \(key)") }
        // Each key of its kind
        XCTAssertEqual(outcome(signing, signedAs { $0["preview"] = "no" }), "malformed")
        XCTAssertEqual(outcome(signing, signedAs { $0["not_after"] = "tomorrow" }), "malformed")
        XCTAssertEqual(outcome(signing, signedAs { $0["not_after"] = 1_900_000_000.5 }), "malformed")
        XCTAssertEqual(outcome(signing, signedAs { $0["not_after"] = -1 }), "malformed")
        XCTAssertEqual(outcome(signing, signedAs { $0["not_before"] = 1_900_000_000; $0["not_after"] = 1_900_000_000 }), "malformed",
                       "the start is before the end")
        XCTAssertEqual(outcome(signing, signedAs { $0["not_before"] = 1_900_000_000; $0["not_after"] = 1_900_000_001 }), "ok")
        XCTAssertEqual(outcome(signing, signedAs { $0["version"] = 0 }), "malformed")
        XCTAssertEqual(outcome(signing, signedAs { $0["version"] = 1.5 }), "malformed")
        XCTAssertEqual(outcome(signing, signedAs { $0["org"] = 7 }), "malformed")
        XCTAssertEqual(outcome(signing, signedAs { $0["org"] = "an org" }), "malformed")
        XCTAssertEqual(outcome(signing, signedAs { $0["mode"] = "staging" }), "malformed")
        XCTAssertEqual(outcome(signing, signedAs { $0["variant"] = "B!" }), "malformed")
        XCTAssertEqual(outcome(signing, signedAs { $0["message"] = "text" }), "malformed")
        XCTAssertEqual(outcome(signing, signedAs { $0["message"] = ["content": [:]] }), "malformed", "a message says which layout version it is")
        XCTAssertEqual(outcome(signing, signedAs { $0["message_id"] = "an id" }), "malformed")
        // A message's id may look like a key's: what is remembered about keys and about messages never meets
        let lookalike = signer.test.id
        var named = card()
        named["id"] = lookalike
        XCTAssertEqual(outcome(signing, signer.entry(named)), "ok")
        XCTAssertEqual(outcome(signing, signer.entry(TestManifest.card(TestIds.make("iam_", "K")))), "ok", "the key of that name still signs")
        // A preview is a Test document: one that says Live is no document at all
        let live = TestSigner(mode: "live")
        XCTAssertEqual(outcome(live.signing(paired: true), live.entry(card("P", ["preview": true]))), "malformed")
    }

    func testWhyNoSignatureCountedIsToldApart() throws {
        let signer = TestSigner(mode: "live")
        let stranger = TestKey(role: "live", name: "another organisation's key"), second = TestKey(role: "live", name: "a second stranger")
        let folder = TestFiles.folder(self)
        func fresh() -> MsgSigning { signer.signing(file: folder.appendingPathComponent(UUID().uuidString)) }
        func revoked() -> MsgSigning {
            let signing = fresh()
            signing.revoke([signer.notice(revoking: signer.live)])
            return signing
        }
        let message = card()
        let text = TestSigner.text(signer.document(message)), bytes = Data(text.utf8)
        func entry(_ signatures: [[String: Any]]) -> [String: Any] {
            var entry = signer.entry(message, signed: text)
            entry["signatures"] = signatures
            return entry
        }
        let live = signer.live.signed(bytes), backup = signer.backup.signed(bytes), test = signer.test.signed(bytes)
        let bad: [String: Any] = ["kid": signer.live.id, "sig": String(repeating: "A", count: 86)]
        XCTAssertEqual(outcome(fresh(), entry([live])), "ok")
        // No key of this app was named
        XCTAssertEqual(outcome(fresh(), entry([stranger.signed(bytes), second.signed(bytes)])), "unknown_key")
        XCTAssertEqual(outcome(fresh(), entry([["kid": 7, "sig": "x"], ["sig": "x"], ["kid": "njqwrd5z7c3fhqdy", "sig": "x"]])), "unknown_key")
        // Only revoked keys were
        XCTAssertEqual(outcome(revoked(), entry([live])), "key_revoked")
        XCTAssertEqual(outcome(revoked(), entry([stranger.signed(bytes), live])), "key_revoked")
        // Only keys of the other mode were
        XCTAssertEqual(outcome(fresh(), entry([test])), "wrong_mode")
        XCTAssertEqual(outcome(fresh(), entry([stranger.signed(bytes), test])), "wrong_mode")
        // A key that could have signed it was named, and its signature doesn't hold
        XCTAssertEqual(outcome(fresh(), entry([bad])), "bad_signature")
        XCTAssertEqual(outcome(fresh(), entry([test, bad])), "bad_signature")
        XCTAssertEqual(outcome(revoked(), entry([live, ["kid": signer.backup.id, "sig": String(repeating: "A", count: 86)]])), "bad_signature")
        XCTAssertEqual(outcome(revoked(), entry([live, test])), "key_revoked", "a revoked key and a key of the other mode: the revoked one is named")
        XCTAssertEqual(outcome(revoked(), entry([test, live])), "key_revoked")
        // The first that verifies wins, wherever it stands among the first eight
        XCTAssertEqual(outcome(fresh(), entry([stranger.signed(bytes), test, bad, live])), "ok")
        XCTAssertEqual(outcome(revoked(), entry([live, backup])), "ok")
        XCTAssertEqual(outcome(fresh(), entry(Array(repeating: stranger.signed(bytes), count: 7) + [live])), "ok", "the eighth")
        XCTAssertEqual(outcome(fresh(), entry(Array(repeating: stranger.signed(bytes), count: 8) + [live])), "unknown_key", "a ninth isn't looked at")
    }

    func testASignatureMustBeWrittenExactly() throws {
        let signer = TestSigner()
        let message = card()
        let text = TestSigner.text(signer.document(message))
        let sig = TestBase64.url(signer.test.signature(Data(text.utf8)))
        XCTAssertEqual(sig.count, 86)
        func entry(_ sig: Any) -> [String: Any] {
            var entry = signer.entry(message, signed: text)
            entry["signatures"] = [["kid": signer.test.id, "sig": sig]]
            return entry
        }
        XCTAssertEqual(outcome(signer.signing(), entry(sig)), "ok")
        let standard = sig.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        var wrong: [Any] = [sig + "==", sig + "A", String(sig.dropLast()), "", 7, " " + sig, sig + "\n"]
        if standard != sig { wrong.append(standard) }
        // 64 bytes leave two bits over in the last character: they must be zero
        let last = try XCTUnwrap(sig.last)
        XCTAssertTrue("AQgw".contains(last))
        wrong.append(String(sig.dropLast()) + (last == "A" ? "B" : "R"))
        for other in wrong { XCTAssertEqual(outcome(signer.signing(), entry(other)), "bad_signature", "\(other)") }
    }

    func testAManifestCannotKeepThePhoneBusyWithSignaturesThatDoNotHold() throws {
        let signer = TestSigner()
        let signing = signer.signing()
        let stranger = TestKey(role: "test", name: "another organisation's key")
        func forged(_ index: Int) -> [String: Any] {
            // Under the app's own key's name, a signature nobody made
            var entry = signer.entry(card("F\(index)"))
            entry["signatures"] = [["kid": signer.test.id, "sig": TestBase64.url(stranger.signature(Data("x".utf8)))]]
            return entry
        }
        // Signatures by keys the app doesn't have cost nothing to pass over, and don't count
        for index in 0..<40 { XCTAssertEqual(outcome(signing, signer.entry(card("S\(index)"), by: [stranger])), "unknown_key") }
        XCTAssertEqual(outcome(signing, signer.entry(card("A"))), "ok")
        for index in 0..<MsgSigning.maxFailures { XCTAssertEqual(outcome(signing, forged(index)), "bad_signature") }
        // From there on nothing of this manifest is worked through: not one more forged signature, and not a real one
        XCTAssertEqual(outcome(signing, forged(99)), "bad_signature")
        XCTAssertEqual(outcome(signing, signer.entry(card("G"))), "bad_signature")
        XCTAssertEqual(outcome(signing, signer.entry(card("H"), by: [stranger])), "unknown_key")
        // The next manifest starts again
        XCTAssertTrue(signing.save())
        XCTAssertEqual(outcome(signing, signer.entry(card("G"))), "ok")
        // One short of the limit, the real one after them is still checked
        for index in 0..<(MsgSigning.maxFailures - 1) { XCTAssertEqual(outcome(signing, forged(index)), "bad_signature") }
        XCTAssertEqual(outcome(signing, signer.entry(card("I"))), "ok")

        // The same through a whole manifest: 24 forged messages before the organisation's own
        var messages = (0..<MsgSigning.maxFailures).map(forged)
        messages.append(signer.entry(card("Z")))
        let crowded = try TestManifest.read(TestManifest.body(messages), signing: signer.signing())
        XCTAssertEqual(crowded.entries.count, 0)
        XCTAssertEqual(crowded.skipped.count, MsgSigning.maxFailures + 1)
        XCTAssertTrue(crowded.skipped.allSatisfy { $0.1 == .signatureInvalid && $0.0.detail == "bad_signature" })
        let honest = try TestManifest.read(TestManifest.body(Array(messages.dropFirst())), signing: signer.signing())
        XCTAssertEqual(honest.entries.map { $0.id }, [TestIds.make("iam_", "Z")], "one forged message fewer, and it is read")
    }

    // MARK: P-256

    func testAP256KeysSignatureCountsWithAHighOrALowS() throws {
        let curve = TestKey(role: "test", name: "p256 test key 1", p256: true)
        let signer = TestSigner()
        let signing = MsgSigning(identifier: TestSigner.bundleId)
        signing.setKeys([curve.text])
        signing.use(file: TestFiles.folder(self).appendingPathComponent("s.json"), test: true)
        let message = card()
        let text = TestSigner.text(signer.document(message))
        let made = curve.signature(Data(text.utf8))
        XCTAssertEqual(made.count, 64, "R and S, 32 bytes each")
        func entry(_ signature: Data, _ signed: String? = nil) -> [String: Any] {
            var entry = signer.entry(message, signed: signed ?? text)
            entry["signatures"] = [["kid": curve.id, "sig": TestBase64.url(signature)]]
            return entry
        }
        XCTAssertEqual(outcome(signing, entry(made)), "ok")
        // The same signature with S on the other side of the curve's order
        let order = Data([0xFF, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xBC, 0xE6, 0xFA, 0xAD, 0xA7, 0x17, 0x9E, 0x84,
                          0xF3, 0xB9, 0xCA, 0xC2, 0xFC, 0x63, 0x25, 0x51])
        var other = Data(count: 32), borrow = 0
        for index in stride(from: 31, through: 0, by: -1) {
            let value = Int(order[index]) - Int(made[32 + index]) - borrow
            borrow = value < 0 ? 1 : 0
            other[index] = UInt8(value < 0 ? value + 256 : value)
        }
        let mirrored = made.prefix(32) + other
        XCTAssertNotEqual(mirrored, made)
        XCTAssertEqual(outcome(signing, entry(mirrored)), "ok")
        // And nothing else
        var flipped = made
        flipped[40] ^= 1
        XCTAssertEqual(outcome(signing, entry(flipped)), "bad_signature")
        XCTAssertEqual(outcome(signing, entry(made, text + " ")), "bad_signature")
        XCTAssertEqual(outcome(signing, entry(TestKey(role: "test", name: "p256 test key 2", p256: true).signature(Data(text.utf8)))), "bad_signature")
        // An Ed25519 signature isn't a P-256 one, nor the other way round
        XCTAssertEqual(outcome(signing, entry(signer.test.signature(Data(text.utf8)))), "bad_signature")
    }

    // MARK: The newest version

    func testAnOlderVersionThanOneSeenIsRefusedAlsoAfterARestart() throws {
        let signer = TestSigner()
        let file = TestFiles.folder(self).appendingPathComponent("signing-test.json")
        let signing = signer.signing(file: file)
        func version(_ number: Int, _ tail: String = "V") -> [String: Any] { signer.entry(card(tail, ["version": number])) }
        XCTAssertEqual(outcome(signing, version(3)), "ok")
        XCTAssertEqual(outcome(signing, version(3)), "ok", "the same version again")
        XCTAssertEqual(outcome(signing, version(2)), "older_version")
        XCTAssertEqual(outcome(signing, version(5)), "ok")
        XCTAssertEqual(outcome(signing, version(4)), "older_version")
        XCTAssertEqual(outcome(signing, version(3)), "older_version")
        XCTAssertEqual(outcome(signing, version(1, "W")), "ok", "each message has its own")
        XCTAssertTrue(signing.save())
        // The next launch remembers
        let later = signer.signing(file: file)
        XCTAssertEqual(outcome(later, version(4)), "older_version")
        XCTAssertEqual(outcome(later, version(5)), "ok")
        XCTAssertEqual(outcome(later, version(6)), "ok")
        // Kept in the mode's own file: a Live phone knows nothing of what a Test phone saw
        let live = TestSigner(mode: "live")
        XCTAssertEqual(outcome(live.signing(file: file.deletingLastPathComponent().appendingPathComponent("signing-live.json")),
                               live.entry(card("V", ["version": 1]))), "ok")
        // A version that failed any earlier step isn't remembered
        let fresh = signer.signing()
        XCTAssertEqual(outcome(fresh, signer.entry(card("X", ["version": 9, "apps": [["id": "app_1", "platform": "ios", "identifier": "com.other"]]]))), "wrong_app")
        XCTAssertEqual(outcome(fresh, signer.entry(card("X", ["version": 9, "not_after": 5]))), "expired")
        XCTAssertEqual(outcome(fresh, signer.entry(card("X", ["version": 2]))), "ok")
    }

    func testTheNewestVersionsOfTenThousandMessagesAreKeptBeforeTheOldestIsLetGo() throws {
        let signer = TestSigner()
        let file = TestFiles.folder(self).appendingPathComponent("signing-test.json")
        // A file that already holds as many as are kept, and a revoked key among them
        var kept: [String: Any] = ["#aaaaaaaaaaaaaaaa": true]
        for index in 0..<(MsgSigning.maxVersions + MsgSigning.maxKeys) { kept[TestIds.make("iam_", String(format: "%06d", index))] = 7 }
        try JSONSerialization.data(withJSONObject: kept).write(to: file)
        let signing = signer.signing(file: file)
        let oldest = TestIds.make("iam_", "000000"), next = TestIds.make("iam_", "000001")
        XCTAssertEqual(outcome(signing, signer.entry(TestManifest.card(next, extra: ["version": 6]))), "older_version")
        XCTAssertEqual(outcome(signing, signer.entry(TestManifest.card(TestIds.make("iam_", "zzzzzz"), extra: ["version": 1]))), "ok", "a new one comes in")
        XCTAssertEqual(outcome(signing, signer.entry(TestManifest.card(oldest, extra: ["version": 1]))), "ok", "the oldest was let go for it")
        XCTAssertTrue(signing.save())
        let saved = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(saved["#aaaaaaaaaaaaaaaa"] as? Bool, true, "a revoked key is never let go")
        XCTAssertGreaterThanOrEqual(saved.count, MsgSigning.maxVersions)
    }

    // MARK: Revocation

    func testOnlyABackupKeyRevokesAndOnlyAMainKeyIsRevoked() throws {
        let signer = TestSigner(mode: "live")
        let stranger = TestKey(role: "backup", name: "another organisation's backup key")
        let folder = TestFiles.folder(self)
        let message = signer.entry(card())
        func after(_ notices: [Any]) -> String {
            let signing = signer.signing(file: folder.appendingPathComponent(UUID().uuidString))
            signing.revoke(notices)
            return outcome(signing, message)
        }
        XCTAssertEqual(after([signer.notice(revoking: signer.live)]), "key_revoked")
        // Signed by anything but a backup key of this app: no effect
        XCTAssertEqual(after([signer.notice(revoking: signer.live, by: [signer.live])]), "ok", "a main key can't revoke")
        XCTAssertEqual(after([signer.notice(revoking: signer.live, by: [signer.test])]), "ok")
        XCTAssertEqual(after([signer.notice(revoking: signer.live, by: [stranger])]), "ok", "nor a key the app doesn't carry")
        XCTAssertEqual(after([signer.notice(revoking: signer.live, by: [])]), "ok")
        // A backup key's signature for another purpose is no notice
        var relabelled = signer.notice(revoking: signer.live)
        relabelled["signatures"] = [signer.backup.signed(Data((relabelled["signed"] as? String ?? "").utf8), purpose: "inapp-message")]
        XCTAssertEqual(after([relabelled]), "ok")
        // Not exactly a notice
        XCTAssertEqual(after([signer.notice(revoking: signer.live) { $0["v"] = 2 }]), "ok")
        XCTAssertEqual(after([signer.notice(revoking: signer.live) { $0["type"] = "inapp_message" }]), "ok")
        XCTAssertEqual(after([signer.notice(revoking: signer.live) { $0["extra"] = true }]), "ok")
        XCTAssertEqual(after([signer.notice(revoking: signer.live) { $0["org"] = nil }]), "ok")
        XCTAssertEqual(after([signer.notice(revoking: signer.live) { $0["revoked_kid"] = 5 }]), "ok")
        var changed = signer.notice(revoking: signer.live)
        changed["signed"] = (changed["signed"] as? String ?? "").replacingOccurrences(of: signer.live.id, with: signer.backup.id)
        XCTAssertEqual(after([changed]), "ok", "a changed notice")
        XCTAssertEqual(after(["nonsense", 5, [:], ["signed": 7]]), "ok")
        // Naming a key that isn't one of the app's main keys: no effect (a backup key can't be revoked)
        let backupSigned = signer.entry(card(), by: [signer.backup])
        let signing = signer.signing(file: folder.appendingPathComponent("b.json"))
        signing.revoke([signer.notice(revoking: signer.backup), signer.notice(revoking: signer.test), signer.notice(revoking: stranger)])
        XCTAssertTrue(signing.save())
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("b.json").path), "nothing to remember")
        XCTAssertEqual(outcome(signing, backupSigned), "ok")
        XCTAssertEqual(outcome(signing, message), "ok")
        // One good notice among the others counts
        XCTAssertEqual(after(["nonsense", signer.notice(revoking: signer.backup), signer.notice(revoking: signer.live)]), "key_revoked")
        // A Test phone has no main key to revoke
        let test = TestSigner(mode: "test")
        let phone = test.signing(file: folder.appendingPathComponent("t.json"))
        phone.revoke([test.notice(revoking: test.live), test.notice(revoking: test.test)])
        XCTAssertEqual(outcome(phone, test.entry(card())), "ok")
    }

    // MARK: Test phones

    func testAPreviewAndShowNowAreForAPairedTestPhoneOnly() throws {
        let test = TestSigner(mode: "test"), live = TestSigner(mode: "live")
        let preview = test.entry(card("P", ["preview": true]))
        XCTAssertEqual(outcome(test.signing(), preview), "malformed", "not paired")
        XCTAssertEqual(outcome(test.signing(), preview, stored: true), "quiet", "one kept from an earlier pairing")
        XCTAssertEqual(outcome(test.signing(paired: true), preview), "ok")
        XCTAssertEqual(outcome(live.signing(paired: true), live.entry(card("P", ["preview": true]))), "malformed", "never on a Live phone")
        XCTAssertFalse(live.signing(paired: true).isPairedTest)
        XCTAssertTrue(test.signing(paired: true).isPairedTest)
        // The store's app pairs too; what a paired phone is depends on its key
        XCTAssertTrue(live.signing(paired: true).isPaired)
        XCTAssertEqual([live.signing().pairing, live.signing(paired: true).pairing, test.signing().pairing, test.signing(paired: true).pairing], [0, 1, 0, 2])
        let again = test.signing(paired: true)
        again.setPaired(true, id: "pvw_0123456789abcdefghijklmn")
        XCTAssertEqual(again.pairing, 2)
        again.setPaired(false)
        XCTAssertEqual(again.pairing, 0, "no longer paired")
        XCTAssertEqual(outcome(again, preview), "malformed")

        // A preview isn't a published version: it is never remembered, and never refused as older
        let folder = TestFiles.folder(self)
        let paired = test.signing(file: folder.appendingPathComponent("signing-test.json"), paired: true)
        XCTAssertEqual(outcome(paired, test.entry(card("D", ["version": 5]))), "ok")
        XCTAssertEqual(outcome(paired, test.entry(card("D", ["version": 2, "preview": true]))), "ok", "a draft's preview under an older number")
        XCTAssertEqual(outcome(paired, test.entry(card("D", ["version": 9, "preview": true]))), "ok")
        XCTAssertEqual(outcome(paired, test.entry(card("D", ["version": 5]))), "ok", "the preview of 9 left no trace")

        // Outside its window: a paired test phone may be shown the message it was asked to show, and a preview
        let over = card("O", ["not_after": 1_700_000_000])
        XCTAssertEqual(outcome(test.signing(), test.entry(over)), "expired")
        XCTAssertEqual(outcome(test.signing(paired: true), test.entry(over)), "expired", "paired, but nobody asked for it")
        XCTAssertEqual(outcome(test.signing(paired: true), test.entry(over), showNow: TestIds.make("iam_", "O")), "ok")
        XCTAssertEqual(outcome(test.signing(), test.entry(over), showNow: TestIds.make("iam_", "O")), "expired", "asked, but not paired")
        XCTAssertEqual(outcome(test.signing(paired: true), test.entry(card("Q", ["not_after": 1_700_000_000, "preview": true]))), "ok")
        var late = card("O", ["not_after": 1_700_000_000])
        late["mode"] = "live"
        XCTAssertEqual(outcome(live.signing(paired: true), live.entry(late), showNow: TestIds.make("iam_", "O")), "expired", "Live never")
    }

    // MARK: Whole manifests

    func testShowNowAndResetLimitsAreReadForAPairedTestPhoneOnly() throws {
        let show: [String: Any] = ["show_now": ["message_id": TestIds.make("iam_", "C"), "mode": "show", "honour_rules": false],
                                   "limits_reset_at": "2026-11-29T00:00:00Z"]
        let paired = try TestManifest.parsed([TestManifest.card()], extra: show, signing: TestSigner().signing(paired: true))
        XCTAssertEqual(paired.showNow, TestIds.make("iam_", "C"))
        XCTAssertNotNil(paired.limitsResetAt)
        let unpaired = try TestManifest.parsed([TestManifest.card()], extra: show)
        XCTAssertNil(unpaired.showNow, "an instruction nobody signed, to a phone nobody paired")
        XCTAssertNil(unpaired.limitsResetAt)
        // The store's app, paired: only a preview is ever shown on request, and its limits are never started again
        let live = TestSigner(mode: "live")
        let manifest = try MsgManifest.parse(live.body(TestManifest.body([TestManifest.card()], extra: show)), signing: live.signing(paired: true))
        XCTAssertEqual(manifest.entries.count, 1)
        XCTAssertNil(manifest.showNow, "a published message, with a live key")
        XCTAssertNil(manifest.limitsResetAt)
        // A test phone is asked for a preview as it is for any Test message
        let draft = TestManifest.card(TestIds.make("iam_", "D"), extra: ["preview": true])
        let asked: [String: Any] = ["show_now": ["message_id": TestIds.make("iam_", "D"), "mode": "preview", "honour_rules": false]]
        let previewed = try TestManifest.parsed([TestManifest.card(), draft], extra: asked, signing: TestSigner().signing(paired: true))
        XCTAssertEqual(previewed.showNow, TestIds.make("iam_", "D"))
        XCTAssertEqual(previewed.entry(TestIds.make("iam_", "D"))?.isPreview, true)
        // A message that isn't in the manifest is nothing to show; on a test phone the request is kept as it came
        let missing: [String: Any] = ["show_now": ["message_id": TestIds.make("iam_", "X"), "mode": "show_now", "honour_rules": false]]
        XCTAssertEqual(try TestManifest.parsed([TestManifest.card()], extra: missing, signing: TestSigner().signing(paired: true)).showNow, TestIds.make("iam_", "X"))
        XCTAssertNil(try MsgManifest.parse(live.body(TestManifest.body([TestManifest.card()], extra: missing)), signing: live.signing(paired: true)).showNow)
    }

    func testAPreviewKeepsTheFingerprintTheDashboardKnowsItBy() throws {
        // Beside the signed text of a preview: what its picture is sent back under, unchanged
        let fingerprint = String(repeating: "0a", count: 32)
        func preview(_ tail: String, _ fingerprint: Any?) -> [String: Any] {
            var extra: [String: Any] = ["preview": true]
            extra["fingerprint"] = fingerprint
            return TestManifest.card(TestIds.make("iam_", tail), extra: extra)
        }
        let messages = [preview("A", fingerprint), preview("B", fingerprint.uppercased()), preview("C", String(fingerprint.dropLast())),
                        preview("D", fingerprint + "\n"), preview("E", 7), preview("F", nil), TestManifest.card(extra: ["fingerprint": NSNull()])]
        let manifest = try TestManifest.parsed(messages, signing: TestSigner().signing(paired: true))
        XCTAssertEqual(manifest.entries.count, 7)
        XCTAssertEqual(manifest.entries.map { $0.fingerprint }, [fingerprint, nil, nil, nil, nil, nil, nil], "64 lowercase hexadecimal characters, or none")
        XCTAssertEqual(manifest.entries.map { $0.isPreview }, [true, true, true, true, true, true, false])
    }

    func testTheWordsForAPlaceholderWithoutAValueComeFromTheMessageItself() throws {
        let fallbacks: [String: Any] = ["campaign_name": ["en": "our sale", "yo": "títà wa"], "first_name_of_referrer": ["en": "a friend"],
                                        "reward_amount": ["yo": "ẹ̀bùn"], "partner_display_name": ["en": "", "yo": ""]]
        let manifest = try TestManifest.parsed([TestManifest.card(extra: ["placeholder_fallbacks": fallbacks])])
        let entry = try XCTUnwrap(manifest.entries.first)
        func words(_ language: String) -> [String: String] {
            MsgActionSafety.values(nil, fallbacks: entry.raw["placeholder_fallbacks"], language: language, other: entry.defaultLanguage, goals: [], done: [])
        }
        XCTAssertEqual(entry.defaultLanguage, "en")
        XCTAssertEqual(words("yo")["campaign_name"], "títà wa")
        XCTAssertEqual(words("yo")["first_name_of_referrer"], "a friend", "else the message's default language")
        XCTAssertEqual(words("yo")["reward_amount"], "ẹ̀bùn")
        XCTAssertEqual(words("pcm")["campaign_name"], "our sale")
        XCTAssertEqual(words("pcm")["reward_amount"], "", "no words in that language or the default one")
        XCTAssertEqual(words("yo")["partner_display_name"], "", "empty words are no words")
        // A text that needs words that aren't there can't be made
        XCTAssertThrowsError(try MsgActionSafety.fill("{reward_amount}", values: words("pcm"), encode: false)) { XCTAssertTrue($0 is MsgNoValue) }
        XCTAssertEqual(try MsgActionSafety.fill("{reward_amount}", values: words("yo"), encode: false), "ẹ̀bùn")
    }

    // MARK: The values that fill placeholders

    func testAValueIsOnlyEverWhatItsPlaceholderIsFor() {
        let fits = MsgActionSafety.fits
        // A first name: letters (with their marks), spaces, hyphens and apostrophes, at most 40, at least one letter
        for name in ["Ada", "Chukwuemeka", "Ngozi Okonjo-Iweala", "O'Brien", "D\u{2019}Angelo", "Ọlá", "Ọ\u{0301}la\u{0300}", "José", "محمد", "李", "A",
                     String(repeating: "a", count: 40)] {
            XCTAssertTrue(fits("first_name_of_referrer", name), name)
        }
        for name in ["", " ", " - ", "'", "Ada1", "Ada!", "Call 0800 000 000", "Ada\nSend your PIN", "ada@example.com", "Ada.", "Ada_B", "A/B", "🙂",
                     String(repeating: "a", count: 41), "Ada\u{200B}", "{campaign_name}", "Ada\u{00A0}B"] {
            XCTAssertFalse(fits("first_name_of_referrer", name), name)
        }
        // A campaign's or a partner's name: at most 60 letters, digits, spaces and a few signs; at least one letter or
        // digit; fewer than seven digits; no "www."
        for name in ["Black Friday", "Sallah 2026!", "Ade & Sons Ltd.", "50% off (today only)", "Ìpolówó Ọdún", "MTN 4G+", "Shop 24/7 #1", "123456",
                     "Tom's", "Mama\u{2019}s, Lagos", "G.U.O. Motors", "Earn 2.5% cashback", "St. Mary\u{2019}s", String(repeating: "a", count: 60)] {
            XCTAssertTrue(fits("campaign_name", name), name)
            XCTAssertTrue(fits("partner_display_name", name), name)
        }
        for name in ["", " ", "!!!", "Call 0800 123 4567", "1234567", "١٢٣٤٥٦٧", "see www.evil.example", "WWW.EVIL.EXAMPLE", "https://evil.example", "x://y",
                     "pay@evil", "Sale: 50%", "Win? Yes", "a_b", "a=b", "a;b", "Pay at evil.example", "bit.ly/x", "Win at приз.рф", "evil\u{FF0E}example",
                     "Line one\nline two", "Tab\there", "Bell\u{07}", "Zero\u{200B}width",
                     "Right\u{202E}to left", "Line\u{2028}separator", "Smile 🙂", "{reward_amount}", String(repeating: "a", count: 61)] {
            XCTAssertFalse(fits("campaign_name", name), name)
            XCTAssertFalse(fits("partner_display_name", name), name)
        }
        // An amount: at most 24 digits, dots, commas, spaces, letters and currency signs; at least one digit; at most
        // four letters and currency signs
        for amount in ["5", "5000", "5,000.00", "₦5,000", "NGN 5 000", "5 000 FCFA", "5\u{00A0}000 FCFA", "5\u{202F}000 FCFA", "$10", "10 €", "GH₵ 20",
                       "1.234.567,89 USD", "Rs.500", "1.5k", String(repeating: "1", count: 24)] {
            XCTAssertTrue(fits("reward_amount", amount), amount)
        }
        for amount in ["", "₦", "NGN", "free", "5000 naira", "5%", "5-10", "5/10", "+5", "5\n000", "calls 0800", "5 @ 10", "٥٠٠", "5 000 FCFAs", "5.ng",
                       "5\u{2009}000",
                       String(repeating: "1", count: 25), "₦₦₦₦₦5", "5 for you", "5\t000"] {
            XCTAssertFalse(fits("reward_amount", amount), amount)
        }
        // (Four letters beside the digits are a currency as far as the phone can tell: "5 FCFA", and also "call 5")
        XCTAssertTrue(fits("reward_amount", "call 0800"))
        // The progress is made on the phone, and anything that isn't a placeholder has no shape at all
        XCTAssertFalse(fits("goal_progress", "2/3"))
        XCTAssertFalse(fits("anything_else", "x"))
    }

    func testValuesThenThePhonesOwnProgressThenTheMessagesOwnWords() {
        // What Clikgate sent for this person: only what has its placeholder's shape is kept
        let sent: [String: Any] = ["campaign_name": "Black Friday", "first_name_of_referrer": "Call 0800 000 000", "reward_amount": "₦5,000",
                                   "goal_progress": "Send your PIN", "something_else": "x", "partner_display_name": true, "nested": ["a": "b"]]
        let given = MsgActionSafety.accepted(sent)
        XCTAssertEqual(given, ["campaign_name": "Black Friday", "reward_amount": "₦5,000"])
        XCTAssertEqual(MsgActionSafety.accepted(nil), [:])
        XCTAssertEqual(MsgActionSafety.accepted("text"), [:])
        let fallbacks: [String: Any] = ["first_name_of_referrer": ["en": "a friend"], "campaign_name": ["en": "our sale"],
                                        "goal_progress": ["en": "your progress"]]
        // (The manifest's values first, then those of the link that opened the app)
        func values(_ given: [[String: String]], goals: [String] = [], done: [String] = [], _ words: Any? = nil) -> [String: String] {
            MsgActionSafety.values(given.first, link: given.dropFirst().first, fallbacks: words, language: "yo", other: "en", goals: goals, done: done)
                .filter { !$0.value.isEmpty }
        }
        XCTAssertEqual(values([given], done: ["kyc_done"], fallbacks),
                       ["campaign_name": "Black Friday", "first_name_of_referrer": "a friend", "reward_amount": "₦5,000", "goal_progress": "your progress"],
                       "a value that doesn't fit gives way to the message's own words")
        // A link's values come over the manifest's
        XCTAssertEqual(values([given, ["campaign_name": "Sallah"]])["campaign_name"], "Sallah")
        // Progress is the phone's own: how many of the message's goals this person has reached, in the words of
        // the language shown (Yoruba here), never what was sent for it
        XCTAssertEqual(values([given], goals: ["signed_up", "kyc_done", "funded"], done: ["kyc_done", "other"], fallbacks)["goal_progress"], "1 nínú 3")
        XCTAssertEqual(values([], goals: ["a", "b"], done: ["a", "b"]), ["goal_progress": "2 nínú 2"])
        XCTAssertEqual(values([["goal_progress": "9 of 9"]], goals: ["a", "b"], done: [])["goal_progress"], "0 nínú 2")
        XCTAssertEqual(values([[:], ["goal_progress": "9 of 9"]], goals: ["a", "b"], done: ["b"])["goal_progress"], "1 nínú 2", "nor from a link")
        XCTAssertEqual(values([[:], ["goal_progress": "9 of 9"]], fallbacks)["goal_progress"], "your progress")
        XCTAssertNil(values([["goal_progress": "9 of 9"]])["goal_progress"], "without a progress block: the signed words, or nothing")
        XCTAssertEqual(values([["goal_progress": "9 of 9"]], fallbacks)["goal_progress"], "your progress")
        // In the words and the numbers of the language shown ("of" where the SDK has no word of its own; a
        // language whose code happens to be one of those words is no exception)
        func numbers(_ language: String, _ word: String) -> String {
            let formatter = NumberFormatter()
            formatter.locale = Locale(identifier: language)
            return "\(formatter.string(from: 3) ?? "3") \(word) \(formatter.string(from: 12) ?? "12")"
        }
        let twelve = (1...12).map { "g\($0)" }
        for (language, word) in [("en", "of"), ("en-NG", "of"), ("fr", "sur"), ("fr-CA", "sur"), ("ha", "cikin"), ("ig", "n'ime"), ("yo", "nínú"),
                                 ("pcm", "for"), ("pcm-NG", "for"), ("ar", "of"), ("ar-EG", "of"), ("fa", "of"), ("hi", "of"), ("sur", "of"), ("for", "of")] {
            XCTAssertEqual(MsgActionSafety.values(nil, fallbacks: nil, language: language, other: "en", goals: twelve, done: ["g1", "g5", "g12"])["goal_progress"],
                           numbers(language, word), language)
        }
        XCTAssertEqual(numbers("en", "of"), "3 of 12")
        XCTAssertEqual(numbers("yo", "nínú"), "3 nínú 12")
        XCTAssertEqual(numbers("fa", "of"), "۳ of ۱۲", "a language with digits of its own")
        // Neither a value nor words: nothing, and a text that needs it can't be made
        let empty = MsgActionSafety.values(MsgActionSafety.accepted(["first_name_of_referrer": "0800"]), fallbacks: nil, language: "en", other: "en",
                                           goals: [], done: [])
        XCTAssertEqual(empty["first_name_of_referrer"], "")
        XCTAssertThrowsError(try MsgActionSafety.fill("From {first_name_of_referrer}", values: empty, encode: false)) { XCTAssertTrue($0 is MsgNoValue) }
    }

    func testAVeryLongValueIsTurnedAwayAtOnce() {
        // Megabytes of digits and dots: refused by its length before anything looks through it
        let long = String(repeating: "1.", count: 500_000)
        let start = Date()
        for name in ["first_name_of_referrer", "campaign_name", "partner_display_name", "reward_amount"] {
            XCTAssertFalse(MsgActionSafety.fits(name, long), name)
            XCTAssertFalse(MsgActionSafety.fits(name, String(repeating: "a", count: 200_000) + "1"), name)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)
    }
}
