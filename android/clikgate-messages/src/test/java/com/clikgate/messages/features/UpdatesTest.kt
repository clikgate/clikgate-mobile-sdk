package com.clikgate.messages.features

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkInfo
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.internal.manifest.Updates
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import java.util.concurrent.atomic.AtomicReference
import kotlin.time.Duration.Companion.seconds
import okhttp3.Headers
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowLog
import org.robolectric.shadows.ShadowNetworkInfo

/**
 * Updates without an app restart: the small "has anything changed?" check, its interval, what it costs, what it
 * does when it fails, and the preview phone's wait for the dashboard's word.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class UpdatesTest : FeatureTest() {
    private val card = message(container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")))
    private val dialog = message(container("root", heading(), text(), button()), "match_app")

    /** The clock that only runs forward, as the checks see it: moved by the test alone. */
    private var t = 50_000_000L

    /** A Wi-Fi network, no Data Saver (Robolectric's own default network is a mobile one). */
    @org.junit.Before
    fun wifi() {
        shadowOf(app.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager).setActiveNetworkInfo(
            ShadowNetworkInfo.newInstance(NetworkInfo.DetailedState.CONNECTED, ConnectivityManager.TYPE_WIFI, 0, true, NetworkInfo.State.CONNECTED),
        )
    }

    /** The module awake, with a message published (with nothing published it sleeps and checks nothing). */
    private fun startWithAMessage() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        started()
    }

    private fun fakeTicks() {
        Updates.ticksForTests = { t }
    }

    /** Runs [block] on the module's state thread and gives back what it returned. */
    private fun <T> state(block: () -> T): T {
        val out = AtomicReference<Any?>(NONE)
        MessageThreads.onState { out.set(block()) }
        await(what = "the state thread") { out.get() !== NONE }
        @Suppress("UNCHECKED_CAST")
        return out.get() as T
    }

    private fun checkNow() {
        val before = backend.versionCalls.get()
        state { Updates.check() }
        await(what = "the version check") { backend.versionCalls.get() > before }
        quiesce()
    }

    private fun started() {
        await(what = "the first version check") { backend.versionCalls.get() >= 1 }
        await(what = "the manifest") { backend.manifestCalls.get() >= 1 }
        quiesce()
    }

    private fun lines(): List<String> = ShadowLog.getLogsForTag("ClikgateMessages").map { it.msg }.filter { "checkInterval" in it }

    private fun headerBytes(h: Headers): Int = (0 until h.size).sumOf { h.name(it).length + 2 + h.value(it).length + 2 }

    // ------------------------------------------------------------------------------------------------ the check

    @Test
    fun theAppsOpenChecksTheVersionFirstAndAsksForTheManifestAtOnce() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        started()
        val first = backend.calls.indexOfFirst { it.first.startsWith("/v1/sdk/inapp/version") }
        val manifest = backend.calls.indexOfFirst { it.first.startsWith("/v1/sdk/inapp/manifest") }
        assertTrue("the version check comes first", first in 0 until manifest)
        assertEquals("180", backend.versionRequests[0].getHeader("X-Clikgate-Check-Interval"))
        assertEquals("GET", backend.versionRequests[0].method)
    }

    @Test
    fun aNothingChangedCheckIsAtMostHalfAKilobyteOnTheWireAndAsksForNothingMore() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        started()
        val manifests = backend.manifestCalls.get()
        checkNow()
        settle(300)
        assertEquals("nothing changed: the manifest isn't asked for", manifests, backend.manifestCalls.get())
        val r = backend.versionRequests.last()
        val sent = r.requestLine.length + 2 + headerBytes(r.headers) + 2 + r.bodySize.toInt()
        val a = backend.lastVersionAnswer!!
        val answer = a.status.length + 2 + headerBytes(a.headers) + 2 + (a.getBody()?.size?.toInt() ?: 0)
        // A phone's own User-Agent is longer than the test JVM's: counted as a long one
        val phoneAgent = "Dalvik/2.1.0 (Linux; U; Android 15; SM-A556E Build/AP3A.240905.015.A2)".length
        val sentOnPhone = sent - (r.getHeader("User-Agent")?.length ?: 0) + phoneAgent
        println("version check, nothing changed: request $sent bytes ($sentOnPhone with a phone's User-Agent), answer $answer bytes")
        assertTrue("the answer is $answer bytes", answer <= 512)
        assertTrue("the request is $sentOnPhone bytes", sentOnPhone <= 512)
        assertNull("no body is sent", r.getHeader("Content-Type"))
    }

    @Test
    fun aChangedVersionBringsTheManifestAfterARandomWaitOfUpToThirtySeconds() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        started()
        Updates.jitterForTests = { 1_500L }
        backend.publish(entry(id(1), "inline_card", card, "home_top", "version" to 2))
        val before = backend.manifestCalls.get()
        checkNow()
        settle(700)
        assertEquals("not at once", before, backend.manifestCalls.get())
        await(what = "the manifest after the wait") { backend.manifestCalls.get() > before }
        await(what = "the new version on screen") { Safety.liveSessions().any { it.ref.version == 2 } }
        // The wait is anywhere from 0 to 30 seconds
        Updates.resetForTests()
        val waits = (1..2_000).map { Updates.jitterMs() }
        assertTrue(waits.all { it in 0L..30_000L })
        assertTrue("spread over the whole range", waits.minOrNull()!! < 3_000L && waits.maxOrNull()!! > 27_000L)
    }

    // ------------------------------------------------------------------------------------------------ the interval

    @Test
    fun theIntervalIs180SecondsUnlessSetAndAValueOutsideIsClampedWithOneLogLine() {
        startWithAMessage()
        assertEquals(180.seconds, ClikgateMessages.checkInterval)
        assertEquals(180_000L, state { Updates.effectiveMs() })
        ClikgateMessages.checkInterval = 120.seconds
        assertEquals(120_000L, state { Updates.effectiveMs() })
        assertTrue(lines().isEmpty())
        ClikgateMessages.checkInterval = 10.seconds
        assertEquals(60.seconds, ClikgateMessages.checkInterval)
        assertEquals(1, lines().size)
        // Started again (the keys given again): the same line isn't written twice
        state { Updates.start(app) }
        quiesce()
        assertEquals(1, lines().size)
        ClikgateMessages.checkInterval = 3_600.seconds
        assertEquals(900.seconds, ClikgateMessages.checkInterval)
        assertEquals(2, lines().size)
        checkNow()
        assertEquals("the server is told the interval in use", "900", backend.versionRequests.last().getHeader("X-Clikgate-Check-Interval"))
    }

    @Test
    fun theRemoteSwitchCanOnlyLengthenTheInterval() {
        startWithAMessage()
        backend.minInterval = 600
        checkNow()
        assertEquals(600_000L, state { Updates.effectiveMs() })
        assertEquals(600_000L, Updates.planned)
        ClikgateMessages.checkInterval = 900.seconds
        assertEquals("the app's longer one", 900_000L, state { Updates.effectiveMs() })
        ClikgateMessages.checkInterval = 120.seconds
        backend.minInterval = 30
        checkNow()
        assertEquals("a shorter switch shortens nothing", 120_000L, state { Updates.effectiveMs() })
        backend.minInterval = null
        checkNow()
        assertEquals(120_000L, state { Updates.effectiveMs() })
        // A wrong value can't stop the checks: a huge one is held to an hour, a negative one is none
        backend.minInterval = Int.MAX_VALUE
        checkNow()
        assertEquals(3_600_000L, state { Updates.effectiveMs() })
        assertEquals("the next check still comes", 3_600_000L, Updates.planned)
        backend.minInterval = -600
        checkNow()
        assertEquals(120_000L, state { Updates.effectiveMs() })
    }

    @Test
    fun theWaitAfterAFailureIsNeverShorterThanDataSaverOrTheRemoteSwitch() {
        fakeTicks()
        startWithAMessage()
        backend.minInterval = 300
        checkNow()
        backend.versionStatus = 503
        val planned = ArrayList<Long>()
        repeat(6) {
            t += 3_600_000
            checkNow()
            planned.add(Updates.planned / 1000)
        }
        assertEquals("the remote switch is the floor", listOf(300L, 300L, 300L, 480L, 900L, 900L), planned)
        // Data Saver on a mobile network: 600 s at least
        val cm = shadowOf(app.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager)
        cm.setActiveNetworkInfo(ShadowNetworkInfo.newInstance(NetworkInfo.DetailedState.CONNECTED, ConnectivityManager.TYPE_MOBILE, 13, true, NetworkInfo.State.CONNECTED))
        cm.setDefaultNetworkActive(true)
        cm.setRestrictBackgroundStatus(ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED)
        backend.versionStatus = 200
        backend.minInterval = null
        checkNow()
        backend.versionStatus = 503
        t += 3_600_000
        checkNow()
        assertEquals("one failure in Data Saver", 600_000L, Updates.planned)
    }

    @Test
    fun dataSaverOr2GChecksEvery600SecondsOrAtTheAppsIntervalIfLonger() {
        startWithAMessage()
        val cm = shadowOf(app.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager)
        fun network(type: Int, subtype: Int) {
            cm.setActiveNetworkInfo(ShadowNetworkInfo.newInstance(NetworkInfo.DetailedState.CONNECTED, type, subtype, true, NetworkInfo.State.CONNECTED))
            cm.setDefaultNetworkActive(true)
        }
        // Data Saver on a mobile network
        network(ConnectivityManager.TYPE_MOBILE, 13)
        cm.setRestrictBackgroundStatus(ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED)
        assertEquals(600_000L, state { Updates.effectiveMs() })
        checkNow()
        assertEquals("the next check is planned 10 minutes on", 600_000L, Updates.planned)
        ClikgateMessages.checkInterval = 900.seconds
        assertEquals("the app's setting when it is longer", 900_000L, state { Updates.effectiveMs() })
        ClikgateMessages.checkInterval = 180.seconds
        // Data Saver doesn't restrict Wi-Fi
        network(ConnectivityManager.TYPE_WIFI, 0)
        assertEquals(180_000L, state { Updates.effectiveMs() })
        // 2G (EDGE, GPRS, GSM), Data Saver off
        cm.setRestrictBackgroundStatus(ConnectivityManager.RESTRICT_BACKGROUND_STATUS_DISABLED)
        for (subtype in listOf(2, 1, 16)) {
            network(ConnectivityManager.TYPE_MOBILE, subtype)
            assertEquals("2G subtype $subtype", 600_000L, state { Updates.effectiveMs() })
        }
        // 4G
        network(ConnectivityManager.TYPE_MOBILE, 13)
        assertEquals(180_000L, state { Updates.effectiveMs() })
    }

    // ------------------------------------------------------------------------------------------------ when it runs

    @Test
    fun aTickIsSkippedAfterOtherClikgateTrafficWithinTheIntervalButNeverTwiceInARow() {
        fakeTicks()
        startWithAMessage()
        val calls = backend.versionCalls.get()
        // Events were taken 100 s after the check; the timer goes off at 190 s
        t += 100_000
        Updates.ok()
        t += 90_000
        state { Updates.fire() }
        quiesce()
        assertEquals("skipped", calls, backend.versionCalls.get())
        assertEquals("planned for 180 s after that traffic", 90_000L, Updates.planned)
        t += 90_000
        state { Updates.fire() }
        await(what = "the check") { backend.versionCalls.get() == calls + 1 }
        quiesce()
        // A check at 0 s, traffic at 170 s: the tick at 180 s is skipped and planned for 350 s. Traffic again at
        // 340 s: the tick at 350 s is not skipped, though the last check was less than two intervals ago
        t += 170_000
        Updates.ok()
        t += 10_000
        state { Updates.fire() }
        quiesce()
        assertEquals("the first skip", calls + 1, backend.versionCalls.get())
        assertEquals(170_000L, Updates.planned)
        t += 160_000
        Updates.ok()
        t += 10_000
        state { Updates.fire() }
        await(what = "the check that is never skipped twice") { backend.versionCalls.get() == calls + 2 }
        quiesce()
        // And after that check a tick may be skipped once again
        t += 170_000
        Updates.ok()
        t += 10_000
        state { Updates.fire() }
        quiesce()
        assertEquals(calls + 2, backend.versionCalls.get())
    }

    @Test
    fun nothingIsCheckedOrFetchedInTheBackgroundAndOneCheckComesOnTheReturn() {
        fakeTicks()
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        started()
        // A change was found and its manifest waits its random time when the app goes away
        Updates.jitterForTests = { 2_000L }
        backend.publish(entry(id(1), "inline_card", card, "home_top", "version" to 2))
        val manifests = backend.manifestCalls.get()
        checkNow()
        controller.pause().stop()
        idle()
        quiesce()
        val calls = backend.versionCalls.get()
        t += 3_600_000
        state { Updates.fire() }
        state { Updates.reconnected() }
        state { Updates.waitLoop() }
        settle(3_000)
        assertEquals("no check in the background", calls, backend.versionCalls.get())
        assertEquals("the waiting manifest was given up", manifests, backend.manifestCalls.get())
        assertEquals(0, backend.waitCalls.get())
        // Back in front: one check, then the manifest
        controller.start().resume()
        controller.windowFocusChanged(true)
        await(what = "one check on the return") { backend.versionCalls.get() == calls + 1 }
        await(what = "the manifest") { backend.manifestCalls.get() > manifests }
        settle(300)
        assertEquals(calls + 1, backend.versionCalls.get())
    }

    // ------------------------------------------------------------------------------------------------ faults

    @Test
    fun aRunawayLoopStopsAt60VersionChecksInARollingHour() {
        fakeTicks()
        startWithAMessage()
        // A fault that asks again as soon as each answer comes, a hundred times
        repeat(100) {
            state { Updates.check() }
            quiesce()
        }
        assertEquals(60, backend.versionCalls.get())
        // Half an hour later still nothing; an hour after the first one, one more
        t += 1_800_000
        state { Updates.check() }
        quiesce()
        assertEquals(60, backend.versionCalls.get())
        t += 1_800_000
        state { Updates.check() }
        await(what = "a check an hour on") { backend.versionCalls.get() == 61 }
        // The preview waits have their own cap, counted the same way: 240 an hour
        val waits = Updates.waitRingForTests()
        assertEquals(240, (1..300).count { Updates.take(waits) })
        t += 3_600_000
        assertTrue(Updates.take(waits))
    }

    @Test
    fun withNoNetworkRetriesWait60To900SecondsAndStayAt900ThenBackToNormal() {
        fakeTicks()
        startWithAMessage()
        backend.online = false
        val planned = ArrayList<Long>()
        repeat(7) {
            val before = backend.refused.get()
            t += 3_600_000
            state { Updates.fire() }
            await(what = "the refused check") { backend.refused.get() > before }
            quiesce()
            planned.add(Updates.planned / 1000)
        }
        assertEquals(listOf(60L, 120L, 240L, 480L, 900L, 900L, 900L), planned)
        assertEquals(listOf(60_000L, 120_000L, 240_000L, 480_000L, 900_000L, 900_000L), (1..6).map { Updates.backoff(it) })
        // Nothing was shown to the person and the stored messages keep working; the next success is back to normal
        assertFalse(MessagesRuntime.overlayShowing)
        backend.online = true
        t += 3_600_000
        val calls = backend.versionCalls.get()
        state { Updates.fire() }
        await(what = "the check") { backend.versionCalls.get() > calls }
        quiesce()
        assertEquals(180_000L, Updates.planned)
    }

    @Test
    fun aManifestThatKeepsFailingWaitsItsOwnBackoffWhileTheVersionChecksSucceed() {
        fakeTicks()
        startWithAMessage()
        // From now on the manifest can't be used (a schema this phone doesn't read; a 5xx or one over 1 MB is the same)
        backend.manifest.put("schema_version", 2)
        val before = backend.manifestCalls.get()
        checkNow()
        await(what = "the manifest of the new version") { backend.manifestCalls.get() > before }
        quiesce()
        val waits = arrayListOf((Updates.pendingFetchMs() + 999) / 1000)
        repeat(5) {
            // A version check in between (the version still differs) asks for nothing more
            val calls = backend.manifestCalls.get()
            t += 3_600_000
            checkNow()
            settle(300)
            assertEquals("no manifest from a version answer while it is failing", calls, backend.manifestCalls.get())
            // Its own retry comes
            refetch()
            await(what = "the retry") { backend.manifestCalls.get() > calls }
            quiesce()
            waits.add((Updates.pendingFetchMs() + 999) / 1000)
        }
        assertEquals(listOf(60L, 120L, 240L, 480L, 900L, 900L), waits)
        // Usable again: no retry waits, and the version checks' own interval was never touched
        backend.manifest.put("schema_version", 1)
        refetch()
        await(what = "the manifest taken") { Updates.pendingFetchMs() < 0 }
        assertEquals(180_000L, Updates.planned)
    }

    /** The manifest fails once while the version checks succeed; its retry is due in a minute. */
    private fun aFailedManifest() {
        fakeTicks()
        startWithAMessage()
        backend.manifest.put("schema_version", 2)
        t += 3_600_000
        val before = backend.manifestCalls.get()
        checkNow()
        await(what = "the failing manifest") { backend.manifestCalls.get() > before }
        quiesce()
        assertTrue("the retry is due in a minute", state { Updates.pendingFetchMs() } in 50_000L..60_000L)
    }

    /** The app goes away for [ms] by the clock that only runs forward, and comes back. */
    private fun awayFor(ms: Long) {
        controller.pause().stop()
        idle()
        await(what = "the app away") { !MessagesRuntime.tracker.foreground }
        quiesce()
        t += ms
        controller.start().resume()
        controller.windowFocusChanged(true)
        quiesce()
    }

    @Test
    fun aManifestRetryCountsTheTimeAwayAfterAShortVisitAway() {
        aFailedManifest()
        awayFor(30_000)
        assertTrue("about 30 s left, not the whole minute again", state { Updates.pendingFetchMs() } in 1L..31_000L)
    }

    @Test
    fun aManifestRetryWhoseWaitPassedWhileTheAppWasAwayComesAtOnce() {
        aFailedManifest()
        val calls = backend.manifestCalls.get()
        awayFor(61_000)
        await(what = "the retry at once") { backend.manifestCalls.get() > calls }
    }

    @Test
    fun aPreviewPhonesFetchesDontCountAgainstTheManifestCap() {
        fakeTicks()
        startWithAMessage()
        // The hour's 30 manifest calls are used up
        while (Updates.take(Updates.manifests)) Unit
        val calls = backend.manifestCalls.get()
        refetch()
        quiesce()
        assertEquals("an ordinary fetch waits", calls, backend.manifestCalls.get())
        assertEquals("and the debug log says why", 1, ShadowLog.getLogsForTag("ClikgateMessages").count { "30 manifest calls" in it.msg })
        // What the dashboard sent a preview phone (a preview, Show now, a reset) is fetched all the same
        MessageThreads.onState { com.clikgate.messages.internal.manifest.Messages.fetch(counted = false) }
        await(what = "the preview phone's fetch") { backend.manifestCalls.get() == calls + 1 }
    }

    @Test
    fun aSignedScheduleShowsOnlyAtHoursBothClocksAllow() {
        val hour = java.time.Instant.ofEpochMilli(now).atZone(java.time.ZoneOffset.UTC).hour
        val from = (hour + 6) % 24
        // Signed for an hour six hours from now by the phone's clock
        backend.publish(entry(id(1), "inline_card", card, "home_top", "schedule" to obj("hours_from" to from, "hours_to" to from + 1, "timezone" to "UTC")))
        start()
        started()
        settle(500)
        assertEquals("outside its signed hours by the phone's clock", 0, place.childCount)
        // Clikgate's time is six hours on, inside the signed hours: still not shown, as the phone's clock says no
        backend.serverTime = iso(now + 6 * 3_600_000L)
        checkNow()
        refetch()
        quiesce()
        settle(1_000)
        assertEquals(0, place.childCount)
    }

    @Test
    fun aGoalMessagesScreenFetchesNeverHoldBackAPause() {
        fakeTicks()
        backend.publish(
            entry(id(1), "inline_card", card, "home_top"),
            entry(id(2), "full_screen", dialog, null, "trigger" to obj("type" to "goal_reached", "goal_key" to "kyc_done")),
        )
        start()
        started()
        val first = backend.manifestCalls.get()
        // The app names a screen about once a minute for 34 minutes (both clocks move with it)
        for (i in 0 until 34) {
            t += 61_000
            now += 61_000
            ClikgateMessages.setScreen("screen_$i")
            quiesce()
        }
        val goals = backend.manifestCalls.get() - first
        assertTrue("at most one goal fetch in 5 minutes ($goals)", goals in 1..7)
        // A pause: the inline message is no longer published. The next version check brings it
        backend.publish(entry(id(2), "full_screen", dialog, null, "trigger" to obj("type" to "goal_reached", "goal_key" to "kyc_done")))
        backend.serverTime = iso(now)
        checkNow()
        await(what = "the pause on screen at the next check") { place.childCount == 0 }
    }

    @Test
    fun aCallTheManifestCapHoldsBackIsNotAFailure() {
        fakeTicks()
        startWithAMessage()
        while (Updates.take(Updates.manifests)) Unit
        val calls = backend.manifestCalls.get()
        refetch()
        quiesce()
        assertEquals(calls, backend.manifestCalls.get())
        // Asked for again when the oldest call leaves the hour, about an hour from now, with nothing doubled
        assertTrue("retried when the hour's oldest call leaves it", state { Updates.pendingFetchMs() } in 3_500_000L..3_600_000L)
        refetch()
        quiesce()
        assertTrue(state { Updates.pendingFetchMs() } in 3_500_000L..3_600_000L)
        // An hour on, a real failure waits the first step of the backoff
        t += 3_600_000
        backend.manifest.put("schema_version", 2)
        refetch()
        await(what = "the failing manifest") { backend.manifestCalls.get() > calls }
        quiesce()
        assertTrue("the first step, not a doubled one", state { Updates.pendingFetchMs() } in 50_000L..60_000L)
    }

    @Test
    fun aServerTimeThatCantBeRightIsIgnored() {
        startWithAMessage()
        for (bad in listOf("not a time", "", "2026-13-45T99:99:99Z", "1733200000", "1970-01-01T00:00:00Z", "2025-12-31T23:59:59Z")) {
            backend.serverTime = bad
            checkNow()
            assertEquals("'$bad' is ignored", 0L, Updates.skew)
        }
        assertEquals(1, place.childCount)
    }

    @Test
    fun aScheduleStartTheLaterClockReachesIsWatched() {
        // The schedule starts in 15 s by the phone's clock; no signed start of its own. Clikgate's time is a day on
        backend.document = { it.put("not_before", JSONObject.NULL) }
        backend.serverTime = iso(now + DAY)
        backend.publish(entry(id(1), "inline_card", card, "home_top", "schedule" to obj("starts_at" to iso(now + 15_000L))))
        start()
        started()
        await(what = "Clikgate's time taken") { Updates.skew > DAY / 2 }
        settle(500)
        assertEquals("not before the phone's clock reaches the start", 0, place.childCount)
        // Nothing asked again: the clock alone brings it
        awaitMessage("the message at its start by the phone's clock", 30_000)
    }

    @Test
    fun noMoreThan30ManifestCallsAreMadeInAnHour() {
        fakeTicks()
        startWithAMessage()
        repeat(45) {
            refetch()
            quiesce()
        }
        assertEquals(30, backend.manifestCalls.get())
        t += 3_600_000
        refetch()
        await(what = "a manifest an hour on") { backend.manifestCalls.get() == 31 }
    }

    @Test
    fun settingTheSameIntervalAgainChangesNothingAndANewOneCountsFromTheLastCheck() {
        fakeTicks()
        startWithAMessage()
        // A check at 0 s, traffic at 100 s, the tick at 190 s skipped: the next is due in 90 s
        t += 100_000
        Updates.ok()
        t += 90_000
        state { Updates.fire() }
        quiesce()
        val due = state { Updates.pendingTickMs() }
        assertTrue("due in about 90 s ($due)", due in 80_000L..90_000L)
        // An app that sets the interval on every screen: the same value changes nothing
        repeat(3) { ClikgateMessages.checkInterval = 180.seconds }
        quiesce()
        assertTrue("still due as before", state { Updates.pendingTickMs() } <= due)
        ClikgateMessages.checkInterval = 10.seconds
        ClikgateMessages.checkInterval = 10.seconds
        assertEquals("one log line for the same value set twice", 1, lines().size)
        // A shorter interval counts from the last check (190 s ago): the check is overdue and comes at once
        val calls = backend.versionCalls.get()
        ClikgateMessages.checkInterval = 120.seconds
        await(what = "the overdue check") { backend.versionCalls.get() == calls + 1 }
        quiesce()
        assertEquals(120_000L, Updates.planned)
    }

    @Test
    fun anAppWithNoKeyForItsModeMakesNoCallEvenWhenItComesBack() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        core = com.clikgate.messages.testkit.FakeCore(feature = true, sdkKey = "cg_sdk_live_0123456789", apiBaseUrl = backend.url)
        MessagesRuntime.core = core
        screen()
        // A live SDK key, and only the test signing key: no answer could ever be used
        ClikgateMessages.setSigningKeys(listOf(com.clikgate.messages.testkit.TestKeys.TEST.publicText))
        ClikgateMessages.attach(app)
        await(what = "the module to wake") { MessagesRuntime.active }
        quiesce()
        settle(300)
        controller.pause().stop()
        idle()
        quiesce()
        controller.start().resume()
        controller.windowFocusChanged(true)
        state { Updates.reconnected() }
        state { Updates.check() }
        settle(1_500)
        assertEquals("nothing at all", emptyList<String>(), backend.calls.map { it.first })
    }

    /** What the guard wrote for each failure it caught (the debug log is on in these tests). */
    private fun failures(): Int = ShadowLog.getLogsForTag("ClikgateMessages").count { it.type >= android.util.Log.WARN && "(" in it.msg }

    @Test
    fun aFaultInEveryStepOfTheSchedulerIsCaughtRecordedAndTheNextCheckStillComes() {
        fakeTicks()
        startWithAMessage()
        val harness = com.clikgate.messages.testkit.FaultHarness()
        var v = 1
        // A tick from its own timer, a new version and its manifest, the app away and back
        val flow = {
            t += 3_600_000
            backend.publish(entry(id(1), "inline_card", card, "home_top", "version" to ++v))
            // Not waited for: a fault may break this very task
            MessageThreads.onState { Updates.tickSoonForTests() }
            settle(300)
            quiesce()
            controller.pause().stop()
            idle()
            quiesce()
            t += 3_600_000
            controller.start().resume()
            controller.windowFocusChanged(true)
            settle(300)
            quiesce()
        }
        harness.record(flow)
        val faults = harness.faults(perSite = 2)
        assertTrue("the flow goes through guarded steps (${faults.size})", faults.size >= 4)
        // The breaker counts failures within ten minutes: each fault is looked at by itself
        var shift = 0L
        com.clikgate.messages.internal.safety.Safety.clock = { System.currentTimeMillis() + shift }
        try {
            for (fault in faults) {
                val logged = failures()
                harness.inject(fault, flow)
                quiesce()
                if (fault.hit.get()) assertTrue("$fault: the failure is recorded", failures() > logged)
                assertTrue("$fault: the add-on is still on", MessagesRuntime.active)
                assertTrue("$fault: a tick is planned", state { Updates.pendingTickMs() } >= 0)
                // And the next tick checks
                val calls = backend.versionCalls.get()
                t += 3_600_000
                state { Updates.fire() }
                await(what = "the next check after $fault") { backend.versionCalls.get() > calls }
                quiesce()
                shift += 11 * 60_000L
            }
        } finally {
            com.clikgate.messages.internal.safety.Safety.clock = System::currentTimeMillis
        }
    }

    @Test
    fun threeSchedulerFaultsInTenMinutesTurnTheAddOnOffForTheLaunch() {
        startWithAMessage()
        var left = 3
        Updates.ticksForTests = { if (left > 0) { left--; throw IllegalStateException("scheduler fault") } else t }
        repeat(3) {
            MessageThreads.onStateLater(0L) { Updates.fire() }
            quiesce()
        }
        assertTrue("the breaker opened", com.clikgate.messages.internal.safety.Safety.tripped)
        // At the gate's next look the add-on goes to sleep for this launch, and the checks with it
        controller.pause().stop()
        idle()
        controller.start().resume()
        controller.windowFocusChanged(true)
        await(what = "the add-on off") { !MessagesRuntime.active }
        quiesce()
        val calls = backend.versionCalls.get()
        t += 3_600_000
        state { Updates.fire() }
        state { Updates.check() }
        settle(1_000)
        assertEquals(calls, backend.versionCalls.get())
        assertEquals(-1L, state { Updates.pendingTickMs() })
    }

    @Test
    fun aFaultInsideTheSchedulerIsCaughtAndTheNextCheckStillComesOnTime() {
        startWithAMessage()
        // The scheduler's clock breaks once, in the middle of a tick
        var broken = true
        Updates.ticksForTests = { if (broken) throw IllegalStateException("scheduler fault") else 50_000_000L }
        val calls = backend.versionCalls.get()
        Updates.planned = 0
        MessageThreads.onStateLater(0L) { Updates.fire() }
        await(what = "the next tick planned in spite of the fault") { Updates.planned == 180_000L }
        quiesce()
        assertEquals(calls, backend.versionCalls.get())
        assertTrue("the add-on is still on", MessagesRuntime.active)
        // The next tick runs as planned and checks
        broken = false
        MessageThreads.onStateLater(0L) { Updates.fire() }
        await(what = "the next check") { backend.versionCalls.get() == calls + 1 }
        // A fault on the network thread, where the cap is counted: a failure, retried after a minute
        broken = true
        state { Updates.check() }
        quiesce()
        assertEquals(60_000L, Updates.planned)
        broken = false
    }

    @Test
    fun theServersTimeIsUsedForSchedulesWhenThePhonesClockIsMoreThanAMinuteOff() {
        startWithAMessage()
        assertEquals("within a minute: the phone's own clock", 0L, Updates.skew)
        backend.serverTime = iso(now + 30_000)
        checkNow()
        assertEquals(0L, Updates.skew)
        backend.serverTime = iso(now + DAY)
        checkNow()
        assertTrue("Clikgate's time, a day on (${Updates.skew})", Math.abs(Updates.skew - DAY) < 10_000L)
        backend.serverTime = iso(now)
        checkNow()
        assertEquals("back within a minute", 0L, Updates.skew)
    }

    private fun iso(ms: Long): String = java.time.Instant.ofEpochMilli(ms).truncatedTo(java.time.temporal.ChronoUnit.SECONDS).toString()

    @Test
    fun clikgatesTimeCanEndASignedMessageSoonerButNeverKeepItOnOrStartItEarly() {
        // Signed to end in two hours by the phone's clock: on screen
        backend.publish(entry(id(1), "inline_card", card, "home_top", "schedule" to obj("ends_at" to iso(now + 2 * 3_600_000L))))
        start()
        awaitMessage()
        started()
        // Clikgate's time is a day on: by it the signed end has passed, and the message leaves at once
        backend.serverTime = iso(now + DAY)
        checkNow()
        await(what = "the message to leave by Clikgate's time") { place.childCount == 0 }
    }

    @Test
    fun clikgatesTimeNeverBringsBackAMessagePastItsSignedEnd() {
        // Ended an hour ago by the phone's clock; Clikgate's time says it is the day before
        backend.serverTime = iso(now - DAY)
        backend.publish(
            entry(id(1), "inline_card", card, "home_top", "schedule" to obj("ends_at" to iso(now - 3_600_000L))),
            entry(id(2), "inline_card", card, "home_top", "schedule" to obj("starts_at" to iso(now + 3_600_000L))),
        )
        start()
        started()
        await(what = "Clikgate's time taken") { Updates.skew < -DAY / 2 }
        refetch()
        quiesce()
        settle(500)
        assertEquals("neither the ended one nor the one that starts in an hour", 0, place.childCount)
        // And the other way: Clikgate a day on doesn't start the one that starts in an hour by the phone
        backend.serverTime = iso(now + DAY)
        checkNow()
        refetch()
        quiesce()
        settle(500)
        assertEquals(0, place.childCount)
    }

    @Test
    fun aScheduleWithNoSignedEndFollowsClikgatesTime() {
        // The schedule ends in two hours; the signature has no end of its own
        backend.document = { it.put("not_after", JSONObject.NULL) }
        backend.publish(entry(id(1), "inline_card", card, "home_top", "schedule" to obj("ends_at" to iso(now + 2 * 3_600_000L))))
        start()
        awaitMessage()
        started()
        backend.serverTime = iso(now + DAY)
        checkNow()
        await(what = "the schedule's end by Clikgate's time") { place.childCount == 0 }
    }

    // ------------------------------------------------------------------------------------------------ preview phones

    @Test
    fun onlyAPairedPhoneWaitsForTheDashboardAndAPreviewArrivesAtOnceWithNoRandomWait() {
        backend.previewSession = true
        startWithAMessage()
        settle(2_000)
        assertEquals("an ordinary phone never waits", 0, backend.waitCalls.get())
        Updates.jitterForTests = { 60_000L }
        // Paired while the dashboard's panel is closed: it asks again when the server says (15 seconds here)
        backend.previewSession = false
        backend.retryAfter = 15
        pairPhone()
        await(what = "the wait") { backend.waitCalls.get() >= 1 }
        assertTrue(backend.waitBodies[0].getString("preview_id").isNotEmpty())
        backend.previewSession = true
        await(20_000, "the wait held while the panel is open") { backend.waitCalls.get() >= 2 }
        // A preview for this phone, which changes no version: it comes through the wait, at once
        val versions = backend.version("live")
        backend.publish(entry(id(1), "inline_card", card, "home_top"), entry(id(7), "inline_card", card, "home_top", "preview" to true, "fingerprint" to "b".repeat(64)))
        assertEquals(versions, backend.version("live"))
        await(10_000, "the preview in its place") { place.childCount == 1 && Safety.liveSessions().any { it.ref.preview } }
        // No session open: asked again only when the server says
        backend.previewSession = false
        settle(2_500)
        val waits = backend.waitCalls.get()
        settle(2_000)
        assertEquals(waits, backend.waitCalls.get())
        // Unpaired: no more waits
        backend.previewSession = true
        ClikgateMessages.unpair()
        quiesce()
        state { Updates.waitLoop() }
        settle(2_000)
        assertEquals(waits, backend.waitCalls.get())
    }

    @Test
    fun aListedInlinePreviewShowsInItsPlaceAndAPreviewPopUpOpensOnlyOnAFreshShowNow() {
        start(sdkKey = "cg_sdk_test_0123456789")
        pairPhone()
        // Listed, with no "Show now": an inline preview is in its place, a preview pop-up stays shut
        val pop = entry(id(3), "dialog", dialog, null, "preview" to true)
        backend.publish(entry(id(7), "inline_card", card, "home_top", "preview" to true), pop)
        refetch()
        awaitMessage("the listed preview")
        settle(1_000)
        assertFalse("no pop-up without Show now", MessagesRuntime.overlayShowing)
        // Show now, with its first delivery: the pop-up opens
        val stamp = "2026-11-30T10:01:00Z"
        backend.publish(entry(id(7), "inline_card", card, "home_top", "preview" to true), pop,
            extra = obj("show_now" to obj("message_id" to id(3), "mode" to "preview", "honour_rules" to false), "generated_at" to stamp))
        refetch()
        await(what = "the preview pop-up") { MessagesRuntime.overlayShowing }
        quiesce()
        MessageThreads.onMain { MessagesRuntime.overlay.dismiss("close") }
        await(what = "it to close") { !MessagesRuntime.overlayShowing }
        // The same delivery again, then the listing alone: it doesn't open again
        refetch()
        settle(800)
        backend.publish(entry(id(7), "inline_card", card, "home_top", "preview" to true), pop, extra = obj("generated_at" to "2026-11-30T10:02:00Z"))
        refetch()
        settle(1_000)
        assertFalse(MessagesRuntime.overlayShowing)
        assertEquals("the inline preview is still listed, so still in its place", 1, place.childCount)
    }

    // ------------------------------------------------------------------------------------------------ on screen

    @Test
    fun aPlaceRedrawsWhenTheVariantChangesAndAnOpenPopUpIsNotChangedUnderThePerson() {
        backend.publish(entry(id(1), "inline_card", card, "home_top", "variant" to "a"), entry(id(2), "dialog", dialog, null))
        start()
        awaitMessage()
        await(what = "the pop-up") { MessagesRuntime.overlayShowing }
        quiesce()
        val words = JSONObject(Layouts.TEXTS).put("heading", "Something new")
        backend.publish(
            entry(id(1), "inline_card", card, "home_top", "variant" to "b"),
            entry(id(2), "dialog", dialog, null, "version" to 2, "translations" to obj("en" to words)),
        )
        refetch()
        await(what = "the place with the new variant") { Safety.liveSessions().any { it.ref.placeKey != null && it.ref.variant == "b" } }
        settle(500)
        val popUp = Safety.liveSessions().first { it.ref.placeKey == null }
        assertEquals("the open pop-up keeps the version it opened with", 1, popUp.ref.version)
    }

    private companion object {
        const val DAY = 86_400_000L
        val NONE = Any()
    }

    private val phoneNetwork get() = shadowOf(app.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager)

    /** The phone itself has no network at all. */
    private fun noNetwork() = phoneNetwork.setActiveNetworkInfo(null)

    /** The app goes away and comes back to the front. */
    private fun awayAndBack() {
        controller.pause().stop()
        idle()
        quiesce()
        // (a screen that was stopped before is started again as the system does it)
        controller.restart().resume()
        controller.windowFocusChanged(true)
        idle()
        quiesce()
    }

    @Test
    fun afterAnErrorFromClikgateTheWaitHoldsWhenTheAppComesBackOrTheNetworkChanges() {
        fakeTicks()
        startWithAMessage()
        // Clikgate is having trouble: the check is answered with an error, and the next one waits 60 seconds
        backend.versionStatus = 503
        t += 3_600_000
        checkNow()
        assertEquals(60_000L, Updates.planned)
        val calls = backend.versionCalls.get()
        // The person leaves and comes back, again and again, and the network changes: none of it asks sooner
        repeat(5) {
            t += 5_000
            awayAndBack()
            state { Updates.reconnected() }
            quiesce()
        }
        settle(300)
        assertEquals("no check before the wait is over", calls, backend.versionCalls.get())
        assertTrue("what is left of the 60 seconds is waited for: ${Updates.planned}", Updates.planned in 1L..35_000L)
        // The wait is over while the app is away: the return checks at once
        controller.pause().stop()
        idle()
        quiesce()
        t += 60_000
        controller.restart().resume()
        controller.windowFocusChanged(true)
        await(what = "the check once the wait is over") { backend.versionCalls.get() == calls + 1 }
        quiesce()
        assertEquals("a second failure waits 120 seconds", 120_000L, Updates.planned)
        // And a return a moment later still waits
        t += 20_000
        awayAndBack()
        state { Updates.reconnected() }
        settle(300)
        assertEquals(calls + 1, backend.versionCalls.get())
    }

    @Test
    fun onceRepeatedErrorsHaveStoppedTheAddOnNothingMoreIsAskedFromThatMoment() {
        fakeTicks()
        startWithAMessage()
        val checks = backend.versionCalls.get()
        val manifests = backend.manifestCalls.get()
        // Three failures of the add-on's own within ten minutes: it stops for this launch
        repeat(Safety.BREAKER_FAILURES) { Safety.onFailure(null, com.clikgate.messages.internal.safety.SkipReason.INTERNAL_ERROR, expected = false) }
        assertTrue(Safety.tripped)
        // No screen has come to the front since. The timer goes off, the network changes, something asks for the manifest
        t += 3_600_000
        state { Updates.fire() }
        state { Updates.reconnected() }
        state { Updates.waitLoop() }
        refetch()
        quiesce()
        settle(500)
        assertEquals("no version check", checks, backend.versionCalls.get())
        assertEquals("no manifest", manifests, backend.manifestCalls.get())
        assertEquals("no timer is left waiting", -1L, state { Updates.pendingTickMs() })
    }

    @Test
    fun anErrorWithALongPageForABodyGetsTheFullWaitToo() {
        fakeTicks()
        startWithAMessage()
        // What stands in front of Clikgate answers with its own error page, far longer than a version answer
        backend.versionStatus = 503
        backend.versionErrorBody = "<html>" + "x".repeat(4096) + "</html>"
        t += 3_600_000
        checkNow()
        assertEquals(60_000L, Updates.planned)
        val calls = backend.versionCalls.get()
        repeat(9) {
            t += 5_000
            awayAndBack()
            state { Updates.reconnected() }
            quiesce()
        }
        settle(300)
        assertEquals("an error is an answer, whatever came with it: no check in the 60 seconds", calls, backend.versionCalls.get())
        assertEquals("what is left of them is waited for", 15_000L, Updates.planned)
    }

    @Test
    fun afterACheckThatGotNoAnswerAReturnOrAChangeOfNetworkTriesAgainHalfAMinuteLaterAtTheSoonest() {
        fakeTicks()
        startWithAMessage()
        // The phone has no network (and what would answer closes the connection on every check)
        noNetwork()
        backend.versionStatus = 0
        t += 3_600_000
        val first = backend.versionCalls.get()
        checkNow()
        settle(300)
        val calls = backend.versionCalls.get()
        // (the phone's own HTTP code may send a call a second time when the connection closes on it)
        val each = calls - first
        // The network comes back five seconds later: the check is made when the half minute is over, not dropped
        // until the wait after failures ends, and not made now
        t += 5_000
        state { Updates.reconnected() }
        quiesce()
        assertEquals(calls, backend.versionCalls.get())
        assertEquals("the rest of the half minute", 25_000L, Updates.planned)
        // Returns and changes of network every five seconds, for a minute in all
        repeat(11) {
            t += 5_000
            awayAndBack()
            state { Updates.reconnected() }
            quiesce()
            settle(200)
            quiesce()
            if (it < 4) assertEquals("nothing in the first half minute", calls, backend.versionCalls.get())
        }
        val more = backend.versionCalls.get() - calls
        assertTrue("one try per half minute at the most: $more", more in each..2 * each)
    }

    @Test
    fun aModuleThatWakesAgainInALaunchKeepsTheWaitAfterAFailedCheck() {
        fakeTicks()
        startWithAMessage()
        backend.versionStatus = 503
        t += 3_600_000
        checkNow()
        assertEquals(60_000L, Updates.planned)
        val calls = backend.versionCalls.get()
        // The app turns in-app messages off and on again (or the mode changes): the module stops and starts
        t += 5_000
        state {
            Updates.stop()
            Updates.start(app)
        }
        quiesce()
        settle(300)
        assertEquals("no check before the wait is over", calls, backend.versionCalls.get())
        assertEquals(55_000L, Updates.planned)
    }

    @Test
    fun onceRepeatedErrorsHaveStoppedTheAddOnNoCallOfAnyKindIsMade() {
        fakeTicks()
        startWithAMessage()
        quiesce()
        settle(2_500)
        quiesce()
        repeat(Safety.BREAKER_FAILURES) { Safety.onFailure(null, com.clikgate.messages.internal.safety.SkipReason.INTERNAL_ERROR, expected = false) }
        assertTrue(Safety.tripped)
        quiesce()
        val before = backend.calls.size
        val pictures = backend.assetCalls.get()
        // The report for "Check my setup", events, the call for an arrival, a picture: each is asked for, none goes out
        ClikgateMessages.checkSetup { }
        state { com.clikgate.messages.internal.manifest.Messages.report(JSONObject().put("asked", true)) }
        val prefix = com.clikgate.messages.internal.assets.MessageHttp.PREFIX
        val answers = java.util.concurrent.CopyOnWriteArrayList<Any?>()
        val done = java.util.concurrent.CountDownLatch(1)
        MessageThreads.onNetwork {
            for (path in listOf("events", "arrival", "report", "variables")) {
                answers.add(MessagesRuntime.http.call("POST", prefix + path, "{}".toByteArray(), emptyMap(), 16 * 1024))
            }
            answers.add(MessagesRuntime.http.download(prefix + "assets/" + "a".repeat(64)) { it.read() })
            done.countDown()
        }
        assertTrue(done.await(10, java.util.concurrent.TimeUnit.SECONDS))
        quiesce()
        settle(2_500)
        quiesce()
        assertEquals("every call is refused before it is made", listOf<Any?>(null, null, null, null, null), answers.toList())
        assertEquals("nothing reached Clikgate", before, backend.calls.size)
        assertEquals("no picture was asked for", pictures, backend.assetCalls.get())
    }

    @Test
    fun aCheckThatIsCutOffWhileThePhoneHasANetworkWaitsTheWholeLadderWhateverBringsTheAppBack() {
        fakeTicks()
        startWithAMessage()
        // The phone is on Wi-Fi; Clikgate (or what stands in front of it) closes the connection on every check
        backend.versionStatus = 0
        val planned = ArrayList<Long>()
        repeat(7) {
            val before = backend.versionCalls.get()
            t += 3_600_000
            state { Updates.fire() }
            await(what = "the check that gets no answer") { backend.versionCalls.get() > before }
            quiesce()
            settle(200)
            quiesce()
            planned.add(Updates.planned / 1000)
        }
        assertEquals(listOf(60L, 120L, 240L, 480L, 900L, 900L, 900L), planned)
        // That is a server in trouble, not a phone without a network: no return and no change of network asks sooner
        val calls = backend.versionCalls.get()
        repeat(6) {
            t += 10_000
            awayAndBack()
            state { Updates.reconnected() }
            quiesce()
        }
        settle(300)
        assertEquals(calls, backend.versionCalls.get())
        assertEquals("what is left of the 900 seconds is waited for", 840_000L, Updates.planned)
    }

    @Test
    fun anErrorWithALongPageSentInPiecesGetsTheFullWaitToo() {
        fakeTicks()
        startWithAMessage()
        // The page comes without its length said ahead: it is found too long only while it is read
        backend.versionStatus = 503
        backend.versionErrorBody = "<html>" + "x".repeat(4096) + "</html>"
        backend.versionChunked = true
        t += 3_600_000
        checkNow()
        assertEquals(60_000L, Updates.planned)
        val calls = backend.versionCalls.get()
        repeat(9) {
            t += 5_000
            awayAndBack()
            state { Updates.reconnected() }
            quiesce()
        }
        settle(300)
        assertEquals(calls, backend.versionCalls.get())
        assertEquals(15_000L, Updates.planned)
    }

    @Test
    fun aCheckWithNoNetworkStillWaitsAsLongAsClikgatesRemoteSwitchSays() {
        fakeTicks()
        startWithAMessage()
        // Clikgate has told every phone to leave five minutes between checks
        backend.minInterval = 300
        t += 3_600_000
        checkNow()
        // Then the phone loses its network, and a check fails for that
        noNetwork()
        backend.versionStatus = 0
        t += 3_600_000
        checkNow()
        settle(300)
        quiesce()
        val calls = backend.versionCalls.get()
        repeat(9) {
            t += 30_000
            awayAndBack()
            state { Updates.reconnected() }
            quiesce()
        }
        settle(300)
        assertEquals("no network is no reason to ask sooner than Clikgate said", calls, backend.versionCalls.get())
        assertEquals("the rest of the five minutes", 30_000L, Updates.planned)
    }

    @Test
    fun onA2GConnectionOrInDataSaverACheckThatGotNoAnswerWaitsTenMinutes() {
        fakeTicks()
        startWithAMessage()
        fun mobile(subtype: Int) {
            phoneNetwork.setActiveNetworkInfo(ShadowNetworkInfo.newInstance(NetworkInfo.DetailedState.CONNECTED, ConnectivityManager.TYPE_MOBILE, subtype, true, NetworkInfo.State.CONNECTED))
            phoneNetwork.setDefaultNetworkActive(true)
        }
        // EDGE: checks run out of time often, and the network comes and goes
        mobile(2)
        backend.versionStatus = 0
        t += 3_600_000
        checkNow()
        settle(300)
        quiesce()
        assertEquals(600_000L, Updates.planned)
        var calls = backend.versionCalls.get()
        repeat(9) {
            t += 60_000
            awayAndBack()
            state { Updates.reconnected() }
            quiesce()
        }
        settle(300)
        assertEquals("nothing before the ten minutes of a 2G connection are over", calls, backend.versionCalls.get())
        // Data Saver on 4G: the same
        mobile(13)
        phoneNetwork.setRestrictBackgroundStatus(ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED)
        t += 3_600_000
        checkNow()
        settle(300)
        quiesce()
        calls = backend.versionCalls.get()
        repeat(9) {
            t += 60_000
            awayAndBack()
            state { Updates.reconnected() }
            quiesce()
        }
        settle(300)
        assertEquals("nor before Data Saver's", calls, backend.versionCalls.get())
    }

    @Test
    fun aCheckThatWaitedItsTurnIsNotMadeOnceTheModuleHasStoppedAndCountsAsNoFailure() {
        fakeTicks()
        startWithAMessage()
        quiesce()
        t += 3_600_000
        // The one network thread is busy with a slow call (a picture, say); a check and a manifest wait behind it
        val hold = java.util.concurrent.CountDownLatch(1)
        MessageThreads.onNetwork { hold.await(20, java.util.concurrent.TimeUnit.SECONDS) }
        val checks = backend.versionCalls.get()
        val manifests = backend.manifestCalls.get()
        state {
            Updates.check()
            com.clikgate.messages.internal.manifest.Messages.fetch()
            // The app turns in-app messages off, or the module sleeps
            Updates.stop()
        }
        hold.countDown()
        quiesce()
        settle(500)
        quiesce()
        assertEquals("no version check goes out after the stop", checks, backend.versionCalls.get())
        assertEquals("and no manifest", manifests, backend.manifestCalls.get())
        // Nothing is left marked as under way and nothing counted as failed: started again, the check is made at once
        state { Updates.start(app) }
        await(what = "the check of the new start") { backend.versionCalls.get() == checks + 1 }
        quiesce()
        assertEquals("the usual interval, not a wait after a failure", 180_000L, Updates.planned)
    }

    @Test
    fun aWaitThatWasOutWhenThePhoneWasUnpairedBringsNoManifest() {
        backend.previewSession = false
        backend.retryAfter = 15
        startWithAMessage()
        pairPhone()
        await(what = "the wait") { backend.waitCalls.get() >= 1 }
        // The dashboard's panel opens: the next wait is held by the server
        backend.holdMs = 8_000L
        backend.previewSession = true
        await(20_000, "the wait held while the panel is open") { backend.waitCalls.get() >= 2 }
        ClikgateMessages.unpair()
        await(what = "the phone to forget its pairing") { !MessagesRuntime.gate.isPaired }
        val manifests = backend.manifestCalls.get()
        // What the wait was held for arrives after that: something for the phone that was paired
        backend.publish(entry(id(1), "inline_card", card, "home_top"), entry(id(7), "inline_card", card, "home_top", "preview" to true, "fingerprint" to "b".repeat(64)))
        settle(3_000)
        assertEquals("a phone that is no longer paired fetches nothing the dashboard sent", manifests, backend.manifestCalls.get())
    }

    @Test
    fun aCheckTheHourlyCapHeldBackKeepsTheWholeWaitWhateverAnotherCallGot() {
        fakeTicks()
        startWithAMessage()
        repeat(100) {
            state { Updates.check() }
            quiesce()
        }
        assertEquals(60, backend.versionCalls.get())
        assertEquals("the checks the cap held back wait as failed ones do", 900_000L, Updates.planned)
        // Another call of the add-on gets no answer at all in between
        backend.versionStatus = 0
        val done = java.util.concurrent.CountDownLatch(1)
        MessageThreads.onNetwork {
            MessagesRuntime.http.call("GET", com.clikgate.messages.internal.assets.MessageHttp.PREFIX + "version", null, emptyMap(), 1024)
            done.countDown()
        }
        assertTrue(done.await(20, java.util.concurrent.TimeUnit.SECONDS))
        backend.versionStatus = 200
        val calls = backend.versionCalls.get()
        // One more check is held back by the cap; 40 seconds later the app comes back
        state { Updates.check() }
        quiesce()
        t += 40_000
        awayAndBack()
        state { Updates.reconnected() }
        quiesce()
        assertEquals(calls, backend.versionCalls.get())
        assertEquals("the rest of the wait, not a new try", 860_000L, Updates.planned)
    }

    @Test
    fun aReturnOrAChangeOfNetworkWhileACheckIsOutMakesNoSecondCallAndTheNextTickIsPlanned() {
        fakeTicks()
        Updates.jitterForTests = { 0L }
        startWithAMessage()
        quiesce()
        t += 3_600_000
        val gate = java.util.concurrent.CountDownLatch(1)
        backend.versionGate = gate
        val before = backend.versionCalls.get()
        state { Updates.check() }
        await(what = "the check on its way") { backend.versionCalls.get() == before + 1 }
        // The app goes away and comes back, and the network changes, while the answer is still to come
        controller.pause().stop()
        idle()
        controller.restart().resume()
        controller.windowFocusChanged(true)
        idle()
        repeat(3) { state { Updates.reconnected() } }
        settle(500)
        assertEquals("one check is out, and no other is made", before + 1, backend.versionCalls.get())
        backend.versionGate = null
        gate.countDown()
        quiesce()
        settle(300)
        quiesce()
        assertEquals(before + 1, backend.versionCalls.get())
        assertEquals("the next tick is planned from the answer", 180_000L, Updates.planned)
        assertTrue(state { Updates.pendingTickMs() } > 0)
    }

    @Test
    fun aCheckThatCannotBeQueuedCountsAsFailedAndTheNextOneStillComes() {
        fakeTicks()
        startWithAMessage()
        quiesce()
        t += 3_600_000
        // The network thread is held and its queue is filled to the brim
        val hold = java.util.concurrent.CountDownLatch(1)
        MessageThreads.onNetwork { hold.await(20, java.util.concurrent.TimeUnit.SECONDS) }
        var queued = 0
        while (queued < 500 && MessageThreads.onNetwork { }) queued++
        assertTrue("the queue took $queued and then no more", queued in 1..499)
        val before = backend.versionCalls.get()
        state { Updates.check() }
        await(what = "the check given up, and the next tick planned") { Updates.planned == 60_000L && state { Updates.pendingTickMs() } > 0 }
        hold.countDown()
        quiesce()
        assertEquals(before, backend.versionCalls.get())
        // Nothing is left marked as under way: the tick after the wait checks
        t += 60_000
        state { Updates.fire() }
        await(what = "the next check") { backend.versionCalls.get() == before + 1 }
        quiesce()
        assertEquals(180_000L, Updates.planned)
    }

    @Test
    fun anAnswerThatCannotBeUsedCountsAsAFailedCheckWithTheWholeWait() {
        fakeTicks()
        startWithAMessage()
        val waits = ArrayList<Long>()
        // Not JSON; JSON with no version; a version longer than any real one
        for (body in listOf("<html>signed in?</html>", "{\"active\":true}", JSONObject().put("version", "v".repeat(65)).toString())) {
            backend.versionBody = body
            t += 3_600_000
            checkNow()
            waits.add(Updates.planned)
        }
        assertEquals(listOf(60_000L, 120_000L, 240_000L), waits)
        val calls = backend.versionCalls.get()
        t += 30_000
        awayAndBack()
        state { Updates.reconnected() }
        quiesce()
        settle(300)
        assertEquals("the wait holds whatever brings the app back", calls, backend.versionCalls.get())
        // A good answer is back to normal
        backend.versionBody = null
        t += 3_600_000
        checkNow()
        assertEquals(180_000L, Updates.planned)
    }

    @Test
    fun whenTheTickAndTheOneBehindItAreBothDueOnlyOneCheckIsMade() {
        fakeTicks()
        startWithAMessage()
        quiesce()
        t += 3_600_000
        val before = backend.versionCalls.get()
        // The tick is due in a millisecond and the one behind it five seconds later; the state thread is held for
        // longer than that, so both are due when it is free again
        MessageThreads.onState {
            Updates.tickSoonForTests()
            Thread.sleep(5_400)
        }
        await(15_000, "the check") { backend.versionCalls.get() > before }
        quiesce()
        settle(1_000)
        quiesce()
        assertEquals(before + 1, backend.versionCalls.get())
        assertEquals(180_000L, Updates.planned)
    }

    @Test
    fun aModuleThatWakesAgainKeepsTheWaitOfTheVersionCheckAndOfTheManifest() {
        // The manifest failed a moment ago (its retry is due in a minute), then the version check fails too
        aFailedManifest()
        backend.versionStatus = 503
        t += 10_000
        checkNow()
        assertEquals(60_000L, Updates.planned)
        val checks = backend.versionCalls.get()
        val manifests = backend.manifestCalls.get()
        // The app turns in-app messages off and on again: the module sleeps and wakes, as at a start
        t += 5_000
        ClikgateMessages.setEnabled(false)
        await(what = "the module asleep") { !MessagesRuntime.active }
        quiesce()
        ClikgateMessages.setEnabled(true)
        await(what = "the module awake") { MessagesRuntime.active }
        quiesce()
        settle(500)
        quiesce()
        assertEquals("no version check before its wait is over", checks, backend.versionCalls.get())
        assertEquals("and no manifest before its own", manifests, backend.manifestCalls.get())
        assertEquals(55_000L, Updates.planned)
        assertTrue("the manifest's wait goes on: ${state { Updates.pendingFetchMs() }}", state { Updates.pendingFetchMs() } > 0)
    }

    @Test
    fun aNetworkThatComesBackIsCheckedAfterASmallRandomWaitNotAtTheVeryMoment() {
        fakeTicks()
        startWithAMessage()
        quiesce()
        Updates.jitterForTests = { 120_000L }
        val calls = backend.versionCalls.get()
        // Long enough since the last answer that a returning network is checked
        t += 20_000
        state { Updates.reconnected() }
        quiesce()
        assertEquals("phones on one network don't all ask in the same second", calls, backend.versionCalls.get())
        assertEquals("a sixth of the manifest's random wait", 20_001L, Updates.planned)
        val left = state { Updates.pendingTickMs() }
        assertTrue("the check is on its way: $left", left in 1..20_001)
    }
}
