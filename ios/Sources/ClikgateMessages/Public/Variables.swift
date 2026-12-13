import Foundation

/// One of your app's own variables, for your team to use in messages as `{{name}}` (for example `first_name`).
///
/// Names are shared with Clikgate; values stay on this device and are never sent to Clikgate. `name`: a letter,
/// then up to 39 letters, digits or `_`. `description` tells your team what it holds, in a few words; never put a
/// value in it.
public struct ClikgateLocalVariable: Sendable {
    public let name: String
    public let description: String?

    public init(_ name: String, description: String? = nil) {
        self.name = name
        self.description = description
    }
}

extension ClikgateMessages {
    /// Names are shared with Clikgate; values stay on this device and are never sent to Clikgate.
    ///
    /// The variables your app can fill in messages (`{{first_name}}`, `{{balance|your balance}}`). Their names and
    /// descriptions are reported with your app version, so your team can pick them in the editor; give the values
    /// with ``onMessageValues(_:)-swift.type.method``. Call it once at start; a later call replaces the list. At
    /// most 200.
    ///
    /// ```swift
    /// ClikgateMessages.setLocalVariables([
    ///     ClikgateLocalVariable("first_name", description: "Customer first name"),
    ///     ClikgateLocalVariable("balance", description: "Wallet balance, like ₦12,400"),
    /// ])
    /// ```
    @MainActor
    public static func setLocalVariables(_ variables: [ClikgateLocalVariable]) {
        MsgPresenter.shared.setLocalVariables(variables.map { ($0.name, $0.description) })
    }

    /// Names are shared with Clikgate; values stay on this device and are never sent to Clikgate.
    ///
    /// Gives the values of the variables you named with ``setLocalVariables(_:)``, matched by name. `values` is
    /// called off the main thread, only when a message that uses one is about to be drawn, with only the names that
    /// message uses; call `reply` once with a value for each name you have now (plain text, cut to 60 characters).
    /// A name left out, or no reply within 300 ms, shows the message's fallback. A value is used for that one
    /// drawing and nowhere else: it isn't stored, logged or sent. Pictures your team asks for from a paired phone
    /// cover it, unless the phone was paired with "Pair and show my values".
    ///
    /// ```swift
    /// ClikgateMessages.onMessageValues { needed, reply in
    ///     reply(["first_name": session.user?.firstName, "balance": wallet.formattedBalance])
    /// }
    /// ```
    public static func onMessageValues(
        _ values: @escaping @Sendable (_ needed: [String], _ reply: @escaping @Sendable ([String: String?]) -> Void) -> Void
    ) {
        MsgMain.run { MsgPresenter.shared.setValueSource(values) }
    }

    /// Names are shared with Clikgate; values stay on this device and are never sent to Clikgate.
    ///
    /// The same as ``onMessageValues(_:)-swift.type.method`` with an `async` function: return a value for each name
    /// you have now, within 300 ms.
    ///
    /// ```swift
    /// ClikgateMessages.onMessageValues { needed in
    ///     ["first_name": session.user?.firstName, "balance": await wallet.currentBalance()]
    /// }
    /// ```
    public static func onMessageValues(_ values: @escaping @Sendable (_ needed: [String]) async -> [String: String?]) {
        onMessageValues { needed, reply in
            Task { reply(await values(needed)) }
        }
    }
}
