package com.clikgate.messages.internal.gate

import com.clikgate.Clikgate
import com.clikgate.ClikgateDeepLink
import java.lang.reflect.Field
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

    @Volatile
    private var listener: Field? = null

    @Volatile
    private var listenerUnknown = false

    /**
     * Hands [path] to the app's `onDeepLink` listener. False when the page didn't reach the app: the core's
     * dispatcher couldn't be reached, or the app gave it no listener (nothing is left waiting for one: a tap
     * opens its page now or not at all). Never throws. Any thread.
     *
     * A listener answers nothing, so whether it knew the path can't be learned here.
     */
    fun deliver(path: String, data: Map<String, Any?>, url: String? = null): Boolean {
        if (failed) return false
        return try {
            val target = dispatcher ?: Clikgate::class.java.getDeclaredField("dispatcher").let { f ->
                f.isAccessible = true
                f.get(Clikgate)
            }.also { dispatcher = it }
            val method = dispatch ?: target!!.javaClass.getMethod("dispatch", Any::class.java).also { dispatch = it }
            if (!listening(target!!)) return false
            method.invoke(target, ClikgateDeepLink(url, path, data, false, null, MATCH_TYPE, null, null))
            true
        } catch (_: Throwable) {
            failed = true
            false
        }
    }

    /**
     * True when the app has given `Clikgate.onDeepLink` a listener (also when that can't be told: the page is
     * then handed over as before).
     */
    private fun listening(target: Any): Boolean {
        if (listenerUnknown) return true
        return try {
            val field = listener ?: holder(target.javaClass).also { listener = it }
            field.get(target) != null
        } catch (_: Throwable) {
            listenerUnknown = true
            true
        }
    }

    /** The dispatcher's `listener` field, wherever in its class line it is declared. */
    private fun holder(type: Class<*>): Field {
        var c: Class<*>? = type
        while (c != null) {
            try {
                return c.getDeclaredField("listener").also { it.isAccessible = true }
            } catch (_: NoSuchFieldException) {
                c = c.superclass
            }
        }
        throw NoSuchFieldException("listener")
    }

    /**
     * True when the app has given `Clikgate.onDeepLink` a listener, so a button's page can reach it (also true
     * when that can't be told). For the setup check.
     */
    fun hasListener(): Boolean = try {
        val target = dispatcher ?: Clikgate::class.java.getDeclaredField("dispatcher").let { f ->
            f.isAccessible = true
            f.get(Clikgate)
        }.also { dispatcher = it }
        target != null && listening(target)
    } catch (_: Throwable) {
        false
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

    /** True when it can also be told whether the app gave the core a listener (pinned to the core by a test). */
    fun listenerKnown(): Boolean = try {
        val target = Clikgate::class.java.getDeclaredField("dispatcher").let { f ->
            f.isAccessible = true
            f.get(Clikgate)!!
        }
        holder(target.javaClass)
        true
    } catch (_: Throwable) {
        false
    }

    /** Tests only. */
    fun resetForTests() {
        dispatcher = null
        dispatch = null
        listener = null
        failed = false
        listenerUnknown = false
    }
}
