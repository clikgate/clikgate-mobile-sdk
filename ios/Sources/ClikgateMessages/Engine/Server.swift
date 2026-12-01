import Foundation

/// A server answer: status, headers (names lowercased) and body.
final class MsgHTTPResponse: @unchecked Sendable {
    let status: Int
    let headers: [String: String]
    var body: Data
    /// The host that answered. Nil when it isn't known.
    var host: String?

    init(status: Int, headers: [String: String] = [:], body: Data = Data(), host: String? = nil) {
        self.status = status
        self.headers = headers
        self.body = body
        self.host = host
    }

    var isSuccess: Bool { (200..<300).contains(status) }

    /// The `code` of an error answer (`{"error": {"code": …}}` or `{"code": …}`), for the core's own rules.
    var errorCode: String? {
        guard let object = MsgFile.object(body) else { return nil }
        return ((object.at("error") as? [String: Any])?["code"] as? String) ?? (object.at("code") as? String)
    }
}

/// The message endpoints of the SDK API, as the module calls them. The live one goes through the core SDK's
/// request context (its key, installation id and API host); tests use a fake. Calls back on any thread, with nil
/// when the call couldn't be made (offline, the core may not call the server yet).
protocol MsgServer: Sendable {
    func send(_ path: String, method: String, query: [String: String], headers: [String: String], body: Data?,
              completion: @escaping @Sendable (MsgHTTPResponse?) -> Void)
    /// Tells the core about an answer it must act on (an SDK key that isn't valid any more, a switched-off feature).
    func report(serverError code: String)
    /// "live" or "test": the key's mode, so stored state of one mode is never used in the other. Nil before the
    /// core is configured.
    func mode(completion: @escaping @Sendable (String?) -> Void)
}

extension MsgServer {
    func get(_ path: String, query: [String: String] = [:], headers: [String: String] = [:],
             completion: @escaping @Sendable (MsgHTTPResponse?) -> Void) {
        send(path, method: "GET", query: query, headers: headers, body: nil, completion: completion)
    }

    func post(_ path: String, json: [String: Any], completion: @escaping @Sendable (MsgHTTPResponse?) -> Void) {
        guard let body = try? JSONSerialization.data(withJSONObject: json) else { return completion(nil) }
        send(path, method: "POST", query: [:], headers: ["Content-Type": "application/json"], body: body, completion: completion)
    }
}

/// A server for a module that isn't wired to the core (tests that don't talk to one): every call fails.
struct MsgNoServer: MsgServer {
    func send(_ path: String, method: String, query: [String: String], headers: [String: String], body: Data?,
              completion: @escaping @Sendable (MsgHTTPResponse?) -> Void) { completion(nil) }
    func report(serverError code: String) {}
    func mode(completion: @escaping @Sendable (String?) -> Void) { completion(nil) }
}
