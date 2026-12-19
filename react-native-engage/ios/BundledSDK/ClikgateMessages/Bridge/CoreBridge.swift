import Foundation
@_spi(ClikgateEngage) import ClikgateReactNative

/// The core SDK, as the message module uses it: only API the core already has. Nothing in the core knows that
/// messages exist, and the core is exactly the same with or without this module.
///
/// - The activation switch is the core's own feature switch `inapp_messages`, answered from the configuration the
///   core already fetched and stored.
/// - Calls to the message endpoints use the core's request context (the SDK key, the installation id, the API
///   base), which also means they follow the core's own rules: nothing is sent before `configure`, after an
///   opt-out, or while the installation is still being registered.
/// - They say which SDK and which installation is asking, and nothing about the person: the identity token the
///   app may have given the core never goes out with a message call.
struct MsgLiveCoreHost: MsgCoreHost {
    func isFeatureEnabled(_ key: String) -> Bool {
        Clikgate.shared.isFeatureEnabled(key)
    }

    /// The core's request context (its key, installation id and API base), or nil when the SDK may not call the
    /// server. The one place where the module waits for the core; everything else takes a completion.
    static func context(wait: Bool, _ completion: @escaping @Sendable (ClikgateRequestContext?) -> Void) {
        Task { completion(try? await Clikgate.shared.requestContext(wait: wait)) }
    }

    /// A request to `path` on the SDK API, or nil when the SDK may not call the server.
    func request(path: String, method: String = "GET", completion: @escaping @Sendable (URLRequest?) -> Void) {
        Self.context(wait: true) { context in
            completion(context.map { Self.request($0, path: path, method: method) })
        }
    }

    /// The request of a message call: the SDK key, the SDK's version and the installation id, and no other header
    /// of the core's. (The core's own calls also carry the identity token of the signed-in customer; a message
    /// call never does.)
    static func request(_ context: ClikgateRequestContext, path: String, method: String) -> URLRequest {
        var request = URLRequest(url: context.apiBaseUrl.appendingPathComponent(path))
        request.httpMethod = method
        // (A preview wait is held open by Clikgate for up to 25 seconds)
        request.timeoutInterval = path.hasSuffix("/wait") ? 35 : 20
        request.setValue(context.sdkKey, forHTTPHeaderField: "Clikgate-SDK-Key")
        request.setValue(context.sdkVersion, forHTTPHeaderField: "Clikgate-SDK-Version")
        request.setValue(context.nativeSdkVersion, forHTTPHeaderField: "Clikgate-SDK-Native-Version")
        request.setValue(context.installationId, forHTTPHeaderField: "Clikgate-Installation-Id")
        if path.hasSuffix("/manifest") {
            // Which Clikgate Engage asks for its messages, and the oldest Clikgate SDK it works with
            request.setValue(MsgAddOn.version, forHTTPHeaderField: "Clikgate-Engage-Version")
            request.setValue(MsgAddOn.firstSDK, forHTTPHeaderField: "Clikgate-Engage-Requires-SDK")
            // And, in an app made with another framework, the package that wraps the add-on: the versions the
            // app's developer installs and updates
            let wrapper = MsgAddOn.wrapper.value
            if wrapper.count == 3 {
                request.setValue(wrapper[0], forHTTPHeaderField: "Clikgate-Engage-Wrapper")
                request.setValue(wrapper[1], forHTTPHeaderField: "Clikgate-Engage-Wrapper-Requires-SDK")
            }
        }
        return request
    }

    /// Tells the core about a server answer it must act on (`feature_disabled`, `invalid_sdk_key`, `sdk_disabled`).
    func report(serverError code: String) {
        Clikgate.shared.reportServerError(code: code, feature: MsgGate.featureKey)
    }

    /// The fetcher for message images: the SDK API's image path, with the same three headers.
    func assetFetcher() -> MsgURLSessionAssetFetcher {
        MsgURLSessionAssetFetcher { ref, completion in
            request(path: MsgURLSessionAssetFetcher.path(ref), completion: completion)
        }
    }
}

extension MsgServices {
    /// The one set of services of the app, wired to the core SDK.
    static let shared = MsgServices(host: MsgLiveCoreHost())
}
