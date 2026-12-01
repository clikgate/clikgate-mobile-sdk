package com.clikgate.messages.internal.gate

/**
 * The values that fill a message's placeholders (`{campaign_name}`, the referrer's first name) are per person, so
 * they can't be inside the text the organisation signed: they come with the manifest, or with the answer about a
 * link that opened the app. Left alone, whoever controls that channel could write words into a signed message.
 *
 * So every value is treated as hostile. Each placeholder has a narrow shape, the same on every platform; a value
 * that doesn't fit it is not used, and the text the organisation signed for that case (its fallback) is shown
 * instead. A message with neither is not shown. So a value can't carry a line break, an `@`, a `:`, a link or a
 * phone number into a signed text. A character is a code point; a letter, a combining mark and a currency sign are
 * what the platform's Unicode tables say they are; a digit is `0` to `9` only. In an address a value is always percent-encoded as one component (see
 * [SafeAction]).
 */
internal object Placeholders {
    /** [value] when it has the shape [name] allows, else null. */
    fun accept(name: String, value: String?): String? {
        if (value == null || value.isEmpty()) return null
        val ok = when (name) {
            "first_name_of_referrer" -> isName(value)
            "campaign_name", "partner_display_name" -> isLabel(value)
            "reward_amount" -> isAmount(value)
            // `goal_progress` is made on the phone from its own numbers, and no other name is ever filled in
            else -> false
        }
        return if (ok) value else null
    }

    private fun isLetter(c: Int): Boolean = when (Character.getType(c).toByte()) {
        Character.UPPERCASE_LETTER, Character.LOWERCASE_LETTER, Character.TITLECASE_LETTER, Character.MODIFIER_LETTER,
        Character.OTHER_LETTER -> true
        else -> false
    }

    private fun isMark(c: Int): Boolean = when (Character.getType(c).toByte()) {
        Character.NON_SPACING_MARK, Character.COMBINING_SPACING_MARK, Character.ENCLOSING_MARK -> true
        else -> false
    }

    private fun isDigit(c: Int): Boolean = c >= '0'.code && c <= '9'.code

    /** 1 to 40 characters, each a letter, a combining mark, a space, `-`, `'` or `’`; at least one letter. */
    private fun isName(text: String): Boolean {
        var count = 0
        var letters = 0
        var i = 0
        while (i < text.length) {
            val c = text.codePointAt(i)
            i += Character.charCount(c)
            if (++count > 40) return false
            if (isLetter(c)) letters++ else if (!(isMark(c) || c == ' '.code || c == '-'.code || c == '\''.code || c == 0x2019)) return false
        }
        return letters > 0
    }

    /**
     * A `.` with two letters straight after it: how every web address ends (`example.com`, `bit.ly`). Initials and
     * numbers (`G.U.O. Motors`, `2.5%`, `St. Mary’s`) aren't that.
     */
    private fun endsLikeAnAddress(text: String): Boolean {
        var i = text.indexOf('.')
        while (i >= 0) {
            if (i + 1 < text.length) {
                val first = text.codePointAt(i + 1)
                val next = i + 1 + Character.charCount(first)
                if (isLetter(first) && next < text.length && isLetter(text.codePointAt(next))) return true
            }
            i = text.indexOf('.', i + 1)
        }
        return false
    }

    /**
     * 1 to 60 characters, each a letter, a combining mark, an ASCII digit, a space or one of `- ' ’ . , & ( ) / + !
     * % #`; at least one letter or digit; fewer than 7 digits; no `www.` in any letter case; no `.` with two
     * letters straight after it.
     */
    private fun isLabel(text: String): Boolean {
        var count = 0
        var digits = 0
        var solid = 0
        var i = 0
        while (i < text.length) {
            val c = text.codePointAt(i)
            i += Character.charCount(c)
            if (++count > 60) return false
            when {
                isDigit(c) -> {
                    solid++
                    if (++digits >= 7) return false
                }
                isLetter(c) -> solid++
                isMark(c) || c == 0x2019 || (c < 128 && c.toChar() in LABEL_SIGNS) -> Unit
                else -> return false
            }
        }
        return solid > 0 && !text.contains("www.", ignoreCase = true) && !endsLikeAnAddress(text)
    }

    /**
     * 1 to 24 characters, each an ASCII digit, `.`, `,`, a space, a no-break space (U+00A0, U+202F), a letter or a
     * currency sign; at least one digit; at most 4 letters and currency signs; no `.` with two letters straight
     * after it.
     */
    private fun isAmount(text: String): Boolean {
        var count = 0
        var words = 0
        var digits = 0
        var i = 0
        while (i < text.length) {
            val c = text.codePointAt(i)
            i += Character.charCount(c)
            if (++count > 24) return false
            when {
                isDigit(c) -> digits++
                c == '.'.code || c == ','.code || c == ' '.code || c == 0xA0 || c == 0x202F -> Unit
                isLetter(c) || Character.getType(c).toByte() == Character.CURRENCY_SYMBOL -> if (++words > 4) return false
                else -> return false
            }
        }
        return digits > 0 && !endsLikeAnAddress(text)
    }

    private const val LABEL_SIGNS = " -'.,&()/+!%#"
}
