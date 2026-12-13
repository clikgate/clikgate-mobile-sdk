// A stand-in for the Clikgate Engage add-on's iOS module (`ClikgateMessages`): the public declarations the
// React Native glue uses (the calls an app makes, and the add-on's calls for wrappers, marked
// `@_spi(ClikgateWrapper)`), copied from the add-on's Public/*.swift, with empty bodies. It lets
// scripts/check_ios_glue.sh type-check the glue in ios/ without building the add-on. That script also checks,
// when the add-on's sources are in the checkout, that every public declaration here is in them word for word.
//
// Not shipped: it is outside ios/ and outside the files npm publishes.
import UIKit

public enum ClikgateMessages {
    public static func setEnabled(_ enabled: Bool) {}
    public static var isEnabled: Bool { true }
}

public struct ClikgateMessageTheme {
    public enum Appearance: String {
        case light, dark, system
    }

    public var fontFamily: String?
    public var fontWeights: [Int]?
    public var primary: UIColor?
    public var secondary: UIColor?
    public var surface: UIColor?
    public var text: UIColor?
    public var accent: UIColor?
    public var onPrimary: UIColor?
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
}

public struct ClikgateSetupStep {
    public let name: String
    public let passed: Bool
}

public struct ClikgateLocalVariable: Sendable {
    public let name: String
    public let description: String?

    public init(_ name: String, description: String? = nil) {
        self.name = name
        self.description = description
    }
}

extension ClikgateMessages {
    @MainActor
    public static func setLocalVariables(_ variables: [ClikgateLocalVariable]) {}
    public static func onMessageValues(
        _ values: @escaping @Sendable (_ needed: [String], _ reply: @escaping @Sendable ([String: String?]) -> Void) -> Void
    ) {}
    @MainActor public static func configure(signingKeys: [String]) {}
    @MainActor public static func configure(languages: [String]? = nil, language: String? = nil) {}
    @MainActor public static func configure(checkInterval: TimeInterval) {}
    @MainActor public static func setLanguage(_ code: String) {}
    @MainActor public static func setScreen(_ name: String) {}
    @MainActor public static func attach() {}
    @MainActor public static func onOpenPath(_ handler: @escaping @MainActor (_ path: String, _ data: [String: String]) -> Bool) {}
    @MainActor public static func registerAction(_ key: String, _ handler: @escaping @MainActor (_ values: [String: Any]) -> Void) {}
    @MainActor public static func registerPaths(_ paths: [String]) {}
    @MainActor public static func checkSetup(completion: @escaping @MainActor @Sendable ([ClikgateSetupStep]) -> Void) {}
    @MainActor public static func pair(code: String, completion: @escaping @MainActor @Sendable (_ paired: Bool) -> Void) {}
    @MainActor
    public static func unpair() {}
    @MainActor public static func clearCache() {}
    public static var isDebugLogEnabled: Bool {
        get { false }
        set {}
    }

    @_spi(ClikgateWrapper) @discardableResult
    public static func setWrapper(name: String, version: String, requiresSdk: String) -> Bool { true }
    @_spi(ClikgateWrapper) @MainActor
    public static func setTheme(_ theme: ClikgateMessageTheme, light: [String: UIColor], dark: [String: UIColor]) {}
    @_spi(ClikgateWrapper) @MainActor
    public static func setPopUpsAllowed(_ allowed: Bool) {}
    @_spi(ClikgateWrapper) @MainActor
    public static func actionFailed(_ key: String) {}
}

@MainActor
public final class ClikgatePlaceView: UIView {
    public let key: String
    public init(key: String, screen: String? = nil) {
        self.key = key
        super.init(frame: .zero)
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
    public override var intrinsicContentSize: CGSize { .zero }
    @_spi(ClikgateWrapper) public func onHeight(_ listener: ((_ height: CGFloat, _ moving: Bool) -> Void)?) {}
    @_spi(ClikgateWrapper) public func fail(_ reason: String = "render_failed") {}
    @_spi(ClikgateWrapper) public func countOnlyOnItsScreen() {}
    @_spi(ClikgateWrapper) public func keepShowing() {}
}
