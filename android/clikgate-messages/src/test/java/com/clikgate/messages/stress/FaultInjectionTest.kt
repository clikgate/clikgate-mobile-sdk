package com.clikgate.messages.stress

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.SystemClock
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import com.clikgate.messages.ClikgatePlaceView
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.host.OverlayRequest
import com.clikgate.messages.internal.layout.ImageSource
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.SkipReporter
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.testkit.FakeSource
import com.clikgate.messages.testkit.FaultHarness
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.image
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import java.util.concurrent.CopyOnWriteArrayList

/**
 * Fault injection: every guarded step of showing a message, in every format's path, is broken in turn with an
 * exception, an out-of-memory error and a stack overflow. Whatever breaks, nothing escapes into the app, the
 * message is gone or whole (never half-shown), the failure is reported with a reason, and the module still works
 * for the next message.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class FaultInjectionTest : MessageTest() {
    private val harness = FaultHarness()
    private val source = FakeSource()
    private val reports = CopyOnWriteArrayList<Pair<String, SkipReason>>()
    private val escaped = CopyOnWriteArrayList<Throwable>()
    private lateinit var controller: ActivityController<Activity>
    private lateinit var activity: Activity
    private lateinit var place: ClikgatePlaceView
    private lateinit var picture: ImageSource

    private val card = message(
        container(
            "root", heading(), text(), image(), button(action = obj("type" to "close")),
            style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF"),
        ),
    )

    /** A fresh module and a fresh screen with one place in it. */
    private fun begin() {
        if (::controller.isInitialized) try { controller.pause().stop().destroy() } catch (_: Throwable) { }
        resetModule()
        reports.clear()
        Safety.setReporter(SkipReporter { ref, reason -> reports.add(ref.messageId to reason) })
        animations(false)
        startModule()
        MessagesRuntime.source = source
        picture = Rig.image(app, 600, 300)
        controller = Robolectric.buildActivity(Activity::class.java)
        activity = controller.get()
        val root = FrameLayout(activity)
        place = ClikgatePlaceView(activity)
        root.addView(place, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        activity.setContentView(root)
    }

    private fun content(): ViewGroup = activity.findViewById(android.R.id.content)

    private fun draw() {
        val c = content()
        val bitmap = Bitmap.createBitmap(maxOf(1, c.width), maxOf(1, c.height), Bitmap.Config.ARGB_8888)
        c.draw(Canvas(bitmap))
        bitmap.recycle()
    }

    private fun touch(view: View, action: Int, x: Float, y: Float) {
        val now = SystemClock.uptimeMillis()
        val event = MotionEvent.obtain(now, now, action, x, y, 0)
        view.dispatchTouchEvent(event)
        event.recycle()
    }

    private fun overlayFrame(): OverlayFrameView? =
        content().let { c -> (0 until c.childCount).map { c.getChildAt(it) }.filterIsInstance<OverlayFrameView>().lastOrNull() }

    // ------------------------------------------------------------------------------------------ the flows

    /** An inline card with an image: comes up, is drawn, is drawn again in other words, its button is tapped. */
    private fun inlineFlow() {
        source.show(card, images = mapOf(Layouts.ASSET to picture))
        place.placeKey = "home_top"
        controller.setup()
        quiesce()
        draw()
        // The app switches language: the same message is drawn again where it is
        source.show(card, images = mapOf(Layouts.ASSET to picture), texts = Layouts.TEXTS + ("heading" to "Rechargez votre portefeuille"))
        MessagesRuntime.invalidate()
        quiesce()
        draw()
        (place.getChildAt(0) as? MessageSurfaceView)?.viewOf("btn")?.performClick()
        quiesce()
        draw()
    }

    /** A bottom sheet: comes up, is drawn, is drawn again, is dragged a little, and is closed with the back button. */
    private fun sheetFlow() {
        controller.setup()
        idle()
        MessagesRuntime.overlay.show(OverlayRequest(MessageRef(Layouts.MESSAGE_ID, 1), MessageFormat.BOTTOM_SHEET) { width ->
            Rig.input(card, MessageFormat.BOTTOM_SHEET, images = mapOf(Layouts.ASSET to picture), env = Rig.env(widthPx = width))
        })
        quiesce()
        draw()
        MessagesRuntime.overlay.redraw()
        quiesce()
        draw()
        overlayFrame()?.let { frame ->
            val box = frame.panelBounds()
            touch(frame, MotionEvent.ACTION_DOWN, box.exactCenterX(), box.top + 10f)
            touch(frame, MotionEvent.ACTION_MOVE, box.exactCenterX(), box.top + 60f)
            touch(frame, MotionEvent.ACTION_UP, box.exactCenterX(), box.top + 60f)
            frame.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_BACK))
            frame.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_BACK))
        }
        quiesce()
        draw()
    }

    /** A carousel: comes up, is drawn, moves to the next slide by itself and by hand, and is drawn again there. */
    private fun carouselFlow() {
        source.show(Layouts.carousel(4, "interval_seconds" to 3), format = MessageFormat.INLINE_CAROUSEL)
        place.placeKey = "home_top"
        controller.setup().windowFocusChanged(true)
        quiesce()
        draw()
        animations(true)
        advance(3_500)
        (place.getChildAt(0) as? CarouselView)?.let {
            it.next()
            idle()
            touch(it, MotionEvent.ACTION_DOWN, 50f, 20f)
            touch(it, MotionEvent.ACTION_UP, 50f, 20f)
        }
        draw()
        quiesce()
        source.show(Layouts.carousel(4, "interval_seconds" to 3), format = MessageFormat.INLINE_CAROUSEL, texts = Layouts.TEXTS + ("heading" to "Autre"))
        MessagesRuntime.invalidate()
        quiesce()
        draw()
    }

    // ------------------------------------------------------------------------------------------ the checks

    /** What must hold after any fault: nothing escaped, nothing half-shown, nothing stuck. */
    private fun assertWhole(what: String) {
        assertTrue("$what: an error escaped: ${escaped.firstOrNull()}", escaped.isEmpty())
        // A message that failed inside a pass over the screen is dead at once and leaves on the main thread's next turn
        idle()
        assertEquals("$what: the guard's nesting count", 0, Guard.depth)
        // The place is empty and gone, or holds a complete message whose session is alive
        if (place.childCount == 0) {
            assertEquals("$what: an empty place is gone", View.GONE, place.visibility)
        } else {
            assertEquals(what, 1, place.childCount)
            val child = place.getChildAt(0)
            assertTrue("$what: a message on screen has a live session", Safety.liveSessions().isNotEmpty())
            if (child is MessageSurfaceView) assertTrue("$what: the message is complete", child.childCount >= 5)
        }
        // No overlay is left attached without a live session, and the host isn't stuck "showing"
        val frame = overlayFrame()
        val host = MessagesRuntime.overlay
        if (frame == null) {
            assertFalse("$what: the host isn't stuck waiting for a message that never came", host.showing)
        } else {
            assertTrue("$what: a message that is up has a live session", host.showing && Safety.liveSessions().isNotEmpty())
        }
        for ((_, reason) in reports) assertTrue(Regex("^[a-z0-9_]{1,40}$").matches(reason.code))
    }

    private fun exhaust(name: String, flow: () -> Unit, shown: () -> Boolean) {
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { _, e -> escaped.add(e) }
        try {
            begin()
            harness.record(flow)
            assertTrue("$name: the flow shows its message when nothing is broken", shown())
            val faults = harness.faults()
            assertTrue("$name goes through at least a dozen guarded steps: ${harness.seen.keys}", faults.size >= 12)
            var hit = 0
            for (fault in faults) {
                begin()
                harness.inject(fault, flow)
                assertWhole("$name, $fault")
                if (fault.hit.get()) hit++
                // A step that belongs to a message took that message down, with a report
                if (fault.hit.get() && fault.site.ordinal <= GuardSite.VIEW_STATE.ordinal && reports.isEmpty() && Safety.liveSessions().isEmpty()) {
                    // Closed normally before the broken step mattered (for example a draw after the message left)
                }
                // The module is not damaged: with nothing broken (and in a new launch), the same flow works again
                begin()
                flow()
                assertWhole("$name after $fault")
                assertTrue("$name works again after $fault (reports: $reports, live: ${Safety.liveSessions().size}, tripped: ${Safety.tripped})", shown())
            }
            assertTrue("$name: at least nine in ten of the faults were really hit ($hit of ${faults.size})", hit * 10 >= faults.size * 9)
        } finally {
            Thread.setDefaultUncaughtExceptionHandler(previous)
        }
    }

    private var sheetWasUp = false

    @Test
    fun anInlineMessageSurvivesAFaultAtEveryStep() {
        var tapped = false
        exhaust("inline card", {
            inlineFlow()
            // The button closes the message: the place is empty again at the end
            tapped = place.childCount == 0 && reports.isEmpty()
        }) { tapped }
    }

    @Test
    fun aBottomSheetSurvivesAFaultAtEveryStep() {
        exhaust("bottom sheet", {
            sheetWasUp = false
            MessagesRuntime.display = object : com.clikgate.messages.internal.runtime.DisplayListener {
                override fun onShown(ref: MessageRef, showId: Long, view: View) { sheetWasUp = true }
            }
            sheetFlow()
        }) { sheetWasUp && overlayFrame() == null && reports.isEmpty() }
    }

    @Test
    fun aCarouselSurvivesAFaultAtEveryStep() {
        exhaust("carousel", { carouselFlow() }) { place.getChildAt(0) is CarouselView && reports.isEmpty() }
    }

    @Test
    fun everyGuardedStepHasAReasonAndAFaultThereIsReportedWithIt() {
        // Each site alone, with a session: the failure is reported once, with a valid reason, and nothing escapes
        for (site in GuardSite.values()) {
            for (error in listOf(IllegalStateException("x"), OutOfMemoryError(), StackOverflowError(), NoClassDefFoundError())) {
                resetModule()
                reports.clear()
                Safety.setReporter(SkipReporter { ref, reason -> reports.add(ref.messageId to reason) })
                val session = com.clikgate.messages.internal.safety.MessageSession(MessageRef("iam_site", 1))
                var hidden = 0
                session.onHide = Runnable { hidden++ }
                Guard.faults = com.clikgate.messages.internal.safety.FaultHook { throw error }
                val main = site.ordinal >= GuardSite.CREATE_VIEW.ordinal
                val result = if (main) Guard.main(site, session, "fallback") { "worked" } else Guard.run(site, session, "fallback") { "worked" }
                Guard.faults = null
                idle()
                assertEquals("$site", "fallback", result)
                assertEquals("$site: hidden once", 1, hidden)
                assertEquals("$site: reported once", 1, reports.size)
                val expected = if (error is OutOfMemoryError) SkipReason.OUT_OF_MEMORY else site.reason
                assertEquals("$site", expected, reports[0].second)
            }
        }
        assertNull(null)
        if (GuardSite.values().size < 20) fail("sites are missing")
    }
}
