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
/// every call answers nil. Answers are capped in size and time while they arrive, as images are, and never follow
/// a redirect.
final class MsgLiveServer: MsgURLSessionAssetFetcher, MsgServer, @unchecked Sendable {
    static let maxBody = 4 * 1024 * 1024
    private let host = MsgLiveCoreHost()

    init() { super.init { _, done in done(nil) } }

    func send(_ path: String, method: String, query: [String: String], headers: [String: String], body: Data?,
              completion: @escaping @Sendable (MsgHTTPResponse?) -> Void) {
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
            load(request, limit: Self.maxBody, completion: completion)
        }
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
/// the share sheet of the person's own referral link.
enum MsgLiveCore {
    static func mode(sdkKey: String) -> String {
        let digest = MsgDigest.sha256Hex(sdkKey.data(using: .utf8) ?? Data())
        return (sdkKey.hasPrefix("cg_sdk_test_") ? "test-" : "live-") + digest.cut(12)
    }

    /// The click id of the latest Clikgate link that opened the app (else the install's own link).
    static func latestClickId() -> String? { latest("cg_click_id") }

    /// One of what the Clikgate SDK says of the link that opened the app last (a read of what it holds).
    static func latest(_ name: String) -> String? {
        Clikgate.shared.attributionMetadata()[name].flatMap { $0.isEmpty ? nil : $0 }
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
