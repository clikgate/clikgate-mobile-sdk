import Foundation

/// A place set to "Show eligible messages as a carousel": up to five eligible inline messages, each published on its
/// own with its own audience, shown as the slides of one carousel in priority order.
///
/// The carousel is one message to the renderer: each member's layout, as it was read from its own signed text,
/// is a slide. A member's words (in the language chosen for it, its placeholders filled from its own values and
/// its own signed words) go in under `m<n>_` and its text ids, so words of different messages never meet; its
/// buttons keep its own values and its own signed links. Views are counted per member, for each slide actually
/// seen; a tap on a slide's button or on the slide is the member's.
final class MsgRotation: @unchecked Sendable {
    static let most = 5
    static let idPrefix = "rotation:"

    let key: String
    let members: MsgEntries
    let choices: ContiguousArray<MsgLanguages.Choice>
    /// The carousel as one entry (its id is `rotation:<place>`; events never carry it).
    let entry: MsgEntry
    /// The members' ids, one space between each (what tells one carousel from another).
    let memberIds: String

    private init(key: String, members: MsgEntries, choices: ContiguousArray<MsgLanguages.Choice>, entry: MsgEntry) {
        self.key = key
        self.members = members
        self.choices = choices
        self.entry = entry
        var ids: [String] = []
        for member in members { ids.append(member.id) }
        memberIds = ids.joined(separator: " ")
    }

    /// The member a block id or slide id of the carousel belongs to (`m<n>_…`).
    func member(_ blockId: String?) -> Int? {
        guard let id = blockId, id.hasPrefix("m"), let end = id.firstIndex(of: "_") else { return nil }
        guard let index = MsgJSON.leadingNumber(String(id[id.index(after: id.startIndex)..<end]), whole: true),
              index < members.count else { return nil }
        return index
    }

    /// Builds the carousel of `entries` (two to five, in the order to show), each with the language chosen for it
    /// (`choices`) and what fills its placeholders (`values`), side by side; `language` is the app's, for the
    /// app's own words. Nil when fewer than two can be slides: a member that isn't a single banner or card, or has
    /// more than one image, is left out; so is one showing another member's image as a different file in its
    /// language, one with a text that can't be made (a placeholder without a value), and one with an address that
    /// doesn't pass the check with its values.
    static func make(key: String, entries: MsgEntries, choices: ContiguousArray<MsgLanguages.Choice>, values: [[String: String]], policy: MsgActionPolicy,
                     language: String) -> MsgRotation? {
        let layout = MsgLayout(format: .inlineCarousel)
        layout.carousel = MsgCarouselSettings()
        var words: [String: Any] = [:]
        var kept = MsgEntries()
        var keptChoices = ContiguousArray<MsgLanguages.Choice>()
        var assets: [String: Any] = [:]
        // Asset id → the file it shows in its member's language (the carousel's own language is "und")
        var images: [String: Any] = [:]
        var stamp = 0
        // The app's own values the slides' words may show: every member's names, filled when the carousel is drawn
        var local = MsgLocalNames()
        for (index, entry) in entries.enumerated() where kept.count < most {
            let choice = choices[index], own = entry.layout
            guard entry.format == .inlineBanner || entry.format == .inlineCard, own.assetIds.count <= 1, let root = own.root,
                  // Its words, as they will be shown, and its addresses, as they will be at a tap
                  let texts = try? MsgLanguages.texts(for: own, words: entry.words(choice.key), values: values[index], language: language)
            else { continue }
            var allowed = true
            for spec in own.actions where (try? MsgActionSafety.check(spec, policy: policy, values: values[index])) == nil { allowed = false }
            for id in own.assetIds {
                let file = entry.imageOverride(choice.key, id) ?? id
                if (images[id] as? String ?? file) != file { allowed = false }
                if allowed { images[id] = file }
            }
            guard allowed else { continue }
            let slide = MsgSlide(id: "m" + String(kept.count) + "_slide", mode: own.mode, root: root)
            slide.prefix = "m" + String(kept.count) + "_"
            slide.isCard = entry.format == .inlineCard
            slide.darkRoot = own.darkRoot
            slide.tapAction = own.tapAction
            slide.values = values[index]
            slide.shrinks = own.shrinksText
            layout.slides.append(slide)
            layout.taps.append(contentsOf: own.taps)
            for id in own.textIds { layout.textIds.append(slide.prefix + id) }
            for id in own.altTextIds { layout.altTextIds.append(slide.prefix + id) }
            for id in own.assetIds where !layout.assetIds.has(id) { layout.assetIds.append(id) }
            for (id, text) in texts { words[slide.prefix + id] = text }
            for (id, info) in entry.raw.at("assets") as? [String: Any] ?? [:] { assets[id] = info }
            kept.append(entry)
            keptChoices.append(choice)
            stamp = stamp &* 31 &+ entry.stamp
            MsgVariables.localNames(entry.raw.at("variables") as? [String: Any], limit: entry.local.limit, into: &local)
        }
        guard kept.count >= 2 else { return nil }
        let entry = MsgEntry(id: idPrefix + key, version: 1, variant: nil, format: .inlineCarousel, layout: layout)
        entry.placeKey = key
        entry.priority = kept[0].priority
        entry.raw = ["translations": ["und": words], "image_overrides": ["und": images], "assets": assets]
        entry.defaultLanguage = "und"
        entry.local = local
        // (Another version of a member makes another carousel, which is drawn again where it is)
        entry.stamp = stamp
        return MsgRotation(key: key, members: kept, choices: keptChoices, entry: entry)
    }
}
