import Foundation

/// The way in for the guidance add-on (tooltips, spotlights, coach marks). The add-on draws nothing of a message
/// itself: it hands Engage the entries of its own list, which Engage reads with every manifest exactly as it reads
/// its own (each one's signature checked with the keys built into the app, its newest version remembered), and
/// shows each in a place of its own, with Engage's limits, layout, actions and events.
@_spi(ClikgateGuidance) public enum MsgDoor {
    nonisolated(unsafe) static var listed: [Any] = []
    nonisolated(unsafe) static var turn: (@Sendable ([String: Any]) -> [String: Any]?)?

    /// The add-on's entries, and a checked document as Engage reads it.
    @inline(never)
    static func entries() -> [Any] {
        MsgBlockHost.lock.lock(); defer { MsgBlockHost.lock.unlock() }
        return listed
    }

    @inline(never)
    static func turned(_ signed: [String: Any]) -> [String: Any] {
        MsgBlockHost.lock.lock()
        let turn = self.turn
        MsgBlockHost.lock.unlock()
        return turn?(signed) ?? signed
    }
}
