package com.clikgate.messages.features

import android.app.Activity
import android.view.KeyEvent
import android.widget.FrameLayout
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.internal.safety.FaultHook
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.view.MessageSurfaceView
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
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Bottom sheets, dialogs and full-screen messages: when they show, where, and how they go. */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class OverlayFlowTest : FeatureTest() {
    private val dialog = message(container("root", heading(), text(), button()), "match_app")

    private fun frame(): OverlayFrameView? {
        val c = content()
        return (0 until c.childCount).map { c.getChildAt(it) }.filterIsInstance<OverlayFrameView>().lastOrNull()
    }

    private fun awaitOverlay(what: String = "the pop-up message"): OverlayFrameView {
        await(15_000, what) { frame() != null && MessagesRuntime.overlayShowing }
        idle()
        return frame()!!
    }

    private fun shownId(): String? = Safety.liveSessions().firstOrNull { it.ref.placeKey == null }?.ref?.messageId

    private fun iso(ms: Long): String = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", Locale.ROOT).also { it.timeZone = TimeZone.getTimeZone("UTC") }.format(Date(ms))

    @Test
    fun anAppOpenDialogShowsWithItsCloseButtonAndBackClosesItWithADismissal() {
        backend.publish(entry(id(1), "dialog", dialog, null, "trigger" to obj("type" to "app_open")))
        start()
        val f = awaitOverlay()
        val close = f.findViewWithTag<android.view.View>("\$close")
        assertNotNull("a dialog has its close button", close)
        assertEquals("Close", close.contentDescription)
        assertEquals(id(1), shownId())
        f.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_BACK))
        f.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_BACK))
        await(what = "the message to go") { frame() == null }
        await(what = "the dismissal") { events("inapp_dismiss").isNotEmpty() }
    }

    @Test
    fun aPopUpThatComesBackAfterARotationOrIsDrawnAgainIsStillOneView() {
        val translations = obj("en" to JSONObject(Layouts.TEXTS), "fr" to JSONObject(Layouts.TEXTS).put("heading", "Rechargez votre portefeuille"))
        backend.publish(entry(id(1), "dialog", dialog, null, "trigger" to obj("type" to "app_open"), "translations" to translations))
        start()
        awaitOverlay()
        repeat(6) { pass(250); Thread.sleep(5) }
        await(what = "the view event") { events("inapp_view").isNotEmpty() }
        // The system rebuilds the screen for the new orientation: the message comes back on the new one
        controller.recreate()
        awaitOverlay("the pop-up on the rebuilt screen")
        assertEquals(id(1), shownId())
        repeat(8) { pass(250); Thread.sleep(5) }
        settle(300)
        assertEquals("the same showing: one view", 1, eventsMade("inapp_view").size)
        // The app switches language: the pop-up is drawn again in place, in the new words
        val before = frame()
        ClikgateMessages.setLanguage("fr")
        await(timeoutMs = 5_000, what = "the French pop-up") { frame().let { it != null && it !== before } }
        idle()
        assertEquals(id(1), shownId())
        assertEquals(1, Safety.liveSessions().count { it.ref.placeKey == null })
        repeat(8) { pass(250); Thread.sleep(5) }
        settle(300)
        assertEquals("drawn again, not seen again", 1, eventsMade("inapp_view").size)
        assertEquals("and never dismissed", 0, eventsMade("inapp_dismiss").size)
    }

    @Test
    fun onlyOnePopUpMessageShowsInASession() {
        backend.publish(
            entry(id(1), "dialog", dialog, null, "trigger" to obj("type" to "app_open"), "priority" to "high"),
            entry(id(2), "bottom_sheet", dialog, null, "trigger" to obj("type" to "screen_view", "screen" to "wallet")),
        )
        start()
        val f = awaitOverlay()
        assertEquals("the higher priority", id(1), shownId())
        f.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_BACK))
        await(what = "the message to go") { frame() == null }
        ClikgateMessages.setScreen("wallet")
        settle(800)
        assertNull("the session's one pop-up was shown", frame())
    }

    @Test
    fun aQuietScreenWaitsForTheNextScreenThatIsntQuiet() {
        backend.publish(entry(id(1), "bottom_sheet", dialog, null, "trigger" to obj("type" to "app_open")))
        ClikgateMessages.setScreen("LoginScreen")
        start()
        await(what = "the manifest") { backend.manifestCalls.get() >= 1 }
        settle(1_000)
        assertNull(frame())
        ClikgateMessages.setScreen("home")
        awaitOverlay()
        assertEquals(id(1), shownId())
    }

    /** Holds every preparation of a message on its work thread until [release] is called. */
    private val held = java.util.concurrent.CountDownLatch(1)
    private val preparing = java.util.concurrent.atomic.AtomicInteger()

    private fun holdPreparations() {
        Guard.faults = FaultHook { site ->
            if (site == GuardSite.PLAN && !MessageThreads.isMain()) {
                preparing.incrementAndGet()
                held.await(5, java.util.concurrent.TimeUnit.SECONDS)
            }
        }
    }

    private fun release() {
        Guard.faults = null
        held.countDown()
    }

    @Test
    fun anAppOpenMessageOnItsWayIsGivenUpWhenTheScreenIsNamedQuietAfterItResumed() {
        backend.publish(entry(id(1), "bottom_sheet", dialog, null, "trigger" to obj("type" to "app_open")))
        holdPreparations()
        // The app names its screen only after super.onResume(): the app-open message is already on its way
        start()
        await(what = "the message being prepared") { preparing.get() > 0 }
        ClikgateMessages.setScreen("LoginScreen")
        release()
        settle(1_000)
        assertNull("nothing covers the login screen", frame())
        assertFalse(MessagesRuntime.overlayShowing)
        // The moment is kept: the next screen that isn't quiet gets the message
        ClikgateMessages.setScreen("home")
        awaitOverlay()
        assertEquals(id(1), shownId())
    }

    @Test
    fun aMessageOnItsWayIsGivenUpWhenTheAppMovesToAQuietScreen() {
        backend.publish(entry(id(1), "dialog", dialog, null, "trigger" to obj("type" to "screen_view", "screen" to "offers")))
        backend.manifest.getJSONObject("settings").put("limits", obj("overlays_per_session" to 5))
        start()
        await(what = "the manifest") { backend.manifestCalls.get() >= 1 }
        settle(300)
        holdPreparations()
        ClikgateMessages.setScreen("offers")
        await(what = "the message being prepared") { preparing.get() > 0 }
        ClikgateMessages.setScreen("PinEntry")
        release()
        settle(1_000)
        assertNull("nothing covers the PIN screen", frame())
        assertFalse(MessagesRuntime.overlayShowing)
    }

    @Test
    fun aScreenTheAppNeverNamedGetsNoPopUpOnceTheAppNamesItsScreens() {
        backend.publish(
            entry(id(1), "dialog", dialog, null, "trigger" to obj("type" to "seconds_on_screen", "screen" to "home", "seconds" to 1)),
        )
        backend.manifest.getJSONObject("settings").put("limits", obj("overlays_per_session" to 5))
        ClikgateMessages.setScreen("home")
        start()
        await(what = "the manifest") { backend.manifestCalls.get() >= 1 }
        settle(200)
        ClikgateMessages.setScreen("home")
        // Another library's screen opens over it (a payment form): the app never names it
        val other = Robolectric.buildActivity(Activity::class.java)
        other.get().setContentView(FrameLayout(other.get()))
        controller.pause()
        other.setup()
        other.windowFocusChanged(true)
        settle(2_000)
        val c = other.get().findViewById<android.view.ViewGroup>(android.R.id.content)
        assertTrue("no pop-up over a screen the app never named", (0 until c.childCount).none { c.getChildAt(it) is OverlayFrameView })
        assertFalse(MessagesRuntime.overlayShowing)
        other.pause().stop().destroy()
    }

    @Test
    fun anAppOpenMessageThatFailsToPrepareLeavesTheMomentForTheNextOne() {
        backend.publish(
            entry(id(1), "dialog", dialog, null, "trigger" to obj("type" to "app_open"), "priority" to "high"),
            entry(id(2), "bottom_sheet", dialog, null, "trigger" to obj("type" to "app_open")),
        )
        // The first message's preparation breaks (once)
        val broken = java.util.concurrent.atomic.AtomicBoolean(false)
        Guard.faults = FaultHook { site ->
            if (site == GuardSite.PLAN && !MessageThreads.isMain() && broken.compareAndSet(false, true)) throw IllegalStateException("broken")
        }
        start()
        await(what = "the broken preparation") { broken.get() }
        settle(800)
        Guard.faults = null
        assertNull(frame())
        // The next moment brings up the other app-open message: the first one never came up, so the moment wasn't used
        ClikgateMessages.setScreen("wallet")
        awaitOverlay()
        assertEquals(id(2), shownId())
    }

    @Test
    fun aScreenViewAndSecondsOnAScreenBringUpTheirMessages() {
        backend.publish(
            entry(id(1), "dialog", dialog, null, "trigger" to obj("type" to "seconds_on_screen", "screen" to "offers", "seconds" to 1),
                "limits" to obj("per_day" to 50, "per_week" to 200)),
        )
        backend.manifest.getJSONObject("settings").put("limits", obj("overlays_per_session" to 5))
        start()
        await(what = "the manifest") { backend.manifestCalls.get() >= 1 }
        settle(300)
        assertNull("not before the screen", frame())
        ClikgateMessages.setScreen("offers")
        settle(300)
        assertNull("not before the seconds have passed", frame())
        awaitOverlay("the message after a second on the screen")
    }

    @Test
    fun aGoalJustReachedBringsUpItsMessageOnce() {
        val reached = iso(now - 60_000)
        backend.publish(entry(id(1), "full_screen", dialog, null, "trigger" to obj("type" to "goal_reached", "goal_key" to "kyc_done"), "goal_reached_at" to reached))
        start()
        val f = awaitOverlay()
        assertNotNull(f.findViewWithTag<android.view.View>("\$close"))
        f.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_BACK))
        await(what = "the message to go") { frame() == null }
        backend.manifest.getJSONObject("settings").put("limits", obj("overlays_per_session" to 5))
        backend.manifest.put("generated_at", "2026-11-30T10:05:00Z")
        refetch()
        await(what = "the new manifest") { backend.manifestCalls.get() >= 2 }
        settle(800)
        assertNull("the same goal moment triggers once", frame())
    }

    @Test
    fun aLinkThatOpenedTheAppBringsUpItsMessageWithTheLinksValues() {
        val welcome = message(container("root", heading("h", "welcome"), button()), "match_app")
        val texts = JSONObject(Layouts.TEXTS).put("welcome", "Your {campaign_name} offer is waiting")
        backend.publish(entry(id(1), "bottom_sheet", welcome, null, "trigger" to obj("type" to "link_open"), "arrival_trigger" to true,
            "translations" to obj("en" to texts)))
        backend.arrival = obj("message_ids" to Layouts.arr(id(1)), "values" to obj("campaign_name" to "Black Friday"), "expires_in_seconds" to 30)
        Messages.clickId = { "clk_0123456789" }
        start()
        val f = awaitOverlay()
        val surface = generateSequence(listOf<android.view.View>(f)) { level ->
            level.flatMap { v -> if (v is android.view.ViewGroup) (0 until v.childCount).map { v.getChildAt(it) } else emptyList() }.takeIf { it.isNotEmpty() }
        }.flatten().filterIsInstance<MessageSurfaceView>().first()
        assertEquals("Your ${piece("Black Friday")} offer is waiting", surface.viewOf("h")!!.contentDescription)
        assertEquals(listOf("clk_0123456789"), backend.arrivals.toList())
        // The call says how long ago the app came to the front, so the server can tell a fresh open from an old click
        val ago = backend.arrivalBodies.single().getInt("opened_seconds_ago")
        assertTrue("seconds since the app opened: $ago", ago in 0..30)
    }

    @Test
    fun aLinkOpenedTooLongAgoBringsNothing() {
        val welcome = message(container("root", heading("h", "welcome"), button()), "match_app")
        val texts = JSONObject(Layouts.TEXTS).put("welcome", "Your {campaign_name} offer is waiting")
        backend.publish(entry(id(1), "bottom_sheet", welcome, null, "trigger" to obj("type" to "link_open"), "arrival_trigger" to true,
            "translations" to obj("en" to texts)))
        // What the server answers when the click is old (the first time the module wakes on this phone, say)
        backend.arrival = obj("message_ids" to Layouts.arr(), "values" to obj(), "expires_in_seconds" to 0)
        Messages.clickId = { "clk_0123456789" }
        start()
        await(what = "the arrival call") { backend.arrivals.isNotEmpty() }
        settle(2_500)
        assertNull("no message for an old click", frame())
        assertFalse(MessagesRuntime.overlayShowing)
        // And the click isn't asked about a second time
        assertEquals(1, backend.arrivals.size)
    }

    @Test
    fun aLinksMessageIsNotShownOnceItsTimeHasRunOut() {
        val welcome = message(container("root", heading("h", "welcome"), button()), "match_app")
        val texts = JSONObject(Layouts.TEXTS).put("welcome", "Your {campaign_name} offer is waiting")
        backend.publish(entry(id(1), "bottom_sheet", welcome, null, "trigger" to obj("type" to "link_open"), "arrival_trigger" to true,
            "translations" to obj("en" to texts)))
        // One second left when the answer arrives; the phone's date is no part of it (the clock that only runs forward)
        backend.arrival = obj("message_ids" to Layouts.arr(id(1)), "values" to obj("campaign_name" to "Black Friday"), "expires_in_seconds" to 1)
        val up = java.util.concurrent.atomic.AtomicLong(5_000_000L)
        Messages.uptime = { up.get() }
        Messages.clickId = { "clk_0123456789" }
        start()
        await(what = "the arrival call") { backend.arrivals.isNotEmpty() }
        // The answer taken (its second counted from when it arrived): the server records the call before it answers
        await(what = "the link's answer taken") { Messages.linkValuesForTests()["campaign_name"] == "Black Friday" }
        // The second runs out before the page the link opened has settled
        up.addAndGet(1_200L)
        settle(2_500)
        assertNull("too late: the message stays away", frame())
        assertFalse(MessagesRuntime.overlayShowing)
    }

    @Test
    fun showNowFromTheDashboardShowsAPreviewMarkedAsSuchOutsideTheLimits() {
        val preview = entry(id(3), "dialog", dialog, null, "preview" to true, "limits" to obj("max_per_person" to 1))
        // A test-key build paired with the dashboard: the only phone a preview is ever taken by
        start(sdkKey = "cg_sdk_test_0123456789")
        pairPhone()
        backend.publish(preview, extra = obj("show_now" to obj("message_id" to id(3), "mode" to "preview", "honour_rules" to false)))
        refetch()
        awaitOverlay()
        assertEquals(id(3), shownId())
        assertTrue(Safety.liveSessions().first { it.ref.placeKey == null }.ref.preview)
    }

    @Test
    fun aFollowOnOpensTheNextMessageInPlaceOfTheFirst() {
        val first = message(container("root", heading(), button(action = obj("type" to "message", "message_id" to id(2)))), "match_app")
        backend.publish(
            entry(id(1), "dialog", first, null, "trigger" to obj("type" to "app_open")),
            entry(id(2), "bottom_sheet", dialog, null, "follow_on_only" to true),
        )
        start()
        awaitOverlay()
        val surface = generateSequence(listOf<android.view.View>(frame()!!)) { level ->
            level.flatMap { v -> if (v is android.view.ViewGroup) (0 until v.childCount).map { v.getChildAt(it) } else emptyList() }.takeIf { it.isNotEmpty() }
        }.flatten().filterIsInstance<MessageSurfaceView>().first()
        surface.viewOf("btn")!!.performClick()
        await(15_000, "the follow-on") { shownId() == id(2) && frame() != null }
    }

    @Test
    fun pauseAllTakesTheMessageDownAndTheEndOfThePauseBringsMessagesBack() {
        val card = message(container("root", heading(), text()), "match_app")
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        val published = backend.manifest
        backend.manifest = JSONObject().put("schema_version", 1).put("active", false).put("reason", "paused").put("refresh_seconds", 300)
        refetch()
        await(what = "the place to empty") { place.childCount == 0 }
        assertTrue(MessagesRuntime.active)
        assertFalse(MessagesRuntime.mayShow)
        backend.manifest = published.put("generated_at", "2026-11-30T11:00:00Z")
        refetch()
        awaitMessage("the message after the pause")
    }
}
