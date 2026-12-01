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
        // (A message that is past its signed end is taken down, and its buttons do nothing)
        guard let presenter = presenter, !presenter.isOver(message.id) else { return }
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
        let url = target.url
        switch target.kind {
        case .appPath, .appURL:
            // A page of the app opens inside this app and nowhere else. The system is never asked to open it:
            // another app may have registered the same scheme. The app's own handler takes the page by its path
            // (a link on the app's scheme is that path too); without a handler the fallback opens
            var path = text
            if let link = url { path = link.absoluteString.replacingOccurrences(of: "^[^:]*:/", with: "", options: .regularExpression) }
            // (When the app listed the paths it opens, a path that isn't among them is one it doesn't know)
            let known = presenter.registeredPaths
            if !known.isEmpty, !known.has(path.replacingOccurrences(of: "\\?.*", with: "", options: .regularExpression)) { return next() }
            if presenter.pathHandler?(path, target.data) != true { next() }
            return
        case .web:
            if let page = url, target.inApp, presenter.links.browse(page) { return }
        case .referralInvite:
            return presenter.links.shareReferral(programId: target.text) { shared in
                if !shared { MsgDebugLog.note(message.id, "the referral invite couldn't be shared") }
            }
        case .custom:
            guard let handler = presenter.customAction(text) else { return MsgDebugLog.note(message.id, "custom action \(text) isn't registered") }
            presenter.lastCustom = (text, message)
            return handler(target.values)
        case .message, .close:
            return
        }
        // A page of the app by its scheme, a full link, or a web page: the system opens it
        guard let url = url else { return next() }
        presenter.links.open(url) { opened in if !opened { next() } }
    }
}

/// The system's call that opens an address, as it is declared for Objective-C: with no options to pass, there is
/// nothing to turn into the options' own type on the way.
@objc protocol MsgOpening {
    @objc(openURL:options:completionHandler:)
    func open(_ url: URL, options: NSDictionary, completion: @escaping (Bool) -> Void)
}

/// The live link source: the core SDK and the system.
@MainActor
final class MsgLiveLinks: MsgLinkSource {
    func latestClickId() -> String? { MsgLiveCore.latestClickId() }
    func latestLinkId() -> String? { MsgLiveCore.latest("cg_link_id") }

    func confirmPairing(_ completion: @escaping @MainActor (Bool) -> Void) -> Bool {
        // (Never over another alert)
        guard let from = Self.top(), !(from is UIAlertController) else { return false }
        from.present(Self.question(completion), animated: true)
        return true
    }

    /// The question that stands before a link pairs the phone, as the system's alert: it names the app, as the
    /// phone shows its name, and says what pairing does. "Pair" is yes and "Not now" is no (`answer`).
    static func question(_ answer: @escaping @MainActor (Bool) -> Void) -> UIAlertController {
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName")
        let alert = UIAlertController(title: "Pair this phone to preview drafts?", message: (name as? String ?? "This app").cut(60)
            + " will show drafts of in-app messages on this phone when its team sends them here from Clikgate. Nothing else changes. Pair only if you asked for this.",
            preferredStyle: .alert)
        let done: (UIAlertAction) -> Void = { answer($0.style == .default) }
        alert.addAction(UIAlertAction(title: "Not now", style: .cancel, handler: done))
        alert.addAction(UIAlertAction(title: "Pair", style: .default, handler: done))
        return alert
    }

    /// The screen in front, for what the system shows over the app (its browser, a question).
    private static func top() -> UIViewController? {
        var top: UIViewController?
        for scene in UIApplication.shared.connectedScenes {
            guard let scene = scene as? UIWindowScene, scene.activationState == .foregroundActive else { continue }
            for window in scene.windows where !(window is MsgOverlayWindow) && !window.isHidden && window.rootViewController != nil {
                if top == nil || window.isKeyWindow { top = window.rootViewController }
            }
        }
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        guard let from = top, from.view.window != nil, !from.isBeingPresented else { return nil }
        return from
    }
    func shareReferral(programId: String?, completion: @escaping @MainActor (Bool) -> Void) {
        MsgLiveCore.shareReferral(programId: programId, completion: completion)
    }
    func open(_ url: URL, completion: @escaping @MainActor (Bool) -> Void) {
        // (A process that has no app, a unit test's, has nobody to ask: nothing is opened, and nothing answers)
        let app = UIApplication.shared
        guard unsafeBitCast(app, to: Int.self) != 0 else { return }
        unsafeBitCast(app, to: MsgOpening.self).open(url, options: NSDictionary()) { opened in
            MsgMain.run { completion(opened) }
        }
    }

    /// The system's in-app browser, shown from whatever the app has in front. It runs outside the app's process:
    /// the page can't read anything of the app's, and the SDK draws none of it.
    func browse(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let from = Self.top() else { return false }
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
