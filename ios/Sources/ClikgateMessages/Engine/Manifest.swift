import Foundation

/// Messages in a list of their own (no bridging checks when one is read).
typealias MsgEntries = ContiguousArray<MsgEntry>

/// When an overlay message shows.
final class MsgTrigger: @unchecked Sendable {
    /// The kinds, numbered in the order of ``kindNames``.
    static let appOpen = 0, screenView = 1, goalReached = 2, secondsOnScreen = 3, linkOpen = 4
    static let kindNames = "app_open screen_view goal_reached seconds_on_screen link_open"
    let kind: Int
    var screen: String?
    var goalKey: String?
    var seconds: Int?
    init(kind: Int) { self.kind = kind }
}

/// Start and end, and optional days and hours, in the organisation's time zone.
final class MsgSchedule: @unchecked Sendable {
    var startsAt: Date?
    var endsAt: Date?
    /// 1 (Monday) to 7 (Sunday); empty: every day.
    var days: [Int] = []
    var hoursFrom: Int?
    var hoursTo: Int?
    var timeZone: TimeZone?
}

/// A message's own limits (the organisation's apply to what isn't set).
final class MsgEntryLimits: @unchecked Sendable {
    var maxPerPerson: Int?
    var stopAfterTap = false
    var stopAfterGoal = false
    var goalKey: String?
    var perDay: Int?
    var perWeek: Int?
}

/// One condition the phone checks itself (app version, app language, phone language).
final class MsgCondition: @unchecked Sendable {
    let type: String
    var op: String?
    var value: String?
    var values: [String] = []
    var negate = false
    init(type: String, op: String? = nil, value: String? = nil, values: [String] = [], negate: Bool = false) {
        self.type = type
        self.op = op
        self.value = value
        self.values = values
        self.negate = negate
    }
}

final class MsgConditions: @unchecked Sendable {
    let matchAll: Bool
    let items: ContiguousArray<MsgCondition>
    init(matchAll: Bool, items: ContiguousArray<MsgCondition>) {
        self.matchAll = matchAll
        self.items = items
    }
}

/// One message of the manifest, with its layout already parsed and checked. Its words, its images' files,
/// per-language images and placeholder fallbacks are read from the message itself when they're needed, not copied.
final class MsgEntry: @unchecked Sendable {
    let id: String
    let version: Int
    let variant: String?
    let format: MsgFormat
    let layout: MsgLayout
    /// The app's own values the message's words may show (the names it was signed with).
    var local = MsgLocalNames()
    /// A story's own layout (its label, picture and parts); nil for any other message.
    var story: MsgStoryLayout?
    var placeKey: String?
    var screen: String?
    var trigger: MsgTrigger?
    var goalReachedAt: Date?
    /// High 2, normal 1, low 0.
    var priority = 1
    var schedule = MsgSchedule()
    var startsLater = false
    var limits = MsgEntryLimits()
    var conditions: MsgConditions?
    /// The message as the manifest sent it.
    var raw: [String: Any] = [:]
    var defaultLanguage = "en"
    var hideIfUntranslated = false
    var pidginFallsBackToEnglish = false
    var followOnOnly = false
    var isPreview = false
    /// The signed start and end. Before the one and from the other on the message is never shown, whatever else
    /// says so (its schedule, a button that opens it).
    var notBefore: Date?
    var notAfter: Date?
    /// What the dashboard knows a preview's content by (64 hexadecimal characters; only a preview has one). It goes
    /// back with a test phone's picture of the preview, unchanged.
    var fingerprint: String?
    /// What tells this message from another one with its id: one number of its version, its variant and whether
    /// it is a preview (for comparing within one launch: it is not the same number in the next). A rotating
    /// place's carousel has the one of all its members.
    var stamp = 0

    init(id: String, version: Int, variant: String?, format: MsgFormat, layout: MsgLayout) {
        self.id = id
        self.version = version
        self.variant = variant
        self.format = format
        self.layout = layout
    }

    /// (A story shows over the screen, like a pop-up: its circles' place isn't its own)
    var ref: MsgRef {
        let ref = MsgRef(id: id, version: version, variant: variant, placeKey: story == nil ? placeKey : nil, isPreview: isPreview)
        ref.grant = grant
        return ref
    }

    /// The flow grant it came with, when a flow granted it to this person.
    var grant: String?

    /// What this person's views, taps and answers of it are counted under: the message, or the grant it came with.
    var counted: String { id + (grant ?? "") }

    /// The languages it has words in.
    var languages: [String] {
        var out: [String] = []
        for (language, _) in raw.at("translations") as? [String: Any] ?? [:] { out.append(language) }
        return out
    }

    /// The words of one language version, by text id.
    func words(_ language: String) -> [String: String] { MsgManifest.strings(part("translations", language)) }

    /// The other image an asset id shows in one language, if it has one.
    func imageOverride(_ language: String?, _ assetId: String) -> String? {
        guard let language = language else { return nil }
        return part("image_overrides", language)?[assetId] as? String
    }

    /// The file of image `assetId` for a screen of `scale`: the one of that density (1x, 2x or 3x), else the
    /// nearest larger, else the largest. Its checksum and size are the ones signed with the message, and come from
    /// nowhere else.
    func asset(_ assetId: String, scale: Double) -> MsgAssetRef? {
        let r = MsgReader(lenient: true), variants = r.object(part("assets", assetId), "variants")
        let wanted = Int(max(1, min(3, scale.rounded(.up))))
        // The density asked for, then 2x, 3x, 1x
        for step in 0..<4 {
            let file = r.object(variants, String(step == 0 ? wanted : step % 3 + 1) + "x")
            if let sha = r.string(file, "sha256"), let bytes = r.int(file, "bytes"), let ref = MsgAssetRef(sha256: sha, bytes: bytes) { return ref }
        }
        return nil
    }

    /// One part of a map in the message: a language's (`translations`, `image_overrides`) or an image's (`assets`).
    @inline(never)
    private func part(_ name: String, _ key: String) -> [String: Any]? {
        (raw[name] as? [String: Any])?[key] as? [String: Any]
    }
}

final class MsgManifestSettings: @unchecked Sendable {
    var perDay = 1
    var perWeek = 3
    var overlaysPerSession = 1
    /// When the signed settings these are from end (Unix seconds); never, when they aren't from signed settings.
    /// From then on the built-in limits and quiet words count, whatever these say.
    var signedEnd = Double.infinity
    var quietScreens: [String] = []
    var quietWords: [String] = ["login", "pin", "otp", "password", "payment"]
    var textScaleCap = 1.3
    var rotatingPlaces: [String] = []
    var defaultLanguage: String?
    var allowedWebDomains: [String]?
    /// The most characters of a value the app gives that are shown (1 to 60).
    var variableMaxLength = MsgLocalValues.maxCharacters
}

/// A verified manifest, read.
///
/// The manifest's own fields are read leniently (a field this SDK doesn't know is left alone, a wrong value takes
/// its default); each message's layout is read strictly (``MsgLayoutParser``), and a message that fails is left
/// out with its reason while the rest of the manifest is used.
///
/// A reference type: read once and never changed afterwards.
final class MsgManifest: @unchecked Sendable {
    var active = false
    var reason: String?
    var settings = MsgManifestSettings()
    var entries = MsgEntries()
    var skipped: [(MsgRef, MsgSkipReason)] = []
    var values: [String: String] = [:]
    /// The message the dashboard asked this phone to show now, and whether its limits and schedule still count
    /// (a paired test phone only).
    var showNow: String?
    var showNowHonoursRules = false
    var limitsResetAt: Date?
    /// One of its notices revoked a key that this phone didn't know as revoked: what is on screen from an earlier
    /// manifest may be what that key signed.
    var revokes = false
    /// The goals this person reached, when the manifest says (progress blocks, "hide when goal reached").
    var goalsDone: [String] = []

    var remoteState: MsgRemoteState { .from(active: active, reason: reason) }

    func entry(_ id: String) -> MsgEntry? {
        for entry in entries where entry.id == id { return entry }
        return nil
    }

    /// What its actions are checked against, with the app's schemes and custom action keys.
    func policy(schemes: [String], customKeys: [String]) -> MsgActionPolicy {
        var ids: [String] = []
        for entry in entries { ids.append(entry.id) }
        return MsgActionPolicy(appSchemes: schemes, allowedWebDomains: settings.allowedWebDomains,
                               customKeys: customKeys, messageIds: ids)
    }

    /// Reads a manifest. Nothing in it is trusted for what a message says or does: each message is used only when
    /// `signing` finds the organisation's own signature on it, and then everything about it comes from its signed
    /// text. The manifest itself says which messages there are for this phone, how often they may show, the
    /// organisation's settings and off switches, and this person's values. `stored`: one this phone kept, read back.
    static func parse(_ data: Data, signing: MsgSigning, now: Date = Date(), stored: Bool = false) throws -> MsgManifest {
        guard data.count <= 4 * 1024 * 1024,
              let object = MsgFile.object(data) else { throw MsgSkipReason.invalidLayout }
        let r = MsgReader(lenient: true)
        guard r.int(object, "schema_version") == MsgLimits.manifestSchemaVersion else { throw MsgSkipReason.schemaVersionUnsupported }
        // A manifest lists at most 200 messages: one with more is refused whole, and the last one stays
        var messages = r.list(object, "messages") ?? []
        guard messages.count <= 200 else { throw MsgSkipReason.limitExceeded }
        // (The guidance add-on's entries come after the manifest's own, as far as there is room)
        for entry in MsgDoor.entries() where messages.count < 200 { messages.append(entry) }
        let manifest = MsgManifest()
        manifest.active = r.bool(object, "active") == true
        manifest.reason = r.string(object, "reason")
        // The organisation's revoked keys first: a message signed only by one of them is not used. Then the
        // messages it withdrew: none of them is used either, whatever the manifest lists
        for kind in 1...2 {
            for raw in r.list(object, kind == 1 ? "revocations" : "withdrawals") ?? [] {
                if signing.check(raw as? [String: Any], showNow: nil, now: now, stored: stored, notice: kind).failure == -2 { manifest.revokes = true }
            }
        }
        guard manifest.active else { return manifest }
        // The organisation's signed settings, after the revocations and the withdrawals and before the messages:
        // the ones that arrive when they count, else the ones this phone holds when they still do
        let listed = r.object(object, "signed_settings")
        var signed = signing.check(listed, showNow: nil, now: now, stored: stored || listed == nil, notice: 3).signed
        if signed == nil, listed != nil { signed = signing.check(nil, showNow: nil, now: now, stored: true, notice: 3).signed }
        // (A phone that never accepted any takes the unsigned limits)
        if signed == nil, !signing.settingsSeen { signed = [:] }
        manifest.settings = settings(r, r.object(object, "settings"), signed)
        // This person's values, each only as far as it has its placeholder's shape
        manifest.values = MsgActionSafety.accepted(object.at("values"))
        // What the dashboard asks of a phone it is paired with, and of no other. With a test key: to show any
        // message of the manifest now, and to start its limits again. With a live key (the store's app): only to
        // show a preview, which the organisation signed for that very phone (below). It asks for now: what a
        // manifest this phone kept asked for is over
        let show = r.object(object, "show_now"), pairing = signing.pairing
        if pairing > 0, !stored, let id = r.string(show, "message_id") {
            manifest.showNow = id
            manifest.showNowHonoursRules = r.bool(show, "honour_rules") == true
        }
        if pairing > 1 { manifest.limitsResetAt = r.date(object, "limits_reset_at") }
        // The goals this person reached: `{goal key: when}` (a plain list of keys is read too)
        var reached = texts(object.at("goals_done"))
        for (key, _) in r.object(object, "goals_done") ?? [:] { reached.append(key) }
        for key in reached where MsgPattern.isTextId(key) { manifest.goalsDone.append(key) }
        for raw in messages {
            let listed = raw as? [String: Any]
            let (signed, failure) = signing.check(listed, showNow: manifest.showNow, now: now, stored: stored)
            do {
                try MsgFault.hit(.signature)
                guard let signed = signed else { throw MsgSkipReason.signatureInvalid }
                // One entry for an id (the API lists a message once, a preview in the place of its published
                // message): a second one is left out, so that nothing found by its id can be the other one
                let made = try entry(signed, listed)
                made.local.limit = manifest.settings.variableMaxLength
                if manifest.entry(made.id) == nil { manifest.entries.append(made) }
            } catch {
                guard let listed = listed, failure >= 0 else { continue }
                let ref = MsgRef(id: r.string(listed, "id") ?? "", version: r.int(listed, "version"), variant: r.string(listed, "variant"))
                // Which part of the signature check failed; or which block isn't drawn here
                ref.detail = signed == nil ? MsgWords.word(failure, in: MsgSigning.details) : MsgBlockHost.missing((signed?["message"] as? [String: Any])?["content"])
                manifest.skipped.append((ref, MsgSkipReason.from(error)))
            }
        }
        if pairing < 2, manifest.entry(manifest.showNow ?? "")?.isPreview != true { manifest.showNow = nil }
        return manifest
    }

    /// The strings of a JSON list (anything else in it is left out), lowercased when `lower`.
    @inline(never)
    static func texts(_ any: Any?, lower: Bool = false) -> [String] {
        var out: [String] = []
        for item in any as? [Any] ?? [] {
            if let text = item as? String { out.append(lower ? text.lowercased() : text) }
        }
        return out
    }

    /// The settings in force. `signed`: the organisation's signed settings when the phone has ones that count now;
    /// nothing in it when the phone never accepted any; nil when it did and none count now. The limits and the
    /// switch of the built-in quiet words are the signed ones. Without them, a phone that once had signed settings
    /// keeps the built-in limits (1 a day, 3 a week, 1 pop-up in a session), and a phone that never did takes the
    /// unsigned limits, each at least 1 and no more than the most the dashboard allows. The quiet screens and the
    /// web domains are the unsigned ones.
    private static func settings(_ r: MsgReader, _ json: [String: Any]?, _ signed: [String: Any]?) -> MsgManifestSettings {
        let out = MsgManifestSettings()
        let own = r.object(signed, "settings"), limits = r.object(signed?.isEmpty == true ? json : own, "limits")
        if let value = r.int(limits, "per_day") { out.perDay = min(50, max(1, value)) }
        if let value = r.int(limits, "per_week") { out.perWeek = min(200, max(1, value)) }
        if let value = r.int(limits, "overlays_per_session") { out.overlaysPerSession = min(5, max(1, value)) }
        if let end = r.number(signed, "not_after") { out.signedEnd = end }
        let quiet = r.object(json, "quiet"), signedQuiet = r.object(own, "quiet")
        out.quietScreens = texts(quiet?.at("screens"))
        // The built-in words always count, unless signed settings turn them off: unsigned words add to them and
        // can't take one away. With signed settings the words on top are the signed ones
        if r.bool(signedQuiet, "defaults") == false { out.quietWords = [] }
        out.quietWords += texts((signedQuiet ?? quiet)?.at("words"), lower: true)
        if let cap = r.number(json, "text_scale_cap") { out.textScaleCap = min(1.3, max(1.15, cap)) }
        out.rotatingPlaces = texts(json?.at("rotating_places"))
        out.defaultLanguage = r.string(json, "default_language")
        let policy = r.object(json, "action_policy")
        if let domains = r.list(policy, "allowed_web_domains") { out.allowedWebDomains = texts(domains, lower: true) }
        if let most = r.int(json, "variable_max_length") { out.variableMaxLength = min(MsgLocalValues.maxCharacters, max(1, most)) }
        return out
    }

    /// One message, from its signed text (`signed`, as ``MsgSigning/check(_:showNow:now:stored:notice:)`` answered it):
    /// what it is, says, shows and does all comes from there. From beside it (`listed`, the manifest's own entry)
    /// comes only what Clikgate decides at delivery: priority, limits, the phone's conditions, when a goal was
    /// reached. What names the message and its layout are read strictly (the layout must parse with this SDK's
    /// schema version); the rest leniently.
    static func entry(_ checked: [String: Any], _ listed: [String: Any]?) throws -> MsgEntry {
        let signed = MsgDoor.turned(checked)
        // First of all, a block this app doesn't draw: nothing of the message is shown, and the block is named
        if MsgBlockHost.missing((signed["message"] as? [String: Any])?["content"]) != nil { throw MsgSkipReason.blockNotDrawn }
        let strict = MsgReader()
        guard let message = strict.object(signed, "message"), let id = strict.string(signed, "message_id"), MsgPattern.isId(id, prefix: "iam_"),
              let version = strict.int(signed, "version"), let formatName = strict.string(message, "format"),
              // A story's parts are full-screen layouts: it is read as one of its own kind below
              let format = formatName == "story" ? MsgFormat.fullScreen : MsgFormat(name: formatName) else {
            throw MsgSkipReason.invalidLayout
        }
        let schema = strict.int(message, "schema_version") ?? 0
        try strict.finish()
        if schema > MsgLimits.supportedSchemaVersion { throw MsgSkipReason.schemaVersionUnsupported }
        var story: MsgStoryLayout?
        let layout: MsgLayout
        if formatName == "story" {
            // Every part, word, button and picture of a story is in this one signed message
            let read = try MsgStoryParser.read(message.at("content"))
            story = read.0
            layout = read.1
        } else {
            layout = try MsgLayoutParser.parse(message.at("content"), format: formatName)
        }
        let r = MsgReader(lenient: true)
        // Where its Clikgate links lead: as signed with it, and from nowhere else
        let links = r.object(message, "links")
        for spec in layout.actions { spec.resolve(links) }
        for spec in layout.taps { spec.resolve(links) }
        let entry = MsgEntry(id: id, version: version, variant: r.string(signed, "variant"), format: format, layout: layout)
        entry.story = story
        // The app's own values its words may show: the names it was signed with, and their fallbacks
        MsgVariables.localNames(r.object(message, "variables"), limit: MsgLocalValues.maxCharacters, into: &entry.local)
        entry.placeKey = r.string(message, "place_key")
        entry.screen = r.string(message, "screen")
        let trigger = r.object(message, "trigger")
        if let name = r.string(trigger, "type") {
            guard let kind = MsgWords.index(of: name, in: MsgTrigger.kindNames) else { throw MsgSkipReason.invalidLayout }
            let made = MsgTrigger(kind: kind)
            made.screen = r.string(trigger, "screen")
            made.goalKey = r.string(trigger, "goal_key")
            made.seconds = r.int(trigger, "seconds")
            entry.trigger = made
        }
        entry.goalReachedAt = r.date(listed, "goal_reached_at")
        let priority = r.string(listed, "priority")
        entry.priority = priority == "high" ? 2 : (priority == "low" ? 0 : 1)
        let schedule = MsgSchedule(), when = r.object(message, "schedule")
        schedule.startsAt = r.date(when, "starts_at")
        schedule.endsAt = r.date(when, "ends_at")
        for day in r.list(when, "days_of_week") ?? [] {
            if let day = MsgJSON.number(day), day >= 1, day <= 7 { schedule.days.append(Int(day)) }
        }
        schedule.hoursFrom = r.int(when, "hours_from")
        schedule.hoursTo = r.int(when, "hours_to")
        if let zone = r.string(when, "timezone") { schedule.timeZone = TimeZone(identifier: zone) }
        entry.schedule = schedule
        entry.startsLater = r.bool(listed, "starts_later") == true
        let limits = MsgEntryLimits(), given = r.object(listed, "limits")
        limits.maxPerPerson = r.int(given, "max_per_person")
        limits.stopAfterTap = r.bool(given, "stop_after_tap") == true
        limits.stopAfterGoal = r.bool(given, "stop_after_goal") == true
        limits.goalKey = r.string(given, "goal_key")
        // (A limit of its own that isn't positive is none)
        if let most = r.int(given, "per_day"), most > 0 { limits.perDay = most }
        if let most = r.int(given, "per_week"), most > 0 { limits.perWeek = most }
        entry.limits = limits
        let conditions = r.object(listed, "device_conditions")
        var items = ContiguousArray<MsgCondition>()
        for raw in r.list(conditions, "conditions") ?? [] {
            let item = raw as? [String: Any]
            guard let type = r.string(item, "type") else { continue }
            items.append(MsgCondition(type: type, op: r.string(item, "op"), value: r.string(item, "value"), values: texts(item?.at("values")),
                                      negate: r.bool(item, "negate") == true))
        }
        if !items.isEmpty { entry.conditions = MsgConditions(matchAll: r.string(conditions, "match") != "any", items: items) }
        entry.raw = message
        entry.defaultLanguage = r.string(message, "default_language") ?? "en"
        entry.hideIfUntranslated = r.string(message, "language_fallback") == "hide"
        entry.pidginFallsBackToEnglish = r.bool(message, "pcm_falls_back_to_english") == true
        entry.followOnOnly = r.bool(listed, "follow_on_only") == true
        if let fingerprint = r.string(listed, "fingerprint"), MsgPattern.isSha256(fingerprint) { entry.fingerprint = fingerprint }
        // A preview is the message that names the one phone it is for (a published message says `false`)
        entry.isPreview = r.object(signed, "preview") != nil
        if let start = r.number(signed, "not_before") { entry.notBefore = Date(timeIntervalSince1970: start) }
        if let end = r.number(signed, "not_after") { entry.notAfter = Date(timeIntervalSince1970: end) }
        // A message a flow granted this person: until the grant ends, and counted for that grant
        let grant = r.object(listed, "grant")
        entry.grant = r.string(grant, "id")
        if let until = r.date(grant, "ends_at"), until < entry.notAfter ?? until.addingTimeInterval(1) { entry.notAfter = until }
        entry.stamp = (version &* 2 &+ (entry.isPreview ? 1 : 0)) ^ (entry.variant ?? "").hashValue
        return entry
    }

    static func strings(_ any: Any?) -> [String: String] {
        var out: [String: String] = [:]
        for (key, value) in any as? [String: Any] ?? [:] {
            if let text = text(value) { out[key] = text }
        }
        return out
    }

    private static func text(_ value: Any) -> String? {
        if let text = value as? String { return text }
        if let number = value as? NSNumber, !MsgJSON.isBool(number) { return number.stringValue }
        return nil
    }
}
