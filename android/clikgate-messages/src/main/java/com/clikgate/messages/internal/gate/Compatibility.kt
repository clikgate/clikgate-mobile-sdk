package com.clikgate.messages.internal.gate

import com.clikgate.ClikgateRequestContext
import com.clikgate.messages.BuildConfig

/**
 * Clikgate Engage (this add-on) and the Clikgate SDK are two packages with their own versions. Each Engage release
 * works with a range of Clikgate SDK versions: from the one it was built and tested against ([SDK_MIN]) up to, and
 * not including, [SDK_BELOW]. A build tool brings an older Clikgate SDK up to the lower end where it can. Where
 * it couldn't (the app pins another version), Engage doesn't start: one line in the log says which versions it
 * needs, and nothing else happens. The app is never broken by it.
 */
internal object Compatibility {
    const val ENGAGE: String = BuildConfig.ENGAGE_VERSION
    const val SDK_MIN: String = BuildConfig.SDK_MIN
    const val SDK_BELOW: String = BuildConfig.SDK_BELOW

    /** In-app messages stay off, whatever the reason. */
    private const val OFF = " In-app messages are off."

    /**
     * The Clikgate SDK's own version as it runs in this app, from what its calls carry (`android/2.1.8`; under a
     * Flutter or React Native package the native SDK's version travels separately). Null when it can't be read.
     * It is asked of the SDK while the app runs: a version number compiled into this add-on would only say which
     * SDK the add-on was built with.
     */
    fun sdkOf(ctx: ClikgateRequestContext): String? {
        val text = (ctx.nativeSdkVersion ?: ctx.sdkVersion).substringAfter('/').trim()
        if (text.length !in 1..40 || numbers(text) == null) return null
        return if (text.all { it in '0'..'9' || it in 'a'..'z' || it in 'A'..'Z' || it == '.' || it == '-' || it == '+' }) text else null
    }

    /** True when the Clikgate SDK [version] is older than this add-on needs. */
    fun tooOld(version: String): Boolean = before(version, SDK_MIN)

    /**
     * Null when this add-on works with the Clikgate SDK [version] (or the version isn't known); else the one line
     * for the log that says why it doesn't start.
     */
    fun problem(version: String?): String? = when {
        version == null -> null
        tooOld(version) -> "Clikgate Engage $ENGAGE needs Clikgate SDK $SDK_MIN or later; this app has $version.$OFF"
        !before(version, SDK_BELOW) ->
            "Clikgate Engage $ENGAGE works with Clikgate SDK versions before $SDK_BELOW; this app has $version. Update Clikgate Engage.$OFF"
        else -> null
    }

    /** The line for a Clikgate SDK too old to say its version (a call this add-on needs isn't in it). */
    fun needs(): String = "Clikgate Engage $ENGAGE needs Clikgate SDK $SDK_MIN or later.$OFF"

    /** True when version [a] comes before version [b], number by number. A version that can't be read comes before none. */
    fun before(a: String, b: String): Boolean {
        val x = numbers(a) ?: return false
        val y = numbers(b) ?: return false
        for (i in 0 until PARTS) if (x[i] != y[i]) return x[i] < y[i]
        return false
    }

    /**
     * The numbers of a version: up to four, separated by dots, before any `-` or `+` (`3.2.0-beta.1` reads as
     * 3.2.0, and 3.2 as 3.2.0). Null for anything else.
     */
    private fun numbers(version: String): IntArray? {
        val out = IntArray(PARTS)
        var part = 0
        var digits = 0
        for (c in version) {
            when {
                c in '0'..'9' -> {
                    if (++digits > 6) return null
                    out[part] = out[part] * 10 + (c - '0')
                }
                c == '.' -> {
                    if (digits == 0 || ++part >= PARTS) return null
                    digits = 0
                }
                c == '-' || c == '+' -> return if (digits == 0) null else out
                else -> return null
            }
        }
        return if (digits == 0) null else out
    }

    private const val PARTS = 4
}
