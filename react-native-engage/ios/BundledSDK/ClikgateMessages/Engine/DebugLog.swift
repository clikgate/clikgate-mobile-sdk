import Foundation
import os.log

/// The SDK debug log: why a message did or didn't show ("not in audience", "limit reached", "image still
/// downloading", "quiet screen", "schedule not started").
///
/// **Debug builds only.** In a release build of the SDK every call here compiles to nothing. Lines carry internal
/// ids only (message ids, place keys, screen names the app chose, reason codes): never message text, values that
/// fill placeholders, device or install ids, or anything about the person.
enum MsgDebugLog {
    #if DEBUG
    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var enabled = false
        var lines: [String] = []
        let log = OSLog(subsystem: "com.clikgate.messages", category: "in-app messages")
    }

    private static let state = State()
    #endif

    /// Switched on by the app (`ClikgateMessages.isDebugLogEnabled`). Always false in release builds.
    static var isEnabled: Bool {
        get {
            #if DEBUG
            state.lock.lock(); defer { state.lock.unlock() }
            return state.enabled
            #else
            return false
            #endif
        }
        set {
            #if DEBUG
            state.lock.lock()
            state.enabled = newValue
            state.lock.unlock()
            #endif
        }
    }

    /// Notes one line (`message` is an internal id or nil).
    @inline(__always)
    static func note(_ message: String?, _ text: @autoclosure () -> String) {
        #if DEBUG
        guard isEnabled else { return }
        let line = (message.map { $0 + ": " } ?? "") + text()
        state.lock.lock()
        state.lines.append(line)
        if state.lines.count > 200 { state.lines.removeFirst(state.lines.count - 200) }
        state.lock.unlock()
        os_log("%{public}@", log: state.log, type: .debug, line)
        #endif
    }

    /// The last lines noted (tests, and the app's own debug screens).
    static var recent: [String] {
        #if DEBUG
        state.lock.lock(); defer { state.lock.unlock() }
        return state.lines
        #else
        return []
        #endif
    }

    static func clear() {
        #if DEBUG
        state.lock.lock()
        state.lines.removeAll()
        state.lock.unlock()
        #endif
    }
}
