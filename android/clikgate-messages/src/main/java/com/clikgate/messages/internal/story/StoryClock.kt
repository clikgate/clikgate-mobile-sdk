package com.clikgate.messages.internal.story

/** Why the part of a story that is up isn't counting down. Several can hold at once; time runs when none does. */
internal object Pause {
    /** A finger is held on the story. */
    const val HOLD = 1
    /** The app is in the background, or the story's screen isn't the one in front. */
    const val AWAY = 2
    /** Something is over the story's window: a call, the notification shade, a system dialog, another window. */
    const val FOCUS = 4
    /** A button of the part was tapped. */
    const val ACTION = 8
    /** The part's views aren't up yet: it is being got ready, or drawn again for a new size, language or look. */
    const val LOADING = 16
    /** The story is being pulled down. */
    const val DRAG = 32
    const val KEYBOARD = 64
    /** A question of the part is being answered. */
    const val ANSWERING = 128
}

/**
 * The time of the part of a story that is up. One timer at most, for the moment the part ends; none while the
 * part stands still. It never ends a part by itself when [auto] is off.
 *
 * [now] is a clock in milliseconds that only moves forward; [post] and [cancel] put a task on the main thread
 * after a delay and take it back. Main thread.
 */
internal class StoryClock(
    private val now: () -> Long,
    private val post: (Runnable, Long) -> Unit,
    private val cancel: (Runnable) -> Unit,
    /** The part's time ran out. */
    private val onEnd: () -> Unit,
    /** The part, how much of it is gone, or whether it runs changed. */
    private val onChange: () -> Unit,
) {
    var durationMs = 0L
        private set
    private var elapsed = 0L
    private var since = 0L
    private var started = false
    private var paused = 0

    /** True while the part's time is running. */
    var running = false
        private set

    /** False: parts don't move on by themselves (reduced motion, a screen reader): time stands still. */
    var auto = true
        set(value) {
            if (field == value) return
            field = value
            update()
        }

    /** The reasons ([Pause]) the time is standing still for. */
    val pausedFor: Int get() = paused

    val elapsedMs: Long get() = minOf(durationMs, elapsed + if (running) maxOf(0L, now() - since) else 0L)

    private val end = Runnable { fire() }

    /** A part came up: it has [durationMs], of which [elapsedMs] are gone already (a part drawn again). */
    fun start(durationMs: Long, elapsedMs: Long = 0L) {
        halt()
        this.durationMs = durationMs
        elapsed = elapsedMs.coerceIn(0L, durationMs)
        started = true
        update()
    }

    fun pause(reason: Int) {
        paused = paused or reason
        update()
    }

    fun resume(reason: Int) {
        paused = paused and reason.inv()
        update()
    }

    /** The story is over: no timer is left behind. */
    fun stop() {
        halt()
        started = false
        paused = 0
    }

    private fun halt() {
        if (running) {
            elapsed = elapsedMs
            running = false
            cancel(end)
        }
    }

    private fun update() {
        val run = started && auto && paused == 0
        if (run && !running) {
            since = now()
            running = true
            post(end, maxOf(0L, durationMs - elapsed))
        } else if (!run) {
            halt()
        }
        onChange()
    }

    private fun fire() {
        if (!running) return
        val left = durationMs - elapsedMs
        // Woken early: wait for the rest
        if (left > 0L) return post(end, left)
        elapsed = durationMs
        running = false
        started = false
        onEnd()
    }

    companion object {
        const val DEFAULT_MS = 5_000L
        const val MIN_MS = 3_000L
        const val MAX_MS = 15_000L

        /** How long a part with [ms] set stays: 5 seconds when nothing is set, never under 3 or over 15. */
        fun duration(ms: Long): Long = if (ms <= 0L) DEFAULT_MS else ms.coerceIn(MIN_MS, MAX_MS)
    }
}
