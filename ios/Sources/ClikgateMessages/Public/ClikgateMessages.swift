import Foundation

/// Clikgate in-app messages: messages a business's team creates in Clikgate and the app draws itself, in named
/// places inside its screens or over them.
///
/// The module does nothing until the organisation has published its first message: no network calls, no
/// downloads, nothing drawn. It can also be switched off for good in the app:
///
/// ```swift
/// ClikgateMessages.setEnabled(false)                // in code, any time, from any thread
/// ```
/// or with `ClikgateInAppMessagesEnabled` set to `NO` in the app's Info.plist.
public enum ClikgateMessages {
    /// Switches in-app messages off or back on for this app. Off hides every message at once and stops all
    /// message work (no network calls, no downloads, nothing drawn) until it is switched on again. It isn't
    /// remembered between launches: call it at each start for as long as messages should stay off. Deep links,
    /// attribution, goals and referrals are never affected.
    public static func setEnabled(_ enabled: Bool) {
        MsgServices.shared.gate.setEnabledInApp(enabled)
    }

    /// False after `setEnabled(false)` or with `ClikgateInAppMessagesEnabled = NO` in Info.plist.
    public static var isEnabled: Bool {
        MsgServices.shared.gate.isEnabledInApp
    }
}
