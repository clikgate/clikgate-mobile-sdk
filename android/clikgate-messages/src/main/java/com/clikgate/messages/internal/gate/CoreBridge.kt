package com.clikgate.messages.internal.gate

import com.clikgate.Clikgate
import com.clikgate.ClikgateDeepLink
import java.lang.reflect.Method

/**
 * Hands a page of the app to the listener the app gave `Clikgate.onDeepLink`, exactly as a tapped Clikgate link
 * would, so a message's button opens app pages with no new code in the app.
 *
 * The core SDK has no public call for this and must stay as it is, so the listener's dispatcher is reached by
 * reflection (kept by this module's consumer rules, and checked by a test against the core of the same build).
 * If that ever fails, [deliver] answers false and the caller uses the next way of opening the page.
 */
internal object CoreBridge {
    /** `ClikgateDeepLink.matchType` of a link opened from a message. */
    const val MATCH_TYPE = "in_app_message"

    @Volatile
    private var dispatcher: Any? = null

    @Volatile
    private var dispatch: Method? = null

    @Volatile
    private var failed = false

    /** False when the core's dispatcher couldn't be reached (never throws). Any thread. */
    fun deliver(path: String, data: Map<String, Any?>, url: String? = null): Boolean {
        if (failed) return false
        return try {
            val target = dispatcher ?: Clikgate::class.java.getDeclaredField("dispatcher").let { f ->
                f.isAccessible = true
                f.get(Clikgate)
            }.also { dispatcher = it }
            val method = dispatch ?: target!!.javaClass.getMethod("dispatch", Any::class.java).also { dispatch = it }
            method.invoke(target, ClikgateDeepLink(url, path, data, false, null, MATCH_TYPE, null, null))
            true
        } catch (_: Throwable) {
            failed = true
            false
        }
    }

    /** True when the dispatcher can be reached (the test that pins this to the core). */
    fun available(): Boolean = try {
        Clikgate::class.java.getDeclaredField("dispatcher").let { f ->
            f.isAccessible = true
            f.get(Clikgate)!!.javaClass.getMethod("dispatch", Any::class.java)
        }
        true
    } catch (_: Throwable) {
        false
    }
}
