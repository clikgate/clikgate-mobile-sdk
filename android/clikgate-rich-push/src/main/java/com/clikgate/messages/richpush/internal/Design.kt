package com.clikgate.messages.richpush.internal

import com.clikgate.messages.internal.gate.ActionGate
import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.gate.LinkTarget
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.manifest.Languages
import org.json.JSONArray
import org.json.JSONObject

/** The four designs this add-on draws, as a design names them (also the format names the app reports). */
internal enum class Template(@JvmField val wire: String) {
    BIG_IMAGE("big_image"),
    COUNTDOWN("countdown"),
    PROGRESS_BAR("progress"),
    CAROUSEL("carousel"),
}

/** A picture of the design: its SHA-256 and size, as signed. */
internal class Asset(@JvmField val sha: String, @JvmField val bytes: Int)

/**
 * A button. [action] for one that opens something; `remind_later` shows the push again after [remindHours];
 * `answer` notes [answer]. The last two close the push.
 */
internal class Button(
    @JvmField val id: String,
    @JvmField val label: String,
    @JvmField val kind: String,
    @JvmField val action: SafeAction?,
    @JvmField val remindHours: Int,
    @JvmField val answer: String?,
)

internal class Slide(@JvmField val id: String, @JvmField val image: Asset, @JvmField val title: String?, @JvmField val action: SafeAction?)

/**
 * A design whose signature held, in the phone's language, with the push's values filled in: everything a
 * notification shows comes from here, or from the plain version when anything fails.
 */
internal class Design(
    @JvmField val template: Template,
    @JvmField val title: String,
    @JvmField val text: String,
    @JvmField val image: Asset?,
    @JvmField val slides: List<Slide>,
    /** Countdown: when it ends, milliseconds; 0 for none. */
    @JvmField val endsAtMs: Long,
    @JvmField val endedText: String?,
    /** Progress: 0 to 100. */
    @JvmField val progress: Int,
    @JvmField val progressLabel: String?,
    @JvmField val buttons: List<Button>,
    @JvmField val tap: SafeAction?,
    /** The signed "done" state, for a clean-up that marks the push done; null when the design has none. */
    @JvmField val doneTitle: String?,
    @JvmField val doneText: String?,
    /** Values to fill into addresses ([SafeAction.resolved]). */
    @JvmField val values: Map<String, String>,
) {
    /** Every picture the design needs. */
    val pictures: List<Asset> get() = listOfNotNull(image) + slides.map { it.image }

    companion object {
        const val MAX_BUTTONS = 3
        private const val MAX_TITLE = 65
        private const val MAX_TEXT = 240
        private const val BIG_IMAGE_BYTES = 300 * 1024
        private const val SLIDE_BYTES = 150 * 1024
        private val BUTTON_ID = Regex("^[A-Za-z0-9_-]{1,40}$")
        private val ANSWER = Regex("^[a-z0-9_]{1,20}$")

        /**
         * The design in [message] (the signed document's `message`) for [push], in [language]. Null when any part
         * of it isn't what a rich push design may hold, a value it needs wasn't sent and it has no fixed one, or an
         * action isn't safe: a design is drawn whole or not at all. [settings] are the organisation's signed settings
         * as in-app messages read them (their allowed web domains count here too); null when there are none.
         */
        fun read(message: JSONObject, push: Push, language: String, settings: JSONObject?, ownsUri: (String) -> Boolean): Design? = try {
            parse(message, push, language, settings, ownsUri)
        } catch (_: Throwable) {
            null
        }

        /** A picture's name: a SHA-256 in lowercase hex. */
        fun isSha(sha: String): Boolean = sha.length == 64 && sha.all { it in '0'..'9' || it in 'a'..'f' }

        private fun parse(m: JSONObject, push: Push, language: String, settings: JSONObject?, ownsUri: (String) -> Boolean): Design? {
            if (m.opt("format") != "rich_push") return null
            val c = m.optJSONObject("content") ?: return null
            val template = Template.values().firstOrNull { it.wire == c.opt("template") } ?: return null
            val translations = m.optJSONObject("translations") ?: return null
            val defaultLanguage = m.optString("default_language").takeIf { it.isNotEmpty() }
            val chosen = Languages.choose(language, translations.keys().asSequence().toList(), defaultLanguage, null, false, true)?.first
                ?: return null
            val words = translations.optJSONObject(chosen) ?: return null
            val draw = push as? Push.Draw
            val values = draw?.values ?: emptyMap()
            val fallbacks = JSONObject()
            m.optJSONObject("placeholder_fallbacks")?.let { all ->
                for (name in all.keys()) {
                    val f = all.optJSONObject(name) ?: continue
                    ((f.opt(chosen) ?: defaultLanguage?.let { f.opt(it) }) as? String)?.let { fallbacks.put(name, it) }
                }
            }
            // A value that came with the push is a piece of its own in the signed words around it
            val pieces = values.mapValues { Languages.piece(it.value) }
            fun words(key: Any?, most: Int): String? {
                val text = words.opt(key as? String ?: return null) as? String ?: return null
                return Languages.fill(text, pieces, fallbacks).trim().takeIf { it.isNotEmpty() && it.length <= most }
            }

            val assets = m.optJSONObject("assets") ?: JSONObject()
            fun asset(key: Any?, most: Int): Asset? {
                val variants = assets.optJSONObject(key as? String ?: return null)?.optJSONObject("variants") ?: return null
                val v = variants.optJSONObject("1x") ?: return null
                val sha = v.opt("sha256") as? String ?: return null
                val bytes = v.opt("bytes") as? Int ?: return null
                if (!isSha(sha) || bytes !in 1..most) return null
                return Asset(sha, bytes)
            }

            val links = HashMap<String, LinkTarget>()
            m.optJSONObject("links")?.let { all ->
                for (id in all.keys()) {
                    val link = all.optJSONObject(id) ?: continue
                    val deep = link.optJSONObject("deep_link")
                    val data = HashMap<String, String>()
                    deep?.optJSONObject("data")?.let { d -> for (k in d.keys()) (d.opt(k) as? String)?.let { data[k] = it } }
                    links[id] = LinkTarget(deep?.optString("path")?.takeIf { it.isNotEmpty() }, data, link.optString("web_url").takeIf { it.isNotEmpty() }, true)
                }
            }
            val policy = ActionPolicy.read(settings, links, null, ownsUri)
            // An action that isn't safe refuses the whole design (the check throws); "close" is no action here
            fun action(o: Any?): SafeAction? = if (o == null) null else ActionGate.check(o, policy).takeIf { it.kind != SafeAction.Kind.CLOSE }

            val title = words(c.opt("title"), MAX_TITLE) ?: return null
            val text = if (c.has("body")) words(c.opt("body"), MAX_TEXT) ?: return null else ""
            val image = if (c.has("image")) asset(c.opt("image"), BIG_IMAGE_BYTES) ?: return null else null
            if (template == Template.BIG_IMAGE && image == null) return null

            var endsAt = 0L
            var ended: String? = null
            if (template == Template.COUNTDOWN) {
                val e = c.optJSONObject("ends_at") ?: return null
                // A clean-up only reads the design's words: it has no values and needs none
                endsAt = 1000L * ((if (e.has("value")) draw?.endsAt else null) ?: (e.opt("fixed") as? Number)?.toLong() ?: if (draw == null) 0L else return null)
                if (c.has("ended")) ended = words(c.opt("ended"), MAX_TITLE) ?: return null
            }
            var progress = 0
            var label: String? = null
            if (template == Template.PROGRESS_BAR) {
                val p = c.optJSONObject("progress") ?: return null
                progress = (if (p.has("value")) draw?.progress else null) ?: (p.opt("fixed") as? Int)?.takeIf { it in 0..100 } ?: if (draw == null) 0 else return null
                if (c.has("progress_label")) label = words(c.opt("progress_label"), MAX_TITLE) ?: return null
            }

            val slides = ArrayList<Slide>()
            if (template == Template.CAROUSEL) {
                val list = c.optJSONArray("slides") ?: return null
                if (list.length() !in 2..5) return null
                for (i in 0 until list.length()) {
                    val s = list.optJSONObject(i) ?: return null
                    val id = s.opt("id") as? String ?: return null
                    if (!BUTTON_ID.matches(id)) return null
                    slides += Slide(
                        id, asset(s.opt("image"), SLIDE_BYTES) ?: return null,
                        if (s.has("title")) words(s.opt("title"), MAX_TITLE) ?: return null else null,
                        action(s.opt("action")),
                    )
                }
            }

            val buttons = ArrayList<Button>()
            (c.opt("buttons") as? JSONArray)?.let { list ->
                if (list.length() > MAX_BUTTONS) return null
                for (i in 0 until list.length()) {
                    val b = list.optJSONObject(i) ?: return null
                    val id = b.opt("id") as? String ?: return null
                    if (!BUTTON_ID.matches(id) || buttons.any { it.id == id }) return null
                    val label = words(b.opt("text"), 30) ?: return null
                    buttons += when (b.opt("kind")) {
                        "open" -> Button(id, label, "open", action(b.opt("action")) ?: return null, 0, null)
                        "remind_later" -> Button(id, label, "remind_later", null, (b.opt("remind_after_hours") as? Int)?.takeIf { it in 1..72 } ?: return null, null)
                        "answer" -> Button(id, label, "answer", null, 0, (b.opt("answer") as? String)?.takeIf { ANSWER.matches(it) } ?: return null)
                        else -> return null
                    }
                }
            }
            val done = c.optJSONObject("states")?.optJSONObject("done")
            val doneTitle = done?.let { words(it.opt("title"), MAX_TITLE) ?: return null }
            val doneText = done?.let { d -> if (d.has("body")) words(d.opt("body"), MAX_TEXT) ?: return null else "" }
            return Design(template, title, text, image, slides, endsAt, ended, progress, label, buttons, action(c.opt("tap_action")), doneTitle, doneText, values)
        }

        /** The formats the add-on draws on this phone, for its report. */
        fun capabilities(sdk: Int): JSONArray = JSONArray().also { a ->
            for (t in Template.values()) a.put(t.wire)
            a.put("buttons").put("cleanup")
            // The system's own ticking countdown in a notification
            if (sdk >= 24) a.put("live_countdown")
        }
    }
}
