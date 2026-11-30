import CryptoKit
import XCTest
@testable import ClikgateMessages

final class ManifestSignatureTests: XCTestCase {
    private struct Sample {
        let body: Data, header: String, keys: [String: String], otherHeader: String, otherKey: [String: String]
    }

    /// A manifest signed with the same steps the API uses (`Fixtures/manifest_signature.json`).
    private func sample() throws -> Sample {
        let json = try XCTUnwrap(TestFiles.json("manifest_signature.json") as? [String: Any])
        return Sample(body: Data(try XCTUnwrap(json["body"] as? String).utf8), header: try XCTUnwrap(json["header"] as? String),
                      keys: try XCTUnwrap(json["keys"] as? [String: String]), otherHeader: try XCTUnwrap(json["other_header"] as? String),
                      otherKey: try XCTUnwrap(json["other_key"] as? [String: String]))
    }

    private func pinned(_ keys: [String: String]) -> MsgManifestKeys {
        var out: [String: Data] = [:]
        for (id, text) in keys { out[id] = MsgManifestKeys.base64URL(text) }
        return MsgManifestKeys(pinned: out)
    }

    func testAManifestSignedByTheApiVerifies() throws {
        let sample = try sample()
        XCTAssertNoThrow(try MsgManifestSignature.verify(body: sample.body, header: sample.header, keys: pinned(sample.keys)).get())
    }

    func testAChangedBodyOrSignatureIsRefused() throws {
        let sample = try sample()
        var body = sample.body
        body[body.count / 2] ^= 1
        XCTAssertEqual(MsgManifestSignature.verify(body: body, header: sample.header, keys: pinned(sample.keys)).failure, .invalid)
        XCTAssertEqual(MsgManifestSignature.verify(body: sample.body + Data(" ".utf8), header: sample.header, keys: pinned(sample.keys)).failure, .invalid)
        // Another key's signature under this key id
        let forged = sample.otherHeader.replacingOccurrences(of: "im2", with: "im1")
        XCTAssertEqual(MsgManifestSignature.verify(body: sample.body, header: forged, keys: pinned(sample.keys)).failure, .invalid)
    }

    func testAMissingOrBrokenHeaderIsRefused() throws {
        let sample = try sample()
        let keys = pinned(sample.keys)
        for header in [nil, "", "sig=\"abc\"", "keyid=\"im1\"", "keyid=\"im1\", sig=\"not base64 !!\"", "keyid=\"im1\", sig=\"AAAA\"",
                       String(repeating: "x", count: 500)] {
            XCTAssertEqual(MsgManifestSignature.verify(body: sample.body, header: header, keys: keys).failure, .missing, header ?? "nil")
        }
    }

    func testTheHeaderIsReadWhateverItsSpacingOrOrder() throws {
        let sample = try sample()
        let parsed = try XCTUnwrap(MsgManifestSignature.parseHeader(sample.header))
        let signature = sample.header.components(separatedBy: "sig=\"")[1].dropLast()
        XCTAssertEqual(parsed.keyId, "im1")
        XCTAssertEqual(MsgManifestSignature.parseHeader("sig=\"\(signature)\",keyid=\"im1\"")?.signature, parsed.signature)
        XCTAssertEqual(MsgManifestSignature.parseHeader(" KeyId = im1 ,  sig = \(signature) ")?.signature, parsed.signature)
    }

    func testAnUnknownKeyIdAsksForTheKeysAndThenVerifies() throws {
        let sample = try sample()
        var keys = MsgManifestKeys(pinned: [:])
        XCTAssertEqual(MsgManifestSignature.verify(body: sample.body, header: sample.header, keys: keys).failure, .unknownKey("im1"))
        XCTAssertEqual(keys.addFetched(sample.keys), 1)
        XCTAssertEqual(keys.addFetched(sample.keys), 0)
        XCTAssertNoThrow(try MsgManifestSignature.verify(body: sample.body, header: sample.header, keys: keys).get())
    }

    func testAFetchedKeyNeverReplacesAPinnedOne() throws {
        let sample = try sample()
        var keys = pinned(sample.keys)
        // Someone serves another key under the pinned id
        XCTAssertEqual(keys.addFetched(["im1": try XCTUnwrap(sample.otherKey["im2"])]), 0)
        let forged = sample.otherHeader.replacingOccurrences(of: "im2", with: "im1")
        XCTAssertEqual(MsgManifestSignature.verify(body: sample.body, header: forged, keys: keys).failure, .invalid)
        XCTAssertNoThrow(try MsgManifestSignature.verify(body: sample.body, header: sample.header, keys: keys).get())
        // A new key id (a rotation) is accepted next to it
        XCTAssertEqual(keys.addFetched(sample.otherKey), 1)
        XCTAssertNoThrow(try MsgManifestSignature.verify(body: sample.body, header: sample.otherHeader, keys: keys).get())
    }

    func testKeysThatAreNot32BytesAreIgnored() {
        var keys = MsgManifestKeys(pinned: [:])
        XCTAssertEqual(keys.addFetched(["short": "AAAA", "bad": "!!!", String(repeating: "k", count: 50): "fSIlH21xceBwQNrdYIXm2bCF-akpwWCxjSMWdwOO-bA"]), 0)
        XCTAssertNil(keys.key("short"))
    }

    func testAFreshKeyPairRoundTrips() throws {
        let key = Curve25519.Signing.PrivateKey()
        let body = Data("{\"active\":false}".utf8)
        let signature = try key.signature(for: body)
        let encode: (Data) -> String = {
            $0.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        let keys = MsgManifestKeys(pinned: ["k9": key.publicKey.rawRepresentation])
        XCTAssertNoThrow(try MsgManifestSignature.verify(body: body, header: "keyid=\"k9\", sig=\"\(encode(signature))\"", keys: keys).get())
    }

    func testAFaultWhileVerifyingRefusesTheManifest() throws {
        let sample = try sample()
        MsgFault.arm(.manifestVerify, .error(nil), times: 1)
        defer { MsgFault.disarmAll() }
        XCTAssertEqual(MsgManifestSignature.verify(body: sample.body, header: sample.header, keys: pinned(sample.keys)).failure, .invalid)
    }
}
