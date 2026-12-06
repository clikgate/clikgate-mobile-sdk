package com.clikgate.messages.internal.story

import kotlin.math.abs

/**
 * What a touch on a story means. It is told every touch on the story's frame, whoever else also gets it, and
 * says what the person did:
 *
 * - **a tap** on the side where reading goes on moves forward, on the first third moves back (mirrored for
 *   right-to-left);
 * - **holding** a finger down stops the part's time, letting go starts it again (and is not a tap);
 * - **pulling down** moves the story with the finger; far or fast enough closes it, else it goes back;
 * - **a swipe sideways** goes to the next or the previous story.
 *
 * A touch that starts on a button of the part (or on one of the story's own controls) is that button's: it is
 * never also a tap or a hold, but it can still become a pull or a swipe. No view is touched here; [post] and
 * [cancel] put a task on the main thread after a delay and take it back. Main thread.
 */
internal class StoryGestures(
    private val slop: Float,
    private val density: Float,
    private val post: (Runnable, Long) -> Unit,
    private val cancel: (Runnable) -> Unit,
    private val out: Out,
) {
    interface Out {
        fun hold(down: Boolean)
        fun tap(forward: Boolean)
        /** Pulled down by [dy] pixels; 0: back where it was. */
        fun pull(dy: Float)
        /** Pulled down far or fast enough, and let go. */
        fun pulledAway()
        fun side(forward: Boolean)
    }

    @JvmField var width = 0
    @JvmField var height = 0
    @JvmField var rtl = false

    private var state = IDLE
    private var control = false
    private var downX = 0f
    private var downY = 0f
    private var downAt = 0L

    private val held = Runnable {
        if (state == DOWN && !control) {
            state = HOLDING
            out.hold(true)
        }
    }

    /** A finger came down at ([x], [y]) at [at] (milliseconds); [onControl]: on something that takes taps itself. */
    fun down(x: Float, y: Float, at: Long, onControl: Boolean) {
        cancel()
        state = DOWN
        control = onControl
        downX = x
        downY = y
        downAt = at
        if (!onControl) post(held, HOLD_MS)
    }

    /**
     * The finger moved. [canPull]: what is under it isn't scrolled down (a pull down then moves the story, not
     * its content). True when the touch is the story's from here on: whatever else had it must let go.
     */
    fun move(x: Float, y: Float, canPull: Boolean): Boolean {
        when (state) {
            DOWN -> {
                val dx = x - downX
                val dy = y - downY
                if (abs(dx) <= slop && abs(dy) <= slop) return false
                cancel(held)
                state = when {
                    dy > slop && dy > abs(dx) -> if (canPull) PULLING else LOST
                    abs(dx) > abs(dy) -> SIDE
                    // Upward: the part's own content scrolls, if it does
                    else -> LOST
                }
                if (state == PULLING) out.pull(maxOf(0f, dy))
                return state == PULLING || state == SIDE
            }
            PULLING -> {
                out.pull(maxOf(0f, y - downY))
                return true
            }
            HOLDING, SIDE -> return true
        }
        return false
    }

    /** The finger was lifted at ([x], [y]) at [at]. */
    fun up(x: Float, y: Float, at: Long) {
        cancel(held)
        val was = state
        state = IDLE
        val ms = maxOf(1L, at - downAt)
        when (was) {
            DOWN -> if (!control) out.tap(forwardAt(x))
            HOLDING -> out.hold(false)
            PULLING -> {
                val dy = y - downY
                val fast = dy > 2 * slop && dy * 1000f / ms > FLING_DP_PER_SECOND * density
                if (fast || dy > height * CLOSE_SHARE) out.pulledAway() else out.pull(0f)
            }
            SIDE -> {
                val dx = x - downX
                val fast = abs(dx) > 2 * slop && abs(dx) * 1000f / ms > FLING_DP_PER_SECOND * density
                if (fast || abs(dx) > SIDE_DP * density) out.side(if (rtl) dx > 0 else dx < 0)
            }
        }
    }

    /** The touch was taken away (the system, a parent): nothing was tapped. */
    fun cancel() {
        cancel(held)
        val was = state
        state = IDLE
        if (was == HOLDING) out.hold(false) else if (was == PULLING) out.pull(0f)
    }

    private fun forwardAt(x: Float): Boolean = if (rtl) x < width * (1f - BACK_SHARE) else x >= width * BACK_SHARE

    companion object {
        /** A finger down this long without moving is holding, not tapping. */
        const val HOLD_MS = 200L
        /** The share of the width, at the side where a line of text starts, where a tap goes back. */
        const val BACK_SHARE = 1f / 3f
        /** Pulled down by this share of the height, the story closes. */
        const val CLOSE_SHARE = 0.25f
        const val SIDE_DP = 64f
        const val FLING_DP_PER_SECOND = 800f
        private const val IDLE = 0
        private const val DOWN = 1
        private const val HOLDING = 2
        private const val PULLING = 3
        private const val SIDE = 4
        private const val LOST = 5
    }
}
