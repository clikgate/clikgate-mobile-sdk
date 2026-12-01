package com.clikgate.messages.internal.safety

import java.lang.ref.WeakReference

/** Where `inapp_render_skipped` goes. The event queue implements it; until it is set, reports wait in [Safety]. */
internal fun interface SkipReporter {
    fun renderSkipped(ref: MessageRef, reason: SkipReason)

    /** The same with [detail]: for a signature that didn't hold, which check failed (never anything personal). */
    fun renderSkipped(ref: MessageRef, reason: SkipReason, detail: String?) = renderSkipped(ref, reason)
}

/**
 * What the guard does after a failure, for the whole module:
 * - reports each (message, version, reason) once per launch, and at most [MAX_REPORTS] in a launch;
 * - keeps a failed message version off the screen for the rest of the launch (for [MEMORY_PAUSE_MS] when it only
 *   ran short of memory, the phone was too busy to get it ready, or one of its images was gone from the store;
 *   not at all for a previewed draft that was refused, which may be put right under the same version);
 * - opens the circuit breaker after [BREAKER_FAILURES] unexpected failures within [BREAKER_WINDOW_MS]: nothing
 *   more is drawn until the next launch;
 * - on out-of-memory and low-memory signals, takes everything down and gives all image memory back.
 */
internal object Safety {
    const val BREAKER_FAILURES = 3
    const val BREAKER_WINDOW_MS = 10 * 60 * 1000L
    private const val MAX_WAITING = 50
    const val MAX_REPORTS = 40
    private const val FOR_THIS_LAUNCH = Long.MAX_VALUE

    /** How long a message that came down for lack of memory stays off the screen. */
    const val MEMORY_PAUSE_MS = 5 * 60 * 1000L

    private val lock = Any()
    private val reported = HashSet<String>()
    /** Message versions kept off the screen, and until when (wall clock; [FOR_THIS_LAUNCH] = until the next launch). */
    private val blocked = HashMap<String, Long>()
    /** Of those, the ones set aside because the app hadn't registered an action one of their buttons runs. */
    private val wantAction = HashSet<String>()
    private val waiting = ArrayList<Triple<MessageRef, SkipReason, String?>>()
    private val failureTimes = ArrayList<Long>()
    private val sessions = ArrayList<WeakReference<MessageSession>>()
    private var reporter: SkipReporter? = null

    /** True once the circuit breaker opened: the module draws nothing more in this launch. */
    @Volatile
    @JvmField
    var tripped: Boolean = false

    /** Gives image memory back (set by the image store). */
    @Volatile
    @JvmField
    var onMemoryPressure: Runnable? = null

    /** The wall clock (replaced in tests). */
    @Volatile
    @JvmField
    var clock: () -> Long = System::currentTimeMillis

    /** Sends waiting reports to [sink] and every later one as it happens. */
    fun setReporter(sink: SkipReporter?) {
        val pending = ArrayList<Triple<MessageRef, SkipReason, String?>>()
        synchronized(lock) {
            reporter = sink
            if (sink != null) {
                pending.addAll(waiting)
                waiting.clear()
            }
        }
        if (sink != null) for ((ref, reason, detail) in pending) deliver(sink, ref, reason, detail)
    }

    /** False for a message version that failed in this launch, and for everything once the breaker opened. */
    fun mayShow(ref: MessageRef): Boolean {
        if (tripped) return false
        synchronized(lock) {
            val until = blocked[ref.key] ?: return true
            if (until == FOR_THIS_LAUNCH) return false
            val now = clock()
            // A memory shortage passes: the message may be tried again a little later
            if (now >= until || until - now > MEMORY_PAUSE_MS) {
                blocked.remove(ref.key)
                return true
            }
            return false
        }
    }

    /** Keeps [ref] off the screen for the rest of the launch and reports [reason] (once). */
    fun refuse(ref: MessageRef, reason: SkipReason) = onFailure(ref, reason, expected = true)

    fun onFailure(ref: MessageRef?, reason: SkipReason, expected: Boolean) {
        var sink: SkipReporter? = null
        var report = false
        var trip = false
        synchronized(lock) {
            if (ref != null) {
                // What passes by itself: memory, a busy phone, an image that has to be fetched again
                val passing = reason == SkipReason.MEMORY_LOW || reason == SkipReason.OUT_OF_MEMORY ||
                    reason == SkipReason.PREPARE_TIMEOUT || reason == SkipReason.ASSET_MISSING
                // A draft being previewed keeps its version while it is worked on: what was wrong with it a
                // moment ago may be put right in the next manifest, so a refusal doesn't keep it away
                val draft = ref.preview && expected
                if (!draft && blocked[ref.key] != FOR_THIS_LAUNCH) {
                    blocked[ref.key] = if (passing) clock() + MEMORY_PAUSE_MS else FOR_THIS_LAUNCH
                    if (reason == SkipReason.ACTION_UNAVAILABLE) wantAction.add(ref.key)
                }
                if (firstReport(ref, reason)) {
                    report = true
                    sink = reporter
                }
            }
            if (!expected && !tripped) {
                val now = clock()
                failureTimes.add(now)
                while (failureTimes.isNotEmpty() && now - failureTimes[0] > BREAKER_WINDOW_MS) failureTimes.removeAt(0)
                if (failureTimes.size >= BREAKER_FAILURES) {
                    tripped = true
                    trip = true
                }
            }
        }
        val s = sink
        if (report && s != null && ref != null) deliver(s, ref, reason)
        if (trip) {
            MsgLog.w("in-app messages paused until the next launch (repeated errors)")
            // Not here: this runs inside the call that failed, which may be in the middle of a pass over the screen
            MessageThreads.postMain({ hideAll() })
        }
    }

    /**
     * The app registered an action it hadn't registered before: the messages that were set aside for want of an
     * action may be tried again. True when there were any.
     */
    fun actionsChanged(): Boolean = synchronized(lock) {
        if (wantAction.isEmpty()) return false
        for (key in wantAction) blocked.remove(key)
        wantAction.clear()
        true
    }

    /**
     * Reports [reason] for [ref] (once) without keeping the message off the screen and without counting a
     * failure: the message only has to wait (the image store is full, the breaker is open, no screen can hold it).
     */
    fun note(ref: MessageRef, reason: SkipReason, detail: String? = null) {
        val sink = synchronized(lock) {
            if (!firstReport(ref, reason, detail)) return
            reporter
        }
        if (sink != null) deliver(sink, ref, reason, detail)
    }

    /**
     * Lock held. True when this report is the first of its kind in this launch (the same message, version, reason
     * and [detail]); it waits when nobody listens yet.
     */
    private fun firstReport(ref: MessageRef, reason: SkipReason, detail: String? = null): Boolean {
        val key = ref.key + ":" + reason.code + if (detail == null) "" else ":$detail"
        if (reported.size >= MAX_REPORTS || !reported.add(key)) return false
        if (reporter == null) {
            if (waiting.size >= MAX_WAITING) waiting.removeAt(0)
            waiting.add(Triple(ref, reason, detail))
        }
        return true
    }

    private fun deliver(sink: SkipReporter, ref: MessageRef, reason: SkipReason, detail: String? = null) {
        try {
            sink.renderSkipped(ref, reason, detail)
        } catch (_: Throwable) {
        }
    }

    fun register(session: MessageSession) {
        synchronized(lock) {
            sessions.removeAll { it.get() == null }
            sessions.add(WeakReference(session))
        }
    }

    fun unregister(session: MessageSession) {
        synchronized(lock) { sessions.removeAll { it.get().let { s -> s == null || s === session } } }
    }

    /** Sessions still showing (or being prepared). */
    fun liveSessions(): List<MessageSession> = synchronized(lock) { sessions.mapNotNull { it.get() }.filter { it.alive } }

    /** Takes every message down without reporting (an off switch, the breaker, the app's memory running out). */
    fun hideAll() {
        for (s in liveSessions()) s.close()
    }

    /** Out of memory inside message code: everything comes down and all image memory is given back. */
    fun onOutOfMemory() {
        lowMemory(report = true)
    }

    /**
     * The system says memory is critically low: every message comes down and the image memory is given back.
     * [report] true while the app is in front (the person loses a message: it is reported, and kept away for
     * [MEMORY_PAUSE_MS]); false in the background, where nothing was on show and nothing failed.
     */
    fun lowMemory(report: Boolean) {
        for (s in liveSessions()) {
            if (report) s.fail(SkipReason.MEMORY_LOW, expected = true) else s.close()
        }
        // After the views are out (those of a failed message go on the main thread's next turn)
        MessageThreads.postMain({
            try {
                onMemoryPressure?.run()
            } catch (_: Throwable) {
            }
        })
    }

    fun resetForTests() {
        synchronized(lock) {
            reported.clear()
            blocked.clear()
            wantAction.clear()
            waiting.clear()
            failureTimes.clear()
            sessions.clear()
            reporter = null
        }
        tripped = false
        clock = System::currentTimeMillis
    }
}
