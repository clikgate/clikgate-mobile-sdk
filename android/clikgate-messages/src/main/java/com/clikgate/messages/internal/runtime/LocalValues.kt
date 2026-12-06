package com.clikgate.messages.internal.runtime

import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.safety.MessageThreads
import java.util.concurrent.Future
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * The names in a message's texts that the app itself gives values for, as the signed message lists them, and what
 * stands in for a value the app doesn't give ([fallbacks], by name; a text may carry its own: `{name|fallback}`).
 */
internal class LocalNames(
    @JvmField val names: Set<String>,
    @JvmField val fallbacks: Map<String, String> = emptyMap(),
    /** The most characters of a value that are shown (never more than [LocalValues.MAX_CHARS]). */
    @JvmField val limit: Int = LocalValues.MAX_CHARS,
)

/**
 * A message's texts after the app's values went in. [fromApp] names the texts that hold one: a picture of the
 * message taken for somebody else covers those.
 */
internal class LocalTexts(texts: Map<String, String>, @JvmField val fromApp: Set<String>) : HashMap<String, String>(texts)

/** The app's own function that gives values. Called off the main thread; [answer] may be called on any thread, once. */
internal fun interface LocalValueSource {
    fun values(needed: List<String>, answer: (Map<*, *>?) -> Unit)
}

/**
 * Values the app gives for a message, on the phone, just before the message is drawn.
 *
 * - **Asked late and only when needed:** each time a message whose texts hold one of its [LocalNames] is about to
 *   be drawn, for the names that message uses and the app declared, and never otherwise.
 * - **Matched by name.** A name the app didn't declare, or the message doesn't list, is never filled in.
 * - **Never kept:** a value lives in the texts of that one drawing. It is not stored, not remembered for the next
 *   drawing, not logged, and nothing here sends anything anywhere.
 * - **Plain text only:** a value goes into the words of a text, a heading, a button's label or an image's
 *   description, and nowhere else. What a tap does, a link and a picture's address are read from the signed
 *   layout, which is never touched. A value is cut to [MAX_CHARS] characters, control characters are taken out,
 *   and what was put in is never read again for names.
 * - **Never in the way:** an answer that takes longer than [WAIT_MS], isn't text, or a function that throws gives
 *   the fallback, and the message shows on time. While the app's function is still running from an earlier
 *   question, it isn't asked again.
 */
internal object LocalValues {
    const val MAX_CHARS = 60
    const val WAIT_MS = 300L
    private const val MAX_NAME = 40
    private const val MAX_FALLBACK = 120

    /** The names the app said it can give values for. Only these are ever asked for. */
    @Volatile
    @JvmField
    var declared: Set<String> = emptySet()

    @Volatile
    @JvmField
    var source: LocalValueSource? = null

    /** The app's function is running. */
    private val asking = AtomicBoolean()

    /**
     * Fills [local]'s names in [input]'s texts and hands the result to [then], on the state thread (or at once,
     * on the calling thread, when the texts hold none of them). [lost] runs instead when the work can't go on.
     */
    fun fill(input: RenderInput, local: LocalNames, lost: () -> Unit, then: (RenderInput) -> Unit) {
        val used = LinkedHashSet<String>()
        for (words in input.texts.values) scan(words, local, null, null, used)
        if (used.isEmpty()) return then(input)
        val known = declared
        val ask = used.filter { it in known }
        val app = source
        if (ask.isEmpty() || app == null || !asking.compareAndSet(false, true)) return then(put(input, local, null, ask))
        val settled = AtomicBoolean()
        val timer = AtomicReference<Future<*>?>()
        val finish = { got: Map<*, *>? ->
            if (settled.compareAndSet(false, true)) {
                timer.get()?.cancel(false)
                MessageThreads.onState(lost) { then(put(input, local, got, ask)) }
            }
        }
        val wait = MessageThreads.onStateLater(WAIT_MS) { finish(null) }
        timer.set(wait)
        val queued = wait != null && MessageThreads.onWork({ asking.set(false) }) {
            try {
                app.values(ask) { answer -> finish(answer) }
            } catch (_: Throwable) {
                // The app's own function failed: its words are not ours to log, and the message shows without them
                finish(null)
            } finally {
                asking.set(false)
            }
        }
        if (!queued) {
            if (wait == null) asking.set(false)
            finish(null)
        }
    }

    /** [input] with every name of [local] replaced: by the app's value when [got] has a usable one, else a fallback. */
    private fun put(input: RenderInput, local: LocalNames, got: Map<*, *>?, asked: List<String>): RenderInput {
        val limit = local.limit.coerceIn(1, MAX_CHARS)
        val values = HashMap<String, String>()
        if (got != null) for (name in asked) clean(got[name], limit)?.let { values[name] = it }
        val out = HashMap<String, String>(input.texts.size)
        val fromApp = HashSet<String>()
        val text = StringBuilder()
        val hit = BooleanArray(1)
        for ((id, words) in input.texts) {
            if ('{' !in words) {
                out[id] = words
                continue
            }
            text.setLength(0)
            hit[0] = false
            scan(words, local, values, text, null, hit)
            out[id] = text.toString()
            if (hit[0]) fromApp.add(id)
        }
        return input.withTexts(LocalTexts(out, fromApp))
    }

    /**
     * Goes through [words] once. With [into]: writes them there with each `{{name}}`, `{{name|fallback}}`, `{name}`
     * or `{name|fallback}` of [local] replaced ([hit] is set when a value of the app's went in). With [found]: collects the names used.
     * A `{` that doesn't start a name of [local] is a `{`.
     */
    private fun scan(
        words: String,
        local: LocalNames,
        values: Map<String, String>?,
        into: StringBuilder?,
        found: MutableSet<String>?,
        hit: BooleanArray? = null,
    ) {
        var i = 0
        while (i < words.length) {
            val open = words.indexOf('{', i)
            if (open < 0) {
                into?.append(words, i, words.length)
                return
            }
            into?.append(words, i, open)
            // The double-brace form the editor writes: `{{name}}` or `{{name|fallback}}`
            val use = Variables.at(words, open)
            if (use != null && use.name in local.names) {
                found?.add(use.name)
                if (into != null) write(into, use.name, use.own, local, values, hit)
                i = use.end
                continue
            }
            var end = open + 1
            while (end < words.length && end - open <= MAX_NAME && nameChar(words[end])) end++
            val name = words.substring(open + 1, end)
            var close = -1
            var own: String? = null
            if (name in local.names && end < words.length) {
                if (words[end] == '}') {
                    close = end
                } else if (words[end] == '|') {
                    val stop = words.indexOf('}', end + 1)
                    if (stop in 0..(end + 1 + MAX_FALLBACK) && words.indexOf('{', end + 1).let { it < 0 || it > stop }) {
                        close = stop
                        own = words.substring(end + 1, stop)
                    }
                }
            }
            if (close < 0) {
                into?.append('{')
                i = open + 1
                continue
            }
            found?.add(name)
            if (into != null) write(into, name, own, local, values, hit)
            i = close + 1
        }
    }

    /** Writes the app's value for [name] into [into] when [values] has one ([hit] is then set), else a fallback. */
    private fun write(into: StringBuilder, name: String, own: String?, local: LocalNames, values: Map<String, String>?, hit: BooleanArray?) {
        val value = values?.get(name)
        if (value != null) {
            // A piece of its own: a value in another script can't change the order of the words around it
            into.append('\u2068').append(value).append('\u2069')
            hit?.set(0, true)
        } else {
            into.append(own ?: local.fallbacks[name].orEmpty())
        }
    }

    private fun nameChar(c: Char): Boolean = c in 'a'..'z' || c in 'A'..'Z' || c in '0'..'9' || c == '_'

    /**
     * [value] as plain text of at most [limit] characters, or null when it isn't text or nothing of it is left.
     * Taken out: control characters (line breaks and tabs among them), the marks that turn the direction of text,
     * line and paragraph separators and halves of a character.
     */
    fun clean(value: Any?, limit: Int): String? {
        val text = value as? String ?: return null
        val out = StringBuilder(minOf(text.length, limit * 2))
        var n = 0
        var i = 0
        while (i < text.length && n < limit) {
            val c = text.codePointAt(i)
            i += Character.charCount(c)
            if (c < 0x20 || c in 0x7F..0x9F || c in 0xD800..0xDFFF || c == 0x061C || c == 0x200E || c == 0x200F ||
                c in 0x2028..0x202E || c in 0x2066..0x2069 || c == 0xFEFF
            ) {
                continue
            }
            out.appendCodePoint(c)
            n++
        }
        return out.toString().trim().takeIf { it.isNotEmpty() }
    }

    fun resetForTests() {
        declared = emptySet()
        source = null
        asking.set(false)
    }
}
