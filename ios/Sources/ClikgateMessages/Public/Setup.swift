import UIKit

/// Your app's theme, used by every "Match my app" message: colours, corner radius, the font family and its
/// weights, and light, dark or system appearance. Colours may be dynamic (`UIColor { traits in … }` or asset
/// catalogue colours): their light and dark versions are both used.
public struct ClikgateMessageTheme {
    public enum Appearance: String {
        case light, dark, system
    }

    /// The app's font family (for example `"Inter"`); nil for the phone's system font.
    public var fontFamily: String?
    /// The weights the app includes (100 to 900). Nil: the SDK finds them among the fonts registered in the app.
    public var fontWeights: [Int]?
    public var primary: UIColor?
    public var secondary: UIColor?
    public var surface: UIColor?
    public var text: UIColor?
    public var accent: UIColor?
    /// Text and icons on the primary colour.
    public var onPrimary: UIColor?
    /// Secondary text, dividers and the unfilled part of progress bars.
    public var muted: UIColor?
    public var cornerRadius: CGFloat
    public var appearance: Appearance

    public init(fontFamily: String? = nil, fontWeights: [Int]? = nil, primary: UIColor? = nil, secondary: UIColor? = nil,
                surface: UIColor? = nil, text: UIColor? = nil, accent: UIColor? = nil, onPrimary: UIColor? = nil,
                muted: UIColor? = nil, cornerRadius: CGFloat = 12, appearance: Appearance = .system) {
        self.fontFamily = fontFamily
        self.fontWeights = fontWeights
        self.primary = primary
        self.secondary = secondary
        self.surface = surface
        self.text = text
        self.accent = accent
        self.onPrimary = onPrimary
        self.muted = muted
        self.cornerRadius = cornerRadius
        self.appearance = appearance
    }

    var model: MsgTheme {
        var theme = MsgTheme()
        theme.isSet = true
        theme.fontFamily = fontFamily.flatMap { $0.isEmpty ? nil : $0 }
        for weight in fontWeights ?? [] where weight >= 100 && weight <= 900 && weight % 100 == 0 { theme.weights.append(weight) }
        if theme.weights.isEmpty, let family = theme.fontFamily { theme.weights = MsgFontReport.weights(of: family) }
        theme.cornerRadius = Double(min(64, max(0, cornerRadius.isFinite ? cornerRadius : 12)))
        switch appearance {
        case .light: theme.appearance = .light
        case .dark: theme.appearance = .dark
        case .system: theme.appearance = .system
        }
        put(&theme, "primary", primary)
        put(&theme, "secondary", secondary)
        put(&theme, "surface", surface)
        put(&theme, "text", text)
        put(&theme, "accent", accent)
        put(&theme, "on_primary", onPrimary)
        put(&theme, "muted", muted)
        return theme
    }

    /// The theme with colours given by token in the place of its own: those of `light`, then those of `dark`
    /// (see ``ClikgateMessages/setTheme(_:light:dark:)``).
    func model(_ light: [String: UIColor], _ dark: [String: UIColor]) -> MsgTheme {
        var theme = model
        Self.put(&theme, light, .light)
        Self.put(&theme, dark, .dark)
        return theme
    }

    /// Sets the tokens that `colors` names, for light or for dark (`style`). A name that is no token is left out.
    @inline(never)
    private static func put(_ theme: inout MsgTheme, _ colors: [String: UIColor], _ style: UIUserInterfaceStyle) {
        for (token, color) in colors {
            let value = bytes(color, style)
            theme.set(token, light: style == .dark ? nil : value, dark: style == .dark ? value : nil)
        }
    }

    /// Sets a token from a colour that may be dynamic: its light and its dark version.
    @inline(never)
    private func put(_ theme: inout MsgTheme, _ token: String, _ color: UIColor?) {
        guard let color = color, let light = Self.bytes(color, .light) else { return }
        let dark = Self.bytes(color, .dark)
        theme.set(token, light: light, dark: dark?.hex == light.hex ? nil : dark)
    }

    static func bytes(_ color: UIColor, _ style: UIUserInterfaceStyle) -> MsgColor? {
        let resolved = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).cgColor
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let converted = resolved.converted(to: space, intent: .defaultIntent, options: nil),
              let parts = converted.components, parts.count >= 3 else { return nil }
        func byte(_ value: CGFloat) -> UInt8 { UInt8(min(255, max(0, (value * 255).rounded()))) }
        return MsgColor(red: byte(parts[0]), green: byte(parts[1]), blue: byte(parts[2]), alpha: byte(parts.count > 3 ? parts[3] : 1))
    }
}

/// One step of "Check my setup".
public struct ClikgateSetupStep {
    /// `sdk_version`, `theme`, `overlay_host`, `places`, `screens`, `paths`, `custom_actions`, `languages`,
    /// `language_switch`, `font_coverage`.
    public let name: String
    public let passed: Bool
}

extension ClikgateMessages {
    /// Your organisation's public signing keys (`cgpk_live_…`, `cgpk_backup_…`, `cgpk_test_…`), built into the
    /// app. A message is shown only when it carries a signature made with one of them on your own servers, so
    /// nobody else, Clikgate included, can put a message in your app or change one. Call once at start; without
    /// keys no message is ever asked for or shown.
    @MainActor
    public static func configure(signingKeys: [String]) {
        MsgServices.shared.signing.setKeys(signingKeys)
        MsgPresenter.shared.start()
    }

    /// Your app's theme for "Match my app" messages, and its font for every message. Call once at start, and
    /// again when the theme changes.
    @MainActor
    public static func setTheme(_ theme: ClikgateMessageTheme) {
        MsgPresenter.shared.theme = theme.model
        MsgPresenter.shared.start()
    }

    /// For a package that wraps the add-on, whose app gives its colours by token: ``setTheme(_:)`` with the
    /// colours of `light`, and then those of `dark`, in the place of the theme's own. Each stands under its token:
    /// `primary`, `secondary`, `surface`, `text`, `accent`, `on_primary` or `muted`. A colour given for dark only
    /// is used in dark mode only; a brand colour (primary, secondary, accent) given for light only serves dark
    /// mode too, as with ``setTheme(_:)``, and a primary that does takes its `on_primary` along unless dark gives
    /// `primary` or `on_primary`.
    @_spi(ClikgateWrapper) @MainActor
    public static func setTheme(_ theme: ClikgateMessageTheme, light: [String: UIColor], dark: [String: UIColor]) {
        MsgPresenter.shared.theme = theme.model(light, dark)
        MsgPresenter.shared.start()
    }

    /// Overrides the languages the SDK reads from the app's own localizations (`Bundle.main.localizations`) and
    /// the language in use (`Bundle.main.preferredLocalizations`). BCP-47 codes: `en-NG`, `pcm`, `yo`, `ha`, `ig`, `fr`.
    @MainActor
    public static func configure(languages: [String]? = nil, language: String? = nil) {
        let presenter = MsgPresenter.shared
        presenter.languagesOverride = languages
        if let language = language { presenter.languageOverride = language }
        presenter.start()
    }

    /// How often, in seconds, the add-on asks Clikgate whether anything changed while the app is in the foreground:
    /// 60 to 900 (a value outside is clamped, with a debug log line), 180 by default. Clikgate can only make it
    /// longer, and Low Data Mode makes it at least 600.
    @MainActor
    public static func configure(checkInterval: TimeInterval) {
        MsgPresenter.shared.checker.setInterval(checkInterval)
        MsgPresenter.shared.start()
    }

    /// The app switched its language: messages on screen are drawn again in it at once (or close when they have no
    /// version in it and no fallback).
    @MainActor
    public static func setLanguage(_ code: String) {
        let presenter = MsgPresenter.shared
        guard MsgLanguages.normalize(code) != nil else { return }
        presenter.languageOverride = code
        presenter.start()
        presenter.languageChanged()
    }

    /// The screen the person is on, by the name you give it (for example `"wallet"`). Pop-up messages can show on
    /// a screen, after some seconds on it, and never on quiet screens. Call when a screen appears, or use
    /// `.clikgateScreen("wallet")` in SwiftUI.
    @MainActor
    public static func setScreen(_ name: String) {
        MsgPresenter.shared.setScreen(name)
    }

    /// Lets messages show over your app: bottom sheets, dialogs and full-screen messages appear in a window of
    /// their own above the app's, in the scene in front. Call once at start (UIKit), or use `.clikgateMessages()`
    /// on your SwiftUI root view.
    @MainActor
    public static func attach() {
        let presenter = MsgPresenter.shared
        presenter.overlayAttached = true
        presenter.start()
    }

    /// Opens a page in your app when a button names one by path (for example `/wallet/fund?amount=5000`). Return
    /// false when the app doesn't know the path: the button's fallback opens instead. Without a handler the fallback
    /// opens too: the SDK never asks the system to open `<your app's scheme>://<path>`.
    @MainActor
    public static func onOpenPath(_ handler: @escaping @MainActor (_ path: String, _ data: [String: String]) -> Bool) {
        MsgPresenter.shared.pathHandler = handler
    }

    /// Registers a custom action (for example `open_kyc`) that buttons can run, with the values the message gives.
    @MainActor
    public static func registerAction(_ key: String, _ handler: @escaping @MainActor (_ values: [String: Any]) -> Void) {
        guard MsgPattern.isKey(key) else { return }
        MsgPresenter.shared.setCustomAction(key, handler)
        MsgPresenter.shared.scheduleReport()
    }

    /// Paths your app opens (for example `/wallet/fund`), suggested in the editor's path picker. A path may be a
    /// pattern: `/product/:id` or `/product/{id}` (any one segment in that place), `/offers/*` (whatever follows).
    @MainActor
    public static func registerPaths(_ paths: [String]) {
        let presenter = MsgPresenter.shared
        for path in paths where MsgActionSafety.isPathPattern(path) && !presenter.registeredPaths.has(path) && presenter.registeredPaths.count < 500 {
            presenter.registeredPaths.append(path)
        }
        presenter.scheduleReport()
    }

    /// "Check my setup" (debug builds of the SDK; a release build answers an empty list): runs every check on this phone. With a test SDK key the result is also sent to Clikgate
    /// and shown in the dashboard (Settings › In-app messages).
    @MainActor
    public static func checkSetup(completion: @escaping @MainActor @Sendable ([ClikgateSetupStep]) -> Void) {
        #if DEBUG
        MsgPresenter.shared.runSetupCheck { steps, _ in
            completion(steps.map { ClikgateSetupStep(name: $0.step, passed: $0.passed) })
        }
        #else
        completion([])
        #endif
    }

    // MARK: For wrappers (React Native, Flutter)

    /// The add-on's version.
    @_spi(ClikgateWrapper) public static var version: String { MsgAddOn.version }

    /// Says which package wraps the add-on: `name` as the Clikgate SDK's own wrapper is called (`react-native`,
    /// `flutter`), that package's `version`, and `requiresSdk`, the oldest version of the framework's Clikgate
    /// SDK package it works with. Clikgate is then told them beside the add-on's own versions (they are the
    /// packages the app's developer installs and updates), and a phone preview says which framework drew the
    /// message. Call it before the signing keys are given. False when a value isn't what it should be (a name of
    /// 1 to 30 small letters, digits and `-`, starting with a letter; versions of 1 to 40 letters, digits and
    /// `. - +`, starting with a digit): nothing changes then.
    @_spi(ClikgateWrapper) @discardableResult
    public static func setWrapper(name: String, version: String, requiresSdk: String) -> Bool {
        let named = name + "/" + version
        guard (named + " " + requiresSdk).range(of: #"\A[a-z][a-z0-9-]{0,29}/[0-9][0-9A-Za-z.+-]{0,39} [0-9][0-9A-Za-z.+-]{0,39}\z"#, options: .regularExpression) != nil
        else { return false }
        MsgAddOn.wrapper.value = [named, requiresSdk, name == "react-native" ? "react_native" : (name == "flutter" ? name : "ios")]
        return true
    }

    /// Whether messages may show over the app (they may, until a host says otherwise). A host that draws the
    /// app's screens itself says `false` while none of them is up: nothing is then presented over the app, and a
    /// pop-up that is up is taken down.
    @_spi(ClikgateWrapper) @MainActor
    public static func setPopUpsAllowed(_ allowed: Bool) {
        MsgPresenter.shared.popUpsAllowed = allowed
        if !allowed { MsgPresenter.shared.runtime.hideOverlays() }
    }

    /// The handler of the custom action `key` failed after its button was tapped (a wrapper's own handler threw):
    /// the tap is reported as a failed action of the message, once, like any failure.
    @_spi(ClikgateWrapper) @MainActor
    public static func actionFailed(_ key: String) {
        MsgPresenter.shared.actionFailed(key)
    }

    // MARK: Preview on my phone and the Test mode tools

    /// Pairs this phone with the dashboard ("Preview on my phone", "Show now"), with the code shown there or the
    /// text of its QR code (`clikgate-pair:<code>`), in a test build or in the app from the App Store. The phone
    /// first asks its user whether to pair, on a screen that names the app and says what pairing does (as soon as
    /// a screen of the app is in front, and never over a pop-up message), and pairs on yes. A code works once.
    /// The phone makes a preview ID for this pairing and sends it with the code: previews are signed for that ID,
    /// and only this phone shows them. It stays a preview phone when the app is opened again, until it is paired
    /// again or unpaired. `paired`: the dashboard took the code (whoever made it still confirms the phone there);
    /// false also for "Not now", for a text that is no code, and in an app that switched messages off or has no
    /// signing keys.
    @MainActor
    public static func pair(code: String, completion: @escaping @MainActor @Sendable (_ paired: Bool) -> Void) {
        MsgPresenter.shared.pair(code, completion: completion)
    }

    /// Hands the add-on a link that opened the app. True when it is the dashboard's pairing code as a link (the
    /// text of its QR code, `clikgate-pair:<code>`): it is then taken as ``pair(code:completion:)`` takes a code,
    /// with the same question first (`completion`). False for any other link: nothing happens, and the link is
    /// the app's as before.
    @MainActor @discardableResult
    public static func pair(link: String, completion: @escaping @MainActor @Sendable (_ paired: Bool) -> Void) -> Bool {
        MsgPresenter.shared.pair(link: link, completion: completion)
    }

    /// Ends this phone's pairing with the dashboard: its preview ID is forgotten, the previews it shows are taken
    /// off the screen, and the dashboard is told.
    @MainActor
    public static func unpair() {
        MsgPresenter.shared.unpair()
    }

    /// Deletes the stored message images and manifest, to try the first download again. A tool of Test mode: it
    /// does nothing with a live SDK key.
    @MainActor
    public static func clearCache() {
        MsgPresenter.shared.clearCache()
    }

    /// Explains in the Xcode console why each message did or didn't show (internal ids only). Debug builds of the
    /// SDK only: in release builds it stays off.
    public static var isDebugLogEnabled: Bool {
        get { MsgDebugLog.isEnabled }
        set { MsgDebugLog.isEnabled = newValue }
    }
}
