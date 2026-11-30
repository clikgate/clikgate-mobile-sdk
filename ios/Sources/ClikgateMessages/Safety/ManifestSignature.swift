import CryptoKit
import Foundation

/// Checks that a manifest really came from Clikgate before anything in it is used.
///
/// Every manifest body is signed with Ed25519; the signature and the key's id travel in the `Clikgate-Signature`
/// header (`keyid="im1", sig="<base64url>"`). The signature covers the exact bytes of the body, so the body is
/// checked before it is parsed. A manifest that fails the check is dropped, and the last good one stays in use.
///
/// Keys:
/// - **Pinned keys** ship inside the SDK. A manifest that names a pinned key id must verify with that key; a key
///   fetched later can never replace it.
/// - **Fetched keys** come only from the keys endpoint of the same API host, over TLS, and only for key ids that
///   aren't pinned (a rotation publishes the new key there before signing with it).
struct MsgManifestKeys: Sendable {
    /// Key id → raw 32-byte Ed25519 public key.
    private(set) var pinned: [String: Data]
    private(set) var fetched: [String: Data] = [:]

    init(pinned: [String: Data] = MsgManifestKeys.shipped) {
        self.pinned = pinned
    }

    /// The production signing keys this SDK version ships with (key id → base64url of the raw public key).
    /// Filled in from the published keys before a release; empty in development builds, where every key comes
    /// from the keys endpoint of the configured API host.
    static let shippedText: [String: String] = [:]

    static var shipped: [String: Data] {
        var keys: [String: Data] = [:]
        for (id, text) in shippedText {
            if let raw = base64URL(text), raw.count == 32 { keys[id] = raw }
        }
        return keys
    }

    func key(_ id: String) -> Data? { pinned[id] ?? fetched[id] }

    /// Adds the keys endpoint's answer (`{"keys": {"<key id>": "<base64url>"}}`). Pinned ids are never replaced.
    /// Returns how many keys are new.
    @discardableResult
    mutating func addFetched(_ keys: [String: String]) -> Int {
        var added = 0
        for (id, text) in keys where pinned[id] == nil {
            guard id.utf8.count <= 40, let raw = Self.base64URL(text), raw.count == 32 else { continue }
            if fetched[id] != raw { added += 1 }
            fetched[id] = raw
        }
        return added
    }

    static func base64URL(_ text: String) -> Data? {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s.append("=") }
        return Data(base64Encoded: s)
    }
}

enum MsgManifestSignature {
    enum Failure: Error, Equatable {
        /// No header, or one that can't be read.
        case missing
        /// The key id isn't known yet: fetch the keys endpoint (at most once an hour) and try again.
        case unknownKey(String)
        /// The signature doesn't match the body.
        case invalid
    }

    /// `keyid="im1", sig="..."` → (key id, signature bytes).
    static func parseHeader(_ header: String?) -> (keyId: String, signature: Data)? {
        guard let header = header, header.utf8.count <= 400 else { return nil }
        var fields: [String: String] = [:]
        for part in header.split(separator: ",") {
            let pair = part.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { return nil }
            let name = pair[0].trimmingCharacters(in: .whitespaces).lowercased()
            let value = pair[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            fields[name] = value
        }
        guard let id = fields["keyid"], !id.isEmpty, let text = fields["sig"],
              let signature = MsgManifestKeys.base64URL(text), signature.count == 64 else { return nil }
        return (id, signature)
    }

    /// Verifies `body` against the header with the known keys.
    static func verify(body: Data, header: String?, keys: MsgManifestKeys) -> Result<Void, Failure> {
        do { try MsgFault.hit(.manifestVerify) } catch { return .failure(.invalid) }
        guard let (id, signature) = parseHeader(header) else { return .failure(.missing) }
        guard let raw = keys.key(id) else { return .failure(.unknownKey(id)) }
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              key.isValidSignature(signature, for: body) else { return .failure(.invalid) }
        return .success(())
    }
}
