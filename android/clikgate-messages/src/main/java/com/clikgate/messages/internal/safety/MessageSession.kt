package com.clikgate.messages.internal.safety

import java.util.concurrent.atomic.AtomicInteger

/** The message (and version) a piece of work belongs to. Internal ids only. */
internal class MessageRef(
    @JvmField val messageId: String,
    @JvmField val version: Int,
    @JvmField val variant: String? = null,
    @JvmField val placeKey: String? = null,
    @JvmField val preview: Boolean = false,
) {
    val key: String get() = "$messageId:$version"
}

/** Something a session holds that must be given back when the message leaves the screen (a bitmap, a timer). */
internal fun interface Releasable {
    fun release()
}

/**
 * One showing of one message: from the moment it is picked until it leaves the screen. Everything that works for
 * the message carries its session; work that finishes after the session ended is dropped ([alive] is false), so
 * nothing is ever drawn into a screen that is gone.
 *
 * It ends once, either by [close] (it left the screen normally) or by [fail] (something went wrong: it is hidden
 * and reported). Both take its views down and give back what it holds, on the main thread.
 */
internal class MessageSession(@JvmField val ref: MessageRef) {
    private val state = AtomicInteger(LIVE)
    private val held = ArrayList<Releasable>()

    /** Takes the message's views down. Runs on the main thread, at most once. Set by whoever shows the message. */
    @Volatile
    @JvmField
    var onHide: Runnable? = null

    /** Told once when the session ends by [fail] (after it is hidden). */
    @Volatile
    @JvmField
    var onFailed: ((SkipReason) -> Unit)? = null

    val alive: Boolean get() = state.get() == LIVE
    val failed: Boolean get() = state.get() == FAILED

    init {
        Safety.register(this)
    }

    /** Hands [item] to the session. If the session already ended, [item] is released at once (false). */
    fun hold(item: Releasable): Boolean {
        synchronized(held) {
            if (alive) {
                held.add(item)
                return true
            }
        }
        releaseQuietly(item)
        return false
    }

    /** The message left the screen (dismissed, replaced, its screen closed). */
    fun close() {
        if (state.compareAndSet(LIVE, CLOSED)) teardown(null)
    }

    /**
     * Something went wrong: hide the message and report `inapp_render_skipped`. [expected] failures are refusals
     * (content this SDK won't draw); the others also count toward the module's circuit breaker.
     */
    fun fail(reason: SkipReason, expected: Boolean = false) {
        if (!state.compareAndSet(LIVE, FAILED)) return
        Safety.onFailure(ref, reason, expected)
        teardown(reason)
    }

    private fun teardown(reason: SkipReason?) {
        MessageThreads.onMain {
            try {
                onHide?.run()
            } catch (_: Throwable) {
            }
            onHide = null
            val items: List<Releasable>
            synchronized(held) {
                items = ArrayList(held)
                held.clear()
            }
            for (item in items) releaseQuietly(item)
            if (reason != null) {
                try {
                    onFailed?.invoke(reason)
                } catch (_: Throwable) {
                }
            }
            onFailed = null
            Safety.unregister(this)
        }
    }

    private fun releaseQuietly(item: Releasable) {
        try {
            item.release()
        } catch (_: Throwable) {
        }
    }

    private companion object {
        const val LIVE = 0
        const val CLOSED = 1
        const val FAILED = 2
    }
}
