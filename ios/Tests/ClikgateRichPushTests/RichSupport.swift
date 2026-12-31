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

/// The shared rich push fixtures (`shared/rich-push-fixtures`): designs the Clikgate API itself made, signed and
/// answered, and the pushes its senders built for them. Every SDK reads the same files.
enum Fixtures {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("shared/rich-push-fixtures")

    static func object(_ file: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent(file)))) as? [String: Any] ?? [:]
    }

    static func object(text: Any?) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(((text as? String) ?? "").utf8))) as? [String: Any] ?? [:]
    }

    static let index = object("index.json")
    static let names = (index["cases"] as? [String]) ?? []
    /// The moment the fixtures were made: "now" for every test.
    static let time = (index["generated_at"] as? NSNumber)?.doubleValue ?? 0
    static let app = (index["ios_bundle_id"] as? String) ?? ""
    static let keys: [String] = {
        let all = (index["public_keys"] as? [String: String]) ?? [:]
        return ["live", "backup", "test"].compactMap { all[$0] }
    }()

    /// A picture's bytes, by its checksum.
    static func asset(_ sha: String) -> Data {
        (try? Data(contentsOf: root.appendingPathComponent("assets/" + sha))) ?? Data()
    }

    /// Serves every picture `message` signed, each with the type the API serves it with.
    static func serve(assetsOf message: [String: Any]) {
        let types = (index["assets"] as? [String: String]) ?? [:]
        for (_, one) in (message["assets"] as? [String: Any]) ?? [:] {
            for (_, form) in ((one as? [String: Any])?["variants"] as? [String: Any]) ?? [:] {
                guard let sha = (form as? [String: Any])?["sha256"] as? String, let type = types[sha] else { continue }
                NetStub.answers["/v1/sdk/rich-push/assets/" + sha] = (200, asset(sha), type)
            }
        }
    }

    struct Case {
        let json: [String: Any]
        var name: String { (json["name"] as? String) ?? "" }
        var ids: [String: Any] { (json["ids"] as? [String: Any]) ?? [:] }
        var design: String { (ids["design_id"] as? String) ?? "" }
        var group: String { (ids["group"] as? String) ?? "" }
        var delivery: String { (ids["delivery_id"] as? String) ?? "" }
        var version: Int { (ids["version"] as? Int) ?? 0 }
        var variant: String? { ids["variant"] as? String }
        var template: String { (json["template"] as? String) ?? "" }
        var isTest: Bool { json["mode"] as? String == "test" }
        /// `rich`, or the reason the push is shown plain on an iPhone.
        var expected: String { (json["expect"] as? String) ?? ((json["expect"] as? [String: Any])?["ios"] as? String) ?? "" }
        private var served: [String: Any] { (json["design"] as? [String: Any]) ?? [:] }
        var path: String { (served["path"] as? String) ?? "" }
        var query: String { ((served["query"] as? [String: String]) ?? [:]).sorted { $0.key > $1.key }.map { $0.key + "=" + $0.value }.joined(separator: "&") }
        /// What the API answered for the design, byte for byte.
        var answer: Data { Data(((served["body_text"] as? String) ?? "").utf8) }
        var entry: [String: Any] { Fixtures.object(text: served["body_text"]) }
        /// The document the organisation's key signed.
        var document: [String: Any] { Fixtures.object(text: entry["signed"]) }
        var message: [String: Any] { (document["message"] as? [String: Any]) ?? [:] }
        private var push: [String: Any] { (json["push"] as? [String: Any]) ?? [:] }

        private static func phone(_ built: Any?, firebase: Bool) -> [AnyHashable: Any] {
            let built = (built as? [String: Any]) ?? [:]
            if !firebase { return (((built["apns"] as? [String: Any]) ?? built)["payload"] as? [String: Any]) ?? [:] }
            // Sent through Firebase, an iPhone gets the APNs part and the data keys side by side
            var info: [AnyHashable: Any] = ((built["apns"] as? [String: Any])?["payload"] as? [String: Any]) ?? [:]
            for (key, value) in (built["data"] as? [String: Any]) ?? [:] { info[key] = value }
            return info
        }

        /// What the phone is handed: sent through APNs, or through Firebase.
        func userInfo(firebase: Bool = false) -> [AnyHashable: Any] {
            Self.phone(firebase ? push["fcm_ios"] : push["apns"], firebase: firebase)
        }

        /// The clean-up of this push (nil: the design keeps its notification).
        func cleanUp(firebase: Bool = false) -> [AnyHashable: Any]? {
            guard let built = push["cleanup"] as? [String: Any], built["apns"] != nil else { return nil }
            return Self.phone(firebase ? built["fcm_ios"] : built["apns"], firebase: firebase)
        }

        /// What the API answers for the design once the organisation revoked its live key (the revoked-key cases).
        var afterRevocation: (status: Int, body: Data)? {
            guard let after = json["after_revocation"] as? [String: Any], let status = after["status"] as? Int else { return nil }
            return (status, Data(((after["body_text"] as? String) ?? "").utf8))
        }

        /// The app's configuration for this case: its bundle, the organisation's keys, a key of the case's mode.
        var config: [String: Any] { Sample.config(sdkKey: isTest ? "cg_sdk_test_abc" : "cg_sdk_live_abc") }
    }

    static func load(_ name: String) -> Case { Case(json: object("cases/" + name + ".json")) }
    static let all = names.map(load)
}

/// A rich push, its design and the phone it arrives on: the fixtures' countdown. Where a test needs a design the
/// API would never make (a field changed, another key), it is that same document with the change, signed again
/// with the shared vector keys.
enum Sample {
    static let base = Fixtures.load("countdown")
    static let design = base.design, group = base.group, delivery = base.delivery, version = base.version
    static let app = Fixtures.app
    static let t = Fixtures.time
    static let now = Date(timeIntervalSince1970: t)
    /// A 1 by 1 PNG, for a picture a test adds itself.
    static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!
    static var pngSha: String { RichSigning.hex(RichSigning.sha256(png)) }

    /// The countdown's own push (sent through APNs), with other values or keys put in.
    static func push(_ values: [String: Any]? = nil, type: String = "rp", extra: [String: Any] = [:]) -> [AnyHashable: Any] {
        var info = base.userInfo()
        var cg = (info["cg"] as? [String: Any]) ?? [:]
        cg["t"] = type
        cg["e"] = nil
        if let values = values { cg["x"] = values }
        for (key, value) in extra { cg[key] = value }
        info["cg"] = cg
        return info
    }

    /// The signed message of the fixture of `template`, with `content` put over its own (`NSNull` takes a key out).
    static func message(template: String = "countdown", content extra: [String: Any] = [:], format: String = "rich_push") -> [String: Any] {
        let source = ["countdown": "countdown", "progress": "progress", "big_image": "big_image_png", "carousel": "carousel"][template] ?? template
        var message = Fixtures.load(source).message
        var content = (message["content"] as? [String: Any]) ?? [:]
        for (key, value) in extra { content[key] = value is NSNull ? nil : value }
        message["content"] = content
        message["format"] = format
        return message
    }

    static func document(_ message: [String: Any], _ change: [String: Any] = [:]) -> [String: Any] {
        var doc = base.document
        doc["message"] = message
        for (key, value) in change { doc[key] = value }
        return doc
    }

    /// What `GET /v1/sdk/rich-push/designs/{id}` answers.
    static func answer(_ document: [String: Any], key: String = "ed25519 live key 1", revocations: [[String: Any]] = []) -> Data {
        var entry = Vectors.envelope(document, key: key)
        entry["id"] = document["message_id"]
        entry["version"] = document["version"]
        entry["variant"] = document["variant"]
        entry["revocations"] = revocations
        return (try? JSONSerialization.data(withJSONObject: entry)) ?? Data()
    }

    static func config(sdkKey: String = "cg_sdk_live_abc", keys: [String]? = nil) -> [String: Any] {
        ["key": sdkKey, "base": "https://sdk.example.test", "sv": "ios/2.3.0", "inst": "0b0e7a2c-1111-4222-8333-444455556666", "app": app,
         "keys": keys ?? Fixtures.keys, "lang": ["en-NG", "en"]]
    }

    /// A folder of its own for a test, with the app's configuration in it.
    static func store(config: [String: Any]? = Sample.config()) -> RichStore {
        let store = RichStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("cg-rich-" + UUID().uuidString))
        if let config = config { store.write(config, store.file("", "config.json")) }
        return store
    }

    static func events(_ store: RichStore, file: StaticString = #filePath, line: UInt = #line) -> [[String: Any]] {
        let all = store.files(store.file("events", "")).compactMap { store.read($0) }
        // (Whatever module wrote it: the service extension, the app, or the app for the content extension's taps)
        all.forEach { assertSendable($0, file: file, line: line) }
        return all
    }

    /// The fields the API takes in an event, and each one's pattern (from its own schema).
    static func assertSendable(_ event: [String: Any], file: StaticString = #filePath, line: UInt = #line) {
        let schema = (Fixtures.index["event_schema"] as? [String: Any]) ?? [:]
        let fields = (schema["properties"] as? [String: Any]) ?? [:]
        XCTAssertFalse(fields.isEmpty, file: file, line: line)
        for name in (schema["required"] as? [String]) ?? [] { XCTAssertNotNil(event[name], name, file: file, line: line) }
        // Every event names the delivery it belongs to (the push's `cg.d`): one without it isn't counted
        XCTAssertNotNil((event["delivery_id"] as? String)?.range(of: "^(pdl|srq)_[0-9A-Za-z]{26}$", options: .regularExpression),
                        "delivery_id of \(event["type"] ?? "")", file: file, line: line)
        for (name, value) in event {
            guard let field = fields[name] as? [String: Any] else { XCTFail("the API takes no '\(name)'", file: file, line: line); continue }
            let forms = [field] + ((field["anyOf"] as? [[String: Any]]) ?? [])
            if let allowed = field["enum"] as? [String] { XCTAssertTrue(allowed.contains((value as? String) ?? ""), "\(name): \(value)", file: file, line: line) }
            if let pattern = forms.compactMap({ $0["pattern"] as? String }).first, !(value is NSNull) {
                XCTAssertNotNil((value as? String)?.range(of: pattern, options: .regularExpression), "\(name): \(value)", file: file, line: line)
            }
            if name == "version" { XCTAssertTrue((1...1_000_000).contains((value as? Int) ?? 0), file: file, line: line) }
        }
    }
}

/// Answers the downloads of a test: by path, a status and a body (and a type; `headers` adds more by path).
final class NetStub: URLProtocol {
    nonisolated(unsafe) static var answers: [String: (Int, Data, String)] = [:]
    nonisolated(unsafe) static var headers: [String: [String: String]] = [:]
    nonisolated(unsafe) static var requests: [URLRequest] = []
    /// What each request carried, by its place in `requests`.
    nonisolated(unsafe) static var sent: [Data] = []
    /// Seconds before a path is answered.
    nonisolated(unsafe) static var delays: [String: Double] = [:]
    static let lock = NSLock()

    static func reset() {
        lock.lock(); answers = [:]; headers = [:]; requests = []; sent = []; delays = [:]; lock.unlock()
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
        let delay = Self.delays[request.url?.path ?? ""] ?? 0
        Self.lock.unlock()
        let (status, data, type) = answer ?? (404, Data("{}".utf8), "application/json")
        fields["Content-Type"] = type
        fields["Content-Length"] = String(data.count)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields)!
        let finish: @Sendable () -> Void = { [self] in
            // (A call that was stopped meanwhile is answered nothing)
            gone.lock()
            let stopped = self.stopped
            gone.unlock()
            guard !stopped else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
        if delay > 0 { DispatchQueue.global().asyncAfter(deadline: .now() + delay, execute: finish) } else { finish() }
    }

    private let gone = NSLock()
    private var stopped = false

    override func stopLoading() {
        gone.lock(); stopped = true; gone.unlock()
    }
}
