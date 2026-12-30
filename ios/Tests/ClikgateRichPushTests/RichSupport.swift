import CryptoKit
import Foundation
import XCTest
@testable @_spi(ClikgateRichPush) import ClikgateRichPushService

/// The shared signing vectors (`shared/signing`), and designs signed with their keys (not real keys: every seed is
/// the SHA-256 of a public sentence).
enum Vectors {
    static func json(_ name: String) -> [String: Any] {
        // ios/Tests/ClikgateRichPushTests/<file> -> repo root
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("shared/signing/\(name).json")
        return (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any] ?? [:]
    }

    static let keys = (json("keys")["keys"] as? [[String: Any]]) ?? []

    static func key(_ name: String) -> [String: Any] { keys.first { $0["name"] as? String == name } ?? [:] }
    static func publicKey(_ name: String) -> String { (key(name)["public"] as? String) ?? "" }
    static func id(_ name: String) -> String { (key(name)["key_id"] as? String) ?? "" }

    static func data(hex: String) -> Data {
        var out = Data(), text = Substring(hex)
        while text.count >= 2 {
            out.append(UInt8(text.prefix(2), radix: 16) ?? 0)
            text = text.dropFirst(2)
        }
        return out
    }

    /// `{"signed", "signatures"}` for `document`, signed by the Ed25519 vector key `name` for `purpose`.
    static func envelope(_ document: [String: Any], key name: String, purpose: String = "inapp-message") -> [String: Any] {
        let bytes = (try? JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])) ?? Data()
        let text = String(decoding: bytes, as: UTF8.self)
        let digest = RichSigning.hex(RichSigning.sha256(Data(text.utf8)))
        let input = Data(["clikgate-signature-v1", purpose, id(name), digest, ""].joined(separator: "\n").utf8)
        let secret = try? Curve25519.Signing.PrivateKey(rawRepresentation: data(hex: (key(name)["secret_hex"] as? String) ?? ""))
        let made = ((try? secret?.signature(for: input)) ?? Data()).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return ["signed": text, "signatures": [["kid": id(name), "sig": made]]]
    }
}

/// A rich push, its design and the phone it arrives on, for the tests.
enum Sample {
    static let design = "rpd_01JE0000000000000000000001", group = "rpg_01JE0000000000000000000002"
    static let delivery = "pdl_01JE0000000000000000000003", app = "com.payease.app"
    static let now = Date(timeIntervalSince1970: 1_798_000_000)
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!
    static var pngSha: String { RichSigning.hex(RichSigning.sha256(png)) }

    static func push(_ values: [String: Any] = [:], type: String = "rp", extra: [String: Any] = [:]) -> [AnyHashable: Any] {
        var cg: [String: Any] = ["t": type, "d": delivery, "m": design, "v": 3, "g": group, "x": values]
        for (key, value) in extra { cg[key] = value }
        return ["aps": ["alert": ["title": "Plain title", "body": "Plain text"], "mutable-content": 1], "cg": cg]
    }

    static func message(template: String = "countdown", content extra: [String: Any] = [:], format: String = "rich_push") -> [String: Any] {
        var content: [String: Any] = ["title": "t_title", "body": "t_body"]
        if template == "countdown" { content["ends_at"] = ["value": "ends_at"]; content["ended"] = "t_ended" }
        if template == "progress" { content["progress"] = ["value": "progress"]; content["progress_label"] = "t_progress" }
        if template == "big_image" { content["image"] = "img_1" }
        if template == "carousel" {
            content["slides"] = [["id": "s1", "image": "img_1", "title": "t_s1", "action": ["type": "deep_link", "path": "/shop/1"]],
                                 ["id": "s2", "image": "img_1", "title": "t_s2", "action": ["type": "clikgate_link", "link_id": "lnk_1"]]]
        }
        content["states"] = ["done": ["title": "t_done_title", "body": "t_done_body"]]
        content["cleanup"] = ["on_done": "done"]
        for (key, value) in extra { content[key] = value }
        return ["schema_version": 2, "format": format, "template": template, "content": content,
                "translations": ["en": ["t_title": "Repayment due", "t_body": "Pay {reward_amount} before 6pm", "t_ended": "Offer ended",
                                        "t_progress": "Savings goal", "t_s1": "Shoes", "t_s2": "Bags", "t_b1": "Pay now",
                                        "t_b2": "Remind me tomorrow", "t_b3": "Yes, I received it", "t_done_title": "Paid",
                                        "t_done_body": "Thank you", "t_name": "From {first_name_of_referrer}"],
                                 "fr": ["t_title": "Remboursement dû"]],
                "placeholder_fallbacks": ["reward_amount": ["en": "your balance"], "first_name_of_referrer": ["en": "a friend"]],
                "assets": ["img_1": ["width": 1, "height": 1, "variants": ["1x": ["sha256": pngSha, "bytes": png.count,
                                                                                 "content_type": "image/png", "width": 1, "height": 1]]]],
                "links": ["lnk_1": ["deep_link": NSNull(), "web_url": "https://shop.example.com/bags"]],
                "default_language": "en", "language_fallback": "default_language"]
    }

    static func document(_ message: [String: Any], _ change: [String: Any] = [:]) -> [String: Any] {
        var doc: [String: Any] = ["v": 1, "type": "inapp_message", "org": "org_01JE0000000000000000000000", "mode": "live",
                                  "apps": [["id": "app_01JE0000000000000000000002", "platform": "ios", "identifier": app]],
                                  "message_id": design, "version": 3, "variant": NSNull(), "preview": false,
                                  "not_before": NSNull(), "not_after": NSNull(), "message": message]
        for (key, value) in change { doc[key] = value }
        return doc
    }

    /// What `GET /v1/sdk/rich-push/designs/{id}` answers.
    static func answer(_ document: [String: Any], key: String = "ed25519 live key 1", revocations: [[String: Any]] = []) -> Data {
        var entry = Vectors.envelope(document, key: key)
        entry["id"] = design
        entry["version"] = 3
        entry["revocations"] = revocations
        return (try? JSONSerialization.data(withJSONObject: entry)) ?? Data()
    }

    static func config(sdkKey: String = "cg_sdk_live_abc", keys: [String]? = nil) -> [String: Any] {
        ["key": sdkKey, "base": "https://sdk.example.test", "sv": "ios/2.3.0", "inst": "0b0e7a2c-1111-4222-8333-444455556666", "app": app,
         "keys": keys ?? [Vectors.publicKey("ed25519 live key 1"), Vectors.publicKey("ed25519 backup key 1"), Vectors.publicKey("ed25519 test key 1")],
         "lang": ["en-NG", "en"]]
    }

    /// A folder of its own for a test, with the app's configuration in it.
    static func store(config: [String: Any]? = Sample.config()) -> RichStore {
        let store = RichStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("cg-rich-" + UUID().uuidString))
        if let config = config { store.write(config, store.file("", "config.json")) }
        return store
    }

    static func events(_ store: RichStore) -> [[String: Any]] {
        store.files(store.file("events", "")).compactMap { store.read($0) }
    }
}

/// Answers the downloads of a test: by path, a status and a body (and a type; `headers` adds more by path).
final class NetStub: URLProtocol {
    nonisolated(unsafe) static var answers: [String: (Int, Data, String)] = [:]
    nonisolated(unsafe) static var headers: [String: [String: String]] = [:]
    nonisolated(unsafe) static var requests: [URLRequest] = []
    /// What each request carried, by its place in `requests`.
    nonisolated(unsafe) static var sent: [Data] = []
    static let lock = NSLock()

    static func reset() {
        lock.lock(); answers = [:]; headers = [:]; requests = []; sent = []; lock.unlock()
    }

    static func loader() -> RichLoader {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [NetStub.self]
        return RichLoader(configuration, timeout: 5)
    }

    static func paths() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return requests.compactMap { $0.url?.path }
    }

    static func asked(_ path: String) -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return requests.filter { $0.url?.path == path }
    }

    /// The JSON objects sent to `path`.
    static func bodies(_ path: String) -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        return requests.indices.filter { requests[$0].url?.path == path }
            .compactMap { (try? JSONSerialization.jsonObject(with: sent[$0])) as? [String: Any] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        // (A session hands a body on as a stream)
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4_096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                body.append(buffer, count: count)
            }
            stream.close()
        }
        Self.lock.lock()
        Self.requests.append(request)
        Self.sent.append(body)
        let answer = Self.answers[request.url?.path ?? ""]
        var fields = Self.headers[request.url?.path ?? ""] ?? [:]
        Self.lock.unlock()
        let (status, data, type) = answer ?? (404, Data("{}".utf8), "application/json")
        fields["Content-Type"] = type
        fields["Content-Length"] = String(data.count)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
