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
    private let channel: FlutterMethodChannel
    /// Whether Dart listens for taps on an in-app message or the app's own action.
    private var listening = false

    init(channel: FlutterMethodChannel) {
        self.channel = channel
    }

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "com.clikgate/rich_push", binaryMessenger: registrar.messenger())
        let plugin = ClikgateRichPushPlugin(channel: channel)
        registrar.addMethodCallDelegate(plugin, channel: channel)
        registrar.addApplicationDelegate(plugin)
        // Set when the app starts, before the tap that started it arrives: it waits here until Dart listens
        ClikgateRichPush.onAction { [weak plugin] action in plugin?.take(action) ?? false }
    }

    /// The last tap that came before Dart listened, and when.
    private var held: [String: Any]?
    private var heldAt = Date.distantPast

    /// A tap that opens a page of the app, an in-app message or the app's own action goes to Dart; a web page is
    /// left to the add-on, which opens it.
    private func take(_ action: ClikgateRichPushAction) -> Bool {
        let target: String?
        switch action.kind {
        // (A push shown plain carries its own link: a path, or else an address of the app)
        case .deepLink: target = action.path ?? action.url?.absoluteString
        case .message: target = action.messageId
        case .custom: target = action.key
        default: return false
        }
        guard let target = target else { return false }
        let sent: [String: Any] = ["type": action.kind.rawValue, "target": target, "values": action.data]
        if listening {
            channel.invokeMethod("action", arguments: sent)
        } else {
            held = sent
            heldAt = Date()
        }
        return true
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
        case "listen":
            listening = (call.arguments as? [String: Any])?["on"] as? Bool == true
            // A tap from the last minute that came before Dart listened
            if listening, let waiting = held, heldAt.timeIntervalSinceNow > -60 { channel.invokeMethod("action", arguments: waiting) }
            held = nil
            result(true)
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
        // The system calls this on the main thread; a delegate's owner that forwards it from elsewhere is moved there
        if Thread.isMainThread {
            MainActor.assumeIsolated { _ = ClikgateRichPush.handle(response) }
        } else {
            DispatchQueue.main.async { MainActor.assumeIsolated { _ = ClikgateRichPush.handle(response) } }
        }
    }
}
