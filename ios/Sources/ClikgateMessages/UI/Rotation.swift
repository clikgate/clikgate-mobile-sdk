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
    let members: MsgEntries
    let choices: [MsgLanguages.Choice]
    /// The carousel as one entry (its id is `rotation:<place>`; events never carry it).
    let entry: MsgEntry
    /// The members' ids, one space between each (what tells one carousel from another).
    let memberIds: String

    private init(key: String, members: MsgEntries, choices: [MsgLanguages.Choice], entry: MsgEntry) {
        self.key = key
        self.members = members
        self.choices = choices
        self.entry = entry
        var ids: [String] = []
        for member in members { ids.append(member.id) }
        memberIds = ids.joined(separator: " ")
    }

    /// The member a block id or slide id of the carousel belongs to.
    func member(_ blockId: String?) -> Int? {
        guard let id = blockId, id.hasPrefix("m"), let end = id.firstIndex(of: "_") else { return nil }
        guard let index = MsgJSON.leadingNumber(String(id[id.index(after: id.startIndex)..<end]), whole: true),
              index < members.count else { return nil }
        return index
    }

    /// Builds the carousel of `entries` (two to five, in the order to show), each with the language chosen for it
    /// (`choices`, side by side). Nil when fewer than two can be slides (a member that isn't a single banner or
    /// card, or has more than one image, is left out; so is one showing another member's image as a different file
    /// in its language).
    static func make(key: String, entries: MsgEntries, choices: [MsgLanguages.Choice]) -> MsgRotation? {
        var slides: [Any] = []
        var words: [String: Any] = [:]
        var kept = MsgEntries()
        var keptChoices: [MsgLanguages.Choice] = []
        var assets: [String: MsgAssetInfo] = [:]
        // Asset id → the file it shows in its member's language (the carousel's own language is "und")
        var images: [String: Any] = [:]
        for (index, entry) in entries.enumerated() where kept.count < most {
            let choice = choices[index]
            guard entry.format == .inlineBanner || entry.format == .inlineCard, entry.layout.assetIds.count <= 1,
                  let content = entry.raw.at("content") as? [String: Any], let root = content.at("root") else { continue }
            var image: String?
            for id in entry.layout.assetIds {
                let file = entry.imageOverride(choice.key, id) ?? id
                guard (images[id] as? String ?? file) == file else { continue }
                image = id
                images[id] = file
            }
            guard image != nil || entry.layout.assetIds.isEmpty else { continue }
            let prefix = "m" + String(kept.count) + "_"
            var slide = content
            slide["id"] = prefix + "slide"
            slide["root"] = renamed(root, prefix)
            slide["layout"] = entry.format == .inlineBanner ? "banner" : "card"
            if let dark = content.at("dark") { slide["dark"] = renamed(dark, prefix) }
            for field in ["schema_version", "dismiss", "text_overflow"] { slide[field] = nil }
            slides.append(slide)
            for (id, text) in entry.words(choice.key) { words[prefix + id] = text }
            for (id, info) in entry.assets { assets[id] = info }
            kept.append(entry)
            keptChoices.append(choice)
        }
        guard kept.count >= 2,
              let layout = try? MsgLayoutParser.parse(["schema_version": 1, "slides": slides, "carousel": ["indicator": "pill"]],
                                                      format: "inline_carousel") else { return nil }
        let entry = MsgEntry(id: idPrefix + key, version: 1, variant: nil, format: .inlineCarousel, layout: layout)
        entry.placeKey = key
        entry.priority = kept[0].priority
        entry.raw = ["translations": ["und": words], "image_overrides": ["und": images]]
        entry.defaultLanguage = "und"
        entry.assets = assets
        return MsgRotation(key: key, members: kept, choices: keptChoices, entry: entry)
    }

    /// The same JSON with every block id and text id prefixed (ids, `text`, `label`, `alt`).
    private static func renamed(_ any: Any, _ prefix: String) -> Any {
        if let list = any as? [Any] {
            var out: [Any] = []
            for item in list { out.append(renamed(item, prefix)) }
            return out
        }
        guard var object = any as? [String: Any] else { return any }
        for (key, value) in object {
            if let text = value as? String, MsgWords.has(key, in: "id text label alt") {
                object[key] = prefix + text
            } else if key == "children" || key == "root" {
                object[key] = renamed(value, prefix)
            }
        }
        return object
    }
}
