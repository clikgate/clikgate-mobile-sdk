#if !CLIKGATE_BUNDLED_SDK // CocoaPods: the guidance add-on is compiled into this module (BundledSDK)
import ClikgateGuidance
#endif
import UIKit

/// Swift behind the `ClikgateEngageGuidance` TurboModule (RNClikgateEngageGuidance.mm): the native add-on's API is
/// Swift only, so this hands it to Objective-C++. No logic of its own.
@objc(ClikgateEngageGuidanceRN)
public final class ClikgateEngageGuidanceRN: NSObject {
    /// The add-on's `install()` (safe from any thread and more than once; false when the add-on and Clikgate Engage
    /// aren't the same version), after giving it `finder`, which lists the anchors `<ClikgateAnchor>` marks in a
    /// window, by name.
    @objc(installWithFinder:)
    public static func install(finder: @escaping (UIWindow) -> NSDictionary) -> Bool {
        DispatchQueue.main.async { MainActor.assumeIsolated { ClikgateGuidance.addAnchorFinder(finder) } }
        return ClikgateGuidance.install()
    }
}
