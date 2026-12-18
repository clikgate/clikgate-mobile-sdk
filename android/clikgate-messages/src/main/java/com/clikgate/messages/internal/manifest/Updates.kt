package com.clikgate.messages.internal.manifest

import android.annotation.SuppressLint
import android.content.Context
import android.net.ConnectivityManager
import android.os.Build
import android.os.SystemClock
import com.clikgate.messages.internal.assets.MessageHttp
import com.clikgate.messages.internal.gate.SigningKeys
import com.clikgate.messages.internal.layout.IsoTime
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.MsgLog
import com.clikgate.messages.internal.safety.Safety
import java.util.concurrent.ScheduledFuture
import org.json.JSONObject

/**
 * Keeps what this phone shows up to date while the app is open, at little cost to the person's data.
 *
 * - **A tiny "has anything changed?" check** (`GET /v1/sdk/inapp/version`): when the app opens, when it comes back
 *   to the front, when the network comes back, and every [effectiveMs] while it is in front. Never in the
 *   background. A tick is skipped when Clikgate answered another call of the add-on within the interval.
 * - **The manifest only when the answer changed**, after a random wait of up to 30 seconds so that phones don't all
 *   ask at the same moment. The app's open asks for it at once, as before.
 * - **The interval** is the app's setting (60 to 900 seconds, 180 by default), never shorter than Clikgate's remote
 *   switch, and at least 10 minutes in Data Saver or on a 2G connection.
 * - **Failures** wait 1, 2, 4, 8, then 15 minutes, and nothing is shown to the person; what is stored keeps working.
 * - **Never more than 60 checks an hour**, counted where the call is made, whatever asked for it.
 * - **A preview phone** (paired with the dashboard) also waits for the dashboard's word while a preview session
 *   is open there, so a preview or "Show now" arrives at once; at most 240 of those calls an hour.
 * - **Clikgate's time**: the time the server gave, carried on by the clock that only runs forward, when the phone's
 *   own clock is more than a minute off.
 *
 * State thread, except where it says otherwise.
 */
internal object Updates {
    const val DEFAULT_S = 180L
    const val MIN_S = 60L
    const val MAX_S = 900L
    const val SAVER_S = 600L
    private const val BACKOFF_S = 60L
    private const val MIN_WAIT_S = 15L
    /** The longest the remote switch may make the interval (a wrong value can't stop the checks for good). */
    private const val MAX_REMOTE_S = 3_600L
    const val JITTER_MS = 30_000L
    const val CHECKS_PER_HOUR = 60
    const val WAITS_PER_HOUR = 240
    private const val HOUR_MS = 3_600_000L
    private const val NEVER = -100 * HOUR_MS
    /** The server's time is cached for up to 30 seconds on the way: a phone within a minute of it keeps its own clock. */
    private const val SKEW_MS = 60_000L
    private const val RECENT_MS = 10_000L
    /** After a check that got no answer at all, a return to the app or a change of network tries again this much later at the soonest. */
    private const val NO_ANSWER_MS = 30_000L
    private const val WAIT_READ_MS = 35_000
    private const val DEFER_TIMES = 30
    private const val MAX_ANSWER = 1024
    private const val PLAN = 0
    private const val FIRE = 1
    private const val FETCH = 2
    private const val CHECK = 3
    private const val CHECKED = 4
    private const val LOST_CHECK = 5
    private const val WAIT = 6
    private const val WAITED = 7
    private const val LOST_WAIT = 8
    private const val WAIT_AGAIN = 9
    /** The random wait of a check after the network came back is a sixth of the manifest's: up to 5 seconds. */
    private const val SPREAD = 6
    const val MANIFESTS_PER_HOUR = 30
    private const val GOAL_GAP_MS = 300_000L
    private const val GOAL_ROOM = 10
    /** Clikgate's time is never earlier than this (2026-01-01): an earlier one is wrong and is ignored. */
    private const val EARLIEST_MS = 1_767_225_600_000L
    /** A second timer behind every tick, in case the tick's own task never runs (a fault at its very start). */
    private const val BACKSTOP_MS = 5_000L
    /** GPRS, EDGE, CDMA, 1xRTT, iDEN, GSM. */
    private val TWO_G = intArrayOf(1, 2, 4, 7, 11, 16)

    /** The interval the app asked for, in seconds, and the one used (clamped). Any thread. */
    @Volatile private var asked = DEFAULT_S
    @Volatile @JvmField var appSeconds = DEFAULT_S
    @Volatile private var told = false

    /** Tests only: the clock that only runs forward, for the intervals and the hourly caps; and the random wait. */
    @Volatile @JvmField var ticksForTests: (() -> Long)? = null
    @Volatile @JvmField var jitterForTests: (() -> Long)? = null

    private fun ticks(): Long = ticksForTests?.invoke() ?: SystemClock.elapsedRealtime()

    /** The wait before a manifest is asked for after a change: 0 to 30 seconds. */
    fun jitterMs(): Long = jitterForTests?.invoke() ?: (Math.random() * (JITTER_MS + 1)).toLong()

    @Volatile private var app: Context? = null
    /** Clikgate's remote switch, in seconds; 0: none. */
    private var remote = 0L
    /** The last version Clikgate answered (written on the network thread), and the one whose manifest this phone has. */
    @Volatile @JvmField var latest: String? = null
    private var seen: String? = null
    @JvmField var fetching = false
    /** The manifest on its way was asked for without something the app can draw now: one more is owed after it. */
    private var owed = false
    private var checking = false
    /** When a call of the add-on last got an answer from Clikgate, and when a version check last did. Any thread. */
    @Volatile private var lastOk = NEVER
    private var lastCheck = NEVER
    /**
     * When a version check last failed (state thread), and whether Clikgate answered that one at all, with an error
     * or anything else (set false on the state thread as the check starts, written on the network thread by the call).
     */
    private var lastTry = NEVER
    @Volatile private var answered = false
    private var failures = 0
    /** Manifest calls that failed in a row: they wait their own backoff, and only a manifest that comes resets it. */
    private var fetchFailures = 0
    /** When the manifest's retry is due, on the clock that only runs forward: time away counts as waiting. */
    private var fetchRetryAt = 0L
    private var lastGoalFetch = NEVER
    /** The last tick was skipped: the next one never is. */
    private var skipped = false
    /** Started for a mode the app has a usable signing key for; cleared when the module sleeps. */
    @Volatile private var enabled = false
    private var backstop: ScheduledFuture<*>? = null
    /** The wait before the next tick, as last planned (tests read it). */
    @Volatile @JvmField var planned = 0L
    private var timer: ScheduledFuture<*>? = null
    private var fetchTimer: ScheduledFuture<*>? = null
    private var waitTimer: ScheduledFuture<*>? = null
    private var waiting = false
    private var waitFails = 0
    private var deferred = 0
    /** The times of the last calls, oldest next, with the index of the next slot in the last place (network thread). */
    private val checks = ring(CHECKS_PER_HOUR)
    private val waits = ring(WAITS_PER_HOUR)
    @JvmField val manifests = ring(MANIFESTS_PER_HOUR)

    /**
     * Clikgate's time less the phone's, when they are more than a minute apart; else 0. For schedules only: a
     * signed start or end holds only when both clocks agree ([Messages]). Any thread.
     */
    @Volatile @JvmField var skew = 0L

    /** The app's setting (any thread). The same value again changes nothing. */
    fun ask(seconds: Long) {
        if (seconds != asked) told = false
        asked = seconds
        val v = seconds.coerceIn(MIN_S, MAX_S)
        val changed = v != appSeconds
        appSeconds = v
        note()
        if (changed && MessagesRuntime.active) MessageThreads.onState(null, Job(PLAN))
    }

    /** One line in the debug log when the app's setting was outside the range. */
    private fun note() {
        if (told || asked == appSeconds || !MsgLog.debug) return
        told = true
        MsgLog.d("checkInterval of $asked s is outside 60 to 900 s: $appSeconds s is used")
    }

    /** How long between two checks now, in milliseconds. */
    fun effectiveMs(): Long {
        var s = maxOf(appSeconds, remote)
        if (saving()) s = maxOf(s, SAVER_S)
        return s * 1000L
    }

    /** Data Saver on a metered network, or a 2G connection. Asked of the system each time; never throws. */
    private fun saving(): Boolean = network(false)

    /**
     * Asked of the system each time (any thread; never throws). [gone]: has the phone itself no network now? Else:
     * Data Saver on a metered network, or a 2G connection. An app that may not ask the system about its network
     * is treated with care: as on a network that counts, and as one that is there.
     */
    @SuppressLint("MissingPermission")
    @Suppress("DEPRECATION")
    private fun network(gone: Boolean): Boolean = try {
        val cm = app?.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
        val now = cm.activeNetworkInfo
        if (gone) {
            now?.isConnected != true
        } else {
            (Build.VERSION.SDK_INT >= 24 && cm.isActiveNetworkMetered && cm.restrictBackgroundStatus == ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED) ||
                (now != null && now.type == ConnectivityManager.TYPE_MOBILE && now.subtype in TWO_G)
        }
    } catch (t: Throwable) {
        !gone && t is SecurityException
    }

    /** Started, and the module is awake (any thread): asked again by every call just before it is made. */
    fun on(): Boolean = enabled && MessagesRuntime.active

    /** Not once repeated errors have stopped the module for this launch: nothing more is asked from that moment. */
    private val inFront: Boolean get() = on() && MessagesRuntime.tracker.foreground && !Safety.tripped

    /** The app opened (or the module woke) with a usable key: one check, before the manifest asked for at once. */
    fun start(context: Context) {
        app = context
        enabled = true
        note()
        // A module that wakes again in a launch keeps the wait after failed checks
        if (inFront) if (failures > 0) due() else check()
    }

    /** The module went to sleep, or has no key it could use: nothing more is asked. */
    fun stop() {
        enabled = false
        foreground(false)
    }

    /** The app came to the front (one check, unless one was answered within the interval) or went away. */
    fun foreground(front: Boolean) {
        if (!front) {
            unplan()
            fetchTimer?.cancel(false)
            waitTimer?.cancel(false)
            fetchTimer = null
            waitTimer = null
            return
        }
        if (!inFront) return
        due()
        // A manifest that failed waits its own backoff again (the timer went with the app)
        if (fetchFailures > 0) retryManifest() else if (latest != seen && !fetching && !checking) later()
        waitLoop()
    }

    /**
     * The network came back while the app is in front: one check, unless one was answered a moment ago. After a
     * failed check, the check is made when it is due again ([retryIn]), and waited for until then. Never at the
     * very moment: a network that comes back for many phones at once is not asked by all of them in one second.
     */
    fun reconnected() {
        if (!inFront) return
        val left = if (failures > 0) retryIn() else lastCheck + RECENT_MS - ticks()
        if (failures == 0 && left > 0) return
        // The tick that comes of this is never the one that is skipped
        skipped = true
        plan(maxOf(left, 1L + jitterMs() / SPREAD))
    }

    /** Checks now when a check is due, else waits for the moment it is. */
    private fun due() {
        val left = retryIn()
        if (left > 0) plan(left) else check()
    }

    /**
     * How long until a check may be made for a return to the app or a change of network; 0 or less: now. After a
     * failed check the wait after failures holds whatever brings the app back. Only a check that failed because
     * the phone itself had no network waits less: half a minute since it failed, or as long as Clikgate's remote
     * switch and Data Saver say when that is longer.
     */
    private fun retryIn(): Long = when {
        failures == 0 -> lastCheck + effectiveMs()
        answered -> lastTry + failedWait(failures)
        else -> lastTry + maxOf(NO_ANSWER_MS, least())
    } - ticks()

    /** Clikgate answered a call of the add-on (any thread). */
    fun ok() {
        lastOk = ticks()
    }

    /** The version check. The cap is counted on the network thread, right where the call is made. */
    fun check() {
        if (checking || !on()) return
        checking = true
        answered = false
        skipped = false
        // The next tick is planned before the call, so a fault while it is under way never stops the checks
        plan(0L)
        MessageThreads.onNetwork(Job(LOST_CHECK), Job(CHECK))
    }

    /**
     * Network thread. While the module is asleep, once a launch: is anything published in [mode]? Only with a
     * signing key for the mode (without one no answer could be used), counted against the 60 version calls an
     * hour. A failure is "no": the module stays asleep until the next launch.
     */
    fun asleepCheck(mode: String): Boolean {
        if (SigningKeys.read(MessagesRuntime.signingKeys).none { it.fits(mode) }) return false
        if (!take(checks)) return false
        val o = read(version()) ?: return false
        ok()
        return o.optBoolean("active")
    }

    /** What a version check sends along: the interval the app asked for (any thread). */
    private fun asking(): Map<String, String> {
        val h = HashMap<String, String>(2)
        h["X-Clikgate-Check-Interval"] = appSeconds.toString()
        return h
    }

    private fun version() = MessagesRuntime.http.call("GET", MessageHttp.PREFIX + "version", null, asking(), MAX_ANSWER)

    /** Network thread: the version call itself, counted against the hourly cap right here. */
    private fun versionCall() {
        // The module was stopped while this waited its turn: no call, and no failure either
        if (!on()) return MessageThreads.onState(null, Job(CHECKED, ""))
        val ok = take(checks)
        if (!ok) MsgLog.d("60 version checks in the last hour: this one waits")
        val a = if (ok) version() else null
        // The short wait is only for a call that was made while the phone had no network. An error (with a page
        // too long to be read, too), a call that ran out of time and one the cap held back keep the whole wait
        answered = !ok || !network(true)
        val o = read(a)
        val v = o?.optString("version")?.takeIf { it.isNotEmpty() && it.length <= 64 }
        if (v != null) latest = v
        // Whatever happens to the answer's task, the check ends (as a failure when the task itself broke)
        MessageThreads.onState(Job(CHECKED), Job(CHECKED, if (v != null) o else null))
    }

    /** [a]: Clikgate's answer; null when the check failed; anything else when it was not made (the module had stopped). */
    private fun checked(a: Any?) {
        val o = a as? JSONObject
        checking = false
        if (o == null) {
            // (started again meanwhile: the check it could not make then is made now)
            if (a != null) return plan(1L)
            failures++
        } else {
            failures = 0
            lastCheck = ticks()
            lastOk = lastCheck
            remote = if (o.isNull("min_interval_seconds")) 0L else o.optLong("min_interval_seconds").coerceIn(0L, MAX_REMOTE_S)
            IsoTime.parse(o.optString("server_time"))?.takeIf { it >= EARLIEST_MS }?.let {
                val d = it - Messages.clock()
                val s = if (Math.abs(d) > SKEW_MS) d else 0L
                if (s != skew) {
                    skew = s
                    // The schedules moved: what may be on screen is looked at again now
                    Messages.timeMoved()
                }
            }
            if (latest != seen && !fetching && fetchFailures == 0) later()
        }
        plan(0L)
        // From here the wait after a failure counts, whatever brings the app back before it is over
        if (o == null) lastTry = ticks()
    }

    /** The next tick: after [delayMs], else after the interval (or the wait after failures). */
    private fun plan(delayMs: Long) {
        unplan()
        if (!inFront) return
        val wait = if (delayMs > 0) delayMs else if (failures > 0) failedWait(failures) else effectiveMs()
        planned = wait
        timer = MessageThreads.onStateLater(wait, Job(FIRE))
        backstop = MessageThreads.onStateLater(wait + BACKSTOP_MS, Job(FIRE))
    }

    /** No tick is waiting any more. */
    private fun unplan() {
        timer?.cancel(false)
        backstop?.cancel(false)
        timer = null
        backstop = null
    }

    /** Tests only: the tick planned now, in [ms]; -1 when none is. */
    fun pendingTickMs(): Long =
        listOfNotNull(timer, backstop).filter { !it.isDone }.minOfOrNull { it.getDelay(java.util.concurrent.TimeUnit.MILLISECONDS) } ?: -1L

    /** Tests only: the manifest's own retry, in [ms]; -1 when none is waiting. */
    fun pendingFetchMs(): Long = fetchTimer?.takeIf { !it.isDone }?.getDelay(java.util.concurrent.TimeUnit.MILLISECONDS) ?: -1L

    /** Tests only: the timer goes off almost at once (through the same task as any tick). */
    fun tickSoonForTests() = plan(1L)

    /**
     * The timer went off. The next tick is planned before this one runs, so a fault in it (caught by the guard
     * around every timer) never stops the checks: the next one still comes on time.
     */
    fun fire() {
        plan(0L)
        tick()
    }

    private fun tick() {
        if (!inFront) return
        val eff = effectiveMs()
        val now = ticks()
        // Clikgate answered another call within the interval: this tick is skipped, but never two in a row
        if (!skipped && failures == 0 && now - lastOk < eff) {
            skipped = true
            return plan(lastOk + eff - now)
        }
        check()
    }

    /** The manifest, after a random wait; given up when the app goes away. */
    private fun later() {
        if (fetchTimer != null) return
        fetchTimer = MessageThreads.onStateLater(jitterMs(), Job(FETCH))
    }

    /** A manifest call ended: [ok] when Clikgate answered it, for the version [asked] (read when it was made). */
    fun fetched(ok: Boolean, asked: String?) {
        fetching = false
        val again = owed
        owed = false
        if (!ok) {
            // Its own backoff (60, 120, 240, 480, then 900 s): a version answer in between doesn't ask again
            fetchFailures++
            fetchRetryAt = ticks() + failedWait(fetchFailures)
            return retryManifest()
        }
        fetchFailures = 0
        // A retry that was waiting isn't needed any more
        fetchTimer?.cancel(false)
        fetchTimer = null
        lastOk = ticks()
        if (asked != null) seen = asked
        if (latest != seen || again) later()
    }

    /**
     * What the phone holds was asked for without something the app can draw now (the blocks add-on came while the
     * app runs): the manifest is asked for again by the timer's rules (state thread). Counted against the 30 an
     * hour, not while its wait after failures runs, not while one is on its way (one more comes after it), and only
     * with the app in front.
     */
    fun askAgain() {
        if (fetching) {
            owed = true
            return
        }
        if (inFront && manifestDue()) Messages.fetch()
    }

    /** May the manifest be asked for now? Not while its wait after failures runs: that wait goes on instead. */
    fun manifestDue(): Boolean {
        if (fetchFailures == 0) return true
        retryManifest()
        return false
    }

    /** Only what is left of the wait (at once when it passed while the app was away). */
    private fun retryManifest() = fetchAt(fetchRetryAt)

    /** The manifest is asked for at [at] on the clock that only runs forward, in place of any wait for it there was. */
    private fun fetchAt(at: Long) {
        fetchTimer?.cancel(false)
        fetchTimer = if (inFront) MessageThreads.onStateLater(maxOf(1L, at - ticks()), Job(FETCH)) else null
    }

    /**
     * The manifest cap held a call back (state thread). Not a failure: nothing doubles, and it is asked for again
     * when the oldest call of the hour leaves it.
     */
    fun capped() {
        fetching = false
        owed = false
        fetchAt(HOUR_MS + synchronized(manifests) { manifests[manifests[manifests.size - 1].toInt()] })
    }

    /**
     * May a screen ask for the manifest because a goal may have been reached? At most once in 5 minutes, and never
     * while fewer than 10 of the hour's 30 manifest calls are left (state thread).
     */
    fun mayGoalFetch(): Boolean {
        val now = ticks()
        if (now - lastGoalFetch < GOAL_GAP_MS) return false
        val used = synchronized(manifests) { (0 until manifests.size - 1).count { now - manifests[it] < HOUR_MS } }
        if (MANIFESTS_PER_HOUR - used < GOAL_ROOM) return false
        lastGoalFetch = now
        return true
    }

    /** The manifest that came couldn't be used for good: it is asked for again after the next version check. */
    fun forget() {
        seen = null
    }

    /**
     * A preview phone waits for the dashboard's word, in the foreground only: again at once while a preview session
     * is open there, otherwise when the server says. Not while its newest manifest or its images are still coming
     * (the one network thread would hold them back), for half a minute at most.
     */
    fun waitLoop() {
        if (waiting || waitTimer != null || !inFront || !MessagesRuntime.gate.isPaired) return
        val id = MessagesRuntime.gate.previewId ?: return
        if ((fetching || Messages.downloading()) && deferred++ < DEFER_TIMES) return waitAgain(1_000L)
        deferred = 0
        waiting = true
        val body = JSONObject().put("preview_id", id).toString().toByteArray(Charsets.UTF_8)
        MessageThreads.onNetwork(Job(LOST_WAIT), Job(WAIT, body))
    }

    /** Network thread: the wait itself, counted against its own hourly cap right here. */
    private fun waitCall(body: ByteArray?) {
        if (!on()) return MessageThreads.onState(null, Job(WAITED, ""))
        // Held by the server for up to 25 seconds: read with a longer limit than other calls
        val ok = take(waits)
        if (!ok) MsgLog.d("240 preview waits in the last hour: this one waits")
        val a = if (ok) MessageHttp(MessagesRuntime.core, readMs = WAIT_READ_MS).call("POST", MessageHttp.PREFIX + "preview/wait", body, emptyMap(), MAX_ANSWER) else null
        MessageThreads.onState(Job(WAITED), Job(WAITED, read(a)))
    }

    /** [a]: as for [checked]. */
    private fun waited(a: Any?) {
        val o = a as? JSONObject
        waiting = false
        var delay = 0L
        if (o == null) {
            if (a != null) return waitAgain(0L)
            delay = backoff(++waitFails)
        } else {
            waitFails = 0
            ok()
            if (!o.optBoolean("session_open")) {
                delay = o.optLong("retry_after_seconds", DEFAULT_S).coerceIn(MIN_WAIT_S, MAX_S) * 1000L
            } else if (o.optBoolean("pending") && inFront && MessagesRuntime.gate.isPaired) {
                // A preview, "Show now" or a reset of the limits is waiting: the manifest at once, with no random wait
                Messages.fetch(counted = false)
            }
        }
        waitAgain(delay)
    }

    private fun waitAgain(delayMs: Long) {
        if (!inFront) return
        waitTimer = MessageThreads.onStateLater(delayMs, Job(WAIT_AGAIN))
    }

    /**
     * Every task this object hands to the module's threads, in one class (each runs inside the guard of the thread
     * it is given to): [k] says which, [a] what it carries.
     */
    private class Job(private val k: Int, private val a: Any? = null) : () -> Unit {
        override fun invoke() {
            when (k) {
                // A new interval counts from the last check (one that is overdue now comes at once)
                PLAN -> if (failures == 0) plan(maxOf(1L, lastCheck + effectiveMs() - ticks()))
                FIRE -> fire()
                FETCH -> {
                    fetchTimer = null
                    if (inFront && !fetching) Messages.fetch()
                }
                CHECK -> versionCall()
                CHECKED -> checked(a)
                LOST_CHECK -> MessageThreads.onState(null, Job(CHECKED))
                WAIT -> waitCall(a as ByteArray?)
                WAITED -> waited(a)
                LOST_WAIT -> MessageThreads.onState(null, Job(WAITED))
                else -> {
                    waitTimer = null
                    waitLoop()
                }
            }
        }
    }

    private fun read(a: MessageHttp.Answer?): JSONObject? {
        val body = a?.takeIf { it.status == 200 }?.body ?: return null
        return try {
            JSONObject(String(body, Charsets.UTF_8))
        } catch (_: Throwable) {
            null
        }
    }

    /** The wait after [n] failures: the backoff, but never shorter than Clikgate's remote switch or Data Saver's 600 s. */
    private fun failedWait(n: Int): Long = maxOf(backoff(n), least())

    /** The least any wait after a failure is: Clikgate's remote switch, and Data Saver's 600 s. */
    private fun least(): Long = (if (saving()) maxOf(remote, SAVER_S) else remote) * 1000L

    /** 60, 120, 240, 480, then 900 seconds. */
    fun backoff(n: Int): Long = minOf(MAX_S, BACKOFF_S shl minOf(n - 1, 4)) * 1000L

    private fun ring(n: Int) = LongArray(n + 1) { if (it < n) NEVER else 0L }

    /** True, and counted, when fewer than the ring's size of calls were made in the last hour. */
    fun take(r: LongArray): Boolean {
        synchronized(r) {
            val n = r.size - 1
            val i = r[n].toInt()
            val now = ticks()
            if (now - r[i] < HOUR_MS) return false
            r[i] = now
            r[n] = ((i + 1) % n).toLong()
            return true
        }
    }

    /** Tests only: the preview waits' ring. */
    fun waitRingForTests(): LongArray = waits

    /** Tests only. */
    fun resetForTests() {
        foreground(false)
        asked = DEFAULT_S
        appSeconds = DEFAULT_S
        told = false
        ticksForTests = null
        jitterForTests = null
        app = null
        remote = 0
        latest = null
        seen = null
        fetching = false
        owed = false
        checking = false
        lastOk = NEVER
        lastCheck = NEVER
        lastTry = NEVER
        answered = false
        failures = 0
        waiting = false
        waitFails = 0
        deferred = 0
        skew = 0
        planned = 0
        fetchFailures = 0
        fetchRetryAt = 0
        lastGoalFetch = NEVER
        skipped = false
        enabled = false
        backstop = null
        for (r in arrayOf(checks, waits, manifests)) synchronized(r) { r.fill(NEVER); r[r.size - 1] = 0L }
    }
}
