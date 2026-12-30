// Stand-in for the public API of the iOS rich push add-on's app part, which the Flutter and React Native bridges
// call. scripts/check_addon_bridges_ios.sh type-checks and measures the bridges against it, and compares each public
// line with the add-on's own sources when they are in this repository.
import Foundation
import UserNotifications

public struct ClikgateRichPushAction: Sendable {
    public enum Kind: String, Sendable {
        case deepLink = "deep_link"
        case web
        case message
        case custom
        case close
    }

    public let kind: Kind
    public let path: String?
    public let data: [String: String]
    public let url: URL?
    public let messageId: String?
    public let key: String?
    public let buttonId: String?
    public let answer: String?
}

public enum ClikgateRichPush {
    public static func install(signingKeys: [String], appGroup: String? = nil) -> Bool { false }
    public static func onAction(_ handler: @escaping @MainActor (ClikgateRichPushAction) -> Bool) {}
    @MainActor public static func handle(_ response: UNNotificationResponse) -> Bool { false }
    public static func handleBackgroundPush(_ userInfo: [AnyHashable: Any], completion: @escaping @Sendable () -> Void) -> Bool { false }
}
