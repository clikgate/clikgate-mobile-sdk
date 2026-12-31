import Foundation
import UIKit
@preconcurrency import UserNotifications
#if !CLIKGATE_POD_SINGLE_MODULE
@_spi(ClikgateEngage) import ClikgateReactNative
#endif

/// What a tap on a rich push, one of its slides or one of its buttons asks the app to do: exactly what the
/// organisation signed in the design, nothing a push could add.
public struct ClikgateRichPushAction: Sendable {
    public enum Kind: String, Sendable {
        /// A page of the app: ``path`` and ``data``. For a push that was shown plain, the link the push itself came
        /// with: in ``path`` when it is a path, else in ``url`` (never opened by the add-on).
        case deepLink = "deep_link"
        /// A web page: ``url`` (https). Opened by the add-on unless the app's handler returns true.
        case web
        /// An in-app message or story of Clikgate Engage: ``messageId``.
        case message
        /// The app's own action: ``key`` and ``data``.
        case custom
        /// Nothing to open (a "Remind me later", an answer, or a button that only closes).
        case close
    }

    public let kind: Kind
    public let path: String?
    public let data: [String: String]
    public let url: URL?
    public let messageId: String?
    public let key: String?
    /// The button that was tapped (its ID in the design), and its answer when it is an answer button.
    public let buttonId: String?
    public let answer: String?
}

/// Rich pushes: the designs a business makes in Clikgate (a big image, a countdown, a progress bar, a carousel,
/// buttons), drawn by the app's notification extensions. This module is the app's side of it.
///
/// Call ``install(signingKeys:appGroup:)`` once when the app starts, pass taps on from the notification delegate
/// with ``handle(_:)``, and background pushes with ``handleBackgroundPush(_:completion:)``. The module then:
/// leaves the extensions what they need in the App Group; tells Clikgate once per app version that this build
/// can draw rich pushes (so only phones that can are sent one); reports opens, button taps and answers (IDs and
/// times, nothing about the person); and takes a notification down, or sets it to its "done" state, once the
/// person did what it asked for.
public enum ClikgateRichPush {
    /// The add-on's version.
    public static let version = "1.0.0"

    /// Makes the app able to show rich pushes. `signingKeys`: the organisation's public keys (`cgpk_…`), the same
    /// the app gives Clikgate Engage. `appGroup`: the App Group the app shares with its notification extensions;
    /// nil reads `ClikgateAppGroup` from Info.plist. Safe from any thread, and more than once.
    ///
    /// Returns false, and does nothing, when the App Group can't be opened: pushes are then shown as plain ones.
    @discardableResult
    public static func install(signingKeys: [String], appGroup: String? = nil) -> Bool {
        RichApp.live.install(keys: signingKeys, group: appGroup)
    }

    /// Called with what a tap asks for. Return true when the app handled it; false lets the add-on do what it can
    /// by itself (it opens a web page; anything else just opens the app). Called on the main thread.
    public static func onAction(_ handler: @escaping @MainActor (ClikgateRichPushAction) -> Bool) {
        RichApp.live.setHandler(handler)
    }

    /// Call from `userNotificationCenter(_:didReceive:withCompletionHandler:)`. For a rich push it reports the open,
    /// the button or the swipe away, does what the design says and returns true; for any other notification it
    /// does nothing and returns false (also when the App Group can't be opened: the tap is the app's own then).
    @discardableResult @MainActor
    public static func handle(_ response: UNNotificationResponse) -> Bool {
        RichApp.live.handle(response.notification.request.content, action: response.actionIdentifier)
    }

    /// Call from `application(_:didReceiveRemoteNotification:fetchCompletionHandler:)`. For a clean-up of a rich
    /// push it takes the notification down, calls `completion` (on the main thread) and returns true; for anything else it returns
    /// false and never calls `completion`.
    @discardableResult
    public static func handleBackgroundPush(_ userInfo: [AnyHashable: Any], completion: @escaping @Sendable () -> Void) -> Bool {
        RichApp.live.cleanUp(userInfo, completion)
    }
}
