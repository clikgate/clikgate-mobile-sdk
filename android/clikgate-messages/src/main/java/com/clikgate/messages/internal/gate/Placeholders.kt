package com.clikgate.messages.internal.gate

/**
 * The values that fill a message's placeholders (`{campaign_name}`, the referrer's first name, a reward amount)
 * are per person, so they can't be inside the text the organisation signed: they come with the manifest, or with
 * the answer about a link that opened the app. Left alone, whoever controls that channel could write words into a
 * signed message.
 *
 * So every value is treated as hostile. Each placeholder has a narrow shape, the same on every platform and decided
 * by the shared tables alone ([ValueTables]), never by a phone's own Unicode tables. A value that doesn't fit is not
 * used, and the text the organisation signed for that case (its fallback) is shown instead; a message with neither
 * is not shown.
 *
 * - **A name** (the referrer's first name, a campaign's or a partner's name): a few words of letters of one script,
 *   each letter with at most a few marks, single spaces between the words, a little punctuation, few digits or
 *   none. It can't end like a web address, and it can't hold a word nobody should be asked for (a PIN, a one-time
 *   password, a card number), however that word is spelled: in capitals, with look-alike letters or digits, with
 *   marks, spaced out or run together with another word.
 * - **An amount:** one number with a currency before it, after it or both. No leading zero, at most nine digits
 *   before the decimal mark, thousands in threes when it is grouped, at most two digits after the mark. Letters
 *   only as a currency. Seven or more digits are an amount only next to a currency or with commas between the
 *   thousands: a bare run of digits, or groups set apart by spaces or dots, is how a phone number is written.
 *
 * So a value can't carry a sentence, a line break, an address, a phone number or a request for a secret into a
 * signed text. In an address a value is always percent-encoded as one component (see [SafeAction]).
 * `{goal_progress}` is counted on the phone and never taken from outside.
 */
internal object Placeholders {
    /** [value] when it has the shape [name] allows, else null. Never throws. */
    fun accept(name: String, value: String?): String? {
        if (value == null) return null
        val ok = try {
            if (name == "reward_amount") amount(points(value)) else {
                val shape = ValueTables.NAMES.indexOf(name)
                // `goal_progress` is made on the phone from its own numbers, and no other name is ever filled in
                shape >= 0 && name(points(value), ValueTables.LIMITS[shape * 3], ValueTables.LIMITS[shape * 3 + 1], ValueTables.LIMITS[shape * 3 + 2], ValueTables.PUNCTUATION[shape])
            }
        } catch (_: Throwable) {
            false
        }
        return if (ok) value else null
    }

    /** The code points of [text]. Half of a pair on its own is a code point of no script. */
    private fun points(text: String): IntArray {
        val out = IntArray(text.codePointCount(0, text.length))
        var i = 0
        var n = 0
        while (i < text.length) {
            val c = text.codePointAt(i)
            out[n++] = c
            i += Character.charCount(c)
        }
        return out
    }

    private fun digit(c: Int): Boolean = c >= '0'.code && c <= '9'.code

    private fun small(c: Char): Boolean = c in 'a'..'z'

    /** True when [c] is inside one of the `from, to` ranges of [ranges] ([step] numbers each; [script]: the third must be it). */
    private fun within(c: Int, ranges: IntArray, step: Int, script: Int): Boolean {
        var i = 0
        while (i < ranges.size) {
            if (c >= ranges[i] && c <= ranges[i + 1] && (step == 2 || ranges[i + 2] == script)) return true
            i += step
        }
        return false
    }

    /** The script the letter [c] belongs to, or -1 when [c] isn't a letter a value may hold. */
    fun scriptOf(c: Int): Int {
        val t = ValueTables.LETTERS
        var i = 0
        while (i < t.size) {
            if (c < t[i]) return -1
            if (c <= t[i + 1]) return t[i + 2]
            i += 3
        }
        return -1
    }

    /**
     * What the letter [c] is read as when a value is searched for secret words: its Latin letter or letters (`É`
     * is `e`, Cyrillic `Р` is `p`, `ß` is `ss`), or `.` for a letter with no Latin reading.
     */
    fun reading(c: Int): String {
        val runs = ValueTables.RUNS
        var i = 0
        var code = '.'
        while (i < runs.size) {
            if (c >= runs[i] && c <= runs[i + 1]) {
                code = ValueTables.READ[runs[i + 2] + c - runs[i]]
                break
            }
            i += 3
        }
        if (i >= runs.size) {
            val at = java.util.Arrays.binarySearch(ValueTables.ODD, c)
            if (at >= 0) code = ValueTables.ODD_READ[at]
        }
        if (code !in 'A'..'Z') return code.toString()
        // A capital stands for a reading of several letters
        var from = 0
        repeat(code - 'A') { from = ValueTables.MANY.indexOf(' ', from) + 1 }
        val to = ValueTables.MANY.indexOf(' ', from)
        return if (to < 0) ValueTables.MANY.substring(from) else ValueTables.MANY.substring(from, to)
    }

    /** [c] as it reads: a look-alike (`0`, `1`, `l`) is the letter it looks like. */
    private fun look(c: Char): Char {
        val at = ValueTables.LOOKS.indexOf(c)
        return if (at < 0) c else ValueTables.LOOKS_AS[at]
    }

    private const val START = 0
    private const val LETTER = 1
    private const val MARK = 2
    private const val DIGIT = 3
    private const val SPACE = 4
    private const val SIGN = 5

    private const val NONE = 0
    private const val UPPER = 1
    private const val LOWER = 2

    /** A name: letters of one script with their marks, spaces between words, and the punctuation its kind allows. */
    private fun name(points: IntArray, maxCharacters: Int, maxWords: Int, maxDigits: Int, punctuation: String): Boolean {
        if (points.isEmpty() || points.size > maxCharacters) return false
        var script = -1
        var letters = 0
        var digits = 0
        var words = 1
        var marks = 0
        var previous = START
        // For the shapes of an address: one character for each code point, marks left out
        val plain = StringBuilder(points.size)
        // For the secret words: the value's words as they read. A word also ends where its case changes
        val units = ArrayList<String>()
        val unit = StringBuilder()
        // How many capitals the unit ends with, and the case of its last letter (ASCII letters only)
        var capitals = 0
        var lastCase = NONE
        for (c in points) {
            if (c == ' '.code) {
                if (previous == START || previous == SPACE) return false
                words++
                plain.append(' ')
                if (unit.isNotEmpty()) units.add(unit.toString())
                unit.setLength(0)
                capitals = 0
                lastCase = NONE
                previous = SPACE
            } else if (digit(c)) {
                digits++
                plain.append(c.toChar())
                unit.append(look(c.toChar()))
                capitals = 0
                lastCase = NONE
                previous = DIGIT
            } else if (c <= 0xffff && punctuation.indexOf(c.toChar()) >= 0) {
                plain.append(c.toChar())
                if (unit.isNotEmpty()) units.add(unit.toString())
                unit.setLength(0)
                capitals = 0
                lastCase = NONE
                previous = SIGN
            } else if (within(c, ValueTables.MARKS, 2, 0) || (script >= 0 && within(c, ValueTables.SCRIPT_MARKS, 3, script))) {
                // A mark stands on a letter, and a letter carries only a few
                if (previous != LETTER && previous != MARK) return false
                if (++marks > ValueTables.MAX_MARKS) return false
                previous = MARK
            } else {
                val own = scriptOf(c)
                // Every letter of a value is of one script: a look-alike from another script has no place in it
                if (own < 0 || (script >= 0 && own != script)) return false
                script = own
                letters++
                marks = 0
                val read = reading(c)
                val case = if (c >= 'A'.code && c <= 'Z'.code) UPPER else if (c >= 'a'.code && c <= 'z'.code) LOWER else NONE
                if (lastCase == LOWER && case == UPPER) {
                    // A capital after a small letter starts a word: "EnterPIN" is "Enter", "PIN"
                    if (unit.isNotEmpty()) units.add(unit.toString())
                    unit.setLength(0)
                } else if (case == LOWER && capitals >= 2) {
                    // After a run of capitals, the last capital may end that word or start the next, so it stands
                    // alone: "PINcode" is "PI", "N", "code". Neighbours are also read together
                    val last = unit[unit.length - 1]
                    unit.setLength(unit.length - 1)
                    if (unit.isNotEmpty()) units.add(unit.toString())
                    unit.setLength(0)
                    units.add(last.toString())
                }
                for (r in read) unit.append(look(r))
                capitals = if (case == UPPER) capitals + 1 else 0
                lastCase = case
                plain.append(if (read == ".") 'x' else read[0])
                previous = LETTER
            }
        }
        if (unit.isNotEmpty()) units.add(unit.toString())
        if (previous == SPACE || letters < 1 || digits > maxDigits || words > maxWords) return false
        if (address(plain)) return false
        return !secret(units)
    }

    /**
     * How a web address is written: "www." in any case; a "." with two letters straight after it; or a "." between
     * a letter and two characters that read as letters ("help.c0m", "help.1o").
     */
    private fun address(plain: CharSequence): Boolean {
        if (plain.indexOf("www.") >= 0) return true
        for (i in 0 until plain.length - 2) {
            if (plain[i] != '.') continue
            val a = plain[i + 1]
            val b = plain[i + 2]
            if (small(a) && small(b)) return true
            if (i > 0 && small(plain[i - 1]) && (small(a) || a in LETTER_DIGITS) && (small(b) || b in LETTER_DIGITS)) return true
        }
        return false
    }

    private const val LETTER_DIGITS = "013457"

    @Volatile
    private var secrets: Array<List<String>>? = null

    /** The secret words, each as its words. Read from the table the first time a value is checked. */
    private fun secretWords(): Array<List<String>> =
        secrets ?: ValueTables.SECRETS.split('|').map { it.split(' ') }.toTypedArray().also { secrets = it }

    /** [unit] is [word], or [word] with `s` or `es` after it. */
    private fun same(unit: String, word: String): Boolean {
        if (!unit.startsWith(word)) return false
        val more = unit.length - word.length
        return more == 0 || (more == 1 && unit.endsWith("s")) || (more == 2 && unit.endsWith("es"))
    }

    /** True when the words of a value, as they read, hold one of the built-in secret words. */
    private fun secret(units: List<String>): Boolean {
        val all = secretWords()
        for (i in units.indices) {
            val unit = units[i]
            val pair = if (i + 1 < units.size) unit + units[i + 1] else null
            // A run of single characters reads as one word: "P I N", "O.T.P"
            var run = ""
            if (unit.length == 1 && (i == 0 || units[i - 1].length != 1)) {
                val joined = StringBuilder()
                var j = i
                while (j < units.size && units[j].length == 1) joined.append(units[j++])
                run = joined.toString()
            }
            for (words in all) {
                if (words.size == 1) {
                    val word = words[0]
                    if (same(unit, word) || (pair != null && same(pair, word)) || (run.length >= 2 && same(run, word))) return true
                } else if (i + words.size <= units.size) {
                    var k = 0
                    while (k < words.size && same(units[i + k], words[k])) k++
                    if (k == words.size) return true
                }
            }
        }
        return false
    }

    private fun letter(c: Int): Boolean = (c >= 'A'.code && c <= 'Z'.code) || (c >= 'a'.code && c <= 'z'.code)

    private fun gap(c: Int): Boolean = c == ' '.code || c == 0xA0 || c == 0x202F

    /**
     * An amount: a number, with a currency before it, after it or both. The number has no leading zero, at most
     * nine digits before its decimal mark, thousands in threes when it is grouped, and at most two digits after
     * the mark. Letters appear only as a currency word. From [LONG_NUMBER] digits on, a number could be a phone or
     * account number: it is an amount only when something says so.
     */
    private fun amount(points: IntArray): Boolean {
        val n = points.size
        if (n < 1 || n > 24) return false
        var at = 0
        // The code point at [i], or -1 past the end
        fun p(i: Int): Int = if (i < n) points[i] else -1
        fun sign(): Boolean {
            val c = p(at)
            if (c < 0 || c > 0xffff || ValueTables.CURRENCY_SIGNS.indexOf(c.toChar()) < 0) return false
            at++
            return true
        }
        // The letters from here on, in small letters, between spaces: as the lists of words hold them
        fun word(): String {
            val out = StringBuilder(" ")
            while (letter(p(at))) out.append(Character.toLowerCase(points[at++].toChar()))
            return out.append(' ').toString()
        }
        fun space(): Boolean {
            if (!gap(p(at))) return false
            at++
            return true
        }
        // Before the number: a sign, a currency word, or a prefix letter straight before the digits ("N5,000")
        var currency = false
        if (sign()) {
            space()
            currency = true
        } else if (letter(p(at))) {
            val text = word()
            val spaced = space()
            if (!(ValueTables.CURRENCY_WORDS.contains(text) || (!spaced && ValueTables.CURRENCY_PREFIXES.contains(text)))) return false
            currency = true
        }
        // The number
        val from = at
        while (digit(p(at))) at++
        var whole = at - from
        if (whole < 1) return false
        val first = whole
        if (points[from] == '0'.code && first > 1) return false
        val separator = p(at)
        var grouped = false
        if (first <= 3 && points[from] != '0'.code && (separator == ','.code || separator == '.'.code || gap(separator))) {
            // Three digits and no fourth
            while (p(at) == separator && digit(p(at + 1)) && digit(p(at + 2)) && digit(p(at + 3)) && !digit(p(at + 4))) {
                at += 4
                whole += 3
                grouped = true
            }
        }
        if (whole > 9) return false
        // The decimal part: a mark that isn't the grouping separator, then one or two digits
        val mark = p(at)
        if ((mark == '.'.code || mark == ','.code) && !(grouped && mark == separator) && digit(p(at + 1))) {
            val decimals = if (digit(p(at + 2))) 2 else 1
            if (digit(p(at + 1 + decimals))) return false
            at += 1 + decimals
        }
        // After the number: nothing, or a currency with at most one space before it
        val spaced = space()
        if (sign()) {
            currency = true
        } else if (letter(p(at))) {
            if (!ValueTables.CURRENCY_WORDS.contains(word())) return false
            currency = true
        } else if (spaced) {
            return false
        }
        if (at != n) return false
        // A long number is an amount only when something says so: a currency next to it, or commas between its thousands
        return whole < LONG_NUMBER || currency || (grouped && separator == ','.code)
    }

    private const val LONG_NUMBER = 7
}
