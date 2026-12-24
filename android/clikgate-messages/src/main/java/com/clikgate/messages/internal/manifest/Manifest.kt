package com.clikgate.messages.internal.manifest

import com.clikgate.messages.internal.runtime.LocalValues
import com.clikgate.messages.internal.assets.AssetNeed
import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.layout.BlockAddOn
import com.clikgate.messages.internal.layout.IsoTime
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.ParsedMessage
import com.clikgate.messages.internal.safety.MessageRef
import java.util.Calendar
import java.util.Locale
import java.util.TimeZone
import org.json.JSONArray
import org.json.JSONObject

/**
 * One message whose signature check passed. Everything that is drawn or done comes from [json], the message the
 * organisation signed: its layout, words, pictures, actions, links, schedule, trigger, format and place. What the
 * manifest says beside it ([delivery]) only decides who sees it and how often: priority, limits, phone conditions.
 * The layout was checked strictly.
 */
internal class Entry(
    @JvmField val json: JSONObject,
    @JvmField val delivery: JSONObject,
    @JvmField val ref: MessageRef,
    @JvmField val format: MessageFormat,
    /** The signed end; 0 for none. After it the message is never shown, whatever anything else says. */
    @JvmField val notAfterMs: Long = 0L,
    /** Changes when the signed text does. (A draft previewed again keeps its id and version.) */
    @JvmField val stamp: Int = 0,
    /** The signed start; 0 for none. Before it the message isn't shown. */
    @JvmField val notBeforeMs: Long = 0L,
) {
    @JvmField val id: String = ref.messageId
    @JvmField val place: String? = text(json, "place_key")
    @JvmField val trigger: JSONObject? = json.optJSONObject("trigger")
    @JvmField val triggerType: String? = trigger?.let { text(it, "type") }
    @JvmField val goalAt: Long = time(delivery, "goal_reached_at")
    /** High 2, normal 1, low 0. */
    @JvmField val priority: Int = when (delivery.optString("priority")) {
        "high" -> 2
        "low" -> 0
        else -> 1
    }
    @JvmField val schedule: JSONObject = json.optJSONObject("schedule") ?: JSONObject()
    @JvmField val startsLater: Boolean = delivery.optBoolean("starts_later")
    @JvmField val limits: JSONObject = delivery.optJSONObject("limits") ?: JSONObject()
    @JvmField val conditions: JSONObject? = delivery.optJSONObject("device_conditions")
    @JvmField val content: JSONObject = json.optJSONObject("content") ?: JSONObject()
    @JvmField val translations: JSONObject = json.optJSONObject("translations") ?: JSONObject()
    @JvmField val followOnOnly: Boolean = delivery.optBoolean("follow_on_only")
    @JvmField val arrival: Boolean = delivery.optBoolean("arrival_trigger") || triggerType == "link_open"

    /** What this message's buttons may open: the organisation's settings and this message's own signed links. */
    @JvmField var policy: ActionPolicy = ActionPolicy()

    /** The placeholders its buttons' addresses and custom values use (a value or a signed fallback is needed for each). */
    @JvmField var addressPlaceholders: List<String> = emptyList()

    /** The layout, read once (strictly) when the manifest was accepted. */
    @JvmField var parsed: ParsedMessage? = null

    /** A story's own layout (its label, picture and parts); null for any other message. */
    @JvmField var story: com.clikgate.messages.internal.story.StoryLayout? = null

    /** The image files this phone needs, by asset id. */
    @JvmField var needs: Map<String, AssetNeed> = emptyMap()

    /** SHA-256 of the signed text, and the key whose signature was taken for it when its manifest was accepted. */
    @JvmField var digest: String = ""
    @JvmField var keyId: String = ""

    val overlay: Boolean get() = format.overlay
    val preview: Boolean get() = ref.preview

    companion object {
        fun text(o: JSONObject, key: String): String? = if (o.isNull(key)) null else (o.opt(key) as? String)?.takeIf { it.isNotEmpty() }

        fun time(o: JSONObject, key: String): Long = text(o, key)?.let { IsoTime.parse(it) } ?: 0L
    }
}

/**
 * A manifest, read. Nothing in it is trusted for what a message says or does: that comes from each message's own
 * signed text. The manifest only says which messages there are for this phone, in which order and how often, the
 * organisation's settings and off switches, and the values for this person.
 */
internal class Manifest(@JvmField val json: JSONObject) {
    @JvmField val active: Boolean = json.optBoolean("active")
    @JvmField val reason: String? = Entry.text(json, "reason")
    @JvmField val settings: JSONObject = json.optJSONObject("settings") ?: JSONObject()
    /** Notices that revoke one of the organisation's main keys, each signed by its backup key. */
    @JvmField val revocations: JSONArray? = json.optJSONArray("revocations")
    @JvmField val values = HashMap<String, String>()
    /** What the dashboard asked a paired phone to show now. Only a manifest that came fresh carries it on. */
    @JvmField var showNow: JSONObject? = json.optJSONObject("show_now")
    @JvmField val limitsResetAt: Long = Entry.time(json, "limits_reset_at")
    @JvmField val goalsDone = HashSet<String>()
    @JvmField val generatedAt: String = json.optString("generated_at")
    @JvmField val raw: JSONArray = json.optJSONArray("messages") ?: JSONArray()

    // The organisation's settings that count ([rule]): its limits, its quiet screens and words, its web domains
    @JvmField var perDay = 1
    @JvmField var perWeek = 3
    @JvmField var perSession = 1
    @JvmField var quietScreens: Set<String> = emptySet()
    @JvmField var quietWords: List<String> = DEFAULT_QUIET
    /** What [ActionPolicy.read] reads the allowed web domains from. */
    @JvmField var policy: JSONObject = settings
    /** When the signed settings in force end, in milliseconds; 0 while none are in force. */
    @JvmField var until = 0L
    /** The signed settings that were in force ended, and the manifest wasn't read again since. */
    @JvmField var ended = false
    @JvmField val textScaleCap: Float = settings.optDouble("text_scale_cap", 1.3).toFloat().coerceIn(1.15f, 1.3f)
    @JvmField val rotating: Set<String> = strings(settings.optJSONArray("rotating_places")).toSet()
    @JvmField val defaultLanguage: String? = Entry.text(settings, "default_language")
    /** The most characters of a value the app gives that are shown. */
    @JvmField val variableMaxLength: Int = settings.optInt("variable_max_length", LocalValues.MAX_CHARS).coerceIn(1, LocalValues.MAX_CHARS)

    /** The messages whose layouts passed, filled in when the manifest is accepted. */
    @JvmField var entries: List<Entry> = emptyList()

    /** The keys that could sign a message when this manifest was accepted: the app's own, for its mode, not revoked. */
    @JvmField var signers: Set<String> = emptySet()

    init {
        rule(null, null)
        json.optJSONObject("values")?.let { v -> for (k in v.keys()) scalar(v.opt(k))?.let { values[k] = it } }
        // Either the goal keys reached, or each with the moment it was first reached
        when (val goals = json.opt("goals_done")) {
            is JSONObject -> goals.keys().forEach { goalsDone.add(it) }
            is JSONArray -> strings(goals).forEach { goalsDone.add(it) }
        }
    }

    fun entry(id: String): Entry? = entries.firstOrNull { it.id == id }

    /**
     * Puts in force the settings that count. The manifest's own settings are signed by nobody, so:
     * - [signed], the signed settings document in force, is used whole: nothing unsigned replaces or widens it,
     *   and only it can turn the built-in quiet words off;
     * - with none in force on a phone that took in signed settings before ([last] is the settings it holds, see
     *   [com.clikgate.messages.internal.gate.MessageSeal.last]), the limits are the lowest there are, the built-in
     *   quiet words are on, and the unsigned web domains count only as far as the signed settings had them too;
     * - on a phone that never took any in ([last] is null), the unsigned limits count up to the most an
     *   organisation can set, and the unsigned quiet words are added to the built-in ones.
     */
    fun rule(signed: JSONObject?, last: JSONObject?) {
        val all = signed?.optJSONObject("settings") ?: settings
        val limits = (if (signed == null && last != null) null else all.optJSONObject("limits")) ?: JSONObject()
        perDay = limits.optInt("per_day", 1).coerceIn(1, MAX_PER_DAY)
        perWeek = limits.optInt("per_week", 3).coerceIn(1, MAX_PER_WEEK)
        perSession = limits.optInt("overlays_per_session", 1).coerceIn(1, MAX_PER_SESSION)
        val quiet = all.optJSONObject("quiet")
        quietScreens = strings(quiet?.optJSONArray("screens")).toSet()
        val words = strings(quiet?.optJSONArray("words")).map { it.lowercase(Locale.ROOT) }
        quietWords = if (signed != null && quiet?.opt("defaults") == false) words else DEFAULT_QUIET + words
        until = (signed?.optLong("not_after") ?: 0L) * 1000L
        policy = when {
            signed != null -> JSONObject().put("action_policy", JSONObject().put("allowed_web_domains", all.opt("web_domains")))
            last != null -> JSONObject().putOpt("action_policy", settings.opt("action_policy")).putOpt("narrow", last.optJSONArray("web_domains"))
            else -> settings
        }
    }

    fun quiet(screen: String?): Boolean {
        if (screen == null) return false
        if (screen in quietScreens) return true
        val lowered = screen.lowercase(Locale.ROOT)
        return quietWords.any { it.isNotEmpty() && it in lowered }
    }

    companion object {
        val DEFAULT_QUIET = listOf("login", "pin", "otp", "password", "payment")
        const val MAX_PER_DAY = 50
        const val MAX_PER_WEEK = 200
        const val MAX_PER_SESSION = 5

        /** A limit a message carries for itself ([own]; 0: none) only narrows the organisation's. */
        fun limit(own: Int, organisation: Int): Int = if (own in 1..organisation) own else organisation

        /**
         * True when [e] asks the person to type an answer and [screen]'s name holds one of the built-in quiet words.
         * Such a message never covers such a screen, whatever the settings say and however it was asked for.
         */
        fun typedOnQuiet(e: Entry, screen: String?): Boolean {
            val lowered = screen?.lowercase(Locale.ROOT) ?: return false
            // As text a question's kind reads `"kind":"short_text"`, and nothing inside a string can: quotes are escaped
            return DEFAULT_QUIET.any { it in lowered } && e.json.toString().contains("\"kind\":\"short_text\"")
        }

        fun strings(a: JSONArray?): List<String> {
            if (a == null) return emptyList()
            val out = ArrayList<String>(a.length())
            for (i in 0 until minOf(a.length(), 1000)) (a.opt(i) as? String)?.let { out.add(it) }
            return out
        }

        fun scalar(v: Any?): String? = when (v) {
            is String -> v
            is Number -> v.toString()
            else -> null
        }
    }
}

/** The rules the phone applies itself: the schedule, the audience's phone conditions, and versions. */
internal object Rules {
    /** Inside the start and end, and on an allowed day and hour in the schedule's time zone. */
    fun scheduled(s: JSONObject, now: Long): Boolean {
        val start = Entry.time(s, "starts_at")
        val end = Entry.time(s, "ends_at")
        if (start > 0 && now < start) return false
        if (end > 0 && now >= end) return false
        val days = s.optJSONArray("days_of_week")
        val from = if (s.isNull("hours_from")) -1 else s.optInt("hours_from", -1)
        val to = if (s.isNull("hours_to")) -1 else s.optInt("hours_to", -1)
        if ((days == null || days.length() == 0) && from < 0 && to < 0) return true
        val zone = Entry.text(s, "timezone")?.let { TimeZone.getTimeZone(it) } ?: TimeZone.getDefault()
        val cal = Calendar.getInstance(zone)
        cal.timeInMillis = now
        if (days != null && days.length() > 0) {
            // Calendar: 1 is Sunday. Schedule: 1 is Monday, 7 is Sunday
            val wd = cal.get(Calendar.DAY_OF_WEEK).let { if (it == Calendar.SUNDAY) 7 else it - 1 }
            if ((0 until days.length()).none { days.optInt(it) == wd }) return false
        }
        val hour = cal.get(Calendar.HOUR_OF_DAY)
        val f = if (from < 0) 0 else from
        val t = if (to < 0) 24 else to
        return if (f <= t) hour in f until t else hour >= f || hour < t
    }

    /**
     * For a schedule with allowed days or hours: the start of the next hour in the schedule's time zone, which is
     * the earliest moment its answer can change (a day changes on the hour too). 0 for a schedule without them.
     */
    fun nextHour(s: JSONObject, now: Long): Long {
        val days = s.optJSONArray("days_of_week")
        val hours = !(s.isNull("hours_from") && s.isNull("hours_to")) && (s.optInt("hours_from", -1) >= 0 || s.optInt("hours_to", -1) >= 0)
        if ((days == null || days.length() == 0) && !hours) return 0L
        val zone = Entry.text(s, "timezone")?.let { TimeZone.getTimeZone(it) } ?: TimeZone.getDefault()
        val cal = Calendar.getInstance(zone)
        cal.timeInMillis = now
        cal.set(Calendar.MINUTE, 0)
        cal.set(Calendar.SECOND, 0)
        cal.set(Calendar.MILLISECOND, 0)
        cal.add(Calendar.HOUR_OF_DAY, 1)
        return cal.timeInMillis
    }

    /** The audience's conditions only the phone knows: app version, app language, phone language. */
    fun conditions(c: JSONObject?, appVersion: String?, app: String, phone: String, device: String = PHONE): Boolean {
        val list = c?.optJSONArray("conditions") ?: return true
        if (list.length() == 0) return true
        val all = c.optString("match") != "any"
        var any = false
        for (i in 0 until list.length()) {
            val item = list.optJSONObject(i) ?: continue
            var hit = when (item.optString("type")) {
                "app_version" -> {
                    val value = Entry.text(item, "value")
                    if (appVersion == null || value == null) false else {
                        val order = compareVersions(appVersion, value)
                        when (item.optString("op")) {
                            "gte" -> order >= 0
                            "lte" -> order <= 0
                            else -> order == 0
                        }
                    }
                }
                "app_language" -> languageIn(app, Manifest.strings(item.optJSONArray("values")))
                "phone_language" -> languageIn(phone, Manifest.strings(item.optJSONArray("values")))
                // A phone or a tablet: a tablet's smaller screen side is at least 600 dp
                "device" -> device in Manifest.strings(item.optJSONArray("values"))
                else -> false
            }
            if (item.optBoolean("negate")) hit = !hit
            if (hit) any = true else if (all) return false
        }
        return all || any
    }

    const val PHONE = "phone"
    const val TABLET = "tablet"
    /** The smaller side of a tablet's screen is at least this many dp. */
    const val TABLET_DP = 600

    /** "tablet" when the smaller side of the device's screen is at least 600 dp, else "phone". */
    fun deviceType(widthPx: Int, heightPx: Int, density: Float): String =
        if (density > 0f && minOf(widthPx, heightPx) / density >= TABLET_DP) TABLET else PHONE

    /** The device this runs on, from its whole screen (never the app's window, which may be split). */
    fun deviceType(): String = try {
        val m = android.content.res.Resources.getSystem().displayMetrics
        deviceType(m.widthPixels, m.heightPixels, m.density)
    } catch (_: Throwable) {
        PHONE
    }

    /** `yo` matches `yo` and `yo-NG`; `en-NG` matches only `en-NG`. */
    fun languageIn(code: String, values: List<String>): Boolean {
        val mine = (Languages.normalize(code) ?: code).lowercase(Locale.ROOT)
        return values.any { v ->
            val wanted = (Languages.normalize(v) ?: v).lowercase(Locale.ROOT)
            wanted == mine || ('-' !in wanted && wanted == Languages.base(mine))
        }
    }

    /** Negative, zero or positive, comparing dotted numbers (`3.4` equals `3.4.0`). */
    fun compareVersions(a: String, b: String): Int {
        val l = a.split('.').map { p -> p.takeWhile { it.isDigit() }.toIntOrNull() ?: 0 }
        val r = b.split('.').map { p -> p.takeWhile { it.isDigit() }.toIntOrNull() ?: 0 }
        for (i in 0 until maxOf(l.size, r.size)) {
            val x = l.getOrElse(i) { 0 }
            val y = r.getOrElse(i) { 0 }
            if (x != y) return if (x < y) -1 else 1
        }
        return 0
    }
}

/**
 * What this person has seen, kept on the phone so the limits hold across launches: when each message was viewed,
 * which were tapped, which goal moments were used as triggers, the last link open asked about. Message ids and
 * times only. State thread.
 */
internal class Ledger(private val saved: JSONObject?) {
    private val views = HashMap<String, ArrayList<Long>>()
    private val tapped = HashSet<String>()
    private val goals = HashMap<String, Long>()
    /** The stories this person opened, as `id:version` (the newest last). */
    private val seen = LinkedHashSet<String>()
    @JvmField var arrival: String? = null
    @JvmField var resetAt = 0L

    // This session only
    @JvmField var overlays = 0
    private val shown = HashSet<String>()

    init {
        if (saved != null) {
            saved.optJSONObject("views")?.let { v ->
                for (id in v.keys()) {
                    val a = v.optJSONArray(id) ?: continue
                    views[id] = ArrayList((0 until a.length()).map { a.optLong(it) })
                }
            }
            Manifest.strings(saved.optJSONArray("tapped")).forEach { tapped.add(it) }
            Manifest.strings(saved.optJSONArray("seen")).forEach { seen.add(it) }
            saved.optJSONObject("goals")?.let { g -> for (id in g.keys()) goals[id] = g.optLong(id) }
            arrival = Entry.text(saved, "arrival")
            resetAt = saved.optLong("reset_at")
        }
    }

    fun json(): JSONObject {
        val v = JSONObject()
        for ((id, times) in views) v.put(id, JSONArray(times))
        val g = JSONObject()
        for ((id, at) in goals) g.put(id, at)
        return JSONObject().put("views", v).put("tapped", JSONArray(tapped.toList())).put("goals", g).put("seen", JSONArray(seen.toList()))
            .put("arrival", arrival ?: JSONObject.NULL).put("reset_at", resetAt)
    }

    /** A story ([key] is `id:version`) was opened: its circle is grey from now on. */
    fun saw(key: String) {
        seen.remove(key)
        seen.add(key)
        while (seen.size > MAX_SEEN) seen.remove(seen.first())
    }

    fun seen(key: String): Boolean = key in seen

    fun view(id: String, at: Long) {
        val list = views.getOrPut(id) { ArrayList() }
        list.add(at)
        while (list.size > MAX_VIEWS) list.removeAt(0)
        // Views older than the week limit's window are of no use to any limit but "show at most N times"
        val cutoff = at - KEEP_MS
        if (views.size > MAX_MESSAGES) views.entries.removeAll { (_, t) -> t.isEmpty() || t.last() < cutoff }
    }

    fun tap(id: String) {
        tapped.add(id)
    }

    fun newSession() {
        overlays = 0
        shown.clear()
    }

    fun markShown(id: String) {
        shown.add(id)
    }

    fun shownThisSession(id: String): Boolean = id in shown

    fun count(id: String): Int = views[id]?.count { it >= resetAt } ?: 0

    fun all(withinMs: Long, now: Long): Int {
        val since = maxOf(resetAt, now - withinMs)
        var n = 0
        for (t in views.values) for (at in t) if (at >= since) n++
        return n
    }

    /** "Reset limits for this device" from the dashboard: views and taps before [at] no longer count. */
    fun reset(at: Long): Boolean {
        if (at <= resetAt) return false
        resetAt = at
        tapped.clear()
        newSession()
        return true
    }

    /** True the first time a goal moment is seen for a message (each moment triggers once). */
    fun takeGoal(id: String, at: Long): Boolean {
        if ((goals[id] ?: 0L) >= at) return false
        goals[id] = at
        return true
    }

    /**
     * Why [e] may not start showing now (a debug-log phrase), or null when it may. Previews and follow-ons count
     * no limit. [showing]: it is on show in the place that asks. Then "at most N times" and "stop after a tap"
     * don't take it away under the person's eyes: they count when a showing starts, and the next one doesn't.
     */
    fun blocked(e: Entry, m: Manifest, now: Long, overlay: Boolean, showing: Boolean = false): String? {
        val l = e.limits
        if (!showing) {
            // With a grant of a flow, views and taps are counted for that grant, and it is shown once unless told
            val key = e.ref.counted
            if (l.optBoolean("stop_after_tap") && key in tapped) return "tapped before"
            val most = l.optInt("max_per_person", if (e.ref.grant != null) 1 else 0)
            if (most > 0 && count(key) >= most) return "limit reached"
            if (BlockAddOn.installed?.answered(e, this) == true) return "answered"
        }
        if (l.optBoolean("stop_after_goal") && Entry.text(l, "goal_key")?.let { it in m.goalsDone } == true) return "goal reached"
        // An inline message already showing in this session keeps its place
        if (!overlay && shownThisSession(e.ref.counted)) return null
        if (all(DAY_MS, now) >= Manifest.limit(l.optInt("per_day"), m.perDay)) return "daily limit reached"
        if (all(7 * DAY_MS, now) >= Manifest.limit(l.optInt("per_week"), m.perWeek)) return "weekly limit reached"
        if (overlay && overlays >= m.perSession) return "session limit reached"
        return null
    }

    companion object {
        const val DAY_MS = 24 * 60 * 60 * 1000L
        private const val KEEP_MS = 8 * DAY_MS
        private const val MAX_VIEWS = 200
        private const val MAX_SEEN = 200
        private const val MAX_MESSAGES = 300
    }
}
