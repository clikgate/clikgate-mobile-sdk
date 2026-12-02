package com.clikgate.messages.features

import android.app.Activity
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import android.widget.ScrollView
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.ClikgatePlaceView
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.FaultHook
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.testkit.Layouts.block
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.arr
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.image
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * What counts as a view: at least a second on screen, at least half visible, in front, once per showing, each
 * showing by its own views. Views are billed, so every way of counting one too many is tested here.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class ViewCountTest : FeatureTest() {
    private val card = message(container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")))
    private val dialog = message(container("root", heading(), text(), button()), "match_app")

    private fun frame(): OverlayFrameView? {
        val c = content()
        return (0 until c.childCount).map { c.getChildAt(it) }.filterIsInstance<OverlayFrameView>().lastOrNull()
    }

    private fun awaitOverlay(): OverlayFrameView {
        await(15_000, "the pop-up message") { frame() != null && MessagesRuntime.overlayShowing }
        idle()
        return frame()!!
    }

    private fun back(f: OverlayFrameView) {
        f.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_BACK))
        f.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_BACK))
        await(what = "the pop-up to go") { frame() == null && !MessagesRuntime.overlayShowing }
    }

    /** Lets [ms] pass a quarter of a second at a time, as frames and timers would see it. */
    private fun watch(ms: Long) {
        var left = ms
        while (left > 0) {
            val step = minOf(left, 125L)
            pass(step)
            Thread.sleep(2)
            left -= step
        }
        settle(200)
    }

    private fun views(messageId: String) = eventsMade("inapp_view").filter { it.getString("message_id") == messageId }

    /** A screen whose place sits far below what is visible (nobody has scrolled to it). */
    private fun screenWithThePlaceBelowTheFold(): Activity {
        controller = Robolectric.buildActivity(Activity::class.java)
        val activity = controller.get()
        val scroller = ScrollView(activity)
        val column = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        column.addView(View(activity), LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 5_000))
        place = ClikgatePlaceView(activity)
        place.placeKey = "home_top"
        column.addView(place, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        scroller.addView(column)
        activity.setContentView(scroller)
        controller.setup()
        controller.windowFocusChanged(true)
        idle()
        return activity
    }

    @Test
    fun aMessageOnScreenForNineTenthsOfASecondIsNotAView() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        watch(880)
        // The person leaves the app
        controller.pause().stop()
        idle()
        watch(3_000)
        assertEquals("less than a second on screen is no view", 0, views(id(1)).size)
        // Back for a full second: now it is one, and it says how long it really was
        controller.start().resume()
        idle()
        watch(1_400)
        val view = views(id(1)).single()
        assertTrue("the measured time, at least a second: ${view.getInt("visible_ms")}", view.getInt("visible_ms") in 1000..1600)
    }

    @Test
    fun aDialogAndABannerUpTogetherAreEachCountedOnceFromTheirOwnViews() {
        backend.publish(
            entry(id(1), "inline_card", card, "home_top"),
            entry(id(2), "dialog", dialog, null, "trigger" to obj("type" to "app_open")),
        )
        start()
        awaitMessage()
        val f = awaitOverlay()
        watch(1_600)
        assertEquals("the dialog was up for a second: one view", 1, views(id(2)).size)
        assertEquals("the banner was under the dialog all that time: no view yet", 0, views(id(1)).size)
        back(f)
        watch(1_600)
        assertEquals("the banner, now in front for a second: one view", 1, views(id(1)).size)
        watch(2_000)
        assertEquals(1, views(id(1)).size)
        assertEquals(1, views(id(2)).size)
    }

    @Test
    fun closingTheDialogEarlyDoesNotStopTheBannersCount() {
        backend.publish(
            entry(id(1), "inline_card", card, "home_top"),
            entry(id(2), "dialog", dialog, null, "trigger" to obj("type" to "app_open")),
        )
        start()
        awaitMessage()
        val f = awaitOverlay()
        watch(400)
        back(f)
        watch(1_800)
        assertEquals("closed before a second: the dialog is no view", 0, views(id(2)).size)
        assertEquals("the banner stayed and is counted", 1, views(id(1)).size)
    }

    @Test
    fun aBannerNobodyScrolledToIsNotCountedWhileADialogIsUp() {
        backend.publish(
            entry(id(1), "inline_card", card, "home_top"),
            entry(id(2), "dialog", dialog, null, "trigger" to obj("type" to "app_open")),
        )
        start(screen = false)
        screenWithThePlaceBelowTheFold()
        awaitMessage()
        awaitOverlay()
        watch(2_500)
        assertEquals(1, views(id(2)).size)
        assertEquals("a banner below the fold was never seen", 0, views(id(1)).size)
    }

    @Test
    fun aBannerUnderAFullScreenMessageIsNotCounted() {
        backend.publish(
            entry(id(1), "inline_card", card, "home_top"),
            entry(id(2), "full_screen", dialog, null, "trigger" to obj("type" to "app_open")),
        )
        start()
        awaitMessage()
        val f = awaitOverlay()
        watch(2_500)
        assertEquals("hidden by the full-screen message: no view", 0, views(id(1)).size)
        assertEquals(1, views(id(2)).size)
        back(f)
        watch(1_600)
        assertEquals(1, views(id(1)).size)
    }

    @Test
    fun aSlidePassedInHalfASecondIsNotSeen() {
        backend.publish(entry(id(1), "inline_carousel", Layouts.carousel(4, "movement" to "swipe"), "home_top"))
        start()
        val carousel = awaitMessage() as CarouselView
        watch(1_400)
        assertEquals(listOf("s0"), eventsMade("inapp_slide_view").map { it.getString("slide_id") })
        // Swiped past the second slide in half a second, then stayed on the third
        carousel.next()
        idle()
        watch(500)
        carousel.next()
        idle()
        watch(1_600)
        assertEquals(listOf("s0", "s2"), eventsMade("inapp_slide_view").map { it.getString("slide_id") })
        assertEquals("one view of the message itself", 1, views(id(1)).size)
    }

    @Test
    fun inARotatingPlaceOnlyTheMessagesThatStayedInFrontAreViews() {
        val list = (1..4).map { entry(id(it), "inline_card", card, "home_top") }
        backend.publish(*list.toTypedArray(), settings = obj("rotating_places" to arr("home_top")))
        start()
        val carousel = awaitMessage() as CarouselView
        assertEquals(4, carousel.count)
        // Three messages swiped past within a second, then the fourth stays
        watch(300)
        carousel.next()
        idle()
        watch(300)
        carousel.next()
        idle()
        watch(300)
        carousel.next()
        idle()
        watch(1_600)
        val seen = eventsMade("inapp_view").map { it.getString("message_id") }
        assertEquals("only the message that stayed in front for a second", 1, seen.size)
        // Back to the first for a second: it is seen now
        carousel.show(0)
        idle()
        watch(1_600)
        assertEquals(2, eventsMade("inapp_view").size)
    }

    @Test
    fun noCallOfTheMessageModuleCarriesTheCustomersIdentity() {
        val picture = backend.image(Layouts.ASSET, 600, 300)
        val withImage = message(container("root", image(), heading(), button()))
        backend.publish(entry(id(1), "inline_card", withImage, "home_top", "assets" to arr(picture)))
        backend.arrival = obj("message_ids" to arr(), "values" to obj(), "expires_in_seconds" to 0)
        Messages.clickId = { "clk_0123456789" }
        core = com.clikgate.messages.testkit.FakeCore(feature = true, sdkKey = "cg_sdk_test_0123456789", apiBaseUrl = backend.url)
        core.identityToken = "idt_secret_token_of_the_customer"
        core.customerUserId = "customer-42"
        MessagesRuntime.core = core
        animations(false)
        screen()
        ClikgateMessages.setSigningKeys(com.clikgate.messages.testkit.TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
        await(what = "the module to wake") { MessagesRuntime.active }
        awaitMessage()
        watch(1_400)
        var paired: Boolean? = null
        ClikgateMessages.pair("ABC123") { paired = it }
        // The phone asks first: "Pair"
        pairingQuestion()!!.getButton(android.content.DialogInterface.BUTTON_POSITIVE).performClick()
        await(what = "the pairing answer") { paired != null }
        await(15_000, "the manifest, image, events, report, arrival and pairing calls") {
            val paths = backend.calls.map { it.first.substringBefore('?').substringAfter("/v1/sdk/inapp/").substringBefore('/') }.toSet()
            paths.containsAll(listOf("manifest", "assets", "events", "report", "arrival", "pair"))
        }
        for ((path, headers) in backend.calls) {
            assertFalse("$path carries an identity header: ${headers.keys}", headers.keys.any { it.contains("identity", ignoreCase = true) })
            for ((name, value) in headers) {
                assertFalse("$path, $name", value.contains("idt_secret") || value.contains("customer-42"))
            }
            val names = headers.keys.map { it.lowercase() }
            assertTrue("$path has the SDK key", "clikgate-sdk-key" in names)
            assertTrue("$path has the SDK version", "clikgate-sdk-version" in names)
            assertTrue("$path has the installation id", "clikgate-installation-id" in names)
            // What a call sends is JSON, and says so (only a form with a picture says something else)
            val what = path.substringBefore('?').substringAfter("/v1/sdk/inapp/").substringBefore('/')
            if (what in setOf("events", "report", "arrival", "pair")) {
                assertEquals("$path", "application/json; charset=utf-8", headers.entries.first { it.key.equals("content-type", ignoreCase = true) }.value)
            }
        }
    }

    /** Counts the module's timer steps (each is one guarded call) from now on. */
    private fun countTimers(): java.util.concurrent.atomic.AtomicInteger {
        val n = java.util.concurrent.atomic.AtomicInteger()
        Guard.faults = FaultHook { if (it == GuardSite.TIMER) n.incrementAndGet() }
        return n
    }

    @Test
    fun nothingLooksForAViewWhileTheAppIsInTheBackgroundAndTheCountGoesOnWhenItIsBack() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        // Away before a second on screen
        controller.pause().stop()
        // The watcher's next look finds the app away, and from then on it waits
        watch(500)
        val looks = countTimers()
        watch(3_000)
        assertEquals("no looking four times a second in the background", 0, looks.get())
        assertTrue(views(id(1)).isEmpty())
        Guard.faults = null
        controller.start().resume()
        controller.windowFocusChanged(true)
        watch(1_500)
        await(what = "the view, once the app is back") { views(id(1)).size == 1 }
    }

    @Test
    fun aCountdownDoesntTickWhileItsWindowIsntVisible() {
        val withCountdown = message(container("root", heading(), block("countdown", "cd", "to" to "2099-01-01T00:00:00Z", "label" to "body")))
        backend.publish(entry(id(1), "inline_card", withCountdown, "home_top"))
        start()
        awaitMessage()
        // Counted first, so the only timer left is the countdown's
        watch(1_500)
        await(what = "the view") { views(id(1)).size == 1 }
        val ticks = countTimers()
        watch(2_500)
        assertTrue("it ticks while visible", ticks.get() >= 2)
        // The screen is covered by another, or the app went to the background
        place.rootView.dispatchWindowVisibilityChanged(View.GONE)
        settle(50)
        ticks.set(0)
        watch(3_000)
        assertEquals("no tick nobody can see", 0, ticks.get())
        place.rootView.dispatchWindowVisibilityChanged(View.VISIBLE)
        watch(2_500)
        assertTrue("it ticks again", ticks.get() >= 2)
        Guard.faults = null
    }
}
