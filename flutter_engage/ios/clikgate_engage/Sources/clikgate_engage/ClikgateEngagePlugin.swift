import Flutter
import Network
import os
import SafariServices
import UIKit

/// The iOS side of clikgate_engage: the few things only native code can tell the add-on or do for it. What the
/// app is to the phone (its bundle ID, its name, its folders, how much memory and space there is, which network
/// it is on, how far a time zone is from UTC), and opening a web page that the add-on's own check has already
/// passed. A page of the app, or a link on the app's own scheme, never comes here: it is handed to the app's own
/// handler in Dart, inside the app, so no other app that claims the same scheme can take it. No message logic
/// lives here: everything else is Dart.
public final class ClikgateEngagePlugin: NSObject, FlutterPlugin {
    static let channelName = "com.clikgate/engage_messages"
    private static let log = OSLog(subsystem: "com.clikgate.engage", category: "messages")

    /// Watches the network from the start, so the first answer is the real one.
    private let monitor = NWPathMonitor()

    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: channelName, binaryMessenger: registrar.messenger())
        let plugin = ClikgateEngagePlugin()
        plugin.monitor.start(queue: DispatchQueue(label: "com.clikgate.engage.network"))
        registrar.addMethodCallDelegate(plugin, channel: channel)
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
        case "zoneOffset":
            let arguments = call.arguments as? [String: Any] ?? [:]
            result(zoneOffset(arguments["zone"] as? String, arguments["at"] as? NSNumber))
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
              let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let cache = files.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return nil }
        // What the add-on keeps for good lives in a folder of its own that no backup and no transfer to another
        // phone copies: a phone restored from another's backup must not come up paired, with the other's preview ID
        var durable = support.appendingPathComponent("ClikgateEngage", isDirectory: true)
        do {
            try files.createDirectory(at: durable, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try durable.setResourceValues(values)
        } catch {
            return nil
        }
        // The phone's model ("iPhone15,2"); on a simulator `machine` is the Mac's processor, so the model it stands
        // for comes first, and "iPhone" when neither says
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { bytes in
            String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] ?? ""
        let model = !simulated.isEmpty ? simulated : (!machine.isEmpty ? machine : "iPhone")
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? ""
        return [
            "platform": "ios",
            // The app's own name on this phone: a signed message says which apps it is for by this
            "identifier": identifier,
            // Kept for good, out of every backup; and the cache, which the system may empty
            "durable": durable.path,
            "cache": cache.path,
            "lowMemory": ProcessInfo.processInfo.physicalMemory < 2_500_000_000,
            "model": model,
            "system": UIDevice.current.systemVersion,
            // For the question asked before this phone is paired as a preview phone
            "name": name,
            // The app's own version, for messages meant for some versions of the app only
            "version": (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "",
        ]
    }

    /// Seconds east of UTC in the time zone `zone` at `at` (milliseconds since 1970); nil for a zone the phone
    /// doesn't know.
    private func zoneOffset(_ zone: String?, _ at: NSNumber?) -> Int? {
        guard let zone, let at, let found = TimeZone(identifier: zone) else { return nil }
        return found.secondsFromGMT(for: Date(timeIntervalSince1970: at.doubleValue / 1000))
    }

    private func freeBytes() -> Int {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage else { return -1 }
        return Int(free)
    }

    /// 0: no network. 1: a metered one (mobile data, a personal hotspot). 2: one that isn't (Wi-Fi).
    private func network() -> Int {
        let path = monitor.currentPath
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

    /// Opens the web page `address`, which the add-on's action check has passed. `how` 1: in the in-app browser.
    /// 2: in the phone's browser. Only `https`; anything else opens nothing. The answer always comes, once.
    private func open(_ how: Int, _ address: String?, _ result: @escaping FlutterResult) {
        guard let address, let url = URL(string: address), url.scheme?.lowercased() == "https", how == 1 || how == 2
        else {
            result(false)
            return
        }
        // A screen that is busy showing or hiding something else drops what it is asked to present, and never
        // says so: the page then goes to the phone's browser
        if how == 1, let top = Self.topViewController(), !top.isBeingPresented, !top.isBeingDismissed,
           top.transitionCoordinator == nil {
            top.present(SFSafariViewController(url: url), animated: true)
            result(true)
            return
        }
        UIApplication.shared.open(url, options: [:]) { opened in result(opened) }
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
