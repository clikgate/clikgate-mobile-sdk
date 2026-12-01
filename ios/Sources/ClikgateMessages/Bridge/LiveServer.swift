import CryptoKit
import Foundation
import UIKit
@_spi(ClikgateEngage) import Clikgate
// The Engage helpers are their own module with Swift Package Manager, and part of the Clikgate module with CocoaPods
#if canImport(ClikgateEngage)
import ClikgateEngage
#endif

/// The message endpoints through the core SDK's request context: its SDK key, installation id and API host.
/// Nothing is sent before `Clikgate.configure`, after an opt-out, or while the core may not call the server; then
/// every call answers nil. Answers are capped in size and never follow a redirect.
final class MsgLiveServer: NSObject, MsgServer, URLSessionDelegate, @unchecked Sendable {
    static let maxBody = 4 * 1024 * 1024
    private let host = MsgLiveCoreHost()
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func send(_ path: String, method: String, query: [String: String], headers: [String: String], body: Data?,
              completion: @escaping @Sendable (MsgHTTPResponse?) -> Void) {
        // Not one call with a Clikgate SDK the add-on wasn't made for
        guard MsgAddOn.works else { return completion(nil) }
        host.request(path: path, method: method) { [self] made in
            guard var request = made else { return completion(nil) }
            if !query.isEmpty, let url = request.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                // In the order of the names, so the same call always has the same address
                var names: [String] = []
                for (name, _) in query { names.append(name) }
                var items: [URLQueryItem] = []
                for name in MsgOrder.ascending(names) { items.append(URLQueryItem(name: name, value: query[name])) }
                parts.queryItems = items
                request.url = parts.url
            }
            for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
            request.httpBody = body
            session.dataTask(with: request) { data, response, _ in
                guard let http = response as? HTTPURLResponse, let data = data, data.count <= Self.maxBody else { return completion(nil) }
                completion(MsgHTTPResponse(status: http.statusCode, etag: http.value(forHTTPHeaderField: "etag"), body: data))
            }.resume()
        }
    }

    /// A redirect is never followed. (The session asks its delegate for this call by name; see the image fetcher.)
    @objc(URLSession:task:willPerformHTTPRedirection:newRequest:completionHandler:)
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func report(serverError code: String) { host.report(serverError: code) }

    /// "test" for a test SDK key, else "live", followed by a short fingerprint of the key, so stored state never
    /// crosses from one key or mode to another.
    func mode(completion: @escaping @Sendable (String?) -> Void) {
        MsgLiveCoreHost.context(wait: false) { context in
            completion(context.map { MsgLiveCore.mode(sdkKey: $0.sdkKey) })
        }
    }
}

/// What the message module reads from the core SDK besides its requests: the latest link that opened the app, and
/// handing a link on the organisation's own domain to the core's deep link handling.
enum MsgLiveCore {
    static func mode(sdkKey: String) -> String {
        let digest = MsgDigest.sha256Hex(sdkKey.data(using: .utf8) ?? Data())
        return (sdkKey.hasPrefix("cg_sdk_test_") ? "test-" : "live-") + digest.cut(12)
    }

    /// The click id of the latest Clikgate link that opened the app (else the install's own link).
    static func latestClickId() -> String? {
        Clikgate.shared.attributionMetadata()["cg_click_id"].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Hands a link to the core's deep link handling (the app's `onDeepLink` handler gets it). False when it isn't
    /// a Clikgate link.
    @MainActor
    static func handleLink(_ url: URL) -> Bool {
        Clikgate.shared.handle(url: url)
    }

    /// The person's own referral link in the share sheet. False when it couldn't be shared.
    @MainActor
    static func shareReferral(programId: String?, completion: @escaping @MainActor (Bool) -> Void) {
        Task { @MainActor in
            do {
                let link: ClikgateReferralLink
                if let programId = programId {
                    link = try await ClikgateEngage.referrals.myLink(programId: programId)
                } else {
                    link = try await ClikgateEngage.referrals.createLink()
                }
                completion(try await ClikgateEngage.share.referralLink(link))
            } catch {
                completion(false)
            }
        }
    }
}
