// Stand-in for the public API of the iOS guidance add-on, which the React Native bridge calls (from Objective-C++).
// scripts/check_addon_bridges_ios.sh compares each public line with the add-on's own sources when they are in this
// repository.
import Foundation
import UIKit

@objc(ClikgateGuidance)
public final class ClikgateGuidance: NSObject {
    @objc public static func install() {}
    @objc public static func addAnchorFinder(_ finder: @escaping @MainActor (UIWindow) -> NSDictionary) {}
}
