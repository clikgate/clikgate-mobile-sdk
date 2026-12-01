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
    /// Key id → the raw 32-byte Ed25519 public key, kept as base64 text (keys are compared and stored far more
    /// often than they are used).
    private var pinned: [String: String]
    /// Two more sets of keys, each with when its list was made (`generated_at`, seconds since 1970; 0 when not
    /// known): 0, brought in by a keys answer that a trusted key signed; 1, listed by an API address that isn't
    /// Clikgate's own.
    private var slots: [[String: String]] = [[:], [:]]
    private var made: [Double] = [0, 0]
    /// A key list never has more keys than this (the one in use, the next one, a few older ones).
    static let maxListed = 8

    /// The keys this SDK version ships with.
    init() {
        pinned = Self.readable(Self.shippedText)
    }

    /// Other pinned keys (tests).
    init(pinned: [String: Data]) {
        var keys: [String: String] = [:]
        for (id, raw) in pinned { keys[id] = raw.base64EncodedString() }
        self.pinned = keys
    }

    /// Brought in by a signed keys answer, as base64 text by key id.
    var fetched: [String: String] { slots[0] }
    /// Listed by another API address, as base64 text by key id.
    var listed: [String: String] { slots[1] }
    var fetchedMade: Double {
        get { made[0] }
        set { made[0] = newValue }
    }
    var listedMade: Double {
        get { made[1] }
        set { made[1] = newValue }
    }

    /// The production signing keys this SDK version ships with (key id → base64url of the raw public key).
    /// Filled in from the published keys before a release; empty in development builds, where every key comes
    /// from the keys endpoint of the configured API host.
    static let shippedText: [String: String] = [:]

    /// The keys of a list that can be keys (ids of up to 32 characters, 32 bytes each), in one spelling.
    private static func readable(_ keys: [String: String]) -> [String: String] {
        var out: [String: String] = [:]
        for (id, text) in keys {
            if id.utf8.count <= 32, let raw = base64URL(text), raw.count == 32 { out[id] = raw.base64EncodedString() }
        }
        return out
    }

    /// The key for a manifest (or a keys answer) from Clikgate's own API, or with `ownAPI` false from another
    /// address.
    func key(_ id: String, ownAPI: Bool = true) -> Data? {
        (pinned[id] ?? slots[0][id] ?? (ownAPI ? nil : slots[1][id])).flatMap { Data(base64Encoded: $0) }
    }

    /// Adds keys (`{"<key id>": "<base64url>"}`) that a trusted key vouched for, or with `trusted` false keys that
    /// another API address listed. Pinned ids are never replaced. Returns how many keys are new.
    @discardableResult
    mutating func addFetched(_ keys: [String: String], trusted: Bool = true) -> Int {
        take(Self.readable(keys), slot: trusted ? 0 : 1, replacing: false)
    }

    private mutating func take(_ keys: [String: String], slot: Int, replacing: Bool) -> Int {
        var held = replacing ? [:] : slots[slot]
        var added = 0
        for (id, text) in keys where pinned[id] == nil {
            if slots[slot][id] != text { added += 1 }
            held[id] = text
        }
        slots[slot] = held
        return added
    }

    /// Takes in the keys endpoint's answer (`{"keys": {"<key id>": "<base64url>"}, "generated_at": …}`), by the
    /// rules above. The signature is the answer's `Clikgate-Signature` header, over the exact bytes of its body.
    /// Returns how many keys are new.
    @discardableResult
    mutating func accept(answer body: Data, signature header: String?, ownAPI: Bool) -> Int {
        if ownAPI, case .failure = MsgManifestSignature.verify(body: body, header: header, keys: self) { return 0 }
        let slot = ownAPI ? 0 : 1
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let published = object.at("keys") as? [String: String], published.count <= Self.maxListed else { return 0 }
        let when = (object.at("generated_at") as? String).flatMap(MsgJSON.date)?.timeIntervalSince1970 ?? 0
        let keys = Self.readable(published)
        // Made before the list already held, or nothing in it that can be a key: ignored whole
        if when < made[slot] || keys.isEmpty { return 0 }
        if when > 0 { made[slot] = when }
        // The newest list is the one that counts: what it no longer names is retired
        return take(keys, slot: slot, replacing: true)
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
        var keyId = "", signature: Data?
        for part in header.components(separatedBy: ",") {
            let text = part as NSString
            let equals = text.range(of: "=")
            guard equals.location != NSNotFound else { return nil }
            let name = text.substring(to: equals.location).trimmingCharacters(in: .whitespaces).lowercased()
            let value = text.substring(from: equals.location + 1).trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
            if name == "keyid" { keyId = value } else if name == "sig" { signature = MsgManifestKeys.base64URL(value) }
        }
        guard !keyId.isEmpty, let bytes = signature, bytes.count == 64 else { return nil }
        return (keyId, bytes)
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
