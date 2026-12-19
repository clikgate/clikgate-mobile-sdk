import CryptoKit
import Foundation
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// A server the test scripts: it records every request and answers with what the test queued for its path.
final class FakeServer: MsgServer, @unchecked Sendable {
    struct Request {
        var path: String
        var method: String
        var query: [String: String]
        var headers: [String: String]
        var json: Any?
        /// The body as it was sent (a form isn't JSON).
        var body: Data?
    }

    private let lock = NSLock()
    private var answers: [String: [MsgHTTPResponse?]] = [:]
    private var fixed: [String: MsgHTTPResponse] = [:]
    private var log: [Request] = []
    private var inFlight = 0
    var modeName: String? = "test-abc123"
    /// How often the key's mode was asked for.
    private(set) var modeAsked = 0
    /// Seconds an answer to a path takes to arrive (none: at once).
    var delays: [String: Double] = [:]
    /// Paths whose answers don't reach the module until ``release(_:)``, and the answers kept back.
    private var holding: Set<String> = []
    private var held: [String: [@Sendable () -> Void]] = [:]
    private(set) var reportedErrors: [String] = []
    /// The other side's doing: called with each request before it is answered, so that what a request changes
    /// there (a phone that pairs gets its drafts signed for the preview ID it sent) is in the answers that follow.
    var onRequest: ((Request) -> Void)?

    /// Answers the next request to `path` (in order); when none is queued, the fixed answer, else nil (offline).
    func queue(_ path: String, _ response: MsgHTTPResponse?) {
        lock.lock(); answers[path, default: []].append(response); lock.unlock()
    }

    func always(_ path: String, _ response: MsgHTTPResponse) {
        lock.lock(); fixed[path] = response; lock.unlock()
    }

    /// Requests to `path` are recorded, and their answers kept back until ``release(_:)``.
    func hold(_ path: String) {
        lock.lock(); holding.insert(path); lock.unlock()
    }

    /// Gives the module the answers kept back; from now on `path` is answered as usual.
    func release(_ path: String) {
        lock.lock()
        holding.remove(path)
        let answers = held.removeValue(forKey: path) ?? []
        lock.unlock()
        answers.forEach { $0() }
    }

    /// `completion`, called only once `path` isn't held.
    private func released(_ path: String, _ completion: @escaping @Sendable (MsgHTTPResponse?) -> Void) -> @Sendable (MsgHTTPResponse?) -> Void {
        { [self] response in
            lock.lock()
            if holding.contains(path) {
                held[path, default: []].append { completion(response) }
                return lock.unlock()
            }
            lock.unlock()
            completion(response)
        }
    }

    var requests: [Request] {
        lock.lock(); defer { lock.unlock() }
        return log
    }

    func requests(_ path: String) -> [Request] { requests.filter { $0.path == path } }

    func send(_ path: String, method: String, query: [String: String], headers: [String: String], body: Data?,
              completion: @escaping @Sendable (MsgHTTPResponse?) -> Void) {
        let completion = released(path, completion)
        let request = Request(path: path, method: method, query: query, headers: headers,
                              json: body.flatMap { try? JSONSerialization.jsonObject(with: $0) }, body: body)
        onRequest?(request)
        lock.lock()
        log.append(request)
        var answer: MsgHTTPResponse?
        if var list = answers[path], !list.isEmpty {
            answer = list.removeFirst()
            answers[path] = list
        } else {
            answer = fixed[path]
        }
        let delay = delays[path] ?? 0
        inFlight += 1
        lock.unlock()
        let sent = answer
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in
            completion(sent)
            lock.lock(); inFlight -= 1; lock.unlock()
        }
    }

    /// Answers given to the module that haven't reached it yet (each is counted until its completion returned).
    var answering: Int {
        lock.lock(); defer { lock.unlock() }
        return inFlight
    }

    func report(serverError code: String) {
        lock.lock(); reportedErrors.append(code); lock.unlock()
    }

    func mode(completion: @escaping @Sendable (String?) -> Void) {
        lock.lock(); modeAsked += 1; lock.unlock()
        let name = modeName
        DispatchQueue.global().async { completion(name) }
    }
}

/// One of an organisation's signing keys with its secret half, as its own signing service holds it. Tests only:
/// the SDK never sees a secret key.
final class TestKey: @unchecked Sendable {
    let role: String
    let isP256: Bool
    /// The public key as an app carries it (`cgpk_<role>_…`).
    let text: String
    /// What a signature names the key by.
    let id: String
    private let ed: Curve25519.Signing.PrivateKey?
    private let ec: P256.Signing.PrivateKey?

    /// The key made from `name` (the same name always gives the same key).
    init(role: String, name: String, p256: Bool = false) {
        self.role = role
        isP256 = p256
        let seed = Data(SHA256.hash(data: Data("clikgate signing vectors: \(name)".utf8)))
        ed = p256 ? nil : try? Curve25519.Signing.PrivateKey(rawRepresentation: seed)
        ec = p256 ? try? P256.Signing.PrivateKey(rawRepresentation: seed) : nil
        let key = (p256 ? ec?.publicKey.rawRepresentation : ed?.publicKey.rawRepresentation) ?? Data()
        text = TestKey.text(role: role, algorithm: p256 ? 2 : 1, key: key)
        id = TestBase32.encode(Data(SHA256.hash(data: Data([p256 ? 2 : 1]) + key)).prefix(10))
    }

    /// `cgpk_<role>_` and the base32 of the algorithm byte, the key and four bytes of checksum.
    static func text(role: String, algorithm: UInt8, key: Data, prefix: String = "cgpk") -> String {
        let head = "\(prefix)_\(role)_", named = Data([algorithm]) + key
        return head + TestBase32.encode(named + Data(SHA256.hash(data: Data(head.utf8) + named)).prefix(4))
    }

    /// The four lines a key signs for a document with this SHA-256.
    func input(_ purpose: String, digest: String, id: String? = nil) -> Data {
        Data("clikgate-signature-v1\n\(purpose)\n\(id ?? self.id)\n\(digest)\n".utf8)
    }

    /// The signature (64 bytes) of `document` for `purpose`.
    func signature(_ document: Data, purpose: String = "inapp-message") -> Data {
        let input = input(purpose, digest: SHA256.hash(data: document).map { String(format: "%02x", $0) }.joined())
        if let ec = ec { return (try? ec.signature(for: input).rawRepresentation) ?? Data() }
        return (try? ed?.signature(for: input)) ?? Data()
    }

    /// One entry of a `signatures` list.
    func signed(_ document: Data, purpose: String = "inapp-message") -> [String: Any] {
        ["kid": id, "sig": TestBase64.url(signature(document, purpose: purpose))]
    }
}

enum TestBase64 {
    /// URL-safe base64 without padding.
    static func url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Base32 as the key format writes it (RFC 4648 alphabet, lowercase, no padding), written apart from the SDK's own.
enum TestBase32 {
    static func encode(_ data: Data) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
        var bits = "", out = ""
        for byte in data { bits += String(repeating: "0", count: 8 - String(byte, radix: 2).count) + String(byte, radix: 2) }
        while bits.count % 5 != 0 { bits += "0" }
        var index = bits.startIndex
        while index < bits.endIndex {
            let next = bits.index(index, offsetBy: 5)
            out.append(alphabet[Int(bits[index..<next], radix: 2) ?? 0])
            index = next
        }
        return out
    }
}

/// An organisation's signing service, as far as a phone can tell: it signs each message (and each revocation
/// notice) with the organisation's own keys. Tests write messages the short way (one flat object); this turns each
/// into what a manifest carries: the signed text, its signatures, and beside them what Clikgate decides at delivery.
struct TestSigner {
    static let organization = "org_01JE0000000000000000000000"
    /// The preview ID of the phone the tests' previews are signed for: what a paired phone made for itself.
    static let phone = "pvw_0123456789abcdefghijklmn"
    /// When a test's preview ends unless the test says (a preview always has an end): far ahead of every clock.
    static let previewEnd = 4_000_000_000
    /// What the checks in tests take the app to be.
    static let bundleId = "com.payease.app"

    let live = TestKey(role: "live", name: "ed25519 live key 1")
    let backup = TestKey(role: "backup", name: "ed25519 backup key 1")
    let test = TestKey(role: "test", name: "ed25519 test key 1")
    /// "test" or "live": what the messages are signed for (tests run with a test SDK key unless they say otherwise).
    var mode = "test"

    init(mode: String = "test") {
        self.mode = mode
    }

    /// The public keys an app of this organisation carries.
    var keys: [String] { [live.text, backup.text, test.text] }

    /// The check as an app with these keys runs it, for this signer's mode. `file`: where it keeps what it
    /// remembers. `paired`: the phone is paired with the dashboard, with the tests' preview ID (``phone``).
    func signing(file: URL? = nil, paired: Bool = false) -> MsgSigning {
        let signing = MsgSigning(identifier: Self.bundleId)
        signing.setKeys(keys)
        signing.use(file: file ?? FileManager.default.temporaryDirectory.appendingPathComponent("cg-signing-\(UUID().uuidString).json"), test: mode == "test")
        if paired { signing.setPaired(true, id: Self.phone) }
        return signing
    }

    /// What belongs to the signed text of a message, of what a test writes for it.
    private static let signedKeys = [
        "schema_version", "content", "translations", "placeholder_fallbacks", "assets", "links", "image_overrides", "format", "place_key",
        "screen", "trigger", "schedule", "default_language", "language_fallback", "pcm_falls_back_to_english",
    ]
    /// What Clikgate decides at delivery, beside the signed text.
    private static let deliveryKeys = ["priority", "limits", "device_conditions", "follow_on_only", "starts_later", "goal_reached_at", "fingerprint", "grant"]

    /// The document the organisation signs for `message` (a test's flat message). `not_after` and `apps` are taken
    /// from the message when it has them. A test writes a preview as `"preview": true` (for the tests' phone) or
    /// as the preview ID of the phone it is for: the document names that one phone, and ends (a preview always
    /// has an end) at ``previewEnd`` unless the test gives it one.
    func document(_ message: [String: Any]) -> [String: Any] {
        var preview: Any = message["preview"] ?? false
        var end: Any = message["not_after"] ?? NSNull()
        if let phone = preview as? String { preview = ["device": phone] }
        if preview as? Bool == true { preview = ["device": Self.phone] }
        if preview is [String: Any], end is NSNull { end = Self.previewEnd }
        var inner: [String: Any] = [:]
        for key in Self.signedKeys { inner[key] = message[key] ?? NSNull() }
        // (The app's own variables, signed with the message when a test gives them)
        if let variables = message["variables"] { inner["variables"] = variables }
        if inner["links"] is NSNull { inner["links"] = [String: Any]() }
        // Tests list a message's images; the signed text holds them by id
        if let list = message["assets"] as? [[String: Any]] {
            var byId: [String: Any] = [:]
            for asset in list {
                guard let id = asset["asset_id"] as? String else { continue }
                var rest = asset
                rest["asset_id"] = nil
                byId[id] = rest
            }
            inner["assets"] = byId
        }
        return [
            "v": 1, "type": "inapp_message", "org": Self.organization, "mode": message["mode"] ?? mode, "apps": message["apps"] ?? "all",
            "message_id": message["id"] ?? NSNull(), "version": message["version"] ?? NSNull(), "variant": message["variant"] ?? NSNull(),
            "preview": preview, "not_before": message["not_before"] ?? NSNull(), "not_after": end,
            "message": inner,
        ]
    }

    /// The bytes of a document as they are signed and sent.
    static func text(_ document: Any) -> String {
        String(data: (try? JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])) ?? Data(), encoding: .utf8) ?? ""
    }

    /// The manifest's entry for `message`: signed by `keys` (the key of the signer's mode when nil).
    func entry(_ message: [String: Any], by keys: [TestKey]? = nil) -> [String: Any] {
        entry(message, signed: Self.text(document(message)), by: keys)
    }

    /// The same with the signed text given (to sign a text and change the entry around it).
    func entry(_ message: [String: Any], signed: String, by keys: [TestKey]? = nil) -> [String: Any] {
        var entry: [String: Any] = ["id": message["id"] ?? NSNull(), "version": message["version"] ?? NSNull(),
                                    "variant": message["variant"] ?? NSNull(), "signed": signed]
        entry["signatures"] = (keys ?? [mode == "test" ? test : live]).map { $0.signed(Data(signed.utf8)) }
        for key in Self.deliveryKeys where message[key] != nil { entry[key] = message[key] }
        return entry
    }

    /// A manifest with every message a test wrote the short way turned into a signed entry (one that already is an
    /// entry stays as it is).
    func manifest(_ manifest: [String: Any]) -> [String: Any] {
        var out = manifest
        if let messages = manifest["messages"] as? [[String: Any]] {
            out["messages"] = messages.map { $0["signed"] == nil && $0["signatures"] == nil ? entry($0) : $0 }
        }
        return out
    }

    /// The bytes of a manifest as the API sends it.
    func body(_ manifest: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: self.manifest(manifest), options: [.sortedKeys])) ?? Data()
    }

    /// A 200 answer with the manifest.
    func response(_ manifest: [String: Any], etag: String = "W/\"1\"") -> MsgHTTPResponse {
        MsgHTTPResponse(status: 200, etag: etag, body: body(manifest))
    }

    /// A notice that revokes `key`, signed by `signers` (the backup key when nil), as a manifest lists it.
    func notice(revoking key: TestKey, by signers: [TestKey]? = nil, change: (inout [String: Any]) -> Void = { _ in }) -> [String: Any] {
        var notice: [String: Any] = ["issued_at": 1_796_083_200, "org": Self.organization, "revoked_kid": key.id, "type": "revocation", "v": 1]
        change(&notice)
        let text = Self.text(notice)
        return ["signed": text, "signatures": (signers ?? [backup]).map { $0.signed(Data(text.utf8), purpose: "revocation") }]
    }
}

extension MsgSigning {
    /// Takes in a manifest's revocation notices, one by one, as the manifest's reader does before its messages.
    func revoke(_ notices: Any?) {
        for raw in notices as? [Any] ?? [] { _ = check(raw as? [String: Any], showNow: nil, now: Date(), notice: true) }
    }
}

extension MsgServices {
    /// The same services with the organisation's test keys built in, as an app set up for messages has them.
    func withKeys() -> MsgServices {
        signing.setKeys(TestSigner().keys)
        return self
    }
}

/// Manifests and messages as the API builds them.
enum TestManifest {
    static func card(_ id: String = TestIds.make("iam_", "C"), place: String = "home_top", format: String = "inline_card",
                     content: [String: Any]? = nil, extra: [String: Any] = [:]) -> [String: Any] {
        var message: [String: Any] = [
            "id": id, "version": 1, "variant": NSNull(), "format": format, "place_key": place, "screen": NSNull(),
            "trigger": NSNull(), "priority": "normal", "schedule": [:], "starts_later": false, "limits": [:],
            "device_conditions": NSNull(), "schema_version": 1,
            "content": content ?? [
                "schema_version": 1, "design_mode": "custom",
                "root": ["id": "root", "type": "container", "style": ["background": "#0F3D3E", "padding": 16], "children": [
                    ["id": "h", "type": "heading", "text": "t_title", "style": ["color": "#FFFFFF"]],
                    ["id": "go", "type": "button", "text": "t_go", "action": ["type": "deep_link", "path": "/wallet/fund"]],
                ]],
            ],
            "translations": ["en": ["t_title": "Fund your wallet", "t_go": "Fund now"], "pcm": ["t_title": "Put moni for wallet", "t_go": "Put am now"]],
            "image_overrides": [:], "default_language": "en", "language_fallback": "show_default", "pcm_falls_back_to_english": false,
            "placeholder_fallbacks": [:], "assets": [], "follow_on_only": false, "preview": false,
        ]
        for (key, value) in extra { message[key] = value }
        return message
    }

    static func overlay(_ id: String = TestIds.make("iam_", "O"), format: String = "bottom_sheet", trigger: [String: Any]? = ["type": "app_open"],
                        extra: [String: Any] = [:]) -> [String: Any] {
        var message = card(id, format: format, extra: extra)
        message["place_key"] = NSNull()
        message["trigger"] = trigger ?? NSNull()
        return message
    }

    static func body(_ messages: [[String: Any]], extra: [String: Any] = [:]) -> [String: Any] {
        var out: [String: Any] = [
            "schema_version": 1, "active": true, "mode": "test", "refresh_seconds": 300,
            "settings": ["limits": ["per_day": 1, "per_week": 3, "overlays_per_session": 1],
                         "quiet": ["screens": ["checkout"], "words": ["login", "pin", "otp", "password", "payment"]],
                         "text_scale_cap": 1.3, "rotating_places": [], "default_language": "en",
                         "action_policy": ["link_hosts": ["pay.example.com"], "allowed_web_domains": NSNull()]],
            "messages": messages, "revocations": [], "values": ["campaign_name": "Black Friday"], "show_now": NSNull(),
            "limits_reset_at": NSNull(), "generated_at": "2026-11-30T18:00:00+00:00",
        ]
        for (key, value) in extra { out[key] = value }
        return out
    }

    /// The manifest of `messages`, each signed by the organisation's test key, read the way the SDK reads one.
    static func parsed(_ messages: [[String: Any]], extra: [String: Any] = [:], signing: MsgSigning? = nil) throws -> MsgManifest {
        try read(body(messages, extra: extra), signing: signing)
    }

    /// A whole manifest read the way the SDK reads one (its messages signed by the organisation's test key).
    static func read(_ manifest: [String: Any], signing: MsgSigning? = nil, now: Date = Date()) throws -> MsgManifest {
        let signer = TestSigner()
        return try MsgManifest.parse(signer.body(manifest), signing: signing ?? signer.signing(), now: now)
    }
}
