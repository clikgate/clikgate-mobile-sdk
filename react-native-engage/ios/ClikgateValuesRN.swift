#if !CLIKGATE_BUNDLED_SDK // CocoaPods: the add-on is compiled into this module (BundledSDK)
import ClikgateMessages
#endif
import Foundation

/// The app's own values, for the life of the process: the way from the Clikgate Engage add-on's question
/// ("this message uses `first_name` and `balance`") to the app's function in JavaScript and back.
///
/// The add-on keeps the function it is given for good, and JavaScript comes and goes (a reload makes a new
/// module): so the add-on is given one function, once, which asks whichever module is alive now, and only while
/// that run of the JavaScript has a function of the app's to ask. The add-on asks from a thread of its own and
/// takes the answer on any thread, once, within its own 300 ms; nothing here waits, and nothing here needs the
/// main thread. What the add-on does with a value (matching by name, taking only text, cleaning, cutting, the
/// fallbacks) is the add-on's.
///
/// A value is passed on and nothing else: it is in here only inside `answer`, never kept, never written
/// anywhere. An answer that comes late, twice or for a question nobody asked is dropped unread.
@objc(ClikgateValuesRN)
public final class ClikgateValuesRN: NSObject, @unchecked Sendable {
    @objc public static let shared = ClikgateValuesRN()

    /// More questions than this open at once: the oldest is answered with nothing. A question JavaScript never
    /// answers is one the add-on stopped waiting for long ago.
    private static let mostWaiting = 16

    private struct Asked {
        let needed: [String]
        let reply: @Sendable ([String: String?]) -> Void
    }

    private let lock = NSLock()
    private weak var listener: AnyObject?
    private var send: (@Sendable (Int, [String]) -> Bool)?
    private var given = false
    private var last = 0
    private var waiting: [Int: Asked] = [:]

    /// `module` is the module of the JavaScript that runs now. `send` hands a question (its number and the
    /// names) to that JavaScript and says whether it could; nil: that JavaScript has no function to ask.
    @objc public func listen(_ module: AnyObject, send: (@Sendable (Int, [String]) -> Bool)?) {
        lock.lock()
        listener = module
        self.send = send
        let first = send != nil && !given
        if first { given = true }
        let open = send == nil ? takeAll() : []
        lock.unlock()
        for asked in open { asked.reply([:]) }
        if first {
            ClikgateMessages.onMessageValues { needed, reply in
                ClikgateValuesRN.shared.ask(needed, reply)
            }
        }
    }

    /// `module`'s run of the JavaScript is over: a question it was asked is answered with nothing, now. A
    /// module that isn't the one listening now changes nothing.
    @objc public func forget(_ module: AnyObject) {
        lock.lock()
        guard listener === module else { return lock.unlock() }
        listener = nil
        send = nil
        let open = takeAll()
        lock.unlock()
        for asked in open { asked.reply([:]) }
    }

    /// JavaScript's answer to the question `ask`: for the names asked for, what it gave as text. False when
    /// nobody waits for it. Any thread.
    @objc public func answer(_ ask: Int, values: NSDictionary) -> Bool {
        lock.lock()
        let asked = waiting.removeValue(forKey: ask)
        lock.unlock()
        guard let asked = asked else { return false }
        var out: [String: String?] = [:]
        for name in asked.needed {
            if let text = values[name] as? String { out[name] = text }
        }
        asked.reply(out)
        return true
    }

    /// The add-on asks, from a thread of its own, just before a message that uses `needed` is drawn.
    private func ask(_ needed: [String], _ reply: @escaping @Sendable ([String: String?]) -> Void) {
        lock.lock()
        // No JavaScript with a function to ask (none was given, or a reload is in progress): the fallbacks show
        guard let send = send else {
            lock.unlock()
            return reply([:])
        }
        last = last == Int(Int32.max) ? 1 : last + 1
        let number = last
        var oldest: Asked?
        if waiting.count >= Self.mostWaiting, let first = waiting.keys.min() {
            oldest = waiting.removeValue(forKey: first)
        }
        waiting[number] = Asked(needed: needed, reply: reply)
        lock.unlock()
        oldest?.reply([:])
        if !send(number, needed) {
            lock.lock()
            let unsent = waiting.removeValue(forKey: number)
            lock.unlock()
            unsent?.reply([:])
        }
    }

    /// How many questions are open.
    var open: Int {
        lock.lock()
        defer { lock.unlock() }
        return waiting.count
    }

    /// Every open question, taken out. Called with the lock held.
    private func takeAll() -> [Asked] {
        let open = Array(waiting.values)
        waiting.removeAll()
        return open
    }
}
