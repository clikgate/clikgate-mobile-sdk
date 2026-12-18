@_spi(ClikgateBlocks) import ClikgateReactNativeEngage

/// The Question and Reveal blocks of in-app messages: questions with choices, ratings and short answers, and
/// rewards that are revealed with a tap.
///
/// They are an add-on to Clikgate Engage. Call ``install()`` once, when the app starts (before or after Clikgate
/// itself starts). From then on the app says it can draw the two blocks each time it asks Clikgate for its
/// messages, and only then is it sent messages that hold one. An app that never calls it is never sent one, and
/// nothing else about its messages changes.
public enum ClikgateEngageBlocks {
    /// Makes the app able to show messages with a Question or a Reveal block. Safe to call from any thread, and
    /// more than once.
    ///
    /// Returns false, and changes nothing, when the Clikgate Engage in the app isn't the version this add-on was
    /// made for: the two are released together and always have the same version.
    @discardableResult
    public static func install() -> Bool {
        MsgBlockHost.install(AddOn.shared, builtFor: version)
    }

    /// The add-on's version: the version of the Clikgate Engage it was made for.
    public static let version = "1.0.0"
}
