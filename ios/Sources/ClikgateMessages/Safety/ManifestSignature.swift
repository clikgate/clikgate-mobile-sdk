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
///   that arrives later can never replace it.
/// - **On Clikgate's own API nothing else is trusted.** A key id nobody pinned can't be made known by serving it:
///   the keys endpoint's answer counts only when it is itself signed by a key the phone already trusts (a pinned
///   one, or one that such an answer brought in earlier), which is how a new key is rotated in without an SDK
///   release: the next key is listed, signed by the key in use, well before it signs anything, and the list is
///   asked for once a day. The newest list is the one that counts: a key it no longer names is retired, and a
///   list made before the one already held is ignored, so an old answer can never bring a retired key back.
/// - **On any other API address** (a test environment of the developer's own) the keys that server lists are
///   used, for that address's manifests only: they never count on Clikgate's own API.
struct MsgManifestKeys: Sendable {
    /// Key id → raw 32-byte Ed25519 public key.
    private(set) var pinned: [String: Data]
    /// Brought in by a keys answer that a trusted key signed.
    private(set) var fetched: [String: Data] = [:]
    /// Listed by an API address that isn't Clikgate's own.
    private(set) var listed: [String: Data] = [:]
    /// When the lists those two came from were made (`generated_at`, seconds since 1970; 0 when not known).
    var fetchedMade = 0.0
    var listedMade = 0.0
    /// A key list never has more keys than this (the one in use, the next one, a few older ones).
    static let maxListed = 8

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

    /// The key for a manifest (or a keys answer) from Clikgate's own API, or with `ownAPI` false from another
    /// address.
    func key(_ id: String, ownAPI: Bool = true) -> Data? {
        pinned[id] ?? fetched[id] ?? (ownAPI ? nil : listed[id])
    }

    /// Adds keys (`{"<key id>": "<base64url>"}`) that a trusted key vouched for, or with `trusted` false keys that
    /// another API address listed. Pinned ids are never replaced. Returns how many keys are new.
    @discardableResult
    mutating func addFetched(_ keys: [String: String], trusted: Bool = true) -> Int {
        var added = 0
        for (id, text) in keys where pinned[id] == nil {
            guard id.utf8.count <= 40, let raw = Self.base64URL(text), raw.count == 32 else { continue }
            if (trusted ? fetched[id] : listed[id]) != raw { added += 1 }
            if trusted { fetched[id] = raw } else { listed[id] = raw }
        }
        return added
    }

    /// Takes in the keys endpoint's answer (`{"keys": {"<key id>": "<base64url>"}, "generated_at": …}`), by the
    /// rules above. The signature is the answer's `Clikgate-Signature` header, over the exact bytes of its body.
    /// Returns how many keys are new.
    @discardableResult
    mutating func accept(answer body: Data, signature header: String?, ownAPI: Bool) -> Int {
        if ownAPI {
            guard let (id, signature) = MsgManifestSignature.parseHeader(header), let raw = key(id),
                  let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw), key.isValidSignature(signature, for: body) else { return 0 }
        }
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let published = object["keys"] as? [String: String], published.count <= Self.maxListed else { return 0 }
        let made = (object["generated_at"] as? String).flatMap(MsgJSON.date)?.timeIntervalSince1970 ?? 0
        if made < (ownAPI ? fetchedMade : listedMade) { return 0 }   // made before the list already held
        var fresh: [String: Data] = [:]
        var readable = 0, added = 0
        for (id, text) in published {
            guard id.utf8.count <= 32, let raw = Self.base64URL(text), raw.count == 32 else { continue }
            readable += 1
            if pinned[id] != nil { continue }   // a pinned id is never replaced
            if (ownAPI ? fetched[id] : listed[id]) != raw { added += 1 }
            fresh[id] = raw
        }
        guard readable > 0 else { return 0 }
        // The newest list is the one that counts: what it no longer names is retired
        if ownAPI {
            fetched = fresh
            if made > 0 { fetchedMade = made }
        } else {
            listed = fresh
            if made > 0 { listedMade = made }
        }
        return added
    }

    /// True for Clikgate's own API (`sdk.clikgate.com`), and for an answer whose host isn't known (the strict
    /// rules are the default).
    static func isOwnAPI(host: String?) -> Bool {
        guard let host = host else { return true }
        return host.lowercased() == "sdk.clikgate.com"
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
        /// The key id isn't known: ask the keys endpoint (at most once an hour) and try again.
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

    /// Verifies `body` against the header with the known keys. `ownAPI` false: the body came from an API address
    /// that isn't Clikgate's own, where the keys that address listed count too.
    static func verify(body: Data, header: String?, keys: MsgManifestKeys, ownAPI: Bool = true) -> Result<Void, Failure> {
        do { try MsgFault.hit(.manifestVerify) } catch { return .failure(.invalid) }
        guard let (id, signature) = parseHeader(header) else { return .failure(.missing) }
        guard let raw = keys.key(id, ownAPI: ownAPI) else { return .failure(.unknownKey(id)) }
        guard let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
              key.isValidSignature(signature, for: body) else { return .failure(.invalid) }
        return .success(())
    }
}
