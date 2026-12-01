import Flutter
import Network
import os
import SafariServices
import UIKit

/// The iOS side of clikgate_engage: the few things only native code can tell the add-on or do for it. What the
/// app is to the phone (its bundle ID, its folders, how much memory and space there is, which network it is
/// on), and opening an address that the add-on's own check has already passed. No message logic lives here:
/// everything else is Dart.
public final class ClikgateEngagePlugin: NSObject, FlutterPlugin {
    static let channelName = "com.clikgate/engage_messages"
    private static let log = OSLog(subsystem: "com.clikgate.engage", category: "messages")

    private var monitor: NWPathMonitor?

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: channelName, binaryMessenger: registrar.messenger())
        registrar.addMethodCallDelegate(ClikgateEngagePlugin(), channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "facts":
            result(facts())
        case "freeBytes":
            result(freeBytes())
        case "network":
            result(network())
        case "ownsScheme":
            result(owns(call.arguments as? String))
        case "open":
            let arguments = call.arguments as? [String: Any] ?? [:]
            open(arguments["how"] as? Int ?? -1, arguments["address"] as? String, result)
        case "log":
            // The one line that says why the add-on didn't start or paused itself; never anything of a message
            os_log("%{public}@", log: Self.log, type: .error, String((call.arguments as? String ?? "").prefix(300)))
            result(nil)
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func facts() -> [String: Any]? {
        let files = FileManager.default
        guard let identifier = Bundle.main.bundleIdentifier,
              let durable = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let cache = files.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return nil }
        var system = utsname()
        uname(&system)
        let model = withUnsafeBytes(of: &system.machine) { bytes in
            String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return [
            "platform": "ios",
            // The app's own name on this phone: a signed message says which apps it is for by this
            "identifier": identifier,
            // Kept for good; and the cache, which the system may empty
            "durable": durable.path,
            "cache": cache.path,
            "lowMemory": ProcessInfo.processInfo.physicalMemory < 2_500_000_000,
            "model": model,
            "system": UIDevice.current.systemVersion,
        ]
    }

    private func freeBytes() -> Int {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage else { return -1 }
        return Int(free)
    }

    /// 0: no network. 1: a metered one (mobile data, a personal hotspot). 2: one that isn't (Wi-Fi).
    private func network() -> Int {
        let watching: NWPathMonitor
        if let monitor {
            watching = monitor
        } else {
            watching = NWPathMonitor()
            watching.start(queue: DispatchQueue(label: "com.clikgate.engage.network"))
            monitor = watching
        }
        let path = watching.currentPath
        if path.status != .satisfied { return 0 }
        return path.isExpensive ? 1 : 2
    }

    private static func ownSchemes() -> [String] {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? []
        var out: [String] = []
        for type in types {
            for scheme in type["CFBundleURLSchemes"] as? [String] ?? [] {
                out.append(scheme.lowercased())
            }
        }
        return out
    }

    /// True when a link on `scheme` is one this app itself handles.
    private func owns(_ scheme: String?) -> Bool {
        guard let scheme, !scheme.isEmpty else { return false }
        return Self.ownSchemes().contains(scheme.lowercased())
    }

    /// Opens `address`, which the add-on's action check has passed. `how` 0: a link on the app's own scheme,
    /// handed to this app. 1: an https page in the in-app browser. 2: an https page in the phone's browser.
    /// Anything else opens nothing.
    private func open(_ how: Int, _ address: String?, _ result: @escaping FlutterResult) {
        guard let address, let url = URL(string: address), let scheme = url.scheme?.lowercased() else {
            result(false)
            return
        }
        switch how {
        case 0:
            guard scheme != "http", scheme != "https", owns(scheme) else {
                result(false)
                return
            }
            UIApplication.shared.open(url, options: [:]) { opened in result(opened) }
        case 1:
            guard scheme == "https" else {
                result(false)
                return
            }
            if let top = Self.topViewController() {
                top.present(SFSafariViewController(url: url), animated: true) { result(true) }
            } else {
                // Nothing to show it from: the phone's browser
                UIApplication.shared.open(url, options: [:]) { opened in result(opened) }
            }
        case 2:
            guard scheme == "https" else {
                result(false)
                return
            }
            UIApplication.shared.open(url, options: [:]) { opened in result(opened) }
        default:
            result(false)
        }
    }

    private static func topViewController() -> UIViewController? {
        var window: UIWindow?
        for scene in UIApplication.shared.connectedScenes {
            guard let scene = scene as? UIWindowScene, scene.activationState == .foregroundActive else { continue }
            window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first
            if window != nil { break }
        }
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}
