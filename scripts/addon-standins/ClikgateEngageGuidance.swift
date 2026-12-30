// Stand-in for the public API of the iOS guidance add-on, which the React Native bridge calls.
// scripts/check_addon_bridges_ios.sh type-checks and measures the bridge against it, and compares each public line
// with the add-on's own sources when they are in this repository.
import UIKit

public enum ClikgateEngageGuidance {
    public static func install() -> Bool { false }
    public static func addAnchorNameReader(_ reader: @escaping (UIView) -> String?) {}
}
