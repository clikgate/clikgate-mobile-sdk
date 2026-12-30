package com.clikgate.richpush.internal.kit

import android.app.LocaleManager
import android.content.Context
import android.content.res.Configuration
import android.content.res.Resources
import android.os.Build
import java.util.Locale
import org.json.JSONObject

/**
 * Language codes, which version of a message a person sees, and its words.
 *
 * Clikgate follows the app's language, not the phone's. Codes are BCP-47 (`en-NG`, `pcm`, `yo`, `ha`, `ig`, `fr`).
 * The version shown is the first that exists of: the exact code, the base language, the message's own fallback,
 * the organisation's default language. Nigerian Pidgin never falls back to English unless the message says so, and
 * a message set to "don't show if not translated" is left out instead.
 */
internal object Languages {

    /** `en_ng` to `en-NG`, `zh-hant-tw` to `zh-Hant-TW`; null unless it is a language code. */
    fun normalize(code: String?): String? {
        val text = code?.trim()?.replace('_', '-') ?: return null
        if (text.isEmpty() || text.length > 35) return null
        val parts = text.split('-')
        val first = parts[0]
        if (first.length !in 2..3 || !first.all { it in 'a'..'z' || it in 'A'..'Z' }) return null
        val out = StringBuilder(first.lowercase(Locale.ROOT))
        for (i in 1 until parts.size) {
            val p = parts[i]
            if (p.length !in 1..8 || !p.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' }) return null
            out.append('-').append(
                when {
                    p.length == 2 && p.all { it.isLetter() } -> p.uppercase(Locale.ROOT)
                    p.length == 4 -> p.substring(0, 1).uppercase(Locale.ROOT) + p.substring(1).lowercase(Locale.ROOT)
                    else -> p.lowercase(Locale.ROOT)
                },
            )
        }
        return out.toString()
    }

    fun base(code: String): String = code.substringBefore('-').lowercase(Locale.ROOT)

    /**
     * The translations key to show for an app in [app], among [available]; null: don't show the message.
     * The second value is true when the person sees another language than the app's (a fallback).
     */
    fun choose(
        app: String, available: Collection<String>, messageDefault: String?, orgDefault: String?, hide: Boolean, pidginToEnglish: Boolean,
    ): Pair<String, Boolean>? {
        val wanted = normalize(app) ?: app
        val index = HashMap<String, String>()
        for (key in available.sorted()) {
            val k = (normalize(key) ?: key).lowercase(Locale.ROOT)
            if (k !in index) index[k] = key
        }
        index[wanted.lowercase(Locale.ROOT)]?.let { return it to false }
        val wantedBase = base(wanted)
        index[wantedBase]?.let { return it to false }
        available.sorted().firstOrNull { base(it) == wantedBase }?.let { return it to false }
        if (hide) return null
        for (fallback in arrayOf(messageDefault, orgDefault)) {
            if (fallback == null) continue
            if (wantedBase == "pcm" && !pidginToEnglish && base(fallback) == "en") continue
            val key = index[(normalize(fallback) ?: fallback).lowercase(Locale.ROOT)] ?: index[base(fallback)]
            if (key != null) return key to true
        }
        return null
    }

    /**
     * Replaces each of the five placeholders with its value, else the message's fallback text, else nothing. A
     * placeholder is `{`, one of the five names and `}`, written exactly so. The text is gone through once, from
     * its start: what is put in is never looked at for placeholders again.
     */
    fun fill(text: String, values: Map<String, String>, fallbacks: JSONObject?, double: Double? = null): String {
        if ('{' !in text) return text
        val out = StringBuilder(text.length + 16)
        var i = 0
        while (i < text.length) {
            val open = text.indexOf('{', i)
            if (open < 0) {
                out.append(text, i, text.length)
                break
            }
            out.append(text, i, open)
            val use = if (double != null) Variables.at(text, open) else null
            if (use != null && use.name in SafeAction.PLACEHOLDERS) {
                out.append(double!!.value(use.name, use.own))
                i = use.end
                continue
            }
            if (use != null) {
                // An app variable: the app's value goes in just before the message is drawn, on the phone
                out.append(text, open, use.end)
                i = use.end
                continue
            }
            val name = SafeAction.PLACEHOLDERS.firstOrNull { text.startsWith(it, open + 1) && text.startsWith("}", open + 1 + it.length) }
            if (name == null) {
                out.append('{')
                i = open + 1
            } else {
                out.append(values[name]?.takeIf { it.isNotEmpty() } ?: fallbacks?.optString(name).orEmpty())
                i = open + name.length + 2
            }
        }
        return out.toString()
    }

    /**
     * What Clikgate's own values written `{{name}}` or `{{name|fallback}}` become: the value for this person
     * ([values], already made a piece of its own), else that use's fallback, else the fallback the message lists for
     * the name ([defaults]). With none of them, nothing goes in and [missing] is set: the message isn't shown.
     */
    class Double(private val values: Map<String, String>, private val defaults: Map<String, String>) {
        @JvmField
        var missing = false

        fun value(name: String, own: String?): String {
            values[name]?.takeIf { it.isNotEmpty() }?.let { return it }
            own?.let { return it }
            defaults[name]?.let { return it }
            missing = true
            return ""
        }
    }

    /**
     * [value] as a piece of its own in a text: between a first strong isolate (U+2068) and its end (U+2069), so
     * that a name in another script can't change the order of the signed words around it. For what isn't signed
     * (a value that came with delivery, the phone's own count); a fallback text is signed and goes in as it is.
     */
    fun piece(value: String): String = "\u2068" + value + "\u2069"

    /** The language the app is in now: the per-app language (Android 13+), else the screen's own resources. */
    fun appLanguage(context: Context): String? {
        try {
            if (Build.VERSION.SDK_INT >= 33) {
                val chosen = context.getSystemService(LocaleManager::class.java)?.applicationLocales
                if (chosen != null && !chosen.isEmpty) return normalize(chosen[0].toLanguageTag())
            }
            return normalize(first(context.resources.configuration))
        } catch (_: Throwable) {
            return null
        }
    }

    fun phoneLanguage(): String? = try {
        normalize(first(Resources.getSystem().configuration))
    } catch (_: Throwable) {
        null
    }

    private fun first(config: Configuration): String =
        if (Build.VERSION.SDK_INT >= 24) config.locales[0].toLanguageTag() else @Suppress("DEPRECATION") config.locale.toLanguageTag()
}
