package com.clikgate.messages.internal.safety

/**
 * An exception that is control flow inside the module, always caught by [Guard]: it records no stack trace (on
 * every Android version; the constructor that does the same needs Android 7).
 */
internal open class Quiet(message: String) : RuntimeException(message) {
    final override fun fillInStackTrace(): Throwable = this
}

/** Thrown when background work ran out of time. */
internal class BudgetExceeded : Quiet("budget")

/** Thrown by checks that refuse a message, with the reason to report. */
internal class Refused(@JvmField val reason: SkipReason) : Quiet(reason.code)

/**
 * The time a thread has spent running, where the platform can tell. A busy phone makes work wait for a processor;
 * that waiting is not the work being slow, so limits on work are counted in running time. Where running time
 * isn't available, the clock is used instead.
 */
internal object WorkClock {
    /** True when this platform reports a thread's own running time. */
    @JvmField
    val running: Boolean = try {
        android.os.Debug.threadCpuTimeNanos() > 0
    } catch (_: Throwable) {
        false
    }

    /** The current thread's running time in nanoseconds (the clock where running time isn't available). */
    fun nanos(): Long = if (running) android.os.Debug.threadCpuTimeNanos() else System.nanoTime()
}

/**
 * A time limit for background work. [check] is called between steps (every block, every text line pass), so work
 * that takes too long stops at the next step instead of running on.
 *
 * A limit on [work] counts the time the thread actually ran (see [WorkClock]); without that, the clock with
 * [CLOCK_ROOM] times the limit. A limit that covers waiting (a download) is always by the [clock].
 * Create and check a deadline on the same thread.
 */
internal class Deadline private constructor(limitNanos: Long, private val byClock: Boolean) {
    constructor(limitMs: Long) : this(
        limitMs * 1_000_000L * (if (WorkClock.running) 1 else CLOCK_ROOM), !WorkClock.running,
    )

    private val end = now() + limitNanos

    private fun now(): Long = if (byClock) System.nanoTime() else WorkClock.nanos()

    val expired: Boolean get() = now() - end > 0 || Thread.currentThread().isInterrupted

    fun check() {
        if (expired) throw BudgetExceeded()
    }

    companion object {
        /** Planning one message (or one carousel slide): parse, styles, measuring and placing. */
        const val PLAN_MS = 400L

        /** Decoding one image. */
        const val DECODE_MS = 1_500L

        /** How much more room a limit on work gets when only the clock can be read. */
        const val CLOCK_ROOM = 8

        /** A limit by the clock, for work that waits (the network, the disk). */
        fun clock(limitMs: Long): Deadline = Deadline(limitMs * 1_000_000L, true)
    }
}

/**
 * Time message code spends on the main thread. No guarded call may hold the main thread for [HARD_MS] or more: a
 * call that does takes its message down, so it can't happen twice. [totalNanos] and [worstNanos] are what the
 * startup and freeze checks read: the time message code itself ran (see [WorkClock]), which is what the module
 * costs; [worstClockNanos] is the longest call by the clock, whatever else the phone was doing.
 */
internal object MainBudget {
    /** A frame is blocked when one call takes this long. */
    const val HARD_MS = 100L

    /** What one slice of view building may take before the rest waits for the next frame. */
    const val SLICE_MS = 6L

    /**
     * False only where nothing waits for a frame (the screenshot tests draw off any screen): a slow call is then
     * still timed but doesn't end its message.
     */
    @Volatile
    @JvmField
    var enforce: Boolean = true

    @Volatile
    @JvmField
    var totalNanos: Long = 0

    @Volatile
    @JvmField
    var worstNanos: Long = 0

    @Volatile
    @JvmField
    var worstSite: GuardSite? = null

    @Volatile
    @JvmField
    var worstClockNanos: Long = 0

    /**
     * True when a call held up a frame because of message code: it took [HARD_MS] or more by the clock
     * ([clockNanos]), and the main thread itself ran for at least half of that ([runningNanos]) or, whatever it
     * was waiting for, the call took four times the limit. A call that was merely kept waiting for a processor on
     * a busy phone is not message code being slow. Where running time isn't available, the clock alone decides.
     */
    fun tooSlow(clockNanos: Long, runningNanos: Long): Boolean {
        val limit = HARD_MS * 1_000_000L
        if (clockNanos < limit) return false
        return !WorkClock.running || runningNanos >= limit / 2 || clockNanos >= limit * 4
    }

    /** Main thread only (the only writer). */
    fun record(site: GuardSite, runningNanos: Long, clockNanos: Long) {
        totalNanos += runningNanos
        if (runningNanos > worstNanos) {
            worstNanos = runningNanos
            worstSite = site
        }
        if (clockNanos > worstClockNanos) worstClockNanos = clockNanos
    }

    fun reset() {
        totalNanos = 0
        worstNanos = 0
        worstSite = null
        worstClockNanos = 0
    }
}
