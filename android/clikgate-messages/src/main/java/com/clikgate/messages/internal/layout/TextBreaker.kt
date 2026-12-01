package com.clikgate.messages.internal.layout

import com.clikgate.messages.internal.safety.Deadline

/**
 * A text broken into lines for a width: the lines as laid out, each line's width, and whether each line's paragraph
 * is set from the right ([TextRules.rtl]).
 */
internal class TextLines(@JvmField val lines: List<String>, @JvmField val widths: DoubleArray, @JvmField val rtl: BooleanArray) {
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
 *   the text starts a line. Words are separated only by the break spaces of [TextRules]; a no-break space is a letter.
 * - A word wider than the whole line is broken between clusters ([TextRules.clusters]).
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
        if (isBlank(text)) return TextLines(lines, DoubleArray(0), BooleanArray(0))
        val directions = ArrayList<Boolean>()
        // L52: the width is at least 1
        val limit = (if (width.isNaN() || width < 1.0) 1.0 else width) + EPSILON
        var start = 0
        while (start <= text.length) {
            var end = text.indexOf('\n', start)
            if (end < 0) end = text.length
            paragraph(text, start, end, limit, deadline, measure, lines)
            val rtl = TextRules.rtl(text, start, end)
            while (directions.size < lines.size) directions.add(rtl)
            start = end + 1
        }
        val widths = DoubleArray(lines.size)
        for (i in lines.indices) widths[i] = if (lines[i].isEmpty()) 0.0 else measure(lines[i])
        return TextLines(lines, widths, BooleanArray(lines.size) { directions[it] })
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
            if (!onlySpaces(line)) {
                out.add(trimEnd(line.toString()))
                line.setLength(0)
            } else {
                line.setLength(0)
            }
            if (measure(token) > limit) {
                // L53: wider than a whole line: broken between clusters (never inside one)
                val current = StringBuilder()
                for (next in TextRules.clusters(token)) {
                    if (current.isNotEmpty() && measure(current.toString() + next) > limit) {
                        out.add(current.toString())
                        current.setLength(0)
                    }
                    current.append(next)
                }
                line.append(current)
            } else {
                line.append(token)
            }
        }
        out.add(trimEnd(line.toString()))
    }

    private fun isSpace(c: Char): Boolean = TextRules.isBreakSpace(c)

    /** L54: a text of only break spaces, line breaks and direction marks (L53) has no lines. */
    private fun isBlank(text: CharSequence): Boolean {
        for (c in text) if (!isSpace(c) && c != '\n' && !TextRules.isDirectionMark(c.code)) return false
        return true
    }

    private fun onlySpaces(text: CharSequence): Boolean {
        for (c in text) if (!isSpace(c)) return false
        return true
    }

    private fun trimEnd(text: String): String {
        var end = text.length
        while (end > 0 && isSpace(text[end - 1])) end--
        return if (end == text.length) text else text.substring(0, end)
    }
}

/** The text rules every platform follows exactly, with their written lists (never the platform's own). */
internal object TextRules {
    /** L52: a line breaks only at these (U+0009 never reaches layout: [clean] makes it a space). */
    fun isBreakSpace(c: Char): Boolean = c == ' ' || c == '\t' || c == '\u1680' || c in '\u2000'..'\u2006' ||
        c in '\u2008'..'\u200A' || c == '\u205F' || c == '\u3000'

    /** L53: marks that sit on the letter before them, as pairs of first and last code point. */
    private val MARKS = intArrayOf(
        0x0300, 0x036F, 0x0483, 0x0489, 0x0591, 0x05BD, 0x064B, 0x065F, 0x0E31, 0x0E31, 0x0E34, 0x0E3A, 0x0E47, 0x0E4E,
        0x1AB0, 0x1AFF, 0x1DC0, 0x1DFF, 0x20D0, 0x20FF, 0xFE00, 0xFE0F, 0xFE20, 0xFE2F, 0x1F3FB, 0x1F3FF, 0xE0020, 0xE007F,
        0xE0100, 0xE01EF,
    )
    private const val JOINER = 0x200D

    fun isMark(cp: Int): Boolean {
        var i = 0
        while (i < MARKS.size) {
            if (cp >= MARKS[i] && cp <= MARKS[i + 1]) return true
            i += 2
        }
        return false
    }

    private fun regional(cp: Int): Boolean = cp in 0x1F1E6..0x1F1FF

    /**
     * L53: the invisible direction marks U+200E, U+200F and U+2066 to U+2069. A phone draws a value filled in from
     * outside the signed words between U+2068 and U+2069, so they reach layout. They have no width, so they are no
     * letter (L50) and no place to cut a word (L53): each joins the cluster it touches, an isolate opener (U+2066 to
     * U+2068) the one after it, the others the one before it; with nothing on that side within the word, the other.
     */
    fun isDirectionMark(cp: Int): Boolean = cp == 0x200E || cp == 0x200F || cp in 0x2066..0x2069

    /**
     * L53: the pieces a long word may be broken between: never before a mark, never next to a zero-width joiner,
     * never inside a pair of regional indicators (counted from the start of a run), never at a direction mark.
     */
    fun clusters(word: String): List<String> {
        val out = ArrayList<StringBuilder>()
        // Direction marks waiting for the cluster after them
        val pending = StringBuilder()
        var run = 0
        var i = 0
        while (i < word.length) {
            val cp = word.codePointAt(i)
            i += Character.charCount(cp)
            if (isDirectionMark(cp)) {
                if (cp in 0x2066..0x2068 || out.isEmpty()) pending.appendCodePoint(cp) else out[out.size - 1].appendCodePoint(cp)
                continue
            }
            val joined = out.isNotEmpty() && pending.isEmpty() && (isMark(cp) || cp == JOINER || out[out.size - 1].endsWithJoiner() ||
                (regional(cp) && run % 2 == 1))
            run = if (regional(cp)) run + 1 else 0
            if (joined) {
                out[out.size - 1].appendCodePoint(cp)
            } else {
                out.add(StringBuilder(pending).appendCodePoint(cp))
                pending.setLength(0)
            }
        }
        if (pending.isNotEmpty()) if (out.isEmpty()) out.add(pending) else out[out.size - 1].append(pending)
        return out.map { it.toString() }
    }

    private fun StringBuilder.endsWithJoiner(): Boolean = isNotEmpty() && this[length - 1].code == JOINER

    /** L50: the letters that get letter spacing: one per cluster, as each is drawn (direction marks only: none). */
    fun letters(text: String): Int {
        var n = 0
        for (c in clusters(text)) if (!marksOnly(c)) n++
        return n
    }

    /** Whether [text] has nothing but direction marks (an empty text too). */
    fun marksOnly(text: CharSequence): Boolean {
        for (c in text) if (!isDirectionMark(c.code)) return false
        return true
    }

    /**
     * L62: a paragraph ([from] to [to] of [text]) is set from the right when its first left-or-right letter is a
     * right-to-left one, from the left otherwise (also when it has none). Letters inside an isolate (U+2066 to
     * U+2068 ... U+2069) are passed over.
     */
    fun rtl(text: String, from: Int, to: Int): Boolean {
        var inside = 0
        var i = from
        while (i < to) {
            val cp = text.codePointAt(i)
            i += Character.charCount(cp)
            when {
                cp in 0x2066..0x2068 -> inside++
                cp == 0x2069 -> if (inside > 0) inside--
                inside == 0 -> when (Character.getDirectionality(cp)) {
                    Character.DIRECTIONALITY_LEFT_TO_RIGHT -> return false
                    Character.DIRECTIONALITY_RIGHT_TO_LEFT, Character.DIRECTIONALITY_RIGHT_TO_LEFT_ARABIC -> return true
                }
            }
        }
        return false
    }

    /**
     * L57: a text as layout reads it: line separators become a line break, a tab a space, and every other control
     * character is dropped. Only for layout: the text itself is never changed.
     */
    fun clean(text: String): String {
        var dirty = false
        for (c in text) if (c < ' ' && c != '\n' || c in '\u007F'..'\u009F' || c == '\u2028' || c == '\u2029') { dirty = true; break }
        if (!dirty) return text
        val out = StringBuilder(text.length)
        var i = 0
        while (i < text.length) {
            val c = text[i]
            when {
                c == '\r' -> {
                    out.append('\n')
                    if (i + 1 < text.length && text[i + 1] == '\n') i++
                }
                c == '\u2028' || c == '\u2029' || c == '\u0085' -> out.append('\n')
                c == '\t' -> out.append(' ')
                c == '\n' -> out.append(c)
                c < ' ' || c in '\u007F'..'\u009F' -> Unit
                else -> out.append(c)
            }
            i++
        }
        return out.toString()
    }

    /** L33: the text without break spaces at either end. */
    fun trim(text: String): String {
        var start = 0
        var end = text.length
        while (start < end && isBreakSpace(text[start])) start++
        while (end > start && isBreakSpace(text[end - 1])) end--
        return text.substring(start, end)
    }
}
