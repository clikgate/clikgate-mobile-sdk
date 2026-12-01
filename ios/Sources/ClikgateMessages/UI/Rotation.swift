import Foundation

/// A place set to "Show eligible messages as a carousel": up to five eligible inline messages, each published on its
/// own with its own audience, shown as the slides of one carousel in priority order.
///
/// The carousel is one message to the renderer: each member's layout becomes a slide (its ids prefixed `m<n>_`, so
/// texts and blocks of different messages never meet), and its words, in the language chosen for that member, are
/// merged under the same prefixes. Views are counted per member, for each slide actually seen; a tap on a slide's
/// button or on the slide is the member's.
final class MsgRotation: @unchecked Sendable {
    static let most = 5
    static let idPrefix = "rotation:"

    let key: String
    let members: [MsgEntry]
    let choices: [MsgLanguages.Choice]
    /// The carousel as one entry (its id is `rotation:<place>`; events never carry it).
    let entry: MsgEntry

    private init(key: String, members: [MsgEntry], choices: [MsgLanguages.Choice], entry: MsgEntry) {
        self.key = key
        self.members = members
        self.choices = choices
        self.entry = entry
    }

    /// The member a block id or slide id of the carousel belongs to.
    func member(_ blockId: String?) -> Int? {
        guard let id = blockId, id.hasPrefix("m"), let end = id.firstIndex(of: "_") else { return nil }
        guard let index = MsgJSON.leadingNumber(String(id[id.index(after: id.startIndex)..<end]), whole: true),
              index < members.count else { return nil }
        return index
    }

    /// Builds the carousel of `members` (two to five, in the order to show), each with the language chosen for it.
    /// Nil when fewer than two can be slides (a member that isn't a single banner or card, or has more than one
    /// image, is left out).
    static func make(key: String, members: [(MsgEntry, MsgLanguages.Choice)]) -> MsgRotation? {
        var slides: [Any] = []
        var words: [String: String] = [:]
        var kept: [MsgEntry] = []
        var choices: [MsgLanguages.Choice] = []
        var assets: [String: MsgAssetInfo] = [:]
        for (entry, choice) in members.prefix(most) {
            guard entry.format == .inlineBanner || entry.format == .inlineCard, entry.layout.assetIds.count <= 1,
                  let content = entry.raw["content"] as? [String: Any], let root = content["root"] else { continue }
            let prefix = "m\(kept.count)_"
            var slide: [String: Any] = ["id": prefix + "slide", "root": renamed(root, prefix),
                                        "layout": entry.format == .inlineBanner ? "banner" : "card"]
            if let mode = content["design_mode"] { slide["design_mode"] = mode }
            if let tap = content["tap_action"] { slide["tap_action"] = tap }
            if let dark = content["dark"] { slide["dark"] = renamed(dark, prefix) }
            slides.append(slide)
            for (id, text) in entry.words(choice.key) { words[prefix + id] = text }
            for (id, info) in entry.assets { assets[id] = info }
            kept.append(entry)
            choices.append(choice)
        }
        guard kept.count >= 2, let first = kept.first,
              let layout = try? MsgLayoutParser.parse(["schema_version": 1, "slides": slides, "carousel": ["indicator": "pill"]],
                                                      format: "inline_carousel") else { return nil }
        let entry = MsgEntry(id: idPrefix + key, version: 1, variant: nil, format: .inlineCarousel, layout: layout)
        entry.placeKey = key
        entry.priority = first.priority
        entry.raw = ["translations": ["und": words]]
        entry.defaultLanguage = "und"
        entry.assets = assets
        return MsgRotation(key: key, members: kept, choices: choices, entry: entry)
    }

    /// The same JSON with every block id and text id prefixed (ids, `text`, `label`, `alt`).
    private static func renamed(_ any: Any, _ prefix: String) -> Any {
        if let list = any as? [Any] { return list.map { renamed($0, prefix) } }
        guard var object = any as? [String: Any] else { return any }
        for (key, value) in object {
            if key == "id" || key == "text" || key == "label" || key == "alt", let text = value as? String {
                object[key] = prefix + text
            } else if key == "children" || key == "root" {
                object[key] = renamed(value, prefix)
            }
        }
        return object
    }
}
