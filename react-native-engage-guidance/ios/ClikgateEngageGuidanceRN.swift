#if !CLIKGATE_BUNDLED_SDK // CocoaPods: the guidance add-on is compiled into this module (BundledSDK)
import ClikgateEngageGuidance
#endif
import UIKit

/// Swift behind the `ClikgateEngageGuidance` TurboModule (RNClikgateEngageGuidance.mm): the native add-on's API is
/// Swift only, so this hands it to Objective-C++, and tells the add-on how to read the anchors `<ClikgateAnchor>`
/// marks (a React Native `nativeID`). No other logic.
@objc(ClikgateEngageGuidanceRN)
public final class ClikgateEngageGuidanceRN: NSObject {
    private static let prefix = "clikgate-anchor:"
    // React Native's own view keeps the nativeID as `nativeId` (Fabric) or `nativeID` (the older views)
    private static let keys = ["nativeId", "nativeID"]

    /// The add-on's `install()`: safe from any thread and more than once. False when the add-on and Clikgate
    /// Engage aren't the same version.
    @objc public static func install() -> Bool {
        ClikgateEngageGuidance.addAnchorNameReader(anchorName)
        return ClikgateEngageGuidance.install()
    }

    /// The anchor name `<ClikgateAnchor name>` gave a view, from its nativeID.
    static func anchorName(_ view: UIView) -> String? {
        for key in keys where view.responds(to: NSSelectorFromString(key)) {
            if let id = view.value(forKey: key) as? String, id.hasPrefix(prefix) {
                return String(id.dropFirst(prefix.count))
            }
        }
        return nil
    }
}
