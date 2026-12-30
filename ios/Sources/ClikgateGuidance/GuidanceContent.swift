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

    /// Nil unless `message` (the signed `message` object) is a guidance message in exactly its shape.
    init?(_ message: [String: Any]) {
        guard let format = Self.formats.firstIndex(of: (message["format"] as? String) ?? ""),
              let content = message["content"] as? [String: Any] else { return nil }
        self.format = format
        screen = message["screen"] as? String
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

/// What Clikgate Engage draws for the add-on: the blocks of a guidance message (or of one step), laid out for a
/// width, with the colour behind them.
struct GuidanceDrawn {
    let view: UIView
    let height: CGFloat
    let background: UIColor
}

/// Clikgate Engage, as the guidance add-on uses it. A guidance message is an in-app message in every way but where
/// it sits: Engage checks its signature, decides whether it may show now (the limits of the message, of the person
/// and of the session, quiet screens, nothing else showing), draws its blocks by the layout rules, runs its
/// buttons' actions and reports its events. The add-on never does any of that a second way: it finds the anchor,
/// places the bubble, the dim and the tour's controls, and takes care of how they go away.
@MainActor
protocol GuidanceEngine: AnyObject {
    /// The screen the app is on, as it reports screens to Engage; nil when it named none.
    var screen: String? { get }
    /// True in an app with a test SDK key (anchors are reported for the dashboard's list in Test mode only).
    var isTest: Bool { get }
    /// The signed `message` of a manifest entry once it passed Engage's check; nil when it didn't (Engage reports why).
    func check(_ entry: [String: Any]) -> [String: Any]?
    /// True when this message may show now. `begin` true: it is about to, and counts from now as the one overlay
    /// on the screen until ``ended(_:)``.
    func mayShow(_ entry: [String: Any], begin: Bool) -> Bool
    func ended(_ entry: [String: Any])
    /// The blocks under `root`, laid out `width` wide; `tapped` is called with a button's ID after Engage ran its
    /// action. Nil when Engage can't draw them (it reports why).
    func draw(_ root: [String: Any], of entry: [String: Any], width: CGFloat, tapped: @escaping (String) -> Void) -> GuidanceDrawn?
    /// The words of a text ID of the message in the app's language; `nil` ID: Engage's own word for "Close".
    func words(_ id: String?, of entry: [String: Any]) -> String?
    /// Reports an in-app event of the message (`inapp_view`, `inapp_slide_view`, `inapp_dismiss`,
    /// `inapp_render_skipped`) with its fields.
    func record(_ type: String, of entry: [String: Any], _ fields: [String: Any])
}
