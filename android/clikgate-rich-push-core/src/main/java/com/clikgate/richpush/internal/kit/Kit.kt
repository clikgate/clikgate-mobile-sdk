package com.clikgate.richpush.internal.kit

import android.os.Handler
import android.os.HandlerThread
import android.os.Looper

/** Why an action was refused (the code is never shown to anyone). */
internal enum class SkipReason { ACTION_UNSAFE, ACTION_UNAVAILABLE, UNKNOWN_ACTION }

/** An action that can't be opened. Carries no stack trace (on every Android version): it is an answer, not an error. */
internal class Refused(@JvmField val reason: SkipReason) : RuntimeException(reason.name) {
    override fun fillInStackTrace(): Throwable = this
}

/** The two modes of an SDK key: a test key sees only Test designs, a live key only Live ones. */
internal object ActivationGate {
    const val MODE_LIVE = "live"
    const val MODE_TEST = "test"

    fun isTestKey(sdkKey: String): Boolean = sdkKey.startsWith("cg_sdk_test_")
}

/**
 * Where the add-on's work runs: one background thread of its own, made the first time it is needed, and the main
 * thread. Nothing it runs blocks the main thread.
 */
internal object Threads {
    private val main by lazy { Handler(Looper.getMainLooper()) }
    private val work by lazy { Handler(HandlerThread("clikgate-rich-push").also { it.start() }.looper) }

    /** Time limits only: never blocked by the work they limit. */
    private val timer by lazy { Handler(HandlerThread("clikgate-rich-push-timer").also { it.start() }.looper) }

    fun isMain(): Boolean = Looper.myLooper() == Looper.getMainLooper()

    /** Runs [task] on the work thread. False when it couldn't be queued. */
    fun onWork(task: () -> Unit): Boolean = work.post {
        try {
            task()
        } catch (_: Throwable) {
        }
    }

    /** Runs [task] on the main thread after [delayMs]. */
    fun postMain(task: () -> Unit, delayMs: Long = 0L) {
        main.postDelayed({
            try {
                task()
            } catch (_: Throwable) {
            }
        }, delayMs)
    }

    /** Runs [task] after [delayMs] on a thread of its own (a time limit's cut-off); the returned task cancels it. */
    fun later(delayMs: Long, task: () -> Unit): () -> Unit {
        val r = Runnable {
            try {
                task()
            } catch (_: Throwable) {
            }
        }
        timer.postDelayed(r, delayMs)
        return { timer.removeCallbacks(r) }
    }
}
