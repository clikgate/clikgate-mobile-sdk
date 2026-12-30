#if !CLIKGATE_BUNDLED_SDK // CocoaPods: the add-on is compiled into this module (BundledSDK)
import ClikgateRichPush
#endif
import Foundation

/// Swift behind the `ClikgateRichPush` TurboModule (RNClikgateRichPush.mm): the native add-on's API is Swift only,
/// so this hands it to Objective-C++. No logic of its own.
@objc(ClikgateRichPushRN)
public final class ClikgateRichPushRN: NSObject {
    /// The add-on's `install()`: safe from any thread and more than once.
    @objc public static func install() -> Bool {
        ClikgateRichPush.install()
    }

    /// The add-on's `handle(_:)` for a push the app's messaging library received (a clean-up push, for example).
    /// True when it is a Clikgate rich push.
    @objc(handle:) public static func handle(_ data: [AnyHashable: Any]) -> Bool {
        ClikgateRichPush.handle(data)
    }
}
