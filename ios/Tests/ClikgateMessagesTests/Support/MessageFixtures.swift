import CryptoKit
import Foundation
import XCTest
@testable import ClikgateMessages

/// A server the test scripts: it records every request and answers with what the test queued for its path.
final class FakeServer: MsgServer, @unchecked Sendable {
    struct Request {
        var path: String
        var method: String
        var query: [String: String]
        var headers: [String: String]
        var json: Any?
    }

    private let lock = NSLock()
    private var answers: [String: [MsgHTTPResponse?]] = [:]
    private var fixed: [String: MsgHTTPResponse] = [:]
    private var log: [Request] = []
    var modeName: String? = "test-abc123"
    /// Seconds an answer to a path takes to arrive (none: at once).
    var delays: [String: Double] = [:]
    private(set) var reportedErrors: [String] = []

    /// Answers the next request to `path` (in order); when none is queued, the fixed answer, else nil (offline).
    func queue(_ path: String, _ response: MsgHTTPResponse?) {
        lock.lock(); answers[path, default: []].append(response); lock.unlock()
    }

    func always(_ path: String, _ response: MsgHTTPResponse) {
        lock.lock(); fixed[path] = response; lock.unlock()
    }

    var requests: [Request] {
        lock.lock(); defer { lock.unlock() }
        return log
    }

    func requests(_ path: String) -> [Request] { requests.filter { $0.path == path } }

    func send(_ path: String, method: String, query: [String: String], headers: [String: String], body: Data?,
              completion: @escaping @Sendable (MsgHTTPResponse?) -> Void) {
        lock.lock()
        log.append(Request(path: path, method: method, query: query, headers: headers,
                           json: body.flatMap { try? JSONSerialization.jsonObject(with: $0) }))
        var answer: MsgHTTPResponse?
        if var list = answers[path], !list.isEmpty {
            answer = list.removeFirst()
            answers[path] = list
        } else {
            answer = fixed[path]
        }
        let delay = delays[path] ?? 0
        lock.unlock()
        let sent = answer
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { completion(sent) }
    }

    func report(serverError code: String) {
        lock.lock(); reportedErrors.append(code); lock.unlock()
    }

    func mode(completion: @escaping @Sendable (String?) -> Void) {
        let name = modeName
        DispatchQueue.global().async { completion(name) }
    }
}

/// Signs manifests the way the API does (Ed25519 over the exact body bytes).
struct TestSigner {
    let key = Curve25519.Signing.PrivateKey()
    var keyId = "t1"

    init(keyId: String = "t1") {
        self.keyId = keyId
    }

    var keys: MsgManifestKeys { MsgManifestKeys(pinned: [keyId: key.publicKey.rawRepresentation]) }

    func header(_ body: Data) -> String {
        let signature = (try? key.signature(for: body)) ?? Data()
        let text = signature.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "keyid=\"\(keyId)\", sig=\"\(text)\""
    }

    /// A 200 answer with the signed manifest.
    func response(_ manifest: [String: Any], etag: String = "W/\"1\"") -> MsgHTTPResponse {
        let body = (try? JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])) ?? Data()
        return MsgHTTPResponse(status: 200, headers: ["clikgate-signature": header(body), "etag": etag], body: body)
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
            "messages": messages, "links": [:], "values": ["campaign_name": "Black Friday"], "show_now": NSNull(),
            "limits_reset_at": NSNull(), "generated_at": "2026-11-30T18:00:00+00:00",
        ]
        for (key, value) in extra { out[key] = value }
        return out
    }

    static func parsed(_ messages: [[String: Any]], extra: [String: Any] = [:]) throws -> MsgManifest {
        try MsgManifest.parse(body(messages, extra: extra))
    }
}
