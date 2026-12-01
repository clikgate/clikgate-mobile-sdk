import Foundation

/// When an overlay message shows.
final class MsgTrigger: @unchecked Sendable {
    enum Kind: Int, Sendable {
        case appOpen, screenView, goalReached, secondsOnScreen, linkOpen
        static let names = "app_open screen_view goal_reached seconds_on_screen link_open"
        init?(name: String) {
            guard let index = MsgWords.index(of: name, in: Self.names) else { return nil }
            self.init(rawValue: index)
        }
    }
    let kind: Kind
    var screen: String?
    var goalKey: String?
    var seconds: Int?
    init(kind: Kind) { self.kind = kind }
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
    let items: [MsgCondition]
    init(matchAll: Bool, items: [MsgCondition]) {
        self.matchAll = matchAll
        self.items = items
    }
}

/// One image of a message: its file for each screen density (1x, 2x, 3x).
final class MsgAssetInfo: @unchecked Sendable {
    var x1: MsgAssetRef?
    var x2: MsgAssetRef?
    var x3: MsgAssetRef?

    func set(_ ref: MsgAssetRef, scale: Int) {
        if scale == 1 { x1 = ref } else if scale == 2 { x2 = ref } else if scale == 3 { x3 = ref }
    }

    /// The file for a screen of `scale` (the exact density, else the nearest larger, else the largest).
    func ref(scale: Double) -> MsgAssetRef? {
        switch Int(max(1, min(3, scale.rounded(.up)))) {
        case 1: return x1 ?? x2 ?? x3
        case 2: return x2 ?? x3 ?? x1
        default: return x3 ?? x2 ?? x1
        }
    }
}

/// One message of the manifest, with its layout already parsed and checked. Its words, per-language images and
/// placeholder fallbacks are read from the message itself when they're needed, not copied.
final class MsgEntry: @unchecked Sendable {
    let id: String
    let version: Int
    let variant: String?
    let format: MsgFormat
    let layout: MsgLayout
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
    var assets: [String: MsgAssetInfo] = [:]
    var followOnOnly = false
    var isPreview = false

    init(id: String, version: Int, variant: String?, format: MsgFormat, layout: MsgLayout) {
        self.id = id
        self.version = version
        self.variant = variant
        self.format = format
        self.layout = layout
    }

    var ref: MsgRef { MsgRef(id: id, version: version, variant: variant, placeKey: placeKey, isPreview: isPreview) }

    /// The languages it has words in.
    var languages: [String] { Array((raw["translations"] as? [String: Any] ?? [:]).keys) }

    /// The words of one language version, by text id.
    func words(_ language: String) -> [String: String] { MsgManifest.strings((raw["translations"] as? [String: Any])?[language]) }

    /// The other image an asset id shows in one language, if it has one.
    func imageOverride(_ language: String?, _ assetId: String) -> String? {
        guard let language = language else { return nil }
        return ((raw["image_overrides"] as? [String: Any])?[language] as? [String: Any])?[assetId] as? String
    }

    /// The fallback words of the placeholders in one language.
    func fallbacks(_ language: String) -> [String: String] { MsgManifest.strings((raw["placeholder_fallbacks"] as? [String: Any])?[language]) }
}

final class MsgShowNow: @unchecked Sendable {
    let messageId: String
    let isPreview: Bool
    let honoursRules: Bool
    init(messageId: String, isPreview: Bool, honoursRules: Bool) {
        self.messageId = messageId
        self.isPreview = isPreview
        self.honoursRules = honoursRules
    }
}

final class MsgManifestSettings: @unchecked Sendable {
    var perDay = 1
    var perWeek = 3
    var overlaysPerSession = 1
    var quietScreens: [String] = []
    var quietWords: [String] = ["login", "pin", "otp", "password", "payment"]
    var textScaleCap = 1.3
    var rotatingPlaces: [String] = []
    var defaultLanguage: String?
    var linkHosts: [String] = []
    var allowedWebDomains: [String]?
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
    var mode: String?
    var refreshSeconds = 300
    var settings = MsgManifestSettings()
    var entries: [MsgEntry] = []
    var skipped: [(MsgRef, MsgSkipReason)] = []
    var links: [String: MsgLinkTarget] = [:]
    var values: [String: String] = [:]
    var showNow: MsgShowNow?
    var limitsResetAt: Date?
    /// The goals this person reached, when the manifest says (progress blocks, "hide when goal reached").
    var goalsDone: [String] = []

    var remoteState: MsgRemoteState { .from(active: active, reason: reason) }

    func entry(_ id: String) -> MsgEntry? { entries.first { $0.id == id } }

    static func parse(_ data: Data) throws -> MsgManifest {
        guard data.count <= 4 * 1024 * 1024,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw MsgSkipReason.invalidLayout }
        return try parse(object)
    }

    static func parse(_ object: [String: Any]) throws -> MsgManifest {
        let r = MsgReader(lenient: true)
        guard r.int(object, "schema_version") == MsgLimits.supportedSchemaVersion else { throw MsgSkipReason.schemaVersionUnsupported }
        let manifest = MsgManifest()
        manifest.active = r.bool(object, "active") == true
        manifest.reason = r.string(object, "reason")
        manifest.mode = r.string(object, "mode")
        if let seconds = r.int(object, "refresh_seconds") { manifest.refreshSeconds = min(3_600, max(60, seconds)) }
        guard manifest.active else { return manifest }
        manifest.settings = settings(r, r.object(object, "settings"))
        for (id, raw) in r.object(object, "links") ?? [:] {
            guard let link = raw as? [String: Any] else { continue }
            var target = MsgLinkTarget()
            let deep = r.object(link, "deep_link")
            target.path = r.string(deep, "path")
            for (name, value) in r.object(deep, "data") ?? [:] { target.data[name] = text(value) }
            target.webURL = r.string(link, "web_url")
            target.isActive = r.bool(link, "active") ?? true
            manifest.links[id] = target
        }
        manifest.values = strings(object["values"])
        let show = r.object(object, "show_now")
        if let id = r.string(show, "message_id") {
            manifest.showNow = MsgShowNow(messageId: id, isPreview: r.string(show, "mode") == "preview", honoursRules: r.bool(show, "honour_rules") == true)
        }
        manifest.limitsResetAt = r.date(object, "limits_reset_at")
        // The goals this person reached: `{goal key: when}` (a plain list of keys is read too)
        let reached = (object["goals_done"] as? [String: Any]).map { Array($0.keys) } ?? object["goals_done"] as? [String] ?? []
        manifest.goalsDone = reached.filter(MsgPattern.isTextId)
        for raw in (object["messages"] as? [Any] ?? []).prefix(200) {
            guard let message = raw as? [String: Any] else { continue }
            do {
                manifest.entries.append(try entry(message))
            } catch {
                let ref = MsgRef(id: message["id"] as? String ?? "", version: (message["version"] as? NSNumber)?.intValue,
                                 variant: message["variant"] as? String)
                manifest.skipped.append((ref, MsgSkipReason.from(error)))
            }
        }
        return manifest
    }

    private static func settings(_ r: MsgReader, _ json: [String: Any]?) -> MsgManifestSettings {
        let out = MsgManifestSettings()
        let limits = r.object(json, "limits")
        if let value = r.int(limits, "per_day") { out.perDay = max(0, value) }
        if let value = r.int(limits, "per_week") { out.perWeek = max(0, value) }
        if let value = r.int(limits, "overlays_per_session") { out.overlaysPerSession = max(0, value) }
        let quiet = r.object(json, "quiet")
        out.quietScreens = quiet?["screens"] as? [String] ?? []
        if let words = quiet?["words"] as? [String] { out.quietWords = words.map { $0.lowercased() } }
        if let cap = r.number(json, "text_scale_cap") { out.textScaleCap = min(1.3, max(1.15, cap)) }
        out.rotatingPlaces = json?["rotating_places"] as? [String] ?? []
        out.defaultLanguage = r.string(json, "default_language")
        if let policy = r.object(json, "action_policy") {
            out.linkHosts = (policy["link_hosts"] as? [String] ?? []).map { $0.lowercased() }
            if let domains = policy["allowed_web_domains"] as? [String] { out.allowedWebDomains = domains.map { $0.lowercased() } }
        }
        return out
    }

    /// One message. What names it and its layout are read strictly (the layout must parse with this SDK's schema
    /// version); the rest leniently.
    static func entry(_ message: [String: Any]) throws -> MsgEntry {
        let strict = MsgReader()
        guard let id = strict.string(message, "id"), MsgPattern.isId(id, prefix: "iam_"), let version = strict.int(message, "version"),
              let formatName = strict.string(message, "format"), let format = MsgFormat(name: formatName) else {
            throw MsgSkipReason.invalidLayout
        }
        let schema = strict.int(message, "schema_version") ?? 0
        try strict.finish()
        if schema > MsgLimits.supportedSchemaVersion { throw MsgSkipReason.schemaVersionUnsupported }
        let layout = try MsgLayoutParser.parse(message["content"], format: formatName)
        let r = MsgReader(lenient: true)
        let entry = MsgEntry(id: id, version: version, variant: r.string(message, "variant"), format: format, layout: layout)
        entry.placeKey = r.string(message, "place_key")
        entry.screen = r.string(message, "screen")
        let trigger = r.object(message, "trigger")
        if let name = r.string(trigger, "type") {
            guard let kind = MsgTrigger.Kind(name: name) else { throw MsgSkipReason.invalidLayout }
            let made = MsgTrigger(kind: kind)
            made.screen = r.string(trigger, "screen")
            made.goalKey = r.string(trigger, "goal_key")
            made.seconds = r.int(trigger, "seconds")
            entry.trigger = made
        }
        entry.goalReachedAt = r.date(message, "goal_reached_at")
        let priority = r.string(message, "priority")
        entry.priority = priority == "high" ? 2 : (priority == "low" ? 0 : 1)
        if let schedule = r.object(message, "schedule") {
            entry.schedule.startsAt = r.date(schedule, "starts_at")
            entry.schedule.endsAt = r.date(schedule, "ends_at")
            for day in schedule["days_of_week"] as? [NSNumber] ?? [] where (1...7).contains(day.intValue) { entry.schedule.days.append(day.intValue) }
            entry.schedule.hoursFrom = r.int(schedule, "hours_from")
            entry.schedule.hoursTo = r.int(schedule, "hours_to")
            entry.schedule.timeZone = r.string(schedule, "timezone").flatMap { TimeZone(identifier: $0) }
        }
        entry.startsLater = r.bool(message, "starts_later") == true
        let limits = r.object(message, "limits")
        entry.limits.maxPerPerson = r.int(limits, "max_per_person")
        entry.limits.stopAfterTap = r.bool(limits, "stop_after_tap") == true
        entry.limits.stopAfterGoal = r.bool(limits, "stop_after_goal") == true
        entry.limits.goalKey = r.string(limits, "goal_key")
        entry.limits.perDay = r.int(limits, "per_day")
        entry.limits.perWeek = r.int(limits, "per_week")
        if let conditions = r.object(message, "device_conditions") {
            var items: [MsgCondition] = []
            for raw in conditions["conditions"] as? [Any] ?? [] {
                guard let item = raw as? [String: Any], let type = item["type"] as? String else { continue }
                items.append(MsgCondition(type: type, op: item["op"] as? String, value: item["value"] as? String,
                                          values: item["values"] as? [String] ?? [], negate: item["negate"] as? Bool ?? false))
            }
            entry.conditions = items.isEmpty ? nil : MsgConditions(matchAll: r.string(conditions, "match") != "any", items: items)
        }
        entry.raw = message
        entry.defaultLanguage = r.string(message, "default_language") ?? "en"
        entry.hideIfUntranslated = r.string(message, "language_fallback") == "hide"
        entry.pidginFallsBackToEnglish = r.bool(message, "pcm_falls_back_to_english") == true
        for raw in message["assets"] as? [Any] ?? [] {
            guard let asset = raw as? [String: Any], let assetId = asset["asset_id"] as? String else { continue }
            let info = MsgAssetInfo()
            for (density, file) in r.object(asset, "variants") ?? [:] {
                guard let scale = MsgJSON.leadingNumber(density.replacingOccurrences(of: "x", with: ""), whole: true), let file = file as? [String: Any],
                      let sha = file["sha256"] as? String, let bytes = (file["bytes"] as? NSNumber)?.intValue,
                      let ref = MsgAssetRef(sha256: sha, bytes: bytes) else { continue }
                info.set(ref, scale: scale)
            }
            entry.assets[assetId] = info
        }
        entry.followOnOnly = r.bool(message, "follow_on_only") == true
        entry.isPreview = r.bool(message, "preview") == true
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
