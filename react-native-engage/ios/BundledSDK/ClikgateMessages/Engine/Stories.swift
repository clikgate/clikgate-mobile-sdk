import Foundation

/// One part of a story as it was signed: a full-screen layout of its own, its time and the colour around it.
final class MsgStoryPartLayout: @unchecked Sendable {
    let id: String
    /// How long it stays up (0: the player's usual five seconds).
    let milliseconds: Int
    /// The part, read as a full-screen message; its `background` is the colour around its column, if it names one.
    let layout: MsgLayout

    init(id: String, milliseconds: Int, layout: MsgLayout) {
        self.id = id
        self.milliseconds = milliseconds
        self.layout = layout
    }
}

/// A story as it was signed: its circle's label and picture, and its parts. All of it is one signed message, so
/// one signature covers every part, button, word and picture of it.
final class MsgStoryLayout: @unchecked Sendable {
    /// The text id of the circle's label.
    let labelId: String
    /// The circle's picture: an image of its own, else the first picture of the part it names, else of its first.
    var thumbnailAsset: String?
    var thumbnailPart: String?
    var parts: [MsgStoryPartLayout] = []

    init(labelId: String) { self.labelId = labelId }

    /// The asset id of the circle's picture, if it has one.
    var thumbnail: String? {
        if let asset = thumbnailAsset { return asset }
        var part = parts.first
        for candidate in parts where candidate.id == thumbnailPart { part = candidate }
        return part.flatMap { Self.firstImage($0.layout.root) }
    }

    private static func firstImage(_ block: MsgBlock?) -> String? {
        guard let block = block else { return nil }
        if let asset = block.assetId { return asset }
        for child in block.children {
            if let asset = firstImage(child) { return asset }
        }
        return nil
    }
}

/// Reads a story strictly, as a message's layout is read:
/// `{"schema_version": 2, "story": {"label", "thumbnail"?}, "parts": [...]}` with 1 to 10 parts. Each part is read
/// as a full-screen layout with at most one button. A key this version doesn't know, or anything out of shape,
/// refuses the whole story.
enum MsgStoryParser {
    static let minSeconds = 3, maxSeconds = 15

    /// The story, and one layout that stands for all of it: every part's words, pictures, goals and actions (what
    /// the action check, the image download and the asset gate go through).
    static func read(_ content: Any?) throws -> (MsgStoryLayout, MsgLayout) {
        if MsgBlockHost.missing(content) != nil { throw MsgSkipReason.blockNotDrawn }
        let r = MsgReader()
        guard let json = content as? [String: Any], let version = r.int(json, "schema_version") else { throw MsgSkipReason.invalidLayout }
        guard version == 2 || version == 3 && MsgBlockHost.installed != nil else { throw MsgSkipReason.schemaVersionUnsupported }
        r.only(json, "schema_version story parts")
        let about = r.object(json, "story")
        r.only(about, "label thumbnail")
        guard let label = r.string(about, "label"), MsgPattern.isTextId(label) else { throw r.reason ?? MsgSkipReason.invalidLayout }
        let story = MsgStoryLayout(labelId: label)
        if r.value(about, "thumbnail") != nil {
            let thumbnail = r.object(about, "thumbnail")
            if thumbnail?.count != 1 { r.fail(.invalidLayout) }
            if let asset = r.string(thumbnail, "asset_id") {
                if !MsgPattern.isId(asset, prefix: "ias_") { r.fail(.invalidLayout) }
                story.thumbnailAsset = asset
            } else if let part = r.string(thumbnail, "part") {
                story.thumbnailPart = part
            } else {
                r.fail(.invalidLayout)
            }
        }
        let list = r.list(json, "parts") ?? []
        if list.isEmpty { r.fail(.invalidLayout) }
        if list.count > MsgLimits.maxStoryParts { r.fail(.limitExceeded) }
        try r.finish()
        let whole = MsgLayout(format: .fullScreen)
        whole.schemaVersion = version
        for raw in list {
            let node = raw as? [String: Any]
            let own = MsgReader()
            own.only(node, "id design_mode root dark duration_seconds background text_overflow")
            guard let node = node, let id = own.string(node, "id"), MsgPattern.isBlockId(id), !story.parts.contains(where: { $0.id == id }) else {
                throw own.reason ?? MsgSkipReason.invalidLayout
            }
            var seconds = 0
            if own.value(node, "duration_seconds") != nil {
                let number = own.number(node, "duration_seconds") ?? 0
                guard number == number.rounded(), number >= Double(minSeconds), number <= Double(maxSeconds) else { throw MsgSkipReason.invalidLayout }
                seconds = Int(number)
            }
            var background: MsgColor?
            if own.value(node, "background") != nil {
                guard let hex = own.string(node, "background"), let color = MsgColor(hex: hex) else { throw MsgSkipReason.invalidLayout }
                background = color
            }
            try own.finish()
            var content: [String: Any] = ["schema_version": version]
            for key in ["design_mode", "root", "dark", "text_overflow"] { content[key] = node[key] }
            let layout = try MsgLayoutParser.parse(content, format: "full_screen", part: true)
            // One button a part
            if max(buttons(layout.root), buttons(layout.darkRoot)) > 1 { throw MsgSkipReason.limitExceeded }
            layout.background = background
            story.parts.append(MsgStoryPartLayout(id: id, milliseconds: seconds * 1_000, layout: layout))
            merge(layout, into: whole)
        }
        if let part = story.thumbnailPart, !story.parts.contains(where: { $0.id == part }) { throw MsgSkipReason.invalidLayout }
        // A story holds at most one optional block, in whichever part, and never a reveal
        if MsgBlockHost.installed?.check(story.parts.map { $0.layout }, format: MsgFormat.fullScreen.rawValue, story: true) == false {
            throw MsgSkipReason.invalidLayout
        }
        if let asset = story.thumbnailAsset, !whole.assetIds.has(asset) { whole.assetIds.append(asset) }
        whole.mode = story.parts[0].layout.mode
        whole.root = story.parts[0].layout.root
        return (story, whole)
    }

    private static func buttons(_ block: MsgBlock?) -> Int {
        guard let block = block else { return 0 }
        var count = block.kind == .button ? 1 : 0
        for child in block.children { count += buttons(child) }
        return count
    }

    private static func merge(_ part: MsgLayout, into whole: MsgLayout) {
        func add(_ ids: [String], _ to: inout [String]) {
            for id in ids where !to.has(id) { to.append(id) }
        }
        add(part.textIds, &whole.textIds)
        add(part.altTextIds, &whole.altTextIds)
        add(part.assetIds, &whole.assetIds)
        add(part.goalKeys, &whole.goalKeys)
        add(part.progressKeys, &whole.progressKeys)
        whole.actions += part.actions
        whole.taps += part.taps
    }
}

/// The app's own variables and the device a message is drawn on.
enum MsgVariables {
    /// The double-brace use of a variable that starts at `open` in `scalars`: `{{name}}` or `{{name|fallback}}`
    /// (spaces around the name allowed; no brace in either part). The index just past it, the name and the use's
    /// own fallback; nil when no well-formed use starts there.
    static func use(_ scalars: [Unicode.Scalar], at open: Int) -> (end: Int, name: String, own: String?)? {
        guard open + 1 < scalars.count, scalars[open] == "{", scalars[open + 1] == "{" else { return nil }
        func text(_ from: Int, _ to: Int) -> String {
            var piece = String.UnicodeScalarView()
            piece.append(contentsOf: scalars[from..<to])
            return String(piece)
        }
        var at = open + 2
        while at < scalars.count, scalars[at] != "{", scalars[at] != "}", scalars[at] != "|" { at += 1 }
        guard at < scalars.count, scalars[at] != "{" else { return nil }
        let name = text(open + 2, at).trimmingCharacters(in: .whitespaces)
        var own: String?
        if scalars[at] == "|" {
            let start = at + 1
            at = start
            while at < scalars.count, scalars[at] != "{", scalars[at] != "}" { at += 1 }
            guard at < scalars.count, scalars[at] != "{" else { return nil }
            own = text(start, at)
        }
        guard at + 1 < scalars.count, scalars[at + 1] == "}" else { return nil }
        return (at + 2, name, own)
    }

    /// The names of the app's own values a message was signed with (its `variables`, `source` "app"), each with
    /// the fallback the team typed. Names and fallbacks only: the values stay on the phone. Added to `out`, where
    /// the names of the messages shown beside it (a rotating place's slides) stay as they are.
    static func localNames(_ listed: [String: Any]?, limit: Int, into out: inout MsgLocalNames) {
        out.limit = limit
        for (name, about) in listed ?? [:] {
            let about = about as? [String: Any]
            guard about?.at("source") as? String == "app", MsgLocalValues.isName(name), !out.names.has(name) else { continue }
            out.names.append(name)
            if let fallback = about?.at("fallback") as? String { out.fallbacks[name] = fallback }
        }
        out.names = MsgOrder.ascending(out.names)
    }

    /// "tablet" when the shorter side of the whole screen is at least 600 points, else "phone". The screen, never
    /// the app's window: a tablet with the app in a split window is still a tablet.
    static func deviceType(width: Double, height: Double) -> String {
        min(width, height) >= 600 ? "tablet" : "phone"
    }
}
