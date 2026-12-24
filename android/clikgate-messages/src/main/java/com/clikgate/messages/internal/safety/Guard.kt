package com.clikgate.messages.internal.safety

import android.os.Looper

/** Test hook: called before every guarded block. Null outside tests. */
internal fun interface FaultHook {
    fun before(site: GuardSite)
}

/** A guarded main-thread call that held the main thread too long. */
internal class SlowCall : Quiet("slow")

/**
 * The guard. Every call into a renderer, the layout engine, an image, an action or a view callback runs inside
 * [run] or [main], so whatever goes wrong (any [Throwable], including out-of-memory and stack overflow) ends the
 * message instead of the app: the message is hidden, `inapp_render_skipped` is reported with a reason, and the
 * caller gets its fallback value. Nothing here ever throws.
 */
internal object Guard {
    /**
     * When a touch last reached a message through another app's window (uptime); far in the past for never.
     * A tap within a second of it runs no button: nobody can get a person to tap one without seeing it.
     */
    @JvmField
    var coveredAt = -1_000L

    @Volatile
    @JvmField
    var faults: FaultHook? = null

    /** Nesting of [main] calls (main thread only), so time is counted once. */
    @JvmField
    var depth: Int = 0

    /** The main thread's running time when the outermost [main] call began. */
    private var runningStart = 0L

    /**
     * A tap was carried out somewhere inside the outermost [main] call that is running, or [untimed] was called
     * there (main thread only).
     */
    private var acting = false

    /**
     * Marks a step inside a block that is already guarded (the fault tests can break it there; the error is
     * caught by the guard around it).
     */
    fun at(site: GuardSite) {
        faults?.before(site)
    }

    /**
     * Main thread, inside a [main] call: what that call does was asked for by a person testing the app (a picture
     * of a message for the dashboard, drawn in software), so the time it takes is not held against a message. The
     * call is still timed and counted; only the limit of [MainBudget.HARD_MS] doesn't end anything for it.
     */
    fun untimed() {
        if (depth > 0) acting = true
    }

    /** Any thread. */
    inline fun <T> run(site: GuardSite, session: MessageSession?, fallback: T, block: () -> T): T {
        try {
            faults?.before(site)
            return block()
        } catch (t: Throwable) {
            failed(site, session, t)
            return fallback
        }
    }

    /**
     * Main thread. Also times the call: one that holds the main thread for [MainBudget.HARD_MS] or more takes its
     * message down ([SkipReason.RENDER_TIMEOUT]) so it can't block a frame again. The one exception is a call
     * that carried out a tap ([GuardSite.ACTION]): what a tap sets off is the app's own code (its handler, the
     * screen it opens), which a message is not answerable for.
     */
    inline fun <T> main(site: GuardSite, session: MessageSession?, fallback: T, block: () -> T): T {
        val start = enter()
        try {
            faults?.before(site)
            val result = block()
            exit(site, session, start)
            return result
        } catch (t: Throwable) {
            abort(site, start)
            failed(site, session, t)
            return fallback
        }
    }

    /** [main] for calls with no result. Returns false when the call failed. */
    inline fun mainDo(site: GuardSite, session: MessageSession?, block: () -> Unit): Boolean =
        main(site, session, false) {
            block()
            true
        }

    /** [run] for calls with no result. Returns false when the call failed. */
    inline fun runDo(site: GuardSite, session: MessageSession?, block: () -> Unit): Boolean =
        run(site, session, false) {
            block()
            true
        }

    fun enter(): Long {
        if (Looper.myLooper() !== Looper.getMainLooper()) return OFF_MAIN
        if (depth++ != 0) return NESTED
        if (WorkClock.running) runningStart = WorkClock.nanos()
        return System.nanoTime()
    }

    fun exit(site: GuardSite, session: MessageSession?, start: Long) {
        if (start == OFF_MAIN) return
        if (depth > 0) depth--
        if (site == GuardSite.ACTION) acting = true
        if (start == NESTED) return
        val tap = acting
        acting = false
        val nanos = System.nanoTime() - start
        val running = if (WorkClock.running) WorkClock.nanos() - runningStart else nanos
        // Counted either way, so that whoever times the task around this call takes it off its own time
        MainBudget.record(site, running, nanos)
        if (!tap && MainBudget.enforce && MainBudget.tooSlow(nanos, running)) failed(site, session, SlowCall())
    }

    fun abort(site: GuardSite, start: Long) {
        if (start == OFF_MAIN) return
        if (depth > 0) depth--
        acting = depth > 0 && (acting || site == GuardSite.ACTION)
    }

    /** Ends [session] (or counts a failure with no message) for [error]. Never throws. */
    fun failed(site: GuardSite, session: MessageSession?, error: Throwable) {
        try {
            if (error is InterruptedException) Thread.currentThread().interrupt()
            val reason = when (error) {
                is Refused -> error.reason
                is BudgetExceeded -> SkipReason.LAYOUT_TIMEOUT
                is SlowCall -> SkipReason.RENDER_TIMEOUT
                is OutOfMemoryError -> SkipReason.OUT_OF_MEMORY
                else -> site.reason
            }
            MsgLog.failure(site.name, reason.code, error)
            // A refusal is the module working as meant; an error in a tap is the app's (its handler threw, the
            // screen couldn't be opened). Neither is the module breaking, so neither counts toward the breaker
            val expected = error is Refused || site == GuardSite.ACTION
            if (session != null) session.fail(reason, expected) else Safety.onFailure(null, reason, expected)
            // After the message that ran out of memory has its own report: everything else comes down too
            if (error is OutOfMemoryError) Safety.onOutOfMemory()
        } catch (_: Throwable) {
            // Reporting a failure must never become one.
        }
    }

    const val OFF_MAIN = -1L
    const val NESTED = 0L
}
