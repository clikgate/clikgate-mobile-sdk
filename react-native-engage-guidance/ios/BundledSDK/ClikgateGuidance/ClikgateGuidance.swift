import Foundation
import UIKit
@_spi(ClikgateEngage) import ClikgateReactNative
@_spi(ClikgateGuidance) @_spi(ClikgateWrapper) import ClikgateReactNativeEngage

/// In-app guidance: tooltips, spotlights and coach marks that point at the parts of a screen the app names.
///
/// An add-on to Clikgate Engage. Name the views guidance may point at (`view.clikgateAnchor = "deposit_button"`,
/// or `.clikgateAnchor("deposit_button")` in SwiftUI) and call ``install()`` once when the app starts. A guidance
/// message is an in-app message in every way but where it sits: signed by the organisation's own key and checked
/// by Clikgate Engage, shown to the people and at the moments the team chose, within the same limits, with the
/// same buttons and events. When its anchor isn't on the screen, nothing is shown.
@objc(ClikgateGuidance)
public final class ClikgateGuidance: NSObject {
    /// The add-on's version.
    public static let version = "1.0.0"

    /// What this build draws, as Clikgate is told.
    static let capabilities = ["coach_marks", "spotlight", "tooltip"]

    @MainActor static var center: GuidanceCenter?

    /// Makes the app able to show guidance. Call it once when the app starts (before or after Clikgate itself
    /// starts), from any thread; calling it again changes nothing.
    @objc public static func install() {
        onMain {
            guard center == nil else { return }
            let window: () -> UIWindow? = {
                UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first { $0.isKeyWindow } }.first
            }
            let engine = LiveEngine()
            let presenter = GuidancePresenter(engine: engine, window: window)
            let live = GuidanceHost.live
            let made = GuidanceCenter(engine: engine, presenter: presenter, host: live)
            made.window = window
            center = made
            let report = AddOnReport(addon: "guidance_widgets", version: version, file: GuidanceHost.file("addon_guidance.json"), host: live)
            GuidanceAnchors.shared.onChange = { made.anchorsChanged() }
            _ = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { report.reportIfDue(capabilities) }
            }
            // Once a second while the app is in front: has the screen changed, does a message fit now. The list is
            // asked for only after Engage asked for its own (the app opened, or something changed)
            let timer = Timer(timeInterval: 1, repeats: true) { _ in
                MainActor.assumeIsolated { if UIApplication.shared.applicationState == .active { made.refresh() } }
            }
            RunLoop.main.add(timer, forMode: .common)
            made.refresh()
            report.reportIfDue(capabilities)
        }
    }

    /// For an app whose screens aren't made of its own `UIView`s (React Native, Flutter): `finder` answers the
    /// named views of a window, name to view, and is asked for an anchor the add-on wasn't given itself and for
    /// the list of anchors in Test mode. Any thread; `finder` is called on the main thread.
    @objc public static func addAnchorFinder(_ finder: @escaping @MainActor (UIWindow) -> NSDictionary) {
        let held = Held(finder)
        onMain { GuidanceAnchors.shared.add(held.finder) }
    }

    private static func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated(work) } else { DispatchQueue.main.async { MainActor.assumeIsolated(work) } }
    }
}

/// Carries a finder to the main thread, where it is kept and called.
private struct Held: @unchecked Sendable {
    let finder: @MainActor (UIWindow) -> NSDictionary
    init(_ finder: @escaping @MainActor (UIWindow) -> NSDictionary) { self.finder = finder }
}

/// Clikgate Engage, through the way in it keeps for this add-on.
@MainActor
private final class LiveEngine: GuidanceEngine {
    var screen: String? { MsgDoor.screen }

    var checked: Date? { MsgDoor.checked }

    func set(_ entries: [Any], turn: @escaping @Sendable ([String: Any]) -> [String: Any]?) { MsgDoor.set(entries, turn) }

    func again(_ entry: [String: Any]) -> Bool { MsgDoor.again(entry) }

    func mayShow(_ id: String, begin: Bool) -> Bool { MsgDoor.mayShow(id, begin: begin) }

    func place(_ key: String, onHeight: @escaping @MainActor (CGFloat) -> Void) -> UIView {
        let view = ClikgatePlaceView(key: key)
        view.onHeight { height, _ in onHeight(height) }
        return view
    }

    func record(_ type: String, _ id: String, _ fields: [String: Any]) { MsgDoor.record(type, id, fields) }
}
