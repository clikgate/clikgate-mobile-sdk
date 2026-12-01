import Network
import SafariServices
import UIKit

/// Does what a button or a tap says, once the safety check passed (it only ever gets a ``MsgSafeAction``):
///
/// - **A page in the app, by path:** handed to the app's path handler (`ClikgateMessages.onOpenPath`), or, without
///   one, opened as `<the app's scheme>://<path>` through the system, as a link tap would. When neither opens it,
///   the button's fallback is opened.
/// - **A link on the organisation's own domain:** handed to the core SDK's deep link handling, so the app's
///   `onDeepLink` handler opens it as if a Clikgate link had been tapped.
/// - **A Clikgate link:** its app path (as above), else its web page. The tap is the message's, not a link click.
/// - **A web page:** `https` only, in the in-app browser (the system's own, over the app) or in the phone's
///   browser, as the button says. When the in-app browser has nowhere to show, the phone's browser opens the page.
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
        switch action.target.kind {
        case .message:
            return presenter.showFollowOn(action.target.text ?? "", from: message)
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
            guard let fallback = fallback else {
                MsgDebugLog.note(message.id, "the app couldn't open it and there is no fallback")
                self?.presenter?.services.guardian.failed(.actionFailed, message: message, site: .actionRun)
                return
            }
            MsgDebugLog.note(message.id, "opening the fallback")
            self?.open(fallback, fallback: nil, message: message)
        }
        let text = target.text ?? ""
        var url = target.url
        switch target.kind {
        case .appPath:
            if let handler = presenter.pathHandler {
                if !handler(text, target.data) { next() }
                return
            }
            url = Self.schemeURL(path: text, data: target.data, schemes: presenter.runtime.actionPolicy.appSchemes)
        case .appURL:
            if let link = url, link.scheme?.lowercased() == "https", presenter.links.handleLink(link) { return }
        case .web:
            if let page = url, target.inApp, presenter.links.browse(page) { return }
        case .referralInvite:
            return presenter.links.shareReferral(programId: target.text) { shared in
                if !shared { MsgDebugLog.note(message.id, "the referral invite couldn't be shared") }
            }
        case .custom:
            guard let handler = presenter.customAction(text) else { return MsgDebugLog.note(message.id, "custom action \(text) isn't registered") }
            return handler(target.values)
        case .message, .close:
            return
        }
        // A page of the app by its scheme, a full link, or a web page: the system opens it
        guard let url = url else { return next() }
        presenter.links.open(url) { opened in if !opened { next() } }
    }

    /// `<scheme>://wallet/fund?amount=5000` for `/wallet/fund?amount=5000` (the app's first scheme), with the
    /// link's values added as query items.
    static func schemeURL(path: String, data: [String: String], schemes: [String]) -> URL? {
        guard let scheme = MsgRuntimeSchemes.preferred(schemes), var parts = URLComponents(string: scheme + ":/" + path) else { return nil }
        if !data.isEmpty {
            var items = parts.queryItems ?? []
            var names: [String] = []
            for (name, _) in data { names.append(name) }
            for name in MsgOrder.ascending(names) { items.append(URLQueryItem(name: name, value: data[name])) }
            parts.queryItems = items
        }
        return parts.url
    }
}

enum MsgRuntimeSchemes {
    /// The app's own scheme for its pages: the first one in Info.plist that isn't a system or sign-in scheme.
    static func preferred(_ schemes: [String], bundle: Bundle = .main) -> String? {
        var ordered: [String] = []
        for type in bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [Any] ?? [] {
            ordered += MsgManifest.texts((type as? [String: Any])?["CFBundleURLSchemes"], lower: true)
        }
        for scheme in ordered + MsgOrder.ascending(schemes) where schemes.has(scheme) {
            if !scheme.hasPrefix("fb"), !scheme.hasPrefix("com.googleusercontent"), !scheme.hasPrefix("http") { return scheme }
        }
        return nil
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

    /// The system's in-app browser, shown from whatever the app has in front. It runs outside the app's process:
    /// the page can't read anything of the app's, and the SDK draws none of it.
    func browse(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https" else { return false }
        var top: UIViewController?
        for scene in UIApplication.shared.connectedScenes {
            guard let scene = scene as? UIWindowScene, scene.activationState == .foregroundActive else { continue }
            for window in scene.windows where !(window is MsgOverlayWindow) && !window.isHidden && window.rootViewController != nil {
                if top == nil || window.isKeyWindow { top = window.rootViewController }
            }
        }
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        guard let from = top, from.view.window != nil, !from.isBeingPresented else { return false }
        from.present(SFSafariViewController(url: url), animated: true)
        return true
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
