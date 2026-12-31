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
        if !schedule.days.isEmpty {
            // Calendar: 1 is Sunday. Schedule: 1 is Monday, 7 is Sunday
            let weekday = calendar.component(.weekday, from: now)
            if !schedule.days.contains(weekday == 1 ? 7 : weekday - 1) { return false }
        }
        do {
            let hour = calendar.component(.hour, from: now)
            let from = schedule.hoursFrom ?? 0, to = schedule.hoursTo ?? 24
            let inside = from <= to ? (hour >= from && hour < to) : (hour >= from || hour < to)
            if !inside { return false }
        }
        return true
    }

    /// The audience's conditions the phone checks: app version, app language, phone language.
    static func conditionsAllow(_ conditions: MsgConditions?, appVersion: String?, appLanguage: String, phoneLanguage: String,
                                device: String = "phone") -> Bool {
        guard let conditions = conditions, !conditions.items.isEmpty else { return true }
        var any = false, all = true
        for condition in conditions.items {
            var hit = false, known = true
            switch condition.type {
            case "app_version":
                if let mine = appVersion, let value = condition.value {
                    let order = compareVersions(mine, value)
                    hit = condition.op == "gte" ? order >= 0 : (condition.op == "lte" ? order <= 0 : order == 0)
                } else {
                    known = false
                }
            case "app_language": hit = languageMatches(appLanguage, condition.values)
            case "phone_language": hit = languageMatches(phoneLanguage, condition.values)
            // A phone or a tablet (``MsgVariables/deviceType(width:height:)``)
            case "device": hit = condition.values.has(device)
            default: known = false
            }
            // A condition the phone can't check never matches, negated or not
            if known && hit != condition.negate { any = true } else { all = false }
        }
        return conditions.matchAll ? all : any
    }

    /// `yo` matches `yo` and `yo-NG`; `en-NG` matches only `en-NG`.
    static func languageMatches(_ code: String, _ values: [String]) -> Bool {
        let mine = (MsgLanguages.normalize(code) ?? code).lowercased()
        for value in values {
            let wanted = (MsgLanguages.normalize(value) ?? value).lowercased()
            if wanted == mine || (!wanted.contains("-") && wanted == MsgLanguages.base(mine)) { return true }
        }
        return false
    }

    /// Negative, zero or positive, comparing dotted numbers (`3.4` equals `3.4.0`).
    static func compareVersions(_ a: String, _ b: String) -> Int {
        let left = a.components(separatedBy: "."), right = b.components(separatedBy: ".")
        for index in 0..<max(left.count, right.count) {
            let l = index < left.count ? MsgJSON.leadingNumber(left[index]) ?? 0 : 0
            let r = index < right.count ? MsgJSON.leadingNumber(right[index]) ?? 0 : 0
            if l != r { return l < r ? -1 : 1 }
        }
        return 0
    }

    /// No bottom sheet, dialog or full-screen message on a quiet screen: one the organisation listed, or one whose
    /// name contains one of the quiet words.
    static func isQuiet(_ screen: String?, settings: MsgManifestSettings) -> Bool {
        guard let screen = screen else { return false }
        if settings.quietScreens.has(screen) { return true }
        let lowered = screen.lowercased()
        // (Signed settings that have ended can't keep the built-in words off)
        var words = settings.quietWords
        if Date().timeIntervalSince1970 >= settings.signedEnd { words += MsgManifestSettings().quietWords }
        for word in words where !word.isEmpty && lowered.contains(word) { return true }
        return false
    }

    /// The message to show among `candidates`: the highest priority, then the one shown least to this person,
    /// then the lowest id (so every phone decides the same way).
    static func pick(_ candidates: MsgEntries, shown: (String) -> Int) -> MsgEntry? {
        var best: MsgEntry?
        for entry in candidates {
            guard let current = best else {
                best = entry
                continue
            }
            if entry.priority != current.priority {
                if entry.priority > current.priority { best = entry }
                continue
            }
            let left = shown(entry.counted), right = shown(current.counted)
            if left != right {
                if left < right { best = entry }
            } else if entry.id < current.id {
                best = entry
            }
        }
        return best
    }

    /// A carousel's slides as they are now: the ones inside their dates and not hidden by a reached goal, and only
    /// those whose images are ready. Nil when none is left. The layout's image list follows the slides kept.
    static func slides(of layout: MsgLayout, now: Date, goalsDone: [String], ready: [String]) -> MsgLayout? {
        guard layout.format == .inlineCarousel else { return layout }
        var slides = ContiguousArray<MsgSlide>()
        var images: [String] = []
        var waiting = false
        for slide in layout.slides {
            if let start = slide.startsAt, now < start { continue }
            if let end = slide.endsAt, now >= end { continue }
            if let goal = slide.hideWhenGoal, goalsDone.has(goal) { continue }
            var own: [String] = []
            assetIds(slide.root, into: &own)
            assetIds(slide.darkRoot, into: &own)
            var allReady = true
            for id in own where !ready.has(id) { allReady = false }
            guard allReady else {
                waiting = true
                continue
            }
            slides.append(slide)
            for id in own where !images.has(id) { images.append(id) }
        }
        guard !slides.isEmpty else { return nil }
        let kept = layout.keeping(slides, assetIds: images)
        kept.imagesWaiting = waiting
        return kept
    }

    /// Every image a block tree shows (image blocks and image backgrounds), each once.
    static func assetIds(_ block: MsgBlock?, into out: inout [String]) {
        guard let block = block else { return }
        if let id = block.assetId, !out.has(id) { out.append(id) }
        if case .image(let id)? = block.style.background, !out.has(id) { out.append(id) }
        for child in block.children { assetIds(child, into: &out) }
    }
}

/// What this person has seen, kept on the phone so the limits hold across launches: when each message was
/// viewed, which were tapped, which goal moments were already used as triggers. Nothing personal: message ids
/// and times only. Thread-safe; the file is read and written on the work queue.
final class MsgLedger: @unchecked Sendable {
    private let file: URL?
    private let lock = NSLock()
    /// Message id → when it was viewed (`[Double]`, seconds since 1970).
    private var views: [String: Any] = [:]
    private var tapped: [String] = []
    /// Message id → the goal moment last used (seconds since 1970).
    private var goalMoments: [String: Any] = [:]
    private var arrivalClick: String?
    /// The stories this person opened, as `id:version` (the newest last, 200 at most).
    private var seen: [String] = []
    private var resetAt: Double = 0
    private var overlaysThisSession = 0
    private var shownThisSession: [String] = []
    private var loaded = false

    init(file: URL?) { self.file = file }

    /// Reads the file once. Work queue.
    func load() {
        lock.lock(); defer { lock.unlock() }
        guard !loaded else { return }
        loaded = true
        guard let saved = MsgFile.read(file) as? [String: Any] else { return }
        let r = MsgReader(lenient: true)
        views = r.object(saved, "views") ?? [:]
        tapped = MsgManifest.texts(saved.at("tapped"))
        goalMoments = r.object(saved, "goals") ?? [:]
        arrivalClick = r.string(saved, "arrival")
        seen = MsgManifest.texts(saved.at("seen"))
        resetAt = r.number(saved, "reset_at") ?? 0
    }

    /// Writes the file. Work queue.
    func save() {
        lock.lock()
        let body: [String: Any] = ["views": views, "tapped": tapped, "goals": goalMoments, "arrival": arrivalClick ?? NSNull(),
                                   "reset_at": resetAt, "seen": seen]
        lock.unlock()
        MsgFile.write(body, to: file)
    }

    func recordView(_ id: String, at date: Date) {
        lock.lock(); defer { lock.unlock() }
        var times = Self.times(views[id])
        if times.count >= 1_000 { times.removeFirst(times.count - 999) }
        times.append(date.timeIntervalSince1970)
        views[id] = times
    }

    /// A story (`key`: `id:version`) was opened: its circle is grey from now on. A new version is new again.
    func saw(_ key: String) {
        lock.lock(); defer { lock.unlock() }
        while let at = seen.firstIndex(of: key) { seen.remove(at: at) }
        seen.append(key)
        if seen.count > 200 { seen.removeFirst(seen.count - 200) }
    }

    func hasSeen(_ key: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return seen.has(key)
    }

    func recordTap(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        if !tapped.has(id) { tapped.append(id) }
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
        if !shownThisSession.has(id) { shownThisSession.append(id) }
    }

    func wasShownThisSession(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return shownThisSession.has(id)
    }

    var overlaysShown: Int {
        lock.lock(); defer { lock.unlock() }
        return overlaysThisSession
    }

    /// Views of `id` since the limits were last reset.
    func viewCount(_ id: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return Self.count(views[id], since: resetAt)
    }

    /// The times of one message's views as they were kept.
    private static func times(_ any: Any?) -> [Double] { any as? [Double] ?? [] }

    private static func count(_ any: Any?, since: Double) -> Int {
        var count = 0
        for time in times(any) where time >= since { count += 1 }
        return count
    }

    /// Views of every message in the last `seconds`.
    func viewsOfAll(within seconds: Double, now: Date) -> Int {
        lock.lock(); defer { lock.unlock() }
        let since = max(resetAt, now.timeIntervalSince1970 - seconds)
        var total = 0
        for (_, times) in views { total += Self.count(times, since: since) }
        return total
    }

    func wasTapped(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return tapped.has(id)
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

    /// True while a goal moment of a message hasn't been used (each moment triggers once); with `keep`, it is used
    /// up now.
    func takeGoalMoment(_ id: String, at date: Date, keep: Bool = true) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let at = date.timeIntervalSince1970
        guard ((goalMoments[id] as? Double) ?? 0) < at else { return false }
        if keep { goalMoments[id] = at }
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
        // With a grant of a flow, views and taps are counted for that grant, and it is shown once unless told
        let key = entry.counted
        if entry.limits.stopAfterTap, wasTapped(key) { return "tapped_before" }
        if let most = entry.limits.maxPerPerson ?? (entry.grant == nil ? nil : 1), viewCount(key) >= most { return "limit_reached" }
        // A question this person answered isn't asked again
        if hasSeen("q:" + key) { return "answered" }
        if wasShownThisSession(key), !overlay { return nil }
        // Signed settings that have ended count no longer: the built-in limits do
        let settings = now.timeIntervalSince1970 < settings.signedEnd ? settings : MsgManifestSettings()
        // A limit a message carries for itself only narrows the organisation's
        let perDay = min(settings.perDay, entry.limits.perDay ?? settings.perDay), perWeek = min(settings.perWeek, entry.limits.perWeek ?? settings.perWeek)
        if viewsOfAll(within: 86_400, now: now) >= perDay { return "daily_limit_reached" }
        if viewsOfAll(within: 7 * 86_400, now: now) >= perWeek { return "weekly_limit_reached" }
        if overlay, overlaysShown >= settings.overlaysPerSession { return "session_limit_reached" }
        return nil
    }
}
