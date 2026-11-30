import Network
import UIKit

/// Does what a button or a tap says, once the safety check passed (it only ever gets a ``MsgSafeAction``):
///
/// - **A page in the app, by path:** handed to the app's path handler (`ClikgateMessages.onOpenPath`), or, without
///   one, opened as `<the app's scheme>://<path>` through the system, as a link tap would. When neither opens it,
///   the button's fallback is opened.
/// - **A link on the organisation's own domain:** handed to the core SDK's deep link handling, so the app's
///   `onDeepLink` handler opens it as if a Clikgate link had been tapped.
/// - **A Clikgate link:** its app path (as above), else its web page. The tap is the message's, not a link click.
/// - **A web page:** `https` only, in the phone's browser.
/// - **Another in-app message, the referral invite, a custom action, close.**
///
/// A button in a pop-up message closes it, except "show another message", which replaces it.
@MainActor
final class MsgActionRunner: MsgActionPerforming {
    weak var presenter: MsgPresenter?

    func perform(_ action: MsgSafeAction, message: MsgRef, blockId: String?) {
        guard let presenter = presenter else { return }
        presenter.tapped(message, blockId: blockId, action: action)
        MsgDebugLog.note(message.id, "tap: \(action.type)")
        switch action.target {
        case .message(let id):
            return presenter.showFollowOn(id, from: message)
        case .close:
            if presenter.isOverlayShowing { presenter.closeOverlay(message, cause: .action) } else { presenter.closeInline(message) }
            return
        default:
            presenter.closeOverlay(message, cause: .action)
            open(action.target, fallback: action.fallback, message: message)
        }
    }

    private func open(_ target: MsgSafeAction.Target, fallback: MsgSafeAction.Target?, message: MsgRef) {
        guard let presenter = presenter else { return }
        let next: () -> Void = { [weak self] in
            guard let fallback = fallback else { return MsgDebugLog.note(message.id, "the app couldn't open it and there is no fallback") }
            MsgDebugLog.note(message.id, "opening the fallback")
            self?.open(fallback, fallback: nil, message: message)
        }
        switch target {
        case .appPath(let path, let data):
            if let handler = presenter.pathHandler {
                if !handler(path, data) { next() }
                return
            }
            guard let url = Self.schemeURL(path: path, data: data, schemes: presenter.runtime.actionPolicy.appSchemes) else { return next() }
            presenter.links.open(url) { opened in if !opened { next() } }
        case .appURL(let url):
            if url.scheme?.lowercased() == "https", presenter.links.handleLink(url) { return }
            presenter.links.open(url) { opened in if !opened { next() } }
        case .web(let url, _):
            presenter.links.open(url) { opened in if !opened { next() } }
        case .referralInvite(let program):
            presenter.links.shareReferral(programId: program) { shared in
                if !shared { MsgDebugLog.note(message.id, "the referral invite couldn't be shared") }
            }
        case .custom(let key, let values):
            guard let handler = presenter.customActions[key] else { return MsgDebugLog.note(message.id, "custom action \(key) isn't registered") }
            var plain: [String: Any] = [:]
            for (name, value) in values {
                switch value {
                case .string(let text): plain[name] = text
                case .number(let number): plain[name] = number
                case .bool(let flag): plain[name] = flag
                }
            }
            handler(plain)
        case .message, .close:
            break
        }
    }

    /// `<scheme>://wallet/fund?amount=5000` for `/wallet/fund?amount=5000` (the app's first scheme), with the
    /// link's values added as query items.
    static func schemeURL(path: String, data: [String: String], schemes: Set<String>) -> URL? {
        guard let scheme = MsgRuntimeSchemes.preferred(schemes), var parts = URLComponents(string: scheme + ":/" + path) else { return nil }
        if !data.isEmpty {
            parts.queryItems = (parts.queryItems ?? []) + data.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return parts.url
    }
}

enum MsgRuntimeSchemes {
    /// The app's own scheme for its pages: the first one in Info.plist that isn't a system or sign-in scheme.
    static func preferred(_ schemes: Set<String>, bundle: Bundle = .main) -> String? {
        let ordered = ((bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]) ?? [])
            .flatMap { ($0["CFBundleURLSchemes"] as? [String]) ?? [] }.map { $0.lowercased() }
        let skip = ["fb", "com.googleusercontent", "http", "https"]
        return (ordered + schemes.sorted()).first { scheme in schemes.contains(scheme) && !skip.contains { scheme.hasPrefix($0) } }
    }
}

/// The live link source: the core SDK and the system.
@MainActor
final class MsgLiveLinks: MsgLinkSource {
    func latestClickId() -> String? { MsgLiveCore.latestClickId() }
    func handleLink(_ url: URL) -> Bool { MsgLiveCore.handleLink(url) }
    func shareReferral(programId: String?, completion: @escaping @MainActor (Bool) -> Void) {
        MsgLiveCore.shareReferral(programId: programId, completion: completion)
    }
    func open(_ url: URL, completion: @escaping @MainActor (Bool) -> Void) {
        UIApplication.shared.open(url, options: [:]) { opened in MsgMain.run { completion(opened) } }
    }
}

/// The network the phone is on (Wi-Fi or mobile data, Low Data Mode), and when it comes back. Needs no permission.
@MainActor
final class MsgPathWatch {
    private let monitor = NWPathMonitor()
    private var online = true

    init(_ change: @escaping @MainActor @Sendable (MsgNetwork, Bool) -> Void) {
        monitor.pathUpdateHandler = { [weak self] path in
            let network = MsgNetwork(isOnline: path.status == .satisfied, isMetered: path.isExpensive, isLowData: path.isConstrained)
            MsgMain.run { [weak self] in
                guard let self = self else { return }
                let back = network.isOnline && !self.online
                self.online = network.isOnline
                change(network, back)
            }
        }
        monitor.start(queue: DispatchQueue.global(qos: .utility))
    }

    deinit { monitor.cancel() }
}
