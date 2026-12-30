import Foundation
import UIKit
@_spi(ClikgateEngage) import Clikgate
import ClikgateMessages

/// In-app guidance: tooltips, spotlights and coach marks that point at the parts of a screen the app names.
///
/// An add-on to Clikgate Engage. Name the views guidance may point at (`view.clikgateAnchor = "deposit_button"`,
/// or `.clikgateAnchor("deposit_button")` in SwiftUI) and call ``install()`` once when the app starts. A guidance
/// message is an in-app message in every way but where it sits: signed by the organisation's own key, shown to the
/// people and at the moments the team chose, within the same limits. When its anchor isn't on the screen, nothing
/// is shown.
public enum ClikgateGuidance {
    /// The add-on's version.
    public static let version = "1.0.0"

    /// What this build draws, as Clikgate is told.
    static let capabilities = ["tooltip", "spotlight", "coach_marks"]

    /// Clikgate Engage as the add-on uses it; nil while the Engage in the app has no way in for guidance.
    @MainActor static var engine: GuidanceEngine?
    @MainActor static var center: GuidanceCenter?
    @MainActor private static var report: AddOnReport?

    /// Makes the app able to show guidance. Call it once, on the main thread, when the app starts (before or after
    /// Clikgate itself starts); calling it again changes nothing.
    ///
    /// Returns false, and does nothing, when the Clikgate Engage in the app can't draw guidance for this add-on:
    /// the app is then never sent a guidance message, and nothing else about it changes.
    @discardableResult @MainActor
    public static func install() -> Bool {
        guard let engine = engine else { return false }
        guard center == nil else { return true }
        let presenter = GuidancePresenter(engine: engine) {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.first { $0.isKeyWindow } }.first
        }
        let live = AddOnReport.Host.live
        let made = GuidanceCenter(engine: engine, presenter: presenter,
                                  host: .init(context: live.context, transport: live.transport, now: live.now, appVersion: live.appVersion))
        center = made
        let report = AddOnReport(addon: "guidance_widgets", version: version, file: AddOnReport.file("addon_guidance.json"), host: live)
        self.report = report
        GuidanceAnchors.shared.onChange = { made.refresh() }
        _ = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { made.refresh() }
            Task { await report.reportIfDue(capabilities) }
        }
        made.refresh()
        Task { await report.reportIfDue(capabilities) }
        return true
    }
}
