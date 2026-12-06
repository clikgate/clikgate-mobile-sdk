package com.clikgate.messages.internal.manifest

import android.annotation.SuppressLint
import android.app.LocaleConfig
import android.app.LocaleManager
import android.content.Context
import android.content.res.Configuration
import android.content.res.Resources
import android.os.Build
import android.os.LocaleList
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.layout.Block
import com.clikgate.messages.internal.layout.ParsedMessage
import com.clikgate.messages.internal.runtime.Variables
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
    // L62: right-to-left languages, and the scripts that decide whatever the language
    private val RTL = setOf("ar", "arc", "ckb", "dv", "fa", "he", "ks", "ku", "nqo", "ps", "sd", "syr", "ug", "ur", "yi")
    private val RTL_SCRIPTS = setOf("arab", "hebr", "thaa", "syrc", "nkoo", "adlm", "rohg")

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

    /** L62: a script subtag decides when there is one (`ku-Latn`, `pa-Arab`); else the language. */
    fun rtl(code: String): Boolean {
        val parts = code.replace('_', '-').split('-').filter { it.isNotEmpty() }.map { it.lowercase(Locale.ROOT) }
        if (parts.isEmpty()) return false
        val script = parts.drop(1).firstOrNull { it.length == 4 && it.all(Char::isLetter) }
        return if (script != null) script in RTL_SCRIPTS else parts[0] in RTL
    }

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

    /**
     * The words of one language version, placeholders filled. A text that uses one of the app's own translation
     * keys takes the app's words when the key resolves ([own]), else the typed text. Texts with no words are left
     * out. The layout engine then refuses a message whose heading, text, badge or button has none (`text_missing`);
     * a countdown's or a progress bar's caption with none is an empty caption, and an image with no description is
     * drawn and passed by screen readers.
     */
    fun texts(
        parsed: ParsedMessage, words: JSONObject?, values: Map<String, String>, fallbacks: JSONObject?, double: Double? = null,
        own: (String) -> String?,
    ): Map<String, String> {
        val out = HashMap<String, String>()
        fun typed(id: String?) {
            if (id == null || id in out) return
            (words?.opt(id) as? String)?.let { out[id] = fill(it, values, fallbacks, double) }
        }
        fun walk(b: Block?) {
            if (b == null) return
            for (id in arrayOf(b.textId, b.altId, b.labelId)) {
                if (id == null || id in out) continue
                val key = if (id == b.textId) b.translationKey else null
                val mine = key?.let(own)?.takeIf { it.isNotEmpty() }
                if (mine != null) out[id] = mine else typed(id)
            }
            // What a screen reader says for a tappable block
            typed(b.tapLabelId)
            for (c in b.children) walk(c)
        }
        for (f in parsed.frames) {
            typed(f.tapLabelId)
            walk(f.root)
            walk(f.darkRoot)
        }
        return out
    }

    /** The app's own words for [key] in [language] from its string resources (`wallet.fund_now` is `wallet_fund_now`). */
    @SuppressLint("DiscouragedApi")
    fun appString(context: Context, key: String, language: String): String? = try {
        val name = key.replace('.', '_').replace('-', '_')
        val id = context.resources.getIdentifier(name, "string", context.packageName)
        if (id == 0) {
            null
        } else {
            val config = Configuration(context.resources.configuration)
            config.setLocale(Locale.forLanguageTag(language))
            context.createConfigurationContext(config).resources.getString(id)
        }
    } catch (_: Throwable) {
        null
    }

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

    /** The languages the app declares in its locale config (Android 13+); empty elsewhere. */
    fun appLanguages(context: Context): List<String> = try {
        if (Build.VERSION.SDK_INT >= 33) {
            val list: LocaleList? = LocaleConfig(context).supportedLocales
            if (list == null) emptyList() else (0 until list.size()).mapNotNull { normalize(list[it].toLanguageTag()) }.distinct().sorted()
        } else {
            emptyList()
        }
    } catch (_: Throwable) {
        emptyList()
    }

    fun phoneLanguage(): String? = try {
        normalize(first(Resources.getSystem().configuration))
    } catch (_: Throwable) {
        null
    }

    private fun first(config: Configuration): String =
        if (Build.VERSION.SDK_INT >= 24) config.locales[0].toLanguageTag() else @Suppress("DEPRECATION") config.locale.toLanguageTag()
}
