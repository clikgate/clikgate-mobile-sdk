package com.clikgate.messages.stress

import android.app.Activity
import android.content.ComponentCallbacks2
import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import com.clikgate.messages.ClikgatePlaceView
import com.clikgate.messages.internal.runtime.DisplayListener
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.FaultHook
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.SkipReporter
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.testkit.FakeSource
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.spin
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

/**
 * What counts as a message's fault and what doesn't: a memory signal in the background, a phone too busy to get a
 * message ready, the app's own handler being slow or broken are not; a banner that holds a frame is, and it is
 * that banner that goes.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class SafetyRulesTest : MessageTest() {
    private val source = FakeSource()
    private val reports = CopyOnWriteArrayList<Pair<String, SkipReason>>()
    private val shows = CopyOnWriteArrayList<String>()
    private lateinit var controller: ActivityController<Activity>
    private lateinit var place: ClikgatePlaceView
    private val card = message(
        container("root", heading(), text(), button(action = obj("type" to "close")), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")),
    )

    private fun begin(): Activity {
        resetModule()
        reports.clear()
        shows.clear()
        Safety.setReporter(SkipReporter { ref, reason -> reports.add(ref.messageId to reason) })
        animations(false)
        startModule()
        MessagesRuntime.source = source
        MessagesRuntime.display = object : DisplayListener {
            override fun onShown(ref: MessageRef, showId: Long, view: View) { shows.add("shown:$showId") }
            override fun onHidden(ref: MessageRef, showId: Long, reason: String) { shows.add("hidden:$showId") }
        }
        controller = Robolectric.buildActivity(Activity::class.java)
        val activity = controller.get()
        val root = FrameLayout(activity)
        place = ClikgatePlaceView(activity)
        place.placeKey = "home_top"
        root.addView(place, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        activity.setContentView(root)
        controller.setup()
        return activity
    }

    private fun draw(activity: Activity) {
        val c = activity.findViewById<ViewGroup>(android.R.id.content)
        val bitmap = Bitmap.createBitmap(maxOf(1, c.width), maxOf(1, c.height), Bitmap.Config.ARGB_8888)
        c.draw(Canvas(bitmap))
        bitmap.recycle()
    }

    @Test
    fun aMemorySignalInTheBackgroundIsNoFailureAndThePlaceFillsAgainOnReturn() {
        for (signal in listOf("trim", "low")) {
            source.show(card)
            begin()
            quiesce()
            assertEquals(signal, 1, place.childCount)
            val first = shows.single()
            // The person switches to another app; the system asks every app in the background for memory
            controller.pause().stop()
            idle()
            @Suppress("DEPRECATION")
            if (signal == "trim") app.onTrimMemory(ComponentCallbacks2.TRIM_MEMORY_COMPLETE) else app.onLowMemory()
            idle()
            assertEquals("$signal: the message's views and images are given back", 0, place.childCount)
            assertTrue("$signal: nothing failed, so nothing is reported: $reports", reports.isEmpty())
            assertTrue("$signal: and the message isn't kept away", Safety.mayShow(MessageRef(Layouts.MESSAGE_ID, 1, null, "home_top")))
            // Back in the app: the banner is where it was, as the same showing
            controller.start().resume()
            quiesce()
            assertEquals("$signal: the place fills again", 1, place.childCount)
            assertEquals(View.VISIBLE, place.visibility)
            assertEquals("$signal: the same showing, not a new one", first, shows.last())
            controller.pause().stop().destroy()
        }
    }

    @Test
    fun aMemorySignalWhileTheAppIsInFrontIsStillReported() {
        source.show(card)
        begin()
        quiesce()
        assertEquals(1, place.childCount)
        @Suppress("DEPRECATION")
        app.onTrimMemory(ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL)
        idle()
        assertEquals(0, place.childCount)
        assertEquals(listOf(Layouts.MESSAGE_ID to SkipReason.MEMORY_LOW), reports.toList())
    }

    @Test
    fun aBannerThatHoldsAFrameIsTheOneTakenDownAndReported() {
        source.show(card)
        val activity = begin()
        quiesce()
        assertEquals(1, place.childCount)
        var hit = false
        Guard.faults = FaultHook { site ->
            if (site == GuardSite.VIEW_DRAW && !hit) {
                hit = true
                spin(130)
            }
        }
        draw(activity)
        Guard.faults = null
        assertTrue(hit)
        idle()
        assertEquals("the slow banner is gone", 0, place.childCount)
        assertEquals(View.GONE, place.visibility)
        assertEquals("and it is reported by name", listOf(Layouts.MESSAGE_ID to SkipReason.RENDER_TIMEOUT), reports.toList())
        assertFalse(Safety.tripped)
        assertFalse("it stays away for the rest of the launch", Safety.mayShow(MessageRef(Layouts.MESSAGE_ID, 1, null, "home_top")))
    }

    @Test
    fun aPhoneTooBusyToPrepareMessagesDoesNotSwitchThemAllOff() {
        resetModule()
        Safety.setReporter(SkipReporter { ref, reason -> reports.add(ref.messageId to reason) })
        // Three preparations that don't finish in time (a cold start on a slow phone: two places and a pop-up)
        val release = CountDownLatch(1)
        val sessions = (1..3).map { MessageSession(MessageRef("iam_busy$it", 1)) }
        for (s in sessions) {
            MessageThreads.background(GuardSite.PLAN, s, 50L, {
                release.await(5, TimeUnit.SECONDS)
                "late"
            }) { }
        }
        await(what = "the three time limits") { sessions.none { it.alive } }
        release.countDown()
        idle()
        assertEquals(sessions.map { it.ref.messageId to SkipReason.PREPARE_TIMEOUT }.toSet(), reports.toSet())
        assertFalse("a busy phone is not three failures of the module", Safety.tripped)
    }

    @Test
    fun theAppsOwnHandlerIsNotHeldToTheFrameLimit() {
        source.show(card)
        begin()
        quiesce()
        // The app's handler does real work (or the system is slow to open a screen): 130 ms inside each of three taps
        repeat(3) {
            var hit = false
            Guard.faults = FaultHook { site ->
                if (site == GuardSite.ACTION && !hit) {
                    hit = true
                    spin(130)
                }
            }
            (place.getChildAt(0) as MessageSurfaceView).viewOf("h")!!.performClick()
            Guard.faults = null
            idle()
            assertTrue(hit)
        }
        assertTrue("a slow tap takes no message down: $reports", reports.isEmpty())
        assertEquals(1, place.childCount)
        assertFalse("and is no failure of the module", Safety.tripped)
    }

    @Test
    fun errorsInATapDontCountAgainstTheModule() {
        source.show(card, id = "iam_tap1")
        begin()
        quiesce()
        // Three taps on a handler that throws
        for (n in 1..3) {
            if (n > 1) {
                source.show(card, id = "iam_tap$n")
                MessagesRuntime.invalidate()
                quiesce()
            }
            assertEquals("message $n is up", 1, place.childCount)
            Guard.faults = FaultHook { site -> if (site == GuardSite.ACTION) throw IllegalStateException("the app's handler") }
            (place.getChildAt(0) as MessageSurfaceView).viewOf("h")!!.performClick()
            Guard.faults = null
            idle()
        }
        assertFalse("three taps on a broken handler don't switch every message off", Safety.tripped)
    }

    @Test
    fun aPlaceWhoseScreenIsRebuiltKeepsItsShowing() {
        source.show(card)
        begin()
        quiesce()
        assertEquals(1, place.childCount)
        val first = shows.single()
        // The phone is turned: the platform destroys the screen and builds it again
        val before = controller.get()
        controller.recreate()
        val activity = controller.get()
        assertTrue(activity !== before)
        val root = FrameLayout(activity)
        place = ClikgatePlaceView(activity)
        place.placeKey = "home_top"
        root.addView(place, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        activity.setContentView(root)
        quiesce()
        assertEquals(1, place.childCount)
        assertEquals("the same showing on the rebuilt screen", first, shows.last())
        assertEquals("shown, hidden with its screen, shown again", 3, shows.size)
    }
}
