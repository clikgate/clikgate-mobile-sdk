package com.clikgate.messages.internal.layout

import com.clikgate.messages.internal.safety.Deadline

/** A text broken into lines for a width: the lines as drawn, and each line's width. */
internal class TextLines(@JvmField val lines: List<String>, @JvmField val widths: DoubleArray) {
    /** The widest line's width (0 for no lines). */
    val widest: Double
        get() {
            var w = 0.0
            for (x in widths) if (x > w) w = x
            return w
        }
}

/**
 * How text is broken into lines: the one rule every platform and the dashboard's preview follow, so a message has the
 * same lines everywhere. The platform's own line breaking is not used.
 *
 * - A line holds as many whole words as fit the width (spaces at the end of a line don't count). A line break in
 *   the text starts a line.
 * - A word wider than the whole line is broken between letters.
 * - Widths are measured on the whole line, so the spacing the font puts between two letters counts.
 */
internal object TextBreaker {
    /** L52, L53: the only tolerance of a fit. */
    private const val EPSILON = 0.01

    /**
     * Breaks [text] at [width]. [measure] gives a line's width in the same unit as [width]: the line's own
     * advance at the block's font size, plus the letter spacing once for every letter. An empty text has no lines.
     * Work thread; [deadline] is checked between words.
     */
    fun breakLines(text: String, width: Double, deadline: Deadline?, measure: (String) -> Double): TextLines {
        val lines = ArrayList<String>()
        if (isBlank(text)) return TextLines(lines, DoubleArray(0))
        // L52: the width is at least 1
        val limit = (if (width.isNaN() || width < 1.0) 1.0 else width) + EPSILON
        var start = 0
        while (start <= text.length) {
            var end = text.indexOf('\n', start)
            if (end < 0) end = text.length
            paragraph(text, start, end, limit, deadline, measure, lines)
            start = end + 1
        }
        val widths = DoubleArray(lines.size)
        for (i in lines.indices) widths[i] = if (lines[i].isEmpty()) 0.0 else measure(lines[i])
        return TextLines(lines, widths)
    }

    private fun paragraph(
        text: String, from: Int, to: Int, limit: Double, deadline: Deadline?, measure: (String) -> Double, out: MutableList<String>,
    ) {
        val line = StringBuilder()
        var i = from
        while (i < to) {
            deadline?.check()
            // The next run of spaces, or the next word
            val space = isSpace(text[i])
            var j = i + 1
            while (j < to && isSpace(text[j]) == space) j++
            val token = text.substring(i, j)
            i = j
            if (space) {
                // Spaces count only between two words of the same line
                if (line.isNotEmpty()) line.append(token)
                continue
            }
            val candidate = trimEnd(line.toString() + token)
            if (measure(candidate) <= limit) {
                line.append(token)
                continue
            }
            if (!isBlank(line)) {
                out.add(trimEnd(line.toString()))
                line.setLength(0)
            } else {
                line.setLength(0)
            }
            if (measure(token) > limit) {
                // Wider than a whole line: broken between letters (never inside one)
                val current = StringBuilder()
                var k = 0
                while (k < token.length) {
                    val letter = Character.charCount(token.codePointAt(k))
                    val next = token.substring(k, k + letter)
                    if (current.isNotEmpty() && measure(current.toString() + next) > limit) {
                        out.add(current.toString())
                        current.setLength(0)
                    }
                    current.append(next)
                    k += letter
                }
                line.append(current)
            } else {
                line.append(token)
            }
        }
        out.add(trimEnd(line.toString()))
    }

    /** A space in the sense of the rule: anything that separates words, the no-break space included. */
    private fun isSpace(c: Char): Boolean = Character.isWhitespace(c) || Character.isSpaceChar(c) || c == '\u0085'

    private fun isBlank(text: CharSequence): Boolean {
        for (c in text) if (!isSpace(c)) return false
        return true
    }

    private fun trimEnd(text: String): String {
        var end = text.length
        while (end > 0 && isSpace(text[end - 1])) end--
        return if (end == text.length) text else text.substring(0, end)
    }
}
