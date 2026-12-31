import UIKit

/// A guidance message as the organisation signed it: what it points at and how it goes away. What it says (its
/// blocks) is drawn by Clikgate Engage, like every in-app message.
struct GuidanceContent {
    struct Step {
        var id: String?
        var anchor: String
        /// 0 auto, 1 above, 2 below, 3 start, 4 end.
        var placement: Int
        var root: [String: Any]
    }

    static let formats = ["tooltip", "spotlight", "coach_marks"]
    static let placements = ["auto", "above", "below", "start", "end"]

    /// 0 tooltip, 1 spotlight, 2 coach marks.
    let format: Int
    let screen: String?
    var steps: [Step] = []
    var closeButton = true, tapOutside = false, swipe = false
    /// Seconds after which a tooltip goes away by itself; nil: it stays.
    var autoDismiss: Double?
    /// The text IDs of a tour's controls, and whether it counts its steps ("1 of 3").
    var next: String?, back: String?, skip: String?, done: String?
    var counter = false
    /// Its words by language, and the language it falls back to.
    var words: [String: Any] = [:]
    var defaultLanguage = "en"

    /// The words of a text ID (a tour's "Next") in the first of `languages` the message has, by its whole code and
    /// then by its language alone, else in its own default language.
    func word(_ id: String?, _ languages: [String]) -> String? {
        guard let id = id else { return nil }
        func base(_ code: String) -> String { String(code.lowercased().prefix { $0 != "-" && $0 != "_" }) }
        for code in languages + [defaultLanguage] {
            for (language, texts) in words where language.lowercased() == code.lowercased() || base(language) == base(code) {
                if let text = (texts as? [String: Any])?[id] as? String, !text.isEmpty { return text }
            }
        }
        return nil
    }

    /// Nil unless `message` (the signed `message` object) is a guidance message in exactly its shape.
    init?(_ message: [String: Any]) {
        guard let format = Self.formats.firstIndex(of: (message["format"] as? String) ?? ""),
              let content = message["content"] as? [String: Any] else { return nil }
        self.format = format
        screen = message["screen"] as? String
        words = (message["translations"] as? [String: Any]) ?? [:]
        defaultLanguage = (message["default_language"] as? String) ?? "en"
        func step(_ json: [String: Any]) -> Step? {
            guard let anchor = json["anchor"] as? [String: Any], let name = anchor["name"] as? String, GuidanceAnchors.isName(name),
                  let root = json["root"] as? [String: Any] else { return nil }
            let placement = Self.placements.firstIndex(of: (anchor["placement"] as? String) ?? "auto") ?? 0
            return Step(id: json["id"] as? String, anchor: name, placement: placement, root: root)
        }
        if format == 2 {
            guard let listed = content["steps"] as? [Any], (2...5).contains(listed.count) else { return nil }
            for raw in listed {
                guard let json = raw as? [String: Any], let one = step(json), one.id?.isEmpty == false else { return nil }
                steps.append(one)
            }
            let controls = content["controls"] as? [String: Any]
            next = controls?["next"] as? String
            back = controls?["back"] as? String
            skip = controls?["skip"] as? String
            done = controls?["done"] as? String
            counter = controls?["counter"] as? Bool == true
        } else {
            guard let one = step(content) else { return nil }
            steps = [one]
        }
        let dismiss = content["dismiss"] as? [String: Any]
        // A spotlight and a tour always have a way out on the screen, whatever the design says
        closeButton = format > 0 || dismiss?["close_button"] as? Bool != false
        tapOutside = dismiss?["tap_outside"] as? Bool == true
        swipe = dismiss?["swipe"] as? Bool == true
        if format == 0, let seconds = (content["auto_dismiss_seconds"] as? NSNumber)?.doubleValue, (3...30).contains(seconds) {
            autoDismiss = seconds
        }
    }
}

/// Clikgate Engage as the add-on uses it. Engage checks every guidance message's signature, keeps its limits,
/// lays out and draws its blocks (in a place of the message's own), runs its buttons and sends its events; the
/// add-on only decides where the bubble goes and when it leaves.
@MainActor
protocol GuidanceEngine: AnyObject {
    /// The screen the app named last.
    var screen: String? { get }
    /// When Clikgate last answered Engage's own manifest call (nil: not yet), and whether the phone is in Low
    /// Data Mode.
    var checked: Date? { get }
    /// Hands Engage the add-on's list. `turn` is called (on any thread) with each document whose signature held and
    /// answers the message for a place that Engage draws in its stead.
    func set(_ entries: [Any], turn: @escaping @Sendable ([String: Any]) -> [String: Any]?)
    /// Has Engage read the one message `id` again and draw it again where it shows (a tour's next step).
    func again(_ entry: [String: Any]) -> Bool
    /// True when the message may show over the screen now; `begin` counts it as one of the session's pop-ups.
    func mayShow(_ id: String, begin: Bool) -> Bool
    /// The view Engage draws the place `key` in. `onHeight`: the height of what it shows (0: nothing).
    func place(_ key: String, onHeight: @escaping @MainActor (CGFloat) -> Void) -> UIView
    /// An event of the message, sent with Engage's own.
    func record(_ type: String, _ id: String, _ fields: [String: Any])
}

/// The guidance messages Engage has checked, as the add-on reads them, and the step each tour is at. Filled from
/// Engage's own queue each time it reads its messages; read on the main thread.
final class GuidanceDocs: @unchecked Sendable {
    private let lock = NSLock()
    private var contents: [String: GuidanceContent] = [:]
    /// The tour that is up, and the step it is at (one tour at a time).
    private var tour: String?
    private var step = 0
    /// Called (on any thread) when a message was read.
    var onRead: (@Sendable () -> Void)?

    /// The place Engage draws the message `id` in.
    static func key(_ id: String) -> String { "cg_g_" + id.lowercased() }

    func content(_ id: String) -> GuidanceContent? {
        lock.lock(); defer { lock.unlock() }
        return contents[id]
    }

    func setStep(_ id: String, _ step: Int) {
        lock.lock(); defer { lock.unlock() }
        tour = id
        self.step = step
    }

    /// Forgets every message (a list arrived: Engage reads its messages again, and each is noted as it is read).
    func clear() {
        lock.lock(); defer { lock.unlock() }
        contents = [:]
    }

    /// A checked guidance document as a message for its own place: the blocks of the tooltip or spotlight, or of
    /// the step its tour is at, and nothing of where they go. Nil for any other document, and for a guidance
    /// message that isn't in its shape (Engage then refuses it, as it refuses a format it doesn't know).
    func turn(_ signed: [String: Any]) -> [String: Any]? {
        guard var message = signed["message"] as? [String: Any], let id = signed["message_id"] as? String,
              let content = GuidanceContent(message), let body = message["content"] as? [String: Any] else { return nil }
        lock.lock()
        contents[id] = content
        let step = min(id == tour ? self.step : 0, content.steps.count - 1)
        lock.unlock()
        var drawn: [String: Any] = ["root": content.steps[step].root]
        for key in ["schema_version", "design_mode", "text_overflow"] { drawn[key] = body[key] }
        if content.format < 2 { drawn["dark"] = body["dark"] }
        message["content"] = drawn
        message["format"] = "inline_card"
        message["place_key"] = Self.key(id)
        var turned = signed
        turned["message"] = message
        onRead?()
        return turned
    }
}
