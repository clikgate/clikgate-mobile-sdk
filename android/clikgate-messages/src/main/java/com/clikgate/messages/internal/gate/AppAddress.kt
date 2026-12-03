package com.clikgate.messages.internal.gate

/**
 * How the address of a page of the app is read. One strict reader, the same on every platform and in the
 * organisation's signer, so that all of them agree on what the path and the parameters of an address are. An
 * address that doesn't read is never repaired: it opens nothing.
 *
 * - **An app path** is `/segment/segment?name=value&…`, in printable ASCII without a backslash or a `#`, of at
 *   most 2,000 characters. Segments and names hold letters, digits and `. _ ~ -`; no segment is empty, `.` or
 *   `..`; a name has 1 to 100 characters and appears once. A value may also hold `+`, placeholders and escapes. An
 *   escape never stands for a control character, nor for `& = # ? / %`: an app that decodes a value before it
 *   splits the address must not find a second parameter in it. A value's escapes decode to valid UTF-8.
 * - **An app link** `scheme://a/b?x=1` is read as the path `/a/b?x=1`.
 * - **An app link in its web form** `https://host/a/b?x=1` names the page `/a/b?x=1`. Its host is a domain name in
 *   lowercase (no IP address, no user name, no port) and plays no part in what is opened: nothing is asked of it.
 */
internal object AppAddress {
    const val MAX_LENGTH = 2000
    private const val NOT_ESCAPED = "&=#?/%"
    private const val WEB = "https://"

    /**
     * True when [text] reads as an app path. [filled]: the values are filled in (each one percent-encoded as a
     * single component), so an escape may stand for any character and no placeholder is left.
     */
    fun isPath(text: String, filled: Boolean = false): Boolean = plain(text, filled) && pathAndQuery(text, filled)

    /** The scheme of the app link [text] (`payease` of `payease://wallet/fund`), or null when it doesn't read as one. */
    fun schemeOf(text: String, filled: Boolean = false): String? {
        if (!plain(text, filled)) return null
        val end = text.indexOf("://")
        if (end < 1 || end > 32 || text[0] !in 'a'..'z') return null
        for (i in 1 until end) {
            val c = text[i]
            if (!(c in 'a'..'z' || c in '0'..'9' || c == '+' || c == '.' || c == '-')) return null
        }
        val rest = text.substring(end + 3)
        if (rest.isEmpty() || rest[0] == '/' || rest[0] == '?' || !pathAndQuery("/$rest", filled)) return null
        return text.substring(0, end)
    }

    /** The page that the app link in its web form [text] names (`/` when nothing follows its host), or null. */
    fun pageOf(text: String): String? {
        if (!text.startsWith(WEB)) return null
        var end = WEB.length
        while (end < text.length && text[end] != '/' && text[end] != '?' && text[end] != '#') end++
        if (!isHost(text, WEB.length, end)) return null
        val rest = text.substring(end)
        val page = if (rest.isEmpty()) "/" else if (rest[0] == '?') "/$rest" else rest
        // The whole address is at most as long as a path may be, and holds nothing a path may not
        return page.takeIf { plain(text, false) && pathAndQuery(it, false) }
    }

    /** A letter, a digit or one of `. _ ~ -`: what stands in an address as itself. */
    fun unreserved(c: Char): Boolean = c in 'a'..'z' || c in 'A'..'Z' || c in '0'..'9' || c == '.' || c == '_' || c == '~' || c == '-'

    private fun plain(text: String, filled: Boolean): Boolean {
        if (text.length > if (filled) MAX_LENGTH * 2 else MAX_LENGTH) return false
        for (c in text) if (c < '!' || c > '~' || c == '\\' || c == '#') return false
        return true
    }

    /**
     * A host name: lowercase labels of letters, digits and inner hyphens, 1 to 63 characters each, joined by dots,
     * at least two, the last one starting with a letter, at most 253 characters in all.
     */
    private fun isHost(text: String, from: Int, to: Int): Boolean {
        if (to - from < 1 || to - from > 253) return false
        var start = from
        var labels = 0
        while (true) {
            var end = text.indexOf('.', start)
            if (end < 0 || end > to) end = to
            if (end - start < 1 || end - start > 63 || text[start] == '-' || text[end - 1] == '-') return false
            for (i in start until end) {
                val c = text[i]
                if (!(c in 'a'..'z' || c in '0'..'9' || c == '-')) return false
            }
            labels++
            if (end == to) return labels >= 2 && text[start] in 'a'..'z'
            start = end + 1
        }
    }

    private fun pathAndQuery(text: String, filled: Boolean): Boolean {
        val question = text.indexOf('?')
        val end = if (question < 0) text.length else question
        if (question >= 0 && !parameters(text.substring(question + 1), filled)) return false
        if (end < 1 || text[0] != '/') return false
        if (end == 1) return true
        var start = 1
        while (true) {
            var next = text.indexOf('/', start)
            if (next < 0 || next > end) next = end
            if (!segment(text, start, next)) return false
            if (next == end) return true
            start = next + 1
        }
    }

    private fun segment(text: String, from: Int, to: Int): Boolean {
        if (to == from) return false
        var dots = 0
        for (i in from until to) {
            if (!unreserved(text[i])) return false
            if (text[i] == '.') dots++
        }
        return dots != to - from || dots > 2
    }

    /** `name=value&name=value`: at least one, each name once. A pair without `=` has an empty value. */
    private fun parameters(query: String, filled: Boolean): Boolean {
        if (query.isEmpty()) return false
        val names = HashSet<String>()
        for (pair in query.split('&')) {
            val equals = pair.indexOf('=')
            val name = if (equals < 0) pair else pair.substring(0, equals)
            if (name.isEmpty() || name.length > 100 || !name.all { unreserved(it) } || !names.add(name)) return false
            if (equals >= 0 && !value(pair, equals + 1, filled)) return false
        }
        return true
    }

    private fun value(text: String, from: Int, filled: Boolean): Boolean {
        val bytes = ByteArray(text.length - from)
        var n = 0
        var i = from
        while (i < text.length) {
            val c = text[i]
            if (c == '%') {
                if (i + 2 >= text.length) return false
                val high = hex(text[i + 1])
                val low = hex(text[i + 2])
                if (high < 0 || low < 0) return false
                val byte = high * 16 + low
                if (byte < 0x20 || byte == 0x7f) return false
                if (!filled && byte < 0x80 && NOT_ESCAPED.indexOf(byte.toChar()) >= 0) return false
                bytes[n++] = byte.toByte()
                i += 3
            } else if (c == '{' && !filled) {
                // A placeholder: its name is 1 to 40 of a to z and _
                var end = i + 1
                while (end < text.length && (text[end] in 'a'..'z' || text[end] == '_')) end++
                if (end == i + 1 || end - i - 1 > 40 || end >= text.length || text[end] != '}') return false
                bytes[n++] = 'x'.code.toByte()
                i = end + 1
            } else if (unreserved(c) || c == '+') {
                bytes[n++] = c.code.toByte()
                i++
            } else {
                return false
            }
        }
        return utf8(bytes, n)
    }

    private fun hex(c: Char): Int = when (c) {
        in '0'..'9' -> c - '0'
        in 'a'..'f' -> c - 'a' + 10
        in 'A'..'F' -> c - 'A' + 10
        else -> -1
    }

    /** True when the first [n] of [bytes] are well-formed UTF-8: no overlong form, no surrogate, nothing cut short. */
    private fun utf8(bytes: ByteArray, n: Int): Boolean {
        var i = 0
        while (i < n) {
            val b = bytes[i].toInt() and 0xff
            val more = when {
                b < 0x80 -> 0
                b in 0xc2..0xdf -> 1
                b in 0xe0..0xef -> 2
                b in 0xf0..0xf4 -> 3
                else -> return false
            }
            if (i + more >= n) return false
            if (more > 0) {
                val second = bytes[i + 1].toInt() and 0xff
                val from = if (b == 0xe0) 0xa0 else if (b == 0xf0) 0x90 else 0x80
                val to = if (b == 0xed) 0x9f else if (b == 0xf4) 0x8f else 0xbf
                if (second < from || second > to) return false
                for (k in 2..more) if ((bytes[i + k].toInt() and 0xc0) != 0x80) return false
            }
            i += more + 1
        }
        return true
    }
}
