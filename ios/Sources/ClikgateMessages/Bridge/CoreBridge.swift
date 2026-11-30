import Foundation
#if !CLIKGATE_POD_SINGLE_MODULE
@_spi(ClikgateEngage) import Clikgate
#endif

/// The core SDK, as the message module uses it: only API the core already has. Nothing in the core knows that
/// messages exist, and the core is exactly the same with or without this module.
///
/// - The activation switch is the core's own feature switch `inapp_messages`, answered from the configuration the
///   core already fetched and stored.
/// - Calls to the message endpoints use the core's request context (the SDK key, the installation id, the API
///   base), which also means they follow the core's own rules: nothing is sent before `configure`, after an
///   opt-out, or while the installation is still being registered.
struct MsgLiveCoreHost: MsgCoreHost {
    func isFeatureEnabled(_ key: String) -> Bool {
        Clikgate.shared.isFeatureEnabled(key)
    }

    /// A request to `path` on the SDK API with the core's headers, or nil when the SDK may not call the server.
    func request(path: String, method: String = "GET") async -> URLRequest? {
        guard let context = try? await Clikgate.shared.requestContext(wait: true) else { return nil }
        var request = URLRequest(url: context.apiBaseUrl.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 20
        for (name, value) in context.headers { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    /// Tells the core about a server answer it must act on (`feature_disabled`, `invalid_sdk_key`, `sdk_disabled`).
    func report(serverError code: String) {
        Clikgate.shared.reportServerError(code: code, feature: MsgGate.featureKey)
    }

    /// The fetcher for message images: the SDK API's image path, with the core's headers.
    func assetFetcher() -> MsgURLSessionAssetFetcher {
        MsgURLSessionAssetFetcher { ref, completion in
            Task {
                completion(await request(path: MsgURLSessionAssetFetcher.path(ref)))
            }
        }
    }
}

extension MsgServices {
    /// The one set of services of the app, wired to the core SDK.
    static let shared = MsgServices(host: MsgLiveCoreHost())
}
