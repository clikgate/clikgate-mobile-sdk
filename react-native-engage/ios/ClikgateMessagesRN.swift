import ClikgateMessages
import Foundation
import UIKit

/// Swift implementation behind the `ClikgateMessages` TurboModule (RNClikgateMessages.mm) over the
/// Clikgate Engage add-on. It holds no logic of its own: it converts arguments and answers, and
/// passes a custom action's tap on to JavaScript. Nothing here throws, and nothing waits for
/// JavaScript.
///
/// Main thread only (the add-on's calls are); RNClikgateMessages.mm hops there before every call.
/// Only Foundation types cross into Objective-C++.
@objc(ClikgateMessagesRN)
@MainActor
public final class ClikgateMessagesRN: NSObject {
    @objc public static let shared = ClikgateMessagesRN()

    /// The module that is alive now, and how to send it a custom action. JavaScript comes and goes
    /// (a reload makes a new module); the add-on keeps a handler for good once it is registered.
    private weak var listener: AnyObject?
    private var emit: ((String, [String: String]) -> Bool)?
    private var registered = Set<String>()

    @objc public func listen(_ module: AnyObject, emit: @escaping (String, [String: String]) -> Bool) {
        listener = module
        self.emit = emit
    }

    /// The module was torn down (a reload): its taps have nowhere to go until the next one listens.
    /// A module that isn't the one listening now changes nothing.
    @objc public func forget(_ module: AnyObject) {
        guard listener === module else { return }
        listener = nil
        emit = nil
    }

    /// Starts in-app messages. Answers `{ok, reason}`.
    @objc public func configure(_ args: NSDictionary) -> NSDictionary {
        let args = args as? [String: Any] ?? [:]
        let keys = (args["signingKeys"] as? [Any] ?? []).compactMap { $0 as? String }
        // Custom actions first: the add-on knows them before it reads its first message
        registerActions(args["actions"] as? [Any] ?? [])
        registerPaths(args["paths"] as? [Any] ?? [])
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
        // The app's own switch, as JavaScript has it in this run of the app
        ClikgateMessages.setEnabled((args["enabled"] as? Bool) ?? true)
        ClikgateMessages.configure(signingKeys: keys)
        let reason: Any = keys.isEmpty ? "no_signing_keys" : NSNull()
        let answer: [String: Any] = ["ok": !keys.isEmpty, "reason": reason]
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
        if emit?(key, text) != true {
            EngageHooks.actionFailed(key)
        }
    }

    @objc public func registerPaths(_ paths: [Any]) {
        let list = paths.compactMap { $0 as? String }
        if !list.isEmpty {
            ClikgateMessages.registerPaths(list)
        }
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
        ClikgateMessages.attach()
    }
}

/// The few things this bridge needs from the Clikgate Engage add-on beyond the calls an app makes,
/// each in one place. Everything here uses only what the add-on offers every app today; where the
/// add-on gains a call made for hosts like this one, only this type changes.
@MainActor
enum EngageHooks {
    /// The height `place` takes now, in points; nothing while it is empty.
    static func height(of place: ClikgatePlaceView) -> CGFloat {
        let height = place.intrinsicContentSize.height
        return height.isFinite && height > 0 ? height : 0
    }

    /// True when the add-on is moving its place to a new height right now (it lays out the view
    /// that holds the place inside its own animation).
    static var isMoving: Bool {
        UIView.inheritedAnimationDuration > 0
    }

    /// The JavaScript around a place failed: what the place shows is taken down. (The add-on has no
    /// call yet that also reports the message as skipped for this reason.)
    static func takeDown(_ place: ClikgatePlaceView, reason: String) {
        place.removeFromSuperview()
    }

    /// A custom action's handler in JavaScript was missing or threw. (The add-on has no call yet
    /// to report a tap as failed afterwards.)
    static func actionFailed(_ key: String) {}
}

/// The view inside `ClikgatePlaceView`'s Fabric component: it hosts the add-on's own place view,
/// which asks for the message, prepares it, draws it and guards every call into it. This view
/// gives the place its width, follows its height, and tells JavaScript that height once each time
/// it changes, so that JavaScript gives it the room.
@objc(ClikgateRNPlaceContainer)
public final class ClikgatePlaceContainer: UIView {
    /// The height the place needs now, in points, and whether the add-on is moving there.
    @objc public var onHeight: ((CGFloat, Bool) -> Void)?

    private var place: ClikgatePlaceView?
    private var key: String?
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

    /// The place's name and the screen it sits on. A new name is a new native place; a name that
    /// isn't one shows nothing (the add-on checks it).
    @objc public func setPlace(_ name: String?, screen: String?) {
        let wanted = (name?.isEmpty ?? true) ? nil : name
        guard wanted != key else { return }
        clear()
        key = wanted
        guard let wanted = wanted else { return }
        let view = ClikgatePlaceView(key: wanted, screen: (screen?.isEmpty ?? true) ? nil : screen)
        view.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 0)
        place = view
        addSubview(view)
        Self.live.removeAll { $0.view == nil || $0.view === self }
        Self.live.append(WeakContainer(self))
        setNeedsLayout()
    }

    /// React Native is done with this view (or is about to use it for another place).
    @objc public func clear() {
        place?.removeFromSuperview()
        place = nil
        key = nil
        Self.live.removeAll { $0.view == nil || $0.view === self }
        tell(0, moving: false)
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        guard let place = place else { return tell(0, moving: false) }
        guard place.superview === self else {
            // Taken down after a failure: nothing is left to give room to
            return tell(0, moving: false)
        }
        let height = EngageHooks.height(of: place)
        place.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
        tell(height, moving: EngageHooks.isMoving)
    }

    /// Tells JavaScript the height the place needs, once per change.
    private func tell(_ height: CGFloat, moving: Bool) {
        guard abs(height - told) > 0.01 else { return }
        told = height
        onHeight?(height, moving)
    }

    /// The JavaScript around the places named `placeKey` failed: what they show is taken down.
    static func takeDown(_ placeKey: String, reason: String) {
        for entry in live {
            guard let view = entry.view, view.key == placeKey, let place = view.place else { continue }
            EngageHooks.takeDown(place, reason: reason)
            view.setNeedsLayout()
        }
    }
}
