package com.clikgate.messages.internal.runtime

/**
 * The double-brace form of a variable in a message's words: `{{name}}`, or `{{name|fallback}}` with a fallback for
 * that one use. Spaces around the name are allowed; neither part may hold a brace. Clikgate's own five values may
 * also be written with single braces (`{campaign_name}`), which [com.clikgate.messages.internal.manifest.Languages]
 * reads.
 */
internal object Variables {
    /** One use: the index just past its closing braces, the name, and the use's own fallback (null: none given). */
    class Use(@JvmField val end: Int, @JvmField val name: String, @JvmField val own: String?)

    /** The use that starts at [open] in [text], or null when no well-formed double-brace use starts there. */
    fun at(text: String, open: Int): Use? {
        if (open + 1 >= text.length || text[open] != '{' || text[open + 1] != '{') return null
        var i = open + 2
        while (i < text.length && text[i] != '{' && text[i] != '}' && text[i] != '|') i++
        if (i >= text.length || text[i] == '{') return null
        val name = text.substring(open + 2, i).trim()
        var own: String? = null
        if (text[i] == '|') {
            val start = i + 1
            i = start
            while (i < text.length && text[i] != '{' && text[i] != '}') i++
            if (i >= text.length || text[i] == '{') return null
            own = text.substring(start, i)
        }
        if (i + 1 >= text.length || text[i + 1] != '}') return null
        return Use(i + 2, name, own)
    }

    /** True when [name] is a name a variable may have: a letter, then up to 39 letters, digits or underscores. */
    fun valid(name: String): Boolean =
        name.length in 1..40 && name[0].let { it in 'a'..'z' || it in 'A'..'Z' } &&
            name.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it == '_' }

    /** The names of every double-brace use in [text], in order. */
    fun names(text: String): List<String> {
        val out = ArrayList<String>()
        var i = text.indexOf("{{")
        while (i >= 0) {
            val use = at(text, i)
            if (use != null) {
                out.add(use.name)
                i = text.indexOf("{{", use.end)
            } else {
                i = text.indexOf("{{", i + 1)
            }
        }
        return out
    }
}
