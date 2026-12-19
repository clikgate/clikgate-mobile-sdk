package com.clikgate.messages.internal.safety

import java.util.concurrent.atomic.AtomicBoolean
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

    /** The flow grant that brought the message to this person (`fgr_…`), when one did. */
    @JvmField
    var grant: String? = null

    /** What this person's views and taps of the message are counted under: the message, or this grant of it. */
    val counted: String get() = grant?.let { messageId + it } ?: messageId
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
 *
 * A failure is found in the middle of something: a measure, a layout or a draw of the screen, a touch on its way
 * down. The screen is walking its views at that moment, and a view taken out of it there can crash the walk. So a
 * session that fails is dead at once (it draws nothing and takes no touch) but its views are taken out on the
 * main thread's next turn, never inside the call that failed.
 */
internal class MessageSession(@JvmField val ref: MessageRef) {
    private val state = AtomicInteger(LIVE)
    private val held = ArrayList<Releasable>()

    /** Takes the message's views down. Runs on the main thread, at most once. Set by whoever shows the message. */
    @Volatile
    @JvmField
    var onHide: Runnable? = null

    val alive: Boolean get() = state.get() == LIVE
    val failed: Boolean get() = state.get() == FAILED

    /** Why the session failed, from the moment it did; null while it is alive and after [close]. */
    @Volatile
    @JvmField
    var failure: SkipReason? = null

    /** True while the note that this showing is being drawn stands ([CrashSentinel]). */
    @JvmField
    val noted = AtomicBoolean()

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

    /**
     * The message left the screen (dismissed, replaced, its screen closed). Its views go at once when this is
     * called on the main thread. Never call it from inside a pass over the screen; [fail] is for that.
     */
    fun close() {
        if (state.compareAndSet(LIVE, CLOSED)) MessageThreads.onMain(teardown())
    }

    /**
     * Something went wrong: hide the message and report `inapp_render_skipped`. [expected] failures are refusals
     * (content this SDK won't draw); the others also count toward the module's circuit breaker.
     */
    fun fail(reason: SkipReason, expected: Boolean = false) {
        if (!state.compareAndSet(LIVE, FAILED)) return
        failure = reason
        Safety.onFailure(ref, reason, expected)
        // On the main thread's next turn: whatever pass over the screen found the failure has finished by then
        MessageThreads.postMain(teardown())
    }

    private fun teardown(): Runnable =
        Runnable {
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
            Safety.unregister(this)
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
