package com.clikgate.messages.internal.safety

/**
 * The message module's only logger. Lines carry internal ids, sites and reason codes, never message text, values
 * from links, language codes next to ids, or an exception's message (it can quote content).
 */
internal object MsgLog {
    private const val TAG = "ClikgateMessages"

    /** On only for debug builds with a test key (the developer's "why did or didn't it show" log). */
    @Volatile
    @JvmField
    var debug: Boolean = false

    fun d(msg: String) {
        if (debug) safe { android.util.Log.d(TAG, msg) }
    }

    fun w(msg: String) = safe { android.util.Log.w(TAG, msg) }

    /** A guarded failure: where, the reason code and the kind of error (its class name only). */
    fun failure(site: String, reason: String, error: Throwable?) {
        if (debug) safe { android.util.Log.w(TAG, "$site: $reason (${error?.javaClass?.simpleName ?: "-"})") }
    }

    private inline fun safe(block: () -> Unit) {
        try {
            block()
        } catch (_: Throwable) {
        }
    }
}
