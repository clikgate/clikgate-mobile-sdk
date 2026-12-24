package com.clikgate.messages.host

import android.app.Activity
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.SystemClock
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.host.OverlayHost
import com.clikgate.messages.internal.host.OverlayRequest
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.runtime.DisplayListener
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.FaultHook
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.SkipReporter
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import com.clikgate.messages.testkit.spin
import java.util.concurrent.CopyOnWriteArrayList
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

/**
 * How a pop-up message ends when the ending starts inside one of the system's own passes over the screen (a
 * measure, a layout, a draw, a touch, a configuration change), or while it is already leaving: the app's screen is
 * never changed in the middle of the pass, and a message that is leaving always goes.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class OverlayEndingTest : MessageTest() {
    private lateinit var controller: ActivityController<Activity>
    private val events = CopyOnWriteArrayList<String>()
    private val reports = CopyOnWriteArrayList<Pair<String, SkipReason>>()
    private val card = message(
        container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")),
    )

    private val host: OverlayHost get() = MessagesRuntime.overlay

    private fun screen(): Activity {
        if (::controller.isInitialized) try { controller.pause().stop().destroy() } catch (_: Throwable) { }
        controller = Robolectric.buildActivity(Activity::class.java)
        val activity = controller.get()
        activity.setContentView(FrameLayout(activity))
        controller.setup()
        idle()
        return activity
    }

    private fun start() {
        resetModule()
        events.clear()
        reports.clear()
        Safety.setReporter(SkipReporter { ref, reason -> reports.add(ref.messageId to reason) })
        startModule()
        MessagesRuntime.display = object : DisplayListener {
            override fun onShown(ref: MessageRef, showId: Long, view: View) { events.add("shown") }
            override fun onHidden(ref: MessageRef, showId: Long, reason: String) { events.add("hidden:$reason") }
        }
    }

    private fun content(activity: Activity): ViewGroup = activity.findViewById(android.R.id.content)

    private fun frame(activity: Activity): OverlayFrameView? =
        content(activity).let { c -> (0 until c.childCount).map { c.getChildAt(it) }.filterIsInstance<OverlayFrameView>().lastOrNull() }

    private fun shown(activity: Activity, format: MessageFormat): OverlayFrameView {
        assertTrue(host.show(OverlayRequest(MessageRef(Layouts.MESSAGE_ID, 1), format) { w -> Rig.input(card, format, env = Rig.env(widthPx = w)) }))
        await(what = "the message to be up") { frame(activity) != null }
        idle()
        return frame(activity)!!
    }

    private fun touch(view: View, action: Int, x: Float, y: Float) {
        val now = SystemClock.uptimeMillis()
        val event = MotionEvent.obtain(now, now, action, x, y, 0)
        view.dispatchTouchEvent(event)
        event.recycle()
    }

    private fun exactly(size: Int) = View.MeasureSpec.makeMeasureSpec(size, View.MeasureSpec.EXACTLY)

    /** The screen's own pass over its content, as the system makes it, that reaches [site] in the pop-up. */
    private fun pass(site: GuardSite, c: ViewGroup, frame: OverlayFrameView) {
        when (site) {
            GuardSite.VIEW_MEASURE -> {
                frame.requestLayout()
                c.measure(exactly(c.width), exactly(c.height))
            }
            GuardSite.VIEW_LAYOUT -> {
                frame.requestLayout()
                c.measure(exactly(c.width), exactly(c.height))
                c.layout(c.left, c.top, c.right, c.bottom)
            }
            GuardSite.VIEW_DRAW -> {
                val bitmap = Bitmap.createBitmap(c.width, c.height, Bitmap.Config.ARGB_8888)
                c.draw(Canvas(bitmap))
                bitmap.recycle()
            }
            GuardSite.VIEW_TOUCH -> {
                val box = frame.panelBounds()
                touch(c, MotionEvent.ACTION_DOWN, box.exactCenterX(), box.exactCenterY())
            }
            GuardSite.VIEW_STATE -> c.dispatchConfigurationChanged(Configuration(c.resources.configuration))
            else -> throw IllegalArgumentException(site.name)
        }
    }

    @Test
    fun aPopUpThatFailsInsideTheScreensOwnPassIsTakenOutAfterThatPass() {
        val sites = listOf(GuardSite.VIEW_MEASURE, GuardSite.VIEW_LAYOUT, GuardSite.VIEW_DRAW, GuardSite.VIEW_TOUCH, GuardSite.VIEW_STATE)
        for (format in listOf(MessageFormat.BOTTOM_SHEET, MessageFormat.DIALOG)) for (site in sites) for (slow in listOf(false, true)) {
            val what = "$format, $site, " + if (slow) "a call that holds the main thread" else "an error"
            start()
            val activity = screen()
            val frame = shown(activity, format)
            val c = content(activity)
            // The message has been up a moment, so a touch counts
            advance(300)
            // What apps do while a message is up: a snackbar, a fragment or an overlay of their own goes on top
            val late = View(activity)
            c.addView(late, FrameLayout.LayoutParams(100, 100))
            idle()
            assertSame(what, frame, c.getChildAt(c.childCount - 2))
            var hit = false
            Guard.faults = FaultHook { s ->
                if (s == site && !hit) {
                    hit = true
                    if (slow) spin(130) else throw IllegalStateException("injected")
                }
            }
            val before = c.childCount
            val escaped = try {
                pass(site, c, frame)
                null
            } catch (t: Throwable) {
                t
            } finally {
                Guard.faults = null
            }
            assertTrue("$what: the step was reached", hit)
            assertNull("$what: nothing escapes into the screen's own pass", escaped)
            assertEquals("$what: the screen's children are not changed in the middle of its own pass", before, c.childCount)
            assertSame(what, frame, c.getChildAt(before - 2))
            // Dead at once: it takes no touch and draws nothing, even before it is out
            assertTrue("$what: the message has ended", Safety.liveSessions().isEmpty())
            idle()
            assertNull("$what: out on the next turn of the main thread", frame.parent)
            assertSame(late, c.getChildAt(c.childCount - 1))
            assertFalse("$what: the host is free again", host.showing)
            assertEquals(what, listOf(Layouts.MESSAGE_ID to if (slow) SkipReason.RENDER_TIMEOUT else SkipReason.RENDER_FAILED), reports.toList())
            assertEquals("$what: the guard's nesting count", 0, Guard.depth)
        }
    }

    @Test
    fun theThirdFailureInARowTakesEveryMessageDownAfterThePassNotInsideIt() {
        start()
        val activity = screen()
        val frame = shown(activity, MessageFormat.DIALOG)
        val c = content(activity)
        c.addView(View(activity), FrameLayout.LayoutParams(100, 100))
        idle()
        // Two failures with no message behind them, then a third inside the screen's draw: the breaker opens there
        Safety.onFailure(null, SkipReason.INTERNAL_ERROR, expected = false)
        Safety.onFailure(null, SkipReason.INTERNAL_ERROR, expected = false)
        val before = c.childCount
        var hit = false
        Guard.faults = FaultHook { s ->
            if (s == GuardSite.CALLBACK && !hit) {
                hit = true
                throw IllegalStateException("injected")
            }
        }
        val escaped = try {
            // A callback of the module with no session of its own, reached from inside the screen's pass
            c.viewTreeObserver.addOnPreDrawListener(object : android.view.ViewTreeObserver.OnPreDrawListener {
                override fun onPreDraw(): Boolean {
                    c.viewTreeObserver.removeOnPreDrawListener(this)
                    Guard.mainDo(GuardSite.CALLBACK, null) { }
                    assertTrue("the breaker opened inside the pass", Safety.tripped)
                    assertEquals("the screen's children are not changed in the middle of its own pass", before, c.childCount)
                    return true
                }
            })
            c.viewTreeObserver.dispatchOnPreDraw()
            null
        } catch (t: Throwable) {
            t
        } finally {
            Guard.faults = null
        }
        assertNull(escaped)
        assertTrue(hit)
        idle()
        assertNull("every message is down once the pass is over", frame.parent)
        assertFalse(host.showing)
    }

    /** Frames come only as the test lets time pass, so a test can act in the middle of an animation. */
    private fun framesByTheClock() {
        org.robolectric.shadows.ShadowChoreographer.setPaused(true)
        org.robolectric.shadows.ShadowChoreographer.setFrameDelay(java.time.Duration.ofMillis(16))
    }

    /** Lets [ms] pass one frame at a time. */
    private fun frames(ms: Long) {
        repeat((ms / 16).toInt()) { advance(16) }
    }

    private fun panelOf(frame: OverlayFrameView): View = (0 until frame.childCount).map { frame.getChildAt(it) }.first { it is android.widget.ScrollView }

    @Test
    fun backDuringADragThenAShortReleaseStillClosesTheSheet() {
        start()
        animations(true)
        framesByTheClock()
        val activity = screen()
        val frame = shown(activity, MessageFormat.BOTTOM_SHEET)
        frames(500)
        val panel = panelOf(frame)
        assertEquals("the sheet has come in", 0f, panel.translationY, 0.01f)
        val box = frame.panelBounds()
        val x = box.exactCenterX()
        val y = box.top + 20f
        // A finger starts dragging the sheet down a little
        touch(frame, MotionEvent.ACTION_DOWN, x, y)
        for (step in 1..3) touch(frame, MotionEvent.ACTION_MOVE, x, y + 30 + step * 10)
        assertEquals("the sheet follows the finger", 60f, panel.translationY, 0.01f)
        // Back, with the finger still down: the sheet starts to leave
        frame.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_BACK))
        frame.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_BACK))
        frames(48)
        assertTrue("still on its way out", frame.parent != null)
        // The finger lifts after its short drag (not far enough to close anything by itself)
        touch(frame, MotionEvent.ACTION_MOVE, x, y + 62)
        touch(frame, MotionEvent.ACTION_UP, x, y + 62)
        frames(3_000)
        assertNull("a sheet that is leaving always goes", frame.parent)
        assertFalse("the host is free again", host.showing)
        assertEquals(listOf("shown", "hidden:back"), events.toList())
        assertTrue(Safety.liveSessions().isEmpty())
    }

    @Test
    fun aSheetThatIsLeavingTakesNoMoreGestures() {
        start()
        animations(true)
        framesByTheClock()
        val activity = screen()
        val frame = shown(activity, MessageFormat.BOTTOM_SHEET)
        frames(500)
        val box = frame.panelBounds()
        frame.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_BACK))
        frame.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_BACK))
        frames(32)
        assertTrue("still on its way out", frame.parent != null)
        // A drag that would otherwise close it with "swipe", and a tap outside: neither changes how it leaves
        val x = box.exactCenterX()
        val y = box.top + 20f
        touch(frame, MotionEvent.ACTION_DOWN, x, y)
        for (step in 1..10) touch(frame, MotionEvent.ACTION_MOVE, x, y + step * 25)
        touch(frame, MotionEvent.ACTION_UP, x, y + 250)
        touch(frame, MotionEvent.ACTION_DOWN, 5f, 5f)
        touch(frame, MotionEvent.ACTION_UP, 5f, 5f)
        frames(3_000)
        assertNull(frame.parent)
        assertEquals(listOf("shown", "hidden:back"), events.toList())
    }

    @Test
    fun aMessageIsAskedAtTheLastMomentWhetherItMayStillComeUp() {
        start()
        val activity = screen()
        var may = true
        var asked = 0
        val ref = MessageRef(Layouts.MESSAGE_ID, 1)
        // While the message is being got ready, the app moves to a screen where no pop-up may show
        val request = OverlayRequest(ref, MessageFormat.DIALOG, allowed = { asked++; may }) { w ->
            may = false
            Rig.input(card, MessageFormat.DIALOG, env = Rig.env(widthPx = w))
        }
        assertTrue(host.show(request))
        quiesce()
        assertEquals("asked once, just before its views would go on the screen", 1, asked)
        assertNull("it never came up", frame(activity))
        assertFalse(host.showing)
        assertTrue("giving a message up is no failure", reports.isEmpty())
        assertTrue(events.isEmpty())
        // Later, on a screen where it may: it comes up
        val again = OverlayRequest(ref, MessageFormat.DIALOG, allowed = { true }) { w -> Rig.input(card, MessageFormat.DIALOG, env = Rig.env(widthPx = w)) }
        assertTrue(host.show(again))
        await(what = "the message") { frame(activity) != null }
        assertEquals(listOf("shown"), events.toList())
    }

    @Test
    fun aMessageOnItsWayCanBeGivenUpAndOneThatIsUpIsLeftAlone() {
        start()
        val activity = screen()
        val ref = MessageRef(Layouts.MESSAGE_ID, 1)
        assertNull("nothing is on its way", host.cancelPending())
        // Held up while it is being prepared
        val hold = java.util.concurrent.CountDownLatch(1)
        val slow = OverlayRequest(ref, MessageFormat.DIALOG) { w ->
            hold.await(5, java.util.concurrent.TimeUnit.SECONDS)
            Rig.input(card, MessageFormat.DIALOG, env = Rig.env(widthPx = w))
        }
        assertTrue(host.show(slow))
        assertTrue(host.showing)
        assertEquals("the host says which message it gave up", ref.messageId, host.cancelPending()?.messageId)
        assertFalse(host.showing)
        hold.countDown()
        quiesce()
        assertNull(frame(activity))
        assertTrue(events.isEmpty())
        assertTrue(reports.isEmpty())
        // A message that is up stays up
        val up = shown(activity, MessageFormat.DIALOG)
        assertNull(host.cancelPending())
        assertTrue(host.showing)
        assertTrue(up.isAttachedToWindow)
    }

    @Test
    fun aFrameTheAppTakesOutOfItsScreenEndsTheMessage() {
        start()
        val activity = screen()
        val frame = shown(activity, MessageFormat.DIALOG)
        assertTrue(host.showing)
        // The app replaces its whole content (a splash layout swapped for the real one)
        activity.setContentView(FrameLayout(activity))
        idle()
        assertFalse(frame.isAttachedToWindow)
        assertFalse("the host no longer believes a message is up", host.showing)
        assertTrue(Safety.liveSessions().isEmpty())
        assertEquals(listOf("shown", "hidden:gone"), events.toList())
        assertTrue("nothing failed: no report", reports.isEmpty())
        // The next message can open
        assertTrue(host.canShow())
        val next = shown(activity, MessageFormat.BOTTOM_SHEET)
        assertTrue(next.isAttachedToWindow)
    }
}
