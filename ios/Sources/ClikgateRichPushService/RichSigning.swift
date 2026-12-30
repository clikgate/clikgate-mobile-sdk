import CryptoKit
import Foundation

/// One of the organisation's own public keys, as the app carries it: `cgpk_<role>_<body>` (the same keys in-app
/// messages are checked with). The body is lowercase base32 without padding of an algorithm byte (1: Ed25519,
/// 2: ECDSA P-256), the key and four bytes of checksum.
struct RichKey {
    /// 0 live, 1 backup, 2 test.
    let role: Int
    let id: String
    private let isP256: Bool
    private let bytes: Data

    /// Nil unless `text` is a public key in exactly the published form.
    init?(_ text: String) {
        let parts = text.components(separatedBy: "_")
        guard parts.count == 3, parts[0] == "cgpk", let role = ["live", "backup", "test"].firstIndex(of: parts[1]),
              let body = RichSigning.base32(parts[2]), body.count == 37 || body.count == 69 else { return nil }
        let end = body.count - 4, named = body.subdata(in: 0..<end)
        var checked = Data(("cgpk_" + parts[1] + "_").utf8)
        checked.append(named)
        isP256 = end == 65
        var key = named
        // P-256: X and Y behind the byte that says "a whole point", so a point off the curve is refused
        if isP256 { key[key.startIndex] = 4 } else { key = body.subdata(in: 1..<end) }
        bytes = key
        self.role = role
        id = RichSigning.base32(RichSigning.sha256(named))
        guard body[body.startIndex] == (isP256 ? 2 : 1),
              RichSigning.sha256(checked).prefix(4) == body.subdata(in: end..<end + 4),
              !isP256 || (try? P256.Signing.PublicKey(x963Representation: bytes)) != nil else { return nil }
    }

    /// True when `signature` (64 bytes) is this key's signature of a document with `digest` for `purpose`: the key
    /// signs four short lines that name the purpose, the key and the digest, never the document itself.
    func verifies(_ signature: Data, purpose: String, digest: String) -> Bool {
        let input = Data(["clikgate-signature-v1", purpose, id, digest, ""].joined(separator: "\n").utf8)
        if isP256 {
            guard let key = try? P256.Signing.PublicKey(x963Representation: bytes),
                  let made = try? P256.Signing.ECDSASignature(rawRepresentation: signature) else { return false }
            return key.isValidSignature(made, for: input)
        }
        return (try? Curve25519.Signing.PublicKey(rawRepresentation: bytes))?.isValidSignature(signature, for: input) == true
    }
}

/// The check a push design passes before anything of it is drawn: it carries the organisation's own signature,
/// made on the organisation's own servers with a key whose public half is built into this app. There is no key of
/// Clikgate's to trust, and nothing beside the signed text can change a design.
enum RichSigning {
    static let maxKeys = 8
    /// A signed design is a few kilobytes; anything larger isn't read.
    static let maxBytes = 65_536

    /// The organisation's public keys, at most eight, each once; one that can't be read is left out.
    static func keys(_ texts: [String]) -> [RichKey] {
        var taken: [RichKey] = []
        for text in texts where taken.count < maxKeys {
            guard let key = RichKey(text.trimmingCharacters(in: .whitespacesAndNewlines)),
                  !taken.contains(where: { $0.id == key.id }) else { continue }
            taken.append(key)
        }
        return taken
    }

    /// The signed text of `entry` (`{"signed": "<text>", "signatures": [{"kid", "sig"}]}`) when one of its first
    /// eight signatures is by one of `keys` and holds for `purpose`; nil for anything else. The caller gives only
    /// the keys that may sign it: for a design the live and backup keys (Live) or the test keys (Test), less the
    /// revoked ones; for a revocation notice the backup keys.
    static func verified(_ entry: [String: Any]?, keys: [RichKey], purpose: String) -> [String: Any]? {
        guard let text = entry?["signed"] as? String, let signatures = entry?["signatures"] as? [Any] else { return nil }
        let bytes = Data(text.utf8)
        guard bytes.count <= maxBytes else { return nil }
        let digest = hex(sha256(bytes))
        for raw in signatures.prefix(maxKeys) {
            guard let signature = raw as? [String: Any], let id = signature["kid"] as? String,
                  let made = self.signature(signature["sig"] as? String) else { continue }
            for key in keys where key.id == id && key.verifies(made, purpose: purpose, digest: digest) {
                return (try? JSONSerialization.jsonObject(with: bytes)) as? [String: Any]
            }
        }
        return nil
    }

    /// A signature as it is written: 64 bytes in base64url without padding (86 characters).
    static func signature(_ text: String?) -> Data? {
        guard let text = text, text.utf8.count == 86,
              text.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) || $0 == 45 || $0 == 95 }),
              let last = text.last, "AQgw".contains(last) else { return nil }
        return Data(base64Encoded: text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "==")
    }

    static func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    static func hex(_ data: Data) -> String {
        var out = ""
        for byte in data { out += String(byte >> 4, radix: 16) + String(byte & 15, radix: 16) }
        return out
    }

    /// Strict base32 (RFC 4648 alphabet, lowercase, no padding, unused bits zero), or nil.
    static func base32(_ text: String) -> Data? {
        var out = Data(capacity: text.utf8.count * 5 / 8)
        var buffer = 0, bits = 0
        for c in text.utf8 {
            // a to z are 0 to 25, 2 to 7 are 26 to 31
            let value = Int(c) - (c >= 97 ? 97 : 24)
            guard c <= 122, value >= 0, value < 32, c >= 97 || value >= 26 else { return nil }
            buffer = buffer << 5 | value
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8(buffer >> bits & 255))
                buffer &= 1 << bits - 1
            }
        }
        return buffer == 0 && bits < 5 ? out : nil
    }

    /// A key's id: the first ten bytes of `digest` in base32 (sixteen characters).
    static func base32(_ digest: Data) -> String {
        var out = "", buffer = 0, bits = 0
        for byte in digest.prefix(10) {
            buffer = buffer << 8 | Int(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                let value = buffer >> bits & 31
                out.unicodeScalars.append(Unicode.Scalar(UInt8(value < 26 ? 97 + value : 24 + value)))
            }
        }
        return out
    }
}
