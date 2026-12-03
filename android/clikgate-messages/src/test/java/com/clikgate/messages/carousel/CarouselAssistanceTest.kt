package com.clikgate.messages.carousel

import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityManager
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import com.clikgate.messages.internal.blocks.Chrome
import com.clikgate.messages.internal.carousel.CarouselSlide
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.view.Mounter
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import com.clikgate.messages.testkit.TestComponents
import com.clikgate.messages.testkit.TestStyles
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/**
 * A carousel with the person's assistance and around the app's own gestures: it never moves by itself while a
 * keyboard's or a switch's focus is inside it or any accessibility service is on, its indicator can be seen on a
 * dark screen, a swipe settles without moving when animations are off, and at its first and last slide a carousel
 * that doesn't loop leaves a sideways drag to the screen around it.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class CarouselAssistanceTest : MessageTest() {
    private val components = TestComponents.all()
    private val engine = LayoutEngine(components, TestStyles)
    private val mounter = Mounter(components)
    private lateinit var activity: Activity
    private lateinit var holder: Holder
    private lateinit var other: Button

    /** The screen around the carousel: it notes when the carousel keeps a gesture for itself. */
    private class Holder(context: Context) : FrameLayout(context) {
        var kept = 0

        override fun requestDisallowInterceptTouchEvent(disallowIntercept: Boolean) {
            if (disallowIntercept) kept++
            super.requestDisallowInterceptTouchEvent(disallowIntercept)
        }
    }

    @After
    fun animationsBack() = animations(true)

    /** A carousel of [count] slides on a screen in front, with a button of the app's own under it. */
    private fun carousel(count: Int = 3, vararg settings: Pair<String, Any?>, dark: Boolean = false, indicator: Boolean = false): CarouselView {
        val controller = Robolectric.buildActivity(Activity::class.java)
        activity = controller.get()
        val column = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        holder = Holder(activity)
        other = Button(activity).apply { isFocusableInTouchMode = true }
        column.addView(holder, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        column.addView(other, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 120))
        activity.setContentView(column)
        controller.setup().windowFocusChanged(true)
        idle()
        val plan = engine.plan(Rig.input(Layouts.carousel(count, *settings), MessageFormat.INLINE_CAROUSEL, env = Rig.env(dark = dark)), Deadline(10_000))
        val session = MessageSession(MessageRef("iam_c", 1))
        val view = CarouselView(activity, mounter)
        view.session = session
        val slides = plan.frames.map { CarouselSlide(it, MountContext(session, it, plan.env, Layouts.TEXTS, emptyMap()) { _, _ -> }) }
        val bar = if (indicator) Chrome.indicator(activity, slides.size, plan.carousel!!, view::show) else null
        view.setSlides(slides, plan.carousel!!, plan.frames[0].widthPx, plan.heightPx, bar)
        holder.addView(view, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        idle()
        return view
    }

    private var downAt = 0L

    private fun touch(view: View, action: Int, x: Float, y: Float = 30f) {
        val now = SystemClock.uptimeMillis()
        if (action == MotionEvent.ACTION_DOWN) downAt = now
        val event = MotionEvent.obtain(downAt, now, action, x, y, 0)
        view.dispatchTouchEvent(event)
        event.recycle()
    }

    /** A finger down at [fromX], moved to [toX] in eight steps, and lifted. */
    private fun swipe(view: View, fromX: Float, toX: Float) {
        touch(view, MotionEvent.ACTION_DOWN, fromX)
        for (i in 1..8) {
            advance(16)
            touch(view, MotionEvent.ACTION_MOVE, fromX + (toX - fromX) * i / 8)
        }
        touch(view, MotionEvent.ACTION_UP, toX)
    }

    @Test
    fun anyAccessibilityServiceKeepsItStillNotOnlyAScreenReader() {
        val manager = app.getSystemService(Context.ACCESSIBILITY_SERVICE) as AccessibilityManager
        val view = carousel(3, "interval_seconds" to 3)
        assertTrue(view.autoSwiping)
        // Switch Access or Voice Access: a service is on, nobody explores by touch
        shadowOf(manager).setEnabled(true)
        idle()
        assertFalse(view.autoSwiping)
        advance(20_000)
        assertEquals(0, view.currentIndex)
        shadowOf(manager).setEnabled(false)
        idle()
        assertTrue(view.autoSwiping)
    }

    @Test
    fun itStaysStillWhileFocusIsInsideItAndMovesAgainOnceFocusLeaves() {
        val view = carousel(3, "interval_seconds" to 3)
        assertTrue(view.autoSwiping)
        // A keyboard or a switch moves focus onto something in the slide in front
        val inside = (view.getChildAt(0) as ViewGroup).getChildAt(0)
        inside.isFocusable = true
        inside.isFocusableInTouchMode = true
        assertTrue(inside.requestFocus())
        idle()
        assertTrue(view.hasFocus())
        assertFalse(view.autoSwiping)
        advance(20_000)
        assertEquals("the slide with focus stays in front", 0, view.currentIndex)
        // Focus moves on to the app's own button under the carousel
        assertTrue(other.requestFocus())
        idle()
        assertFalse(view.hasFocus())
        assertTrue(view.autoSwiping)
    }

    @Test
    fun theIndicatorIsLightOnADarkScreenAndDarkOnALightOne() {
        for (dark in listOf(false, true)) {
            val view = carousel(3, dark = dark, indicator = true)
            val bar = view.getChildAt(1)
            val bitmap = Bitmap.createBitmap(bar.width, bar.height, Bitmap.Config.ARGB_8888)
            bar.draw(Canvas(bitmap))
            // The dot of the slide in front: the most opaque pixels drawn
            var best = 0
            for (y in 0 until bitmap.height) for (x in 0 until bitmap.width) {
                val c = bitmap.getPixel(x, y)
                if (Color.alpha(c) > Color.alpha(best)) best = c
            }
            assertTrue("something is drawn", Color.alpha(best) > 200)
            if (dark) assertTrue("light on dark: ${Integer.toHexString(best)}", Color.red(best) > 200)
            else assertTrue("dark on light: ${Integer.toHexString(best)}", Color.red(best) < 60)
        }
    }

    @Test
    fun withAnimationsOffASwipeComesToRestWithoutMoving() {
        animations(false)
        val view = carousel(3, "movement" to "swipe")
        swipe(view, 600f, 100f)
        // No frame has passed: the row is already at rest on the next slide
        assertEquals(1, view.currentIndex)
        val row = view.getChildAt(0) as ViewGroup
        assertTrue("a cell exactly in front", (0 until row.childCount).any { row.getChildAt(it).left == 0 })
    }

    @Test
    fun atItsEndsACarouselThatDoesntLoopLeavesASidewaysDragToTheScreenAroundIt() {
        val view = carousel(3, "movement" to "swipe", "loop" to false)
        // Before the first slide: the screen's
        swipe(view, 100f, 600f)
        assertEquals(0, holder.kept)
        advance(700)
        // Towards the next slide: the carousel's
        swipe(view, 600f, 100f)
        advance(700)
        assertEquals(1, view.currentIndex)
        assertEquals(1, holder.kept)
        swipe(view, 600f, 100f)
        advance(700)
        assertEquals(2, view.currentIndex)
        val kept = holder.kept
        // Past the last slide: the screen's again
        swipe(view, 600f, 100f)
        advance(700)
        assertEquals(kept, holder.kept)
        assertEquals(2, view.currentIndex)
        // A carousel that loops keeps a sideways drag, also at its ends
        val looping = carousel(3, "movement" to "swipe", "loop" to true)
        swipe(looping, 100f, 600f)
        assertEquals(1, holder.kept)
    }

    @Test
    fun onlyTheSlideInFrontIsReadNotWhatShowsOfItsNeighbours() {
        val view = carousel(3, "slide_size" to "centered_peek", "movement" to "swipe", "loop" to true)
        val row = view.getChildAt(0) as ViewGroup
        fun check(front: Int) {
            val cells = (0 until row.childCount).map { row.getChildAt(it) }
            assertEquals(3, cells.size)
            for (cell in cells) {
                val inFront = cell.left == front
                assertEquals(
                    "${cell.left}",
                    if (inFront) View.IMPORTANT_FOR_ACCESSIBILITY_AUTO else View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS,
                    cell.importantForAccessibility,
                )
            }
            // What a screen reader finds in the row is all in the slide in front
            val found = ArrayList<View>()
            row.addChildrenForAccessibility(found)
            val inFront = cells.single { it.left == front }
            assertTrue("something of the slide in front is read", found.isNotEmpty())
            for (v in found) {
                var p: View? = v
                while (p != null && p !== inFront) p = p.parent as? View
                assertTrue("$v is in the slide in front", p === inFront)
            }
        }
        check(64)
        swipe(view, 600f, 100f)
        advance(700)
        assertEquals(1, view.currentIndex)
        check(64)
    }
}
