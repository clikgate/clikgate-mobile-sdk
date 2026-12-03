package com.clikgate.messages.internal.safety

import android.os.Handler
import android.os.Looper
import android.os.Message
import android.os.Process
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.Future
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.ThreadFactory
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

/**
 * The message module's threads. Only drawing runs on the main thread; everything else (state, files, checksums,
 * decoding, measuring) runs here.
 *
 * - **state**: one thread that owns the module's state and its timers.
 * - **work**: at most two threads for slow work (checksums, decoding, measuring), each task with a time limit.
 * - **network**: one thread for the module's own calls and downloads, so a slow network never holds up drawing.
 *
 * The state and network threads run at background priority. The work threads run just below the default: a
 * message is short work with a time limit by the clock, and at background priority a busy phone can keep it
 * waiting past that limit (the phones that most need a message to be ready on time are the slow ones).
 *
 * No thread exists until the module has something to do, and idle threads end after [IDLE_SECONDS], so a module
 * that is switched off holds no thread at all.
 */
internal object MessageThreads {
    private const val IDLE_SECONDS = 20L
    private const val WORK_QUEUE = 64

    /**
     * Every task the module puts on the main thread runs through here, so that nothing built on top can forget:
     * whatever it throws ends here, counted as a failure of the module, and never reaches the app; and the time it
     * spends outside any guarded call of its own counts as the module's time on the main thread, against the same
     * limit as one guarded call.
     */
    private val mainHandler = object : Handler(Looper.getMainLooper()) {
        override fun dispatchMessage(msg: Message) = contained { super.dispatchMessage(msg) }
    }

    private inline fun contained(task: () -> Unit) {
        // Inside a guarded call already (a task run at once): that call's own timing covers it
        val top = Guard.depth == 0
        val guarded = MainBudget.totalNanos
        val start = if (top) WorkClock.nanos() else 0L
        try {
            task()
        } catch (t: Throwable) {
            Guard.failed(GuardSite.CALLBACK, null, t)
            caught?.invoke(t)
        }
        if (!top) return
        // What the task did outside its own guarded calls (those have counted themselves)
        val own = WorkClock.nanos() - start - (MainBudget.totalNanos - guarded)
        if (own <= 0L) return
        MainBudget.record(GuardSite.CALLBACK, own, own)
        if (MainBudget.enforce && own >= MainBudget.HARD_MS * 1_000_000L) Guard.failed(GuardSite.CALLBACK, null, SlowCall())
    }

    /** Test hook: told what the net caught (a test fails on it). Null outside tests. */
    @Volatile
    @JvmField
    var caught: ((Throwable) -> Unit)? = null
    private val created = AtomicInteger()
    private val lock = Any()
    private var stateExecutor: ScheduledThreadPoolExecutor? = null
    private var workExecutor: ThreadPoolExecutor? = null
    private var networkExecutor: ThreadPoolExecutor? = null

    /** How many threads the module ever started (the startup check reads it: none while switched off). */
    val threadsStarted: Int get() = created.get()

    fun isMain(): Boolean = Looper.myLooper() === Looper.getMainLooper()

    /** Runs [task] now when already on the main thread, else posts it. Whatever it throws ends here. */
    fun onMain(task: Runnable) {
        if (isMain()) contained { task.run() } else mainHandler.post(task)
    }

    /** Runs [task] on the main thread after this turn (or [delayMs] later). Whatever it throws ends here. */
    fun postMain(task: Runnable, delayMs: Long = 0) {
        if (delayMs <= 0) mainHandler.post(task) else mainHandler.postDelayed(task, delayMs)
    }

    fun cancelMain(task: Runnable) = mainHandler.removeCallbacks(task)

    private fun factory(name: String, priority: Int = Process.THREAD_PRIORITY_BACKGROUND) = ThreadFactory { r ->
        val n = created.incrementAndGet()
        Thread({
            try {
                Process.setThreadPriority(priority)
            } catch (_: Throwable) {
            }
            r.run()
        }, "$name-$n").apply { isDaemon = true }
    }

    private fun state(): ScheduledThreadPoolExecutor = synchronized(lock) {
        stateExecutor ?: ScheduledThreadPoolExecutor(1, factory("clikgate-msg")).apply {
            setKeepAliveTime(IDLE_SECONDS, TimeUnit.SECONDS)
            allowCoreThreadTimeOut(true)
            removeOnCancelPolicy = true
        }.also { stateExecutor = it }
    }

    private fun work(): ThreadPoolExecutor = synchronized(lock) {
        workExecutor ?: ThreadPoolExecutor(
            2, 2, IDLE_SECONDS, TimeUnit.SECONDS, ArrayBlockingQueue(WORK_QUEUE),
            factory("clikgate-msg-work", Process.THREAD_PRIORITY_DEFAULT + Process.THREAD_PRIORITY_LESS_FAVORABLE),
        ).apply { allowCoreThreadTimeOut(true) }.also { workExecutor = it }
    }

    private fun network(): ThreadPoolExecutor = synchronized(lock) {
        networkExecutor ?: ThreadPoolExecutor(
            1, 1, IDLE_SECONDS, TimeUnit.SECONDS, ArrayBlockingQueue(WORK_QUEUE), factory("clikgate-msg-net"),
        ).apply { allowCoreThreadTimeOut(true) }.also { networkExecutor = it }
    }

    /**
     * Runs [task] under the guard; if it fails, runs [lost] instead (also guarded). Whoever waits for a task's
     * result passes [lost], so a task that breaks, or never runs, can't leave them waiting for ever.
     */
    private fun guarded(task: () -> Unit, lost: (() -> Unit)?): Runnable = Runnable {
        if (!Guard.runDo(GuardSite.BACKGROUND, null, task) && lost != null) Guard.runDo(GuardSite.CALLBACK, null, lost)
    }

    private fun giveUp(lost: (() -> Unit)?) {
        if (lost != null) Guard.runDo(GuardSite.CALLBACK, null, lost)
    }

    /**
     * Runs [task] on the network thread (one call at a time: manifest, events, image downloads). If the task
     * fails or can't be queued, [lost] runs instead.
     */
    fun onNetwork(lost: (() -> Unit)? = null, task: () -> Unit): Boolean = try {
        network().execute(guarded(task, lost))
        true
    } catch (_: RejectedExecutionException) {
        giveUp(lost)
        false
    }

    /** Runs [task] on the state thread. Errors end nothing but the task; then, or if it can't run, [lost] runs. */
    fun onState(lost: (() -> Unit)? = null, task: () -> Unit) {
        try {
            state().execute(guarded(task, lost))
        } catch (_: RejectedExecutionException) {
            giveUp(lost)
        }
    }

    /** Runs [task] on the state thread after [delayMs]; cancel with the returned future. */
    fun onStateLater(delayMs: Long, task: () -> Unit): ScheduledFuture<*>? = try {
        state().schedule({ Guard.runDo(GuardSite.BACKGROUND, null, task) }, delayMs, TimeUnit.MILLISECONDS)
    } catch (_: RejectedExecutionException) {
        null
    }

    /**
     * Runs [task] on a work thread under [site] and a time limit, then [then] on the main thread with its result.
     *
     * [then] runs only if [session] is still alive, so a result that arrives after its screen is gone is dropped.
     * If [task] fails or doesn't finish within [timeoutMs] by the clock, the session ends
     * ([SkipReason.PREPARE_TIMEOUT] for a timeout) and [then] never runs. A timeout is the phone being busy, not
     * the module breaking: it is reported, the message is tried again later, and it doesn't count toward the
     * breaker. Time during which the app was away doesn't count: the system may hold an app still there, with the
     * work half done, and the wait starts again when it is back. Returns false when the work couldn't even be queued.
     */
    fun <T : Any> background(
        site: GuardSite,
        session: MessageSession,
        timeoutMs: Long,
        task: () -> T?,
        then: (T) -> Unit,
    ): Boolean {
        val settled = AtomicBoolean(false)
        val running = AtomicReference<Future<*>?>()
        val watchdog = AtomicReference<Future<*>?>()
        val timeout = object : Runnable {
            override fun run() {
                if (settled.get()) return
                // Only a wait that the app spent in front, all of it, is the work taking too long
                if (!WorkClock.inFrontFor(timeoutMs * 1_000_000L)) {
                    watchdog.set(onStateLater(timeoutMs) { this.run() })
                    // It finished in the meantime: the new wait isn't needed
                    if (settled.get()) watchdog.get()?.cancel(false)
                    return
                }
                if (settled.compareAndSet(false, true)) {
                    running.get()?.cancel(true)
                    session.fail(SkipReason.PREPARE_TIMEOUT, expected = true)
                }
            }
        }
        watchdog.set(onStateLater(timeoutMs) { timeout.run() })
        try {
            running.set(
                work().submit {
                    val result = Guard.run(site, session, null) { if (session.alive) task() else null }
                    val first = settled.compareAndSet(false, true)
                    watchdog.get()?.cancel(false)
                    if (!first || result == null || !session.alive) return@submit
                    mainHandler.post {
                        if (session.alive) Guard.mainDo(site, session) { then(result) }
                    }
                },
            )
        } catch (_: RejectedExecutionException) {
            settled.set(true)
            watchdog.get()?.cancel(false)
            session.fail(SkipReason.INTERNAL_ERROR)
            return false
        }
        return true
    }

    /** Runs [task] on a work thread with no session (file checks). Errors end only the task; then [lost] runs. */
    fun onWork(lost: (() -> Unit)? = null, task: () -> Unit): Boolean = try {
        work().execute(guarded(task, lost))
        true
    } catch (_: RejectedExecutionException) {
        giveUp(lost)
        false
    }

    /** Tests only: true when no thread of the module is working and nothing waits to run now. */
    fun quietForTests(): Boolean = synchronized(lock) {
        val state = stateExecutor
        val stateQuiet = state == null || (state.activeCount == 0 &&
            state.queue.all { (it as? java.util.concurrent.Delayed)?.getDelay(TimeUnit.MILLISECONDS)?.let { d -> d > 0 } ?: false })
        stateQuiet && listOfNotNull(workExecutor, networkExecutor).all { it.activeCount == 0 && it.queue.isEmpty() }
    }

    fun resetForTests() {
        synchronized(lock) {
            for (executor in listOfNotNull(stateExecutor, workExecutor, networkExecutor)) {
                executor.shutdownNow()
                // Nothing of the old threads may still be writing when the next test starts
                try {
                    executor.awaitTermination(2, TimeUnit.SECONDS)
                } catch (_: InterruptedException) {
                }
            }
            stateExecutor = null
            workExecutor = null
            networkExecutor = null
        }
        // A new launch has none of the old one's timers either
        mainHandler.removeCallbacksAndMessages(null)
        created.set(0)
    }
}
