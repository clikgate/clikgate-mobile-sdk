// A stand-in for the one call of the Clikgate Engage add-on that ios/ClikgateValuesRN.swift makes, for
// scripts/check_ios_values.sh: it keeps the function the glue gives the add-on, so the check can ask as the
// add-on does. Foundation only, so the check runs on the Mac itself. Not shipped.
import Foundation

public enum ClikgateMessages {
    public typealias Reply = @Sendable ([String: String?]) -> Void
    public typealias Source = @Sendable (_ needed: [String], _ reply: @escaping Reply) -> Void

    private static let lock = NSLock()
    nonisolated(unsafe) private static var kept: Source?
    nonisolated(unsafe) private static var count = 0

    public static func onMessageValues(
        _ values: @escaping @Sendable (_ needed: [String], _ reply: @escaping @Sendable ([String: String?]) -> Void) -> Void
    ) {
        lock.lock()
        kept = values
        count += 1
        lock.unlock()
    }

    /// The function the glue gave, and how often it gave one.
    public static var source: Source? {
        lock.lock()
        defer { lock.unlock() }
        return kept
    }

    public static var given: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}
