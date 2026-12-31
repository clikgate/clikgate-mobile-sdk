#if !CLIKGATE_BUNDLED_SDK // CocoaPods: the add-on's app part is compiled into this module (BundledSDK)
import ClikgateRichPush
#endif
import Foundation

/// Swift behind the `ClikgateRichPush` TurboModule (RNClikgateRichPush.mm): the native add-on's API is Swift only,
/// so this hands it to Objective-C++. No logic of its own.
@objc(ClikgateRichPushRN)
public final class ClikgateRichPushRN: NSObject {
    /// The add-on's `install(signingKeys:appGroup:)`: safe from any thread and more than once. Keys that aren't
    /// strings are left out.
    @objc(installWithSigningKeys:appGroup:)
    public static func install(signingKeys: [Any], appGroup: String?) -> Bool {
        ClikgateRichPush.install(signingKeys: signingKeys.compactMap { $0 as? String }, appGroup: appGroup)
    }

    /// Taps that open a page of the app go to `open` (its path, or for a push shown plain the address it came
    /// with, and its values), which hands them to the app's `Clikgate.onDeepLink` listeners; false when it
    /// couldn't. Web pages are left to the add-on.
    @objc(listen:)
    public static func listen(_ open: @escaping (String?, String?, [String: String]) -> Bool) {
        ClikgateRichPush.onAction { action in
            guard action.kind == .deepLink, action.path != nil || action.url != nil else { return false }
            return open(action.path, action.url?.absoluteString, action.data)
        }
    }

    /// The add-on's `handleBackgroundPush(_:completion:)` for a push the app's messaging library received: true for
    /// a clean-up of a rich push, which it applies. The JavaScript handler finishes the system's background call.
    @objc(handle:)
    public static func handle(_ data: [AnyHashable: Any]) -> Bool {
        ClikgateRichPush.handleBackgroundPush(data, completion: {})
    }
}
