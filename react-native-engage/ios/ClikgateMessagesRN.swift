#if !CLIKGATE_BUNDLED_SDK // CocoaPods: the add-on is compiled into this module (BundledSDK)
@_spi(ClikgateWrapper) import ClikgateMessages
#endif
import Foundation
import UIKit

/// Swift implementation behind the `ClikgateMessages` TurboModule (RNClikgateMessages.mm) over the
/// Clikgate Engage add-on. It holds no logic of its own: it converts arguments and answers, and
/// passes a custom action's tap and an app page on to JavaScript. Nothing here throws, and nothing
/// waits for JavaScript.
///
/// Main thread only (the add-on's calls are); RNClikgateMessages.mm hops there before every call.
/// Only Foundation types cross into Objective-C++.
@objc(ClikgateMessagesRN)
@MainActor
public final class ClikgateMessagesRN: NSObject {
    @objc public static let shared = ClikgateMessagesRN()

    /// The module that is alive now, and how to send it a custom action and an app page. JavaScript
    /// comes and goes (a reload makes a new module); the add-on keeps a handler for good once it is
    /// registered.
    private weak var listener: AnyObject?
    private var emitAction: ((String, [String: String]) -> Bool)?
    private var emitPath: ((String, [String: String]) -> Bool)?
    private var registered = Set<String>()

    /// The signing keys of the first `configure` that brought any. They hold for the life of the
    /// process: a later call, from this run of the JavaScript or the next, can't change the keys a
    /// message's signature is checked against.
    private var firstKeys: [String]?

    /// True once the add-on hands app pages to this class.
    private var takesPaths = false

    /// True once this run of the JavaScript has said whether messages may show over the app.
    private var overlaysSaid = false

    @objc public func listen(
        _ module: AnyObject,
        action: @escaping (String, [String: String]) -> Bool,
        path: @escaping (String, [String: String]) -> Bool
    ) {
        listener = module
        emitAction = action
        emitPath = path
    }

    /// The module was torn down (a reload): its taps have nowhere to go until the next one listens,
    /// and its overlay host is gone with it. A module that isn't the one listening now changes
    /// nothing.
    @objc public func forget(_ module: AnyObject) {
        guard listener === module else { return }
        listener = nil
        emitAction = nil
        emitPath = nil
        overlaysSaid = false
        EngageHooks.overlays(false)
    }

    /// Starts in-app messages. Answers `{ok, reason, keysKept}`.
    @objc public func configure(_ args: NSDictionary) -> NSDictionary {
        let args = args as? [String: Any] ?? [:]
        let given = (args["signingKeys"] as? [Any] ?? []).compactMap { $0 as? String }
        let keys: [String]
        let kept: Bool
        if let first = firstKeys {
            keys = first
            kept = Set(given) != Set(first)
        } else {
            if !given.isEmpty { firstKeys = given }
            keys = given
            kept = false
        }
        // Who wraps the add-on, before the keys are given
        if let wrapper = args["wrapper"] as? [String: Any],
           let name = wrapper["name"] as? String,
           let version = wrapper["version"] as? String,
           let requiresSdk = wrapper["requiresSdk"] as? String {
            EngageHooks.wrapper(name: name, version: version, requiresSdk: requiresSdk)
        }
        // Until JavaScript's overlay host is in the app's tree, no message may show over the app
        if !overlaysSaid {
            overlaysSaid = true
            EngageHooks.overlays(false)
        }
        // A button's page of the app goes to JavaScript, to the app's own deep link listener
        if !takesPaths {
            takesPaths = true
            ClikgateMessages.onOpenPath { path, data in
                ClikgateMessagesRN.shared.open(path, data)
            }
        }
        // Custom actions first: the add-on knows them before it reads its first message
        registerActions(args["actions"] as? [Any] ?? [])
        registerPaths(args["paths"] as? [Any] ?? [])
        // The app's own variables: names and descriptions, known before the add-on reads its first message
        if let names = args["variables"] as? [Any] {
            setLocalVariables(names, descriptions: args["descriptions"] as? [Any] ?? [])
        }
        let languages = (args["languages"] as? [Any])?.compactMap { $0 as? String }
        let language = (args["language"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        if languages != nil || language != nil {
            ClikgateMessages.configure(languages: languages, language: language)
        }
        if let theme = args["theme"] as? [String: Any] {
            ClikgateThemeRN.apply(theme)
        }
        if let screen = args["screen"] as? String, !screen.isEmpty {
            ClikgateMessages.setScreen(screen)
        }
        if let debug = args["debugLog"] as? Bool {
            ClikgateMessages.isDebugLogEnabled = debug
        }
        // How often the add-on asks whether anything changed, as the app gave it: Engage's checkInterval clamps it
        if let seconds = (args["checkIntervalSeconds"] as? NSNumber)?.doubleValue, seconds.isFinite {
            ClikgateMessages.configure(checkInterval: seconds)
        }
        // The app's own switch, as JavaScript has it in this run of the app
        ClikgateMessages.setEnabled((args["enabled"] as? Bool) ?? true)
        ClikgateMessages.configure(signingKeys: keys)
        let reason: Any = keys.isEmpty ? "no_signing_keys" : NSNull()
        let answer: [String: Any] = ["ok": !keys.isEmpty, "reason": reason, "keysKept": kept]
        return answer as NSDictionary
    }

    @objc public func setTheme(_ theme: NSDictionary) {
        ClikgateThemeRN.apply(theme as? [String: Any] ?? [:])
    }

    @objc public func setLanguage(_ code: String) {
        ClikgateMessages.setLanguage(code)
    }

    @objc public func setScreen(_ name: String) {
        ClikgateMessages.setScreen(name)
    }

    @objc public func setEnabled(_ enabled: Bool) {
        ClikgateMessages.setEnabled(enabled)
    }

    @objc public func registerActions(_ keys: [Any]) {
        for case let key as String in keys where !registered.contains(key) {
            registered.insert(key)
            ClikgateMessages.registerAction(key) { values in
                ClikgateMessagesRN.shared.deliver(key, values)
            }
        }
    }

    /// Runs on the main thread, just after the tap. Never waits for JavaScript.
    private func deliver(_ key: String, _ values: [String: Any]) {
        var text: [String: String] = [:]
        for (name, value) in values {
            if let string = value as? String {
                text[name] = string
            } else if let number = value as? NSNumber {
                text[name] = number.stringValue
            }
        }
        // No JavaScript to run it (a reload in progress, or nobody listening): the tap failed
        if emitAction?(key, text) != true {
            EngageHooks.actionFailed(key)
        }
    }

    /// A button opened a page of the app by its path. True when it was handed to JavaScript, where
    /// it reaches the app's own deep link listener; false (the button's fallback opens) when there
    /// is no JavaScript to hand it to.
    private func open(_ path: String, _ data: [String: String]) -> Bool {
        emitPath?(path, data) == true
    }

    @objc public func registerPaths(_ paths: [Any]) {
        let list = paths.compactMap { $0 as? String }
        if !list.isEmpty {
            ClikgateMessages.registerPaths(list)
        }
    }

    /// The app's own variables: names and, at the same positions, descriptions (empty: none). Never a value.
    @objc public func setLocalVariables(_ names: [Any], descriptions: [Any]) {
        var list: [ClikgateLocalVariable] = []
        for (index, item) in names.enumerated() {
            guard let name = item as? String else { continue }
            let about = index < descriptions.count ? descriptions[index] as? String : nil
            list.append(ClikgateLocalVariable(name, description: about?.isEmpty == false ? about : nil))
        }
        ClikgateMessages.setLocalVariables(list)
    }

    @objc public func actionFailed(_ key: String) {
        EngageHooks.actionFailed(key)
    }

    @objc public func placeFailed(_ placeKey: String, reason: String) {
        ClikgatePlaceContainer.takeDown(placeKey, reason: reason)
    }

    @objc public func pair(_ text: String, completion: @escaping (Bool) -> Void) {
        ClikgateMessages.pair(code: text) { paired in
            completion(paired)
        }
    }

    /// Ends this phone's time as a preview phone.
    @objc public func unpair() {
        EngageHooks.unpair()
    }

    /// Answers `{steps: [{name, passed}]}`.
    @objc public func checkSetup(_ completion: @escaping (NSDictionary) -> Void) {
        ClikgateMessages.checkSetup { steps in
            let list: [[String: Any]] = steps.map { ["name": $0.name, "passed": $0.passed] }
            let answer: [String: Any] = ["steps": list]
            completion(answer as NSDictionary)
        }
    }

    @objc public func clearCache() {
        ClikgateMessages.clearCache()
    }

    @objc public func setDebugLog(_ enabled: Bool) {
        ClikgateMessages.isDebugLogEnabled = enabled
    }

    /// JavaScript's overlay host is in the app's tree: messages may show over the app from now on.
    @objc public func attachOverlays() {
        overlaysSaid = true
        EngageHooks.overlays(true)
        ClikgateMessages.attach()
    }

    /// JavaScript's last overlay host is gone, or in-app messages went off: no message may show
    /// over the app.
    @objc public func detachOverlays() {
        overlaysSaid = true
        EngageHooks.overlays(false)
    }
}

/// What this bridge needs from the Clikgate Engage add-on beyond the calls an app makes: the
/// add-on's calls for wrappers (packages that put in-app messages into an app made with another
/// framework), each in one place.
@MainActor
enum EngageHooks {
    /// Says which package wraps the add-on, with its version and the oldest Clikgate SDK for React
    /// Native it works with: Clikgate is told them beside the add-on's own, and a phone preview
    /// says which framework drew the message. Before the signing keys are given.
    static func wrapper(name: String, version: String, requiresSdk: String) {
        ClikgateMessages.setWrapper(name: name, version: version, requiresSdk: requiresSdk)
    }

    /// Whether messages may show over the app: true while JavaScript's overlay host is in the app's
    /// tree. While it is false nothing is presented over the app, and a pop-up that is up is taken
    /// down.
    static func overlays(_ allowed: Bool) {
        ClikgateMessages.setPopUpsAllowed(allowed)
    }

    /// React Native takes a place out of its screen and puts it back as it pleases: a place with
    /// the same name and the same messages that is back within a few seconds goes on with the
    /// showing this one left, so a view is counted once.
    static func keepShowing(_ place: ClikgatePlaceView) {
        place.keepShowing()
    }

    /// Ends this phone's time as a preview phone: the add-on forgets the pairing, takes a preview
    /// off the screen and tells Clikgate.
    static func unpair() {
        ClikgateMessages.unpair()
    }

    /// The app's theme, with its colours by the add-on's token for light and for dark as the app
    /// gave them: a colour given for dark only is used in dark only.
    static func theme(_ theme: ClikgateMessageTheme, light: [String: UIColor], dark: [String: UIColor]) {
        ClikgateMessages.setTheme(theme, light: light, dark: dark)
    }

    /// A React Native app keeps the screens beneath the one in front in its window, where they are
    /// still drawn. A place the app named a screen for counts a view only while the app is on that
    /// screen.
    static func holdToScreen(_ place: ClikgatePlaceView) {
        place.countOnlyOnItsScreen()
    }

    /// `listener` hears the height `place` needs, in points, each time it changes (0: nothing to
    /// show), with whether the place animates to it. Nil stops it.
    static func onHeight(_ place: ClikgatePlaceView, _ listener: ((CGFloat, Bool) -> Void)?) {
        place.onHeight(listener)
    }

    /// The height `place` takes now, in points; nothing while it is empty.
    static func height(of place: ClikgatePlaceView) -> CGFloat {
        let height = place.intrinsicContentSize.height
        return height.isFinite && height > 0 ? height : 0
    }

    /// The JavaScript around `place` failed: what the place shows is taken down and reported as not
    /// shown, once, for `reason`, as any failure of a message is.
    static func failPlace(_ place: ClikgatePlaceView, reason: String) {
        place.fail(reason)
    }

    /// The handler of the custom action `key` in JavaScript was missing or failed after its button
    /// was tapped: the tap is reported as failed.
    static func actionFailed(_ key: String) {
        ClikgateMessages.actionFailed(key)
    }
}

/// The view inside `ClikgatePlaceView`'s Fabric component: it hosts the add-on's own place view,
/// which asks for the message, prepares it, draws it and guards every call into it. This view
/// gives the place its width, follows its height, and tells JavaScript the height the place says
/// it needs, so that JavaScript gives it the room.
@objc(ClikgateRNPlaceContainer)
public final class ClikgatePlaceContainer: UIView {
    /// Tells JavaScript the height the place needs, in points, and whether the place animates to
    /// it. Answers whether JavaScript could be told.
    @objc public var onHeight: ((CGFloat, Bool) -> Bool)?

    private var place: ClikgatePlaceView?
    private var key: String?
    private var screen: String?

    /// The height the place asked for last, and whether it animates there.
    private var wanted: CGFloat = 0
    private var wantedMoving = false

    /// The height JavaScript was told last.
    private var told: CGFloat = 0

    private static var live: [WeakContainer] = []

    private final class WeakContainer {
        weak var view: ClikgatePlaceContainer?
        init(_ view: ClikgatePlaceContainer) { self.view = view }
    }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        // The place takes this view's whole width, also while it is hidden
        layoutMargins = .zero
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// The place's name, and the screen it sits on when the app named one for it. A new name or
    /// another screen is a new native place; a name that isn't one shows nothing (the add-on
    /// checks it).
    @objc public func setPlace(_ name: String?, screen: String?) {
        let wanted = (name?.isEmpty ?? true) ? nil : name
        let on = (screen?.isEmpty ?? true) ? nil : screen
        guard wanted != key || on != self.screen else { return }
        clear()
        key = wanted
        self.screen = on
        guard let wanted = wanted else { return }
        let view = ClikgatePlaceView(key: wanted, screen: on)
        // React Native makes this view again whenever it pleases: the showing goes on, a view is
        // counted once
        EngageHooks.keepShowing(view)
        // Under another screen of the app nobody sees the place: it counts no view there
        if on != nil { EngageHooks.holdToScreen(view) }
        EngageHooks.onHeight(view) { [weak self] height, moving in
            self?.heard(height, moving)
        }
        view.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 0)
        place = view
        addSubview(view)
        Self.live.removeAll { $0.view == nil || $0.view === self }
        Self.live.append(WeakContainer(self))
        setNeedsLayout()
    }

    /// The place says the height it needs now.
    private func heard(_ height: CGFloat, _ moving: Bool) {
        wanted = height.isFinite && height > 0 ? height : 0
        wantedMoving = moving
        tell()
        setNeedsLayout()
    }

    /// React Native is done with this view (or is about to use it for another place).
    @objc public func clear() {
        if let place = place {
            EngageHooks.onHeight(place, nil)
            place.removeFromSuperview()
        }
        place = nil
        key = nil
        screen = nil
        Self.live.removeAll { $0.view == nil || $0.view === self }
        wanted = 0
        wantedMoving = false
        tell()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        if let place = place {
            place.frame = CGRect(x: 0, y: 0, width: bounds.width, height: EngageHooks.height(of: place))
        }
        // A height JavaScript couldn't be told earlier is told now
        tell()
    }

    /// Tells JavaScript the height the place needs, once per change. A height that couldn't be
    /// sent (JavaScript isn't there yet, or is going) isn't taken as told: the next layout tries
    /// again.
    private func tell() {
        guard abs(wanted - told) > 0.01 else { return }
        if onHeight?(wanted, wantedMoving) == true {
            told = wanted
        }
    }

    /// The JavaScript around the places named `placeKey` failed: what they show is taken down and
    /// reported.
    static func takeDown(_ placeKey: String, reason: String) {
        for entry in live {
            guard let view = entry.view, view.key == placeKey, let place = view.place else { continue }
            EngageHooks.failPlace(place, reason: reason)
        }
    }
}
