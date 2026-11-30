import Foundation

/// When an overlay message shows.
struct MsgTrigger: Sendable {
    enum Kind: String, Sendable {
        case appOpen = "app_open", screenView = "screen_view", goalReached = "goal_reached"
        case secondsOnScreen = "seconds_on_screen", linkOpen = "link_open"
    }
    var kind: Kind
    var screen: String?
    var goalKey: String?
    var seconds: Int?
}

/// Start and end, and optional days and hours, in the organisation's time zone.
struct MsgSchedule: Sendable {
    var startsAt: Date?
    var endsAt: Date?
    /// 1 (Monday) to 7 (Sunday); empty: every day.
    var days: [Int] = []
    var hoursFrom: Int?
    var hoursTo: Int?
    var timeZone: TimeZone?
}

/// A message's own limits (the organisation's apply to what isn't set).
struct MsgEntryLimits: Sendable {
    var maxPerPerson: Int?
    var stopAfterTap = false
    var stopAfterGoal = false
    var goalKey: String?
    var perDay: Int?
    var perWeek: Int?
}

/// One condition the phone checks itself (app version, app language, phone language).
struct MsgCondition: Sendable {
    var type: String
    var op: String?
    var value: String?
    var values: [String] = []
    var negate = false
}

struct MsgConditions: Sendable {
    var matchAll = true
    var items: [MsgCondition] = []
}

/// One image of a message: its file for each screen density.
struct MsgAssetInfo: Sendable {
    var variants: [Int: MsgAssetRef] = [:]

    /// The file for a screen of `scale` (the exact density, else the nearest larger, else the largest).
    func ref(scale: Double) -> MsgAssetRef? {
        let wanted = Int(max(1, min(3, scale.rounded(.up))))
        if let exact = variants[wanted] { return exact }
        if let larger = variants.keys.filter({ $0 > wanted }).min() { return variants[larger] }
        return variants.keys.max().flatMap { variants[$0] }
    }
}

/// One message of the manifest, with its layout already parsed and checked.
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
    var translations: [String: [String: String]] = [:]
    var imageOverrides: [String: [String: String]] = [:]
    var defaultLanguage = "en"
    var hideIfUntranslated = false
    var pidginFallsBackToEnglish = false
    var placeholderFallbacks: [String: [String: String]] = [:]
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
}

struct MsgShowNow: Sendable {
    var messageId: String
    var isPreview: Bool
    var honoursRules: Bool
}

struct MsgManifestSettings: Sendable {
    var perDay = 1
    var perWeek = 3
    var overlaysPerSession = 1
    var quietScreens: Set<String> = []
    var quietWords: [String] = ["login", "pin", "otp", "password", "payment"]
    var textScaleCap = 1.3
    var rotatingPlaces: Set<String> = []
    var defaultLanguage: String?
    var linkHosts: Set<String> = []
    var allowedWebDomains: Set<String>?
}

/// A verified manifest, read.
///
/// The manifest's own fields are read leniently (a field this SDK doesn't know is left alone, a wrong value takes
/// its default); each message's layout is read strictly (``MsgLayoutParser``), and a message that fails is left
/// out with its reason while the rest of the manifest is used.
struct MsgManifest: Sendable {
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
    var goalsDone: Set<String> = []

    var remoteState: MsgRemoteState { .from(active: active, reason: reason) }

    func entry(_ id: String) -> MsgEntry? { entries.first { $0.id == id } }

    static func parse(_ data: Data) throws -> MsgManifest {
        guard data.count <= 4 * 1024 * 1024,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw MsgSkipReason.invalidLayout }
        return try parse(object)
    }

    static func parse(_ object: [String: Any]) throws -> MsgManifest {
        let json = MsgJSON(object)
        guard (try? json.int("schema_version")) == MsgLimits.supportedSchemaVersion else { throw MsgSkipReason.schemaVersionUnsupported }
        var manifest = MsgManifest()
        manifest.active = (try? json.bool("active")) == true
        manifest.reason = try? json.string("reason")
        manifest.mode = try? json.string("mode")
        if let seconds = try? json.int("refresh_seconds") { manifest.refreshSeconds = min(3_600, max(60, seconds)) }
        guard manifest.active else { return manifest }
        if let settings = try? json.dictionary("settings") { manifest.settings = Self.settings(settings) }
        if let links = try? json.dictionary("links") {
            for (id, raw) in links.object {
                guard let link = raw as? [String: Any] else { continue }
                let entry = MsgJSON(link)
                var target = MsgLinkTarget()
                if let deep = try? entry.dictionary("deep_link") {
                    target.path = try? deep.string("path")
                    if let data = try? deep.dictionary("data") {
                        for (name, value) in data.object { target.data[name] = Self.text(value) }
                    }
                }
                target.webURL = try? entry.string("web_url")
                target.isActive = (try? entry.bool("active")) ?? true
                manifest.links[id] = target
            }
        }
        manifest.values = Self.strings(object["values"])
        if let show = try? json.dictionary("show_now"), let id = try? show.string("message_id") {
            manifest.showNow = MsgShowNow(messageId: id, isPreview: (try? show.string("mode")) == "preview",
                                          honoursRules: (try? show.bool("honour_rules")) == true)
        }
        manifest.limitsResetAt = (try? json.string("limits_reset_at")).flatMap { $0 }.flatMap(MsgJSON.date)
        // The goals this person reached: `{goal key: when}` (a plain list of keys is read too)
        let reached = (object["goals_done"] as? [String: Any]).map { Array($0.keys) } ?? object["goals_done"] as? [String] ?? []
        manifest.goalsDone = Set(reached.filter(MsgPattern.isTextId))
        for raw in (object["messages"] as? [Any] ?? []).prefix(200) {
            guard let message = raw as? [String: Any] else { continue }
            let id = message["id"] as? String ?? ""
            let ref = MsgRef(id: id, version: (message["version"] as? NSNumber)?.intValue, variant: message["variant"] as? String)
            do {
                manifest.entries.append(try entry(message))
            } catch {
                manifest.skipped.append((ref, MsgSkipReason.from(error)))
            }
        }
        return manifest
    }

    private static func settings(_ json: MsgJSON) -> MsgManifestSettings {
        var out = MsgManifestSettings()
        if let limits = try? json.dictionary("limits") {
            if let value = try? limits.int("per_day") { out.perDay = max(0, value) }
            if let value = try? limits.int("per_week") { out.perWeek = max(0, value) }
            if let value = try? limits.int("overlays_per_session") { out.overlaysPerSession = max(0, value) }
        }
        if let quiet = try? json.dictionary("quiet") {
            out.quietScreens = Set(quiet.object["screens"] as? [String] ?? [])
            if let words = quiet.object["words"] as? [String] { out.quietWords = words.map { $0.lowercased() } }
        }
        if let cap = try? json.number("text_scale_cap") { out.textScaleCap = min(1.3, max(1.15, cap)) }
        out.rotatingPlaces = Set(json.object["rotating_places"] as? [String] ?? [])
        out.defaultLanguage = (try? json.string("default_language")).flatMap { $0 }
        if let policy = try? json.dictionary("action_policy") {
            out.linkHosts = Set((policy.object["link_hosts"] as? [String] ?? []).map { $0.lowercased() })
            if let domains = policy.object["allowed_web_domains"] as? [String] { out.allowedWebDomains = Set(domains.map { $0.lowercased() }) }
        }
        return out
    }

    /// One message, strictly: its layout must parse with this SDK's schema version.
    static func entry(_ message: [String: Any]) throws -> MsgEntry {
        let json = MsgJSON(message)
        guard let id = try json.string("id"), MsgPattern.isId(id, prefix: "iam_"), let version = try json.int("version"),
              let formatName = try json.string("format"), let format = MsgFormat(name: formatName) else {
            throw MsgSkipReason.invalidLayout
        }
        if let schema = try json.int("schema_version"), schema > MsgLimits.supportedSchemaVersion { throw MsgSkipReason.schemaVersionUnsupported }
        let layout = try MsgLayoutParser.parse(message["content"], format: formatName)
        let entry = MsgEntry(id: id, version: version, variant: try? json.string("variant"), format: format, layout: layout)
        entry.placeKey = try? json.string("place_key")
        entry.screen = try? json.string("screen")
        if let trigger = try? json.dictionary("trigger"), let name = try? trigger.string("type") {
            guard let kind = MsgTrigger.Kind(rawValue: name) else { throw MsgSkipReason.invalidLayout }
            entry.trigger = MsgTrigger(kind: kind, screen: try? trigger.string("screen"), goalKey: try? trigger.string("goal_key"),
                                       seconds: try? trigger.int("seconds"))
        }
        entry.goalReachedAt = (try? json.string("goal_reached_at")).flatMap { $0 }.flatMap(MsgJSON.date)
        entry.priority = ["high": 2, "low": 0][(try? json.string("priority")).flatMap { $0 } ?? ""] ?? 1
        if let schedule = try? json.dictionary("schedule") {
            entry.schedule.startsAt = (try? schedule.string("starts_at")).flatMap { $0 }.flatMap(MsgJSON.date)
            entry.schedule.endsAt = (try? schedule.string("ends_at")).flatMap { $0 }.flatMap(MsgJSON.date)
            for day in schedule.object["days_of_week"] as? [NSNumber] ?? [] where (1...7).contains(day.intValue) { entry.schedule.days.append(day.intValue) }
            entry.schedule.hoursFrom = try? schedule.int("hours_from")
            entry.schedule.hoursTo = try? schedule.int("hours_to")
            entry.schedule.timeZone = (try? schedule.string("timezone")).flatMap { $0 }.flatMap { TimeZone(identifier: $0) }
        }
        entry.startsLater = (try? json.bool("starts_later")) == true
        if let limits = try? json.dictionary("limits") {
            entry.limits.maxPerPerson = try? limits.int("max_per_person")
            entry.limits.stopAfterTap = (try? limits.bool("stop_after_tap")) == true
            entry.limits.stopAfterGoal = (try? limits.bool("stop_after_goal")) == true
            entry.limits.goalKey = try? limits.string("goal_key")
            entry.limits.perDay = try? limits.int("per_day")
            entry.limits.perWeek = try? limits.int("per_week")
        }
        if let conditions = try? json.dictionary("device_conditions") {
            var out = MsgConditions(matchAll: (try? conditions.string("match")) != "any")
            for raw in conditions.object["conditions"] as? [Any] ?? [] {
                guard let item = raw as? [String: Any], let type = item["type"] as? String else { continue }
                out.items.append(MsgCondition(type: type, op: item["op"] as? String, value: item["value"] as? String,
                                              values: item["values"] as? [String] ?? [], negate: item["negate"] as? Bool ?? false))
            }
            entry.conditions = out.items.isEmpty ? nil : out
        }
        for (language, words) in (message["translations"] as? [String: Any] ?? [:]) { entry.translations[language] = strings(words) }
        for (language, map) in (message["image_overrides"] as? [String: Any] ?? [:]) { entry.imageOverrides[language] = strings(map) }
        for (language, map) in (message["placeholder_fallbacks"] as? [String: Any] ?? [:]) { entry.placeholderFallbacks[language] = strings(map) }
        entry.defaultLanguage = (try? json.string("default_language")).flatMap { $0 } ?? "en"
        entry.hideIfUntranslated = (try? json.string("language_fallback")) == "hide"
        entry.pidginFallsBackToEnglish = (try? json.bool("pcm_falls_back_to_english")) == true
        for raw in message["assets"] as? [Any] ?? [] {
            guard let asset = raw as? [String: Any], let assetId = asset["asset_id"] as? String else { continue }
            var info = MsgAssetInfo()
            for (density, file) in asset["variants"] as? [String: Any] ?? [:] {
                guard let scale = Int(density.replacingOccurrences(of: "x", with: "")), let file = file as? [String: Any],
                      let sha = file["sha256"] as? String, let bytes = (file["bytes"] as? NSNumber)?.intValue,
                      let ref = MsgAssetRef(sha256: sha, bytes: bytes) else { continue }
                info.variants[scale] = ref
            }
            entry.assets[assetId] = info
        }
        entry.followOnOnly = (try? json.bool("follow_on_only")) == true
        entry.isPreview = (try? json.bool("preview")) == true
        return entry
    }

    private static func strings(_ any: Any?) -> [String: String] {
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
