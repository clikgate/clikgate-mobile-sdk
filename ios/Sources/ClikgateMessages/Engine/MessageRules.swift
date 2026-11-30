import Foundation

/// The rules the phone applies itself: schedule, the audience's phone conditions, quiet screens, priority. The
/// server already chose the messages this phone qualifies for; these are what only the phone knows now.
enum MsgRules {
    /// Inside the start and end, and on an allowed day and hour in the schedule's time zone.
    static func scheduleAllows(_ schedule: MsgSchedule, now: Date) -> Bool {
        if let start = schedule.startsAt, now < start { return false }
        if let end = schedule.endsAt, now >= end { return false }
        guard !schedule.days.isEmpty || schedule.hoursFrom != nil || schedule.hoursTo != nil else { return true }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = schedule.timeZone ?? .current
        let parts = calendar.dateComponents([.weekday, .hour], from: now)
        if !schedule.days.isEmpty, let weekday = parts.weekday {
            // Calendar: 1 is Sunday. Schedule: 1 is Monday, 7 is Sunday
            let day = weekday == 1 ? 7 : weekday - 1
            if !schedule.days.contains(day) { return false }
        }
        if let hour = parts.hour {
            let from = schedule.hoursFrom ?? 0, to = schedule.hoursTo ?? 24
            let inside = from <= to ? (hour >= from && hour < to) : (hour >= from || hour < to)
            if !inside { return false }
        }
        return true
    }

    /// The audience's conditions the phone checks: app version, app language, phone language.
    static func conditionsAllow(_ conditions: MsgConditions?, appVersion: String?, appLanguage: String, phoneLanguage: String) -> Bool {
        guard let conditions = conditions, !conditions.items.isEmpty else { return true }
        let results = conditions.items.map { condition -> Bool in
            let hit: Bool
            switch condition.type {
            case "app_version":
                guard let mine = appVersion, let value = condition.value else { return false }
                let order = compareVersions(mine, value)
                switch condition.op {
                case "gte": hit = order >= 0
                case "lte": hit = order <= 0
                default: hit = order == 0
                }
            case "app_language": hit = languageMatches(appLanguage, condition.values)
            case "phone_language": hit = languageMatches(phoneLanguage, condition.values)
            default: return false
            }
            return condition.negate ? !hit : hit
        }
        return conditions.matchAll ? results.allSatisfy { $0 } : results.contains(true)
    }

    /// `yo` matches `yo` and `yo-NG`; `en-NG` matches only `en-NG`.
    static func languageMatches(_ code: String, _ values: [String]) -> Bool {
        let mine = (MsgLanguages.normalize(code) ?? code).lowercased()
        return values.contains { value in
            let wanted = (MsgLanguages.normalize(value) ?? value).lowercased()
            return wanted == mine || (!wanted.contains("-") && wanted == MsgLanguages.base(mine))
        }
    }

    /// Negative, zero or positive, comparing dotted numbers (`3.4` equals `3.4.0`).
    static func compareVersions(_ a: String, _ b: String) -> Int {
        func numbers(_ text: String) -> [Int] {
            text.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
        }
        let left = numbers(a), right = numbers(b)
        for index in 0..<max(left.count, right.count) {
            let l = index < left.count ? left[index] : 0, r = index < right.count ? right[index] : 0
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }

    /// No bottom sheet, dialog or full-screen message on a quiet screen: one the organisation listed, or one whose
    /// name contains one of the quiet words.
    static func isQuiet(_ screen: String?, settings: MsgManifestSettings) -> Bool {
        guard let screen = screen else { return false }
        if settings.quietScreens.contains(screen) { return true }
        let lowered = screen.lowercased()
        return settings.quietWords.contains { !$0.isEmpty && lowered.contains($0) }
    }

    /// The message to show among `candidates`: the highest priority, then the one shown least to this person,
    /// then the lowest id (so every phone decides the same way).
    static func pick(_ candidates: [MsgEntry], shown: (String) -> Int) -> MsgEntry? {
        candidates.min { a, b in
            if a.priority != b.priority { return a.priority > b.priority }
            let left = shown(a.id), right = shown(b.id)
            if left != right { return left < right }
            return a.id < b.id
        }
    }

    /// A carousel's slides as they are now: the ones inside their dates and not hidden by a reached goal, and only
    /// those whose images are ready. Nil when none is left. The layout's image list follows the slides kept.
    static func slides(of layout: MsgLayout, now: Date, goalsDone: Set<String>, ready: (String) -> Bool) -> MsgLayout? {
        guard layout.format == .inlineCarousel else { return layout }
        var slides: [MsgSlide] = []
        var images: [String] = []
        for slide in layout.slides {
            if let start = slide.startsAt, now < start { continue }
            if let end = slide.endsAt, now >= end { continue }
            if let goal = slide.hideWhenGoal, goalsDone.contains(goal) { continue }
            var own: [String] = []
            assetIds(slide.root, into: &own)
            assetIds(slide.darkRoot, into: &own)
            guard own.allSatisfy(ready) else { continue }
            slides.append(slide)
            for id in own where !images.contains(id) { images.append(id) }
        }
        return slides.isEmpty ? nil : layout.keeping(slides, assetIds: images)
    }

    /// Every image a block tree shows (image blocks and image backgrounds), each once.
    static func assetIds(_ block: MsgBlock?, into out: inout [String]) {
        guard let block = block else { return }
        if let id = block.assetId, !out.contains(id) { out.append(id) }
        if case .image(let id)? = block.style.background, !out.contains(id) { out.append(id) }
        for child in block.children { assetIds(child, into: &out) }
    }
}

/// What this person has seen, kept on the phone so the limits hold across launches: when each message was
/// viewed, which were tapped, which goal moments were already used as triggers. Nothing personal: message ids
/// and times only. Thread-safe; the file is read and written on the work queue.
final class MsgLedger: @unchecked Sendable {
    private let file: URL?
    private let lock = NSLock()
    private var views: [String: [Double]] = [:]
    private var tapped = Set<String>()
    private var goalMoments: [String: Double] = [:]
    private var arrivalClick: String?
    private var resetAt: Double = 0
    private var overlaysThisSession = 0
    private var shownThisSession = Set<String>()
    private var loaded = false

    init(file: URL?) { self.file = file }

    /// Reads the file once. Work queue.
    func load() {
        lock.lock(); defer { lock.unlock() }
        guard !loaded else { return }
        loaded = true
        guard let file = file, let data = try? Data(contentsOf: file),
              let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        views = (saved["views"] as? [String: [Double]]) ?? [:]
        tapped = Set((saved["tapped"] as? [String]) ?? [])
        goalMoments = (saved["goals"] as? [String: Double]) ?? [:]
        arrivalClick = saved["arrival"] as? String
        resetAt = (saved["reset_at"] as? Double) ?? 0
    }

    /// Writes the file. Work queue.
    func save() {
        lock.lock()
        let body: [String: Any] = ["views": views, "tapped": Array(tapped), "goals": goalMoments, "arrival": arrivalClick ?? NSNull(),
                                   "reset_at": resetAt]
        lock.unlock()
        guard let file = file, let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    func recordView(_ id: String, at date: Date) {
        lock.lock(); defer { lock.unlock() }
        var times = views[id] ?? []
        times.append(date.timeIntervalSince1970)
        views[id] = Array(times.suffix(1_000))
    }

    func recordTap(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        tapped.insert(id)
    }

    /// An overlay was shown in this session (one counts against the per-session limit).
    func recordOverlay() {
        lock.lock(); defer { lock.unlock() }
        overlaysThisSession += 1
    }

    /// The app came back after a long time away: a new session (its own pop-up message allowance).
    func newSession() {
        lock.lock(); defer { lock.unlock() }
        overlaysThisSession = 0
        shownThisSession.removeAll()
    }

    func markShown(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        shownThisSession.insert(id)
    }

    func wasShownThisSession(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return shownThisSession.contains(id)
    }

    var overlaysShown: Int {
        lock.lock(); defer { lock.unlock() }
        return overlaysThisSession
    }

    /// Views of `id` since the limits were last reset.
    func viewCount(_ id: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return (views[id] ?? []).filter { $0 >= resetAt }.count
    }

    /// Views of every message in the last `seconds`.
    func viewsOfAll(within seconds: Double, now: Date) -> Int {
        lock.lock(); defer { lock.unlock() }
        let since = max(resetAt, now.timeIntervalSince1970 - seconds)
        return views.values.reduce(0) { $0 + $1.filter { $0 >= since }.count }
    }

    func wasTapped(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return tapped.contains(id)
    }

    /// The "reset limits for this device" moment the dashboard set; views and taps before it no longer count.
    func reset(at date: Date) {
        lock.lock(); defer { lock.unlock() }
        let at = date.timeIntervalSince1970
        guard at > resetAt else { return }
        resetAt = at
        tapped.removeAll()
        overlaysThisSession = 0
        shownThisSession.removeAll()
    }

    /// True the first time a goal moment is seen for a message (each moment triggers once).
    func takeGoalMoment(_ id: String, at date: Date) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let at = date.timeIntervalSince1970
        guard (goalMoments[id] ?? 0) < at else { return false }
        goalMoments[id] = at
        return true
    }

    /// True the first time a click id is seen (each link open asks once).
    func takeArrival(_ clickId: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard arrivalClick != clickId else { return false }
        arrivalClick = clickId
        return true
    }

    /// Why `entry` may not start showing now, or nil when it may. `inSession`: it is already showing in this
    /// session (an inline message coming back to a screen isn't a new showing).
    func block(_ entry: MsgEntry, settings: MsgManifestSettings, now: Date, overlay: Bool) -> String? {
        if entry.limits.stopAfterTap, wasTapped(entry.id) { return "tapped_before" }
        if let most = entry.limits.maxPerPerson, viewCount(entry.id) >= most { return "limit_reached" }
        if wasShownThisSession(entry.id), !overlay { return nil }
        let perDay = entry.limits.perDay ?? settings.perDay, perWeek = entry.limits.perWeek ?? settings.perWeek
        if viewsOfAll(within: 86_400, now: now) >= perDay { return "daily_limit_reached" }
        if viewsOfAll(within: 7 * 86_400, now: now) >= perWeek { return "weekly_limit_reached" }
        if overlay, overlaysShown >= settings.overlaysPerSession { return "session_limit_reached" }
        return nil
    }
}
