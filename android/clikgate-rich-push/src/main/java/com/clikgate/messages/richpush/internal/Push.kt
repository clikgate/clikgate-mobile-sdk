package com.clikgate.messages.richpush.internal

import com.clikgate.messages.internal.gate.Placeholders
import org.json.JSONObject

/**
 * One push for the add-on, read from its data: a design to draw ([Draw]) or the clean-up of one already on the
 * phone ([CleanUp]). Everything here comes from the push, which anyone who can send to the app could have written:
 * it names a design and carries values, and nothing of it is drawn until the design's signature holds, except the
 * plain title and text, which are what any push shows.
 */
internal sealed class Push {
    /** Delivery id (`pdl_…` from Clikgate, `srq_…` from the business's server); null for a push without one. */
    abstract val delivery: String?

    /** The notification's identity for later clean-ups (its tag); the delivery id when it has none. */
    abstract val group: String

    abstract val designId: String
    abstract val version: Int
    abstract val variant: String?

    class Draw(
        override val delivery: String?,
        override val group: String,
        override val designId: String,
        override val version: Int,
        override val variant: String?,
        /** The values the sender filled in, each already of the shape its name allows. Never stored. */
        @JvmField val values: Map<String, String>,
        /** `ends_at` (Unix seconds) and `progress` (0 to 100), when sent and within their limits. */
        @JvmField val endsAt: Long?,
        @JvmField val progress: Int?,
        /** The plain version: shown whenever the design can't be. */
        @JvmField val fallbackTitle: String,
        @JvmField val fallbackText: String,
        /** What a tap on the plain version opens (as on today's plain push); null opens the app. */
        @JvmField val fallbackLink: String?,
        /** Not shown after this, milliseconds; 0 for no end. */
        @JvmField val expiresMs: Long,
        /** The notification channel the app made for it; null for the add-on's own. */
        @JvmField val channel: String?,
    ) : Push()

    class CleanUp(
        override val delivery: String?,
        override val group: String,
        override val designId: String,
        override val version: Int,
        override val variant: String?,
        /** True: replace the notification by the design's signed "done" state. False: take it off. */
        @JvmField val done: Boolean,
    ) : Push()

    companion object {
        const val TYPE = "cg_t"
        const val DRAW = "rp"
        const val CLEAN_UP = "rpc"
        const val DELIVERY = "cg_d"
        const val DESIGN = "cg_m"
        const val VERSION = "cg_v"
        const val VARIANT = "cg_a"
        const val GROUP = "cg_g"
        const val TITLE = "cg_ft"
        const val TEXT = "cg_fb"
        const val LINK = "cg_l"
        const val VALUES = "cg_x"
        const val EXPIRES = "cg_e"
        const val CHANNEL = "cg_ch"
        const val HOW = "cg_c"

        /** The names a design's text may hold, besides the two numbers. */
        private val TEXT_VALUES = arrayOf("reward_amount", "campaign_name", "first_name_of_referrer", "partner_display_name")
        private const val MAX_VALUES_BYTES = 512

        /**
         * The plain version alone of a design push that can't be drawn here (its design, version or variant can't be
         * read, or the add-on doesn't match the app's Clikgate Engage): its title, text and link, as any push shows
         * them. Null when it isn't a design push, has no title or has ended.
         */
        fun plainOnly(data: Map<String, *>, nowMs: Long = System.currentTimeMillis()): Draw? {
            if (data[TYPE] != DRAW) return null
            val title = (data[TITLE] as? String)?.trim()?.takeIf { it.isNotEmpty() }?.take(65) ?: return null
            val expires = (data[EXPIRES] as? String)?.toLongOrNull()?.takeIf { it > 0 }?.times(1000) ?: 0L
            if (expires != 0L && nowMs >= expires) return null
            val group = (data[GROUP] as? String)?.takeIf { Ids.group(it) } ?: (data[DELIVERY] as? String)?.takeIf { Ids.delivery(it) } ?: "plain"
            return Draw(
                null, group, "", 0, null, emptyMap(), null, null, title, (data[TEXT] as? String)?.trim()?.take(240) ?: "",
                (data[LINK] as? String)?.takeIf { it.length <= 2_000 }, expires, (data[CHANNEL] as? String)?.takeIf { it.isNotEmpty() && it.length <= 100 },
            )
        }

        /** True when [data] is a push for this add-on (to draw or to clean up). */
        fun isOurs(data: Map<String, *>?): Boolean = data?.get(TYPE).let { it == DRAW || it == CLEAN_UP }

        /** The push in [data], or null when it isn't one for this add-on or can't be read. */
        fun read(data: Map<String, *>, nowMs: Long = System.currentTimeMillis()): Push? {
            fun s(key: String): String? = data[key] as? String
            val type = s(TYPE)
            val delivery = s(DELIVERY)?.takeIf { Ids.delivery(it) }
            val design = s(DESIGN)?.takeIf { Ids.message(it) } ?: return null
            val version = s(VERSION)?.toIntOrNull()?.takeIf { it >= 1 } ?: return null
            val variant = s(VARIANT)?.let { v -> v.takeIf { Ids.variant(it) } ?: return null }
            val group = s(GROUP)?.takeIf { Ids.group(it) } ?: delivery ?: return null
            if (type == CLEAN_UP) {
                val done = when (s(HOW)) {
                    "done" -> true
                    "dismiss" -> false
                    else -> return null
                }
                return CleanUp(delivery, group, design, version, variant, done)
            }
            if (type != DRAW) return null
            // A design push without its plain title is never one: the plain version must be there to fall back on
            val title = s(TITLE)?.trim()?.takeIf { it.isNotEmpty() }?.take(65) ?: return null
            val text = s(TEXT)?.trim()?.take(240) ?: ""
            val link = s(LINK)?.takeIf { it.length <= 2_000 }
            val expires = s(EXPIRES)?.toLongOrNull()?.takeIf { it > 0 }?.times(1000) ?: 0L
            val channel = s(CHANNEL)?.takeIf { it.isNotEmpty() && it.length <= 100 }
            val values = HashMap<String, String>()
            var endsAt: Long? = null
            var progress: Int? = null
            val raw = s(VALUES)
            if (raw != null && raw.toByteArray(Charsets.UTF_8).size <= MAX_VALUES_BYTES) {
                val o = try {
                    JSONObject(raw)
                } catch (_: Exception) {
                    null
                }
                if (o != null) {
                    // The two numbers: integers within their limits, never text
                    (o.opt("ends_at") as? Number)?.let { n ->
                        val v = n.toLong()
                        if (n.toDouble() == v.toDouble() && v * 1000 > nowMs - DAY_MS && v * 1000 < nowMs + 366 * DAY_MS) endsAt = v
                    }
                    (o.opt("progress") as? Number)?.let { n ->
                        val v = n.toInt()
                        if (n.toDouble() == v.toDouble() && v in 0..100) progress = v
                    }
                    // The texts: exactly the shapes in-app messages allow, checked by the same code
                    for (name in TEXT_VALUES) {
                        val v = o.opt(name) as? String ?: continue
                        Placeholders.accept(name, v)?.let { values[name] = it }
                    }
                }
            }
            return Draw(delivery, group, design, version, variant, values, endsAt, progress, title, text, link, expires, channel)
        }

        private const val DAY_MS = 86_400_000L
    }
}

/** What ids and names may look like. Anything else is refused, never cut to fit. */
internal object Ids {
    private fun word(s: String, min: Int, max: Int, signs: String): Boolean =
        s.length in min..max && s.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it in signs }

    private fun prefixed(s: String, prefix: String): Boolean =
        s.length == prefix.length + 26 && s.startsWith(prefix) && word(s.substring(prefix.length), 26, 26, "")

    /** As Clikgate makes them: `pdl_` (its own sends) or `srq_` (the business's server) and 26 letters and digits. */
    fun delivery(s: String): Boolean = prefixed(s, "pdl_") || prefixed(s, "srq_")
    fun message(s: String): Boolean = prefixed(s, "iam_")
    fun group(s: String): Boolean = prefixed(s, "pug_")
    fun variant(s: String): Boolean = s.length == 1 && s[0] in 'a'..'e'
    fun button(s: String): Boolean = word(s, 1, 40, "_-")
}
