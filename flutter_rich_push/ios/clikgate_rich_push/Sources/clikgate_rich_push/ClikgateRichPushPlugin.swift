#if !CLIKGATE_BUNDLED_SDK // CocoaPods: the add-on's app part is compiled into this module (BundledSDK)
import ClikgateRichPush
#endif
import Flutter
import UserNotifications

/// iOS side of clikgate_rich_push: passes `install` and `handle` to the native rich push add-on's app part, and the
/// background pushes and taps on a push's buttons that the app delegate hands to plugins. The designs themselves are drawn by the
/// add-on's notification service and content extensions, which the app adds as extension targets. No logic of its
/// own; never throws.
public final class ClikgateRichPushPlugin: NSObject, FlutterPlugin {
    public static func register(with registrar: FlutterPluginRegistrar) {
        let plugin = ClikgateRichPushPlugin()
        registrar.addMethodCallDelegate(plugin, channel: FlutterMethodChannel(
            name: "com.clikgate/rich_push", binaryMessenger: registrar.messenger()))
        registrar.addApplicationDelegate(plugin)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "install":
            let arguments = call.arguments as? [String: Any]
            let keys = (arguments?["signingKeys"] as? [Any] ?? []).compactMap { $0 as? String }
            result(ClikgateRichPush.install(signingKeys: keys, appGroup: arguments?["appGroup"] as? String))
        case "handle":
            // A clean-up of a shown rich push (the designs themselves are drawn by the extensions)
            let data = (call.arguments as? [String: Any])?["data"] as? [AnyHashable: Any] ?? [:]
            result(ClikgateRichPush.handleBackgroundPush(data, completion: {}))
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    /// A background push the app delegate hands to plugins: a clean-up of a shown rich push is applied here, so it
    /// works without a Dart handler. Anything else is left to the other plugins.
    public func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) -> Bool {
        ClikgateRichPush.handleBackgroundPush(userInfo) { completionHandler(.noData) }
    }

    /// A tap on a rich push or one of its buttons: the add-on records it and opens its target. Whoever owns the
    /// notification centre's delegate completes the response, so this never calls `completionHandler`.
    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        MainActor.assumeIsolated { _ = ClikgateRichPush.handle(response) }
    }
}
