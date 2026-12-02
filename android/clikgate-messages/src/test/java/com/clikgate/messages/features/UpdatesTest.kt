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
        // Traffic again just before each of the next two ticks: the first is skipped, the second isn't
        t += 170_000
        Updates.ok()
        t += 20_000
        state { Updates.fire() }
        quiesce()
        assertEquals(calls + 1, backend.versionCalls.get())
        t += 170_000
        Updates.ok()
        t += 20_000
        state { Updates.fire() }
        await(what = "the check that is never skipped twice") { backend.versionCalls.get() == calls + 2 }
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
    fun theServersTimeIsUsedWhenThePhonesClockIsOff() {
        backend.serverTime = java.time.Instant.now().truncatedTo(java.time.temporal.ChronoUnit.SECONDS).toString()
        startWithAMessage()
        assertTrue("near the phone's own", Math.abs(Updates.now() - System.currentTimeMillis()) < 5_000L)
        backend.serverTime = "2031-01-01T00:00:00Z"
        checkNow()
        val server = java.time.Instant.parse("2031-01-01T00:00:00Z").toEpochMilli()
        assertTrue("Clikgate's time", Math.abs(Updates.now() - server) < 5_000L)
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
        val NONE = Any()
    }
}
