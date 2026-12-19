#if !CLIKGATE_BUNDLED_SDK // CocoaPods: the blocks are compiled into this module (BundledSDK)
import ClikgateEngageBlocks
#endif
import Foundation

/// Swift behind the `ClikgateEngageBlocks` TurboModule (RNClikgateEngageBlocks.mm): the native add-on's
/// `install()` is Swift only, so this hands it to Objective-C++. No logic of its own.
@objc(ClikgateEngageBlocksRN)
public final class ClikgateEngageBlocksRN: NSObject {
    /// The add-on's `install()`: safe from any thread and more than once. False when the add-on and Clikgate
    /// Engage aren't the same version.
    @objc public static func install() -> Bool {
        ClikgateEngageBlocks.install()
    }
}
