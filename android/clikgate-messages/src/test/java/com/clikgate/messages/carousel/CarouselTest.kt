package com.clikgate.messages.carousel

import android.app.Activity
import android.content.Context
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityManager
import android.widget.FrameLayout
import android.widget.ScrollView
import com.clikgate.messages.internal.carousel.CarouselSlide
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.layout.CarouselSettings
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MessagePlan
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.runtime.CarouselIndicator
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.internal.view.Mounter
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import com.clikgate.messages.testkit.TestComponents
import com.clikgate.messages.testkit.TestHooks
import com.clikgate.messages.testkit.TestStyles
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class CarouselTest : MessageTest() {
    private val components = TestComponents.all()
    private val engine = LayoutEngine(components, TestStyles)
    private val mounter = Mounter(components)
    private lateinit var controller: ActivityController<Activity>
    private lateinit var activity: Activity
    private lateinit var holder: FrameLayout
    private lateinit var scroller: ScrollView
    private lateinit var session: MessageSession
    private val pages = ArrayList<Int>()

    private fun plan(count: Int, vararg settings: Pair<String, Any?>): MessagePlan =
        engine.plan(Rig.input(Layouts.carousel(count, *settings), MessageFormat.INLINE_CAROUSEL), Deadline(10_000))

    /** A carousel on a screen that is in front and has the window's focus. */
    private fun carousel(count: Int = 4, vararg settings: Pair<String, Any?>, inScroller: Boolean = false, bar: CarouselIndicator? = null): CarouselView {
        controller = Robolectric.buildActivity(Activity::class.java)
        activity = controller.get()
        holder = FrameLayout(activity)
        if (inScroller) {
            // A long page: the carousel at the top, a lot of other content below it
            scroller = ScrollView(activity)
            val page = android.widget.LinearLayout(activity).apply { orientation = android.widget.LinearLayout.VERTICAL }
            page.addView(holder, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            page.addView(View(activity), ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 5000))
            scroller.addView(page)
            activity.setContentView(scroller)
        } else {
            activity.setContentView(holder)
        }
        controller.setup().windowFocusChanged(true)
        idle()
        val plan = plan(count, *settings)
        session = MessageSession(MessageRef("iam_c", 1))
        val view = CarouselView(activity, mounter)
        view.session = session
        val slides = plan.frames.map { CarouselSlide(it, MountContext(session, it, plan.env, Layouts.TEXTS, emptyMap()) { _, _ -> }) }
        view.setSlides(slides, plan.carousel!!, plan.frames[0].widthPx, plan.heightPx, bar)
        view.onPage = { pages.add(it) }
        holder.addView(view, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        idle()
        return view
    }

    /** The row of slides inside the carousel (its first child; the indicator, when there is one, comes after it). */
    private fun pager(view: CarouselView): ViewGroup = view.getChildAt(0) as ViewGroup

    private fun touch(view: View, action: Int, x: Float = 100f, y: Float = 20f) {
        val now = SystemClock.uptimeMillis()
        val event = MotionEvent.obtain(now, now, action, x, y, 0)
        view.dispatchTouchEvent(event)
        event.recycle()
    }

    @Test
    fun onlyTheSlideInFrontAndItsNeighboursHaveViews() {
        val view = carousel(8)
        assertEquals(8, view.count)
        assertEquals(720, view.width)
        // Two text lines per slide: 27.5 + 21 units at two pixels a unit
        assertEquals(97, view.height)
        val list = pager(view)
        assertTrue("of 8 slides, ${list.childCount} have views", list.childCount in 1..3)
        val built = TestHooks.created.get()
        assertTrue("at most three slides' views were built, not all eight", built <= 3 * 2)
        // Going through all slides never keeps more than a few alive
        animations(false)
        for (i in 1 until 8) {
            view.show(i)
            idle()
            assertEquals(i, view.currentIndex)
            assertTrue(list.childCount <= 3)
            val front = (0 until list.childCount).map { list.getChildAt(it) }.first { it.left == 0 }
            assertTrue("the slide in front is complete", (front as ViewGroup).getChildAt(0) is MessageSurfaceView)
        }
        assertEquals((1 until 8).toList(), pages)
    }

    @Test
    fun itMovesByItselfEveryFewSecondsAndLoops() {
        val view = carousel(3, "interval_seconds" to 3)
        assertTrue(view.autoSwiping)
        advance(2_900)
        assertEquals(0, view.currentIndex)
        advance(600)
        assertEquals(1, view.currentIndex)
        advance(3_500)
        assertEquals(2, view.currentIndex)
        // After the last slide it goes back to the first
        advance(3_500)
        assertEquals(0, view.currentIndex)
        assertEquals(listOf(1, 2, 0), pages)
    }

    @Test
    fun withoutLoopItStopsAtTheLastSlide() {
        val view = carousel(2, "interval_seconds" to 3, "loop" to false)
        advance(3_500)
        assertEquals(1, view.currentIndex)
        advance(10_000)
        assertEquals(1, view.currentIndex)
        assertFalse("the timer is gone, not idling", view.autoSwiping)
    }

    @Test
    fun aSwipeOnlyCarouselNeverMovesByItself() {
        val view = carousel(3, "movement" to "swipe")
        assertFalse(view.autoSwiping)
        advance(30_000)
        assertEquals(0, view.currentIndex)
        view.next()
        idle()
        assertEquals(1, view.currentIndex)
        view.previous()
        idle()
        assertEquals(0, view.currentIndex)
        // Swipe only doesn't loop unless asked
        view.previous()
        idle()
        assertEquals(0, view.currentIndex)
    }

    @Test
    fun itPausesWhileTouchedAndStartsAgainFiveSecondsAfter() {
        val view = carousel(3, "interval_seconds" to 3)
        advance(1_000)
        touch(view, MotionEvent.ACTION_DOWN)
        assertFalse(view.autoSwiping)
        advance(20_000)
        assertEquals("it never moves under a finger", 0, view.currentIndex)
        touch(view, MotionEvent.ACTION_UP)
        assertTrue(view.autoSwiping)
        // Not after the 3 second interval, but 5 seconds after the finger lifted
        advance(4_000)
        assertEquals(0, view.currentIndex)
        advance(1_500)
        assertEquals(1, view.currentIndex)
    }

    @Test
    fun itStopsUnderAPopUpInTheBackgroundAndWithoutTheWindowsFocus() {
        val view = carousel(3, "interval_seconds" to 3)
        val stops: List<Pair<String, (Boolean) -> Unit>> = listOf(
            "a pop-up message is open" to { on -> view.underOverlay = on },
            "the app is in the background" to { on -> view.appInFront = !on },
            "the window lost the focus (the app's own dialog, the notification shade)" to { on -> controller.windowFocusChanged(!on); idle() },
            "the carousel is hidden" to { on -> view.visibility = if (on) View.INVISIBLE else View.VISIBLE; idle() },
        )
        for ((what, set) in stops) {
            val page = view.currentIndex
            set(true)
            assertFalse(what, view.autoSwiping)
            advance(20_000)
            assertEquals(what, page, view.currentIndex)
            set(false)
            assertTrue("moving again after: $what", view.autoSwiping)
        }
        // Leaving the screen removes the timer for good
        holder.removeView(view)
        assertFalse(view.autoSwiping)
        advance(20_000)
        assertEquals(emptyList<String>(), com.clikgate.messages.testkit.LeakCheck.screensHeld())
    }

    @Test
    fun itStopsWhenScrolledOffScreenAndStartsAgainWhenBack() {
        val view = carousel(3, "interval_seconds" to 3, inScroller = true)
        assertTrue(view.autoSwiping)
        // The platform tells scroll listeners when it draws the next frame; the test runner draws no frames
        fun scrollTo(y: Int) {
            scroller.scrollTo(0, y)
            idle()
            val observer = view.viewTreeObserver
            observer.javaClass.getDeclaredMethod("dispatchOnScrollChanged").apply { isAccessible = true }.invoke(observer)
        }
        scrollTo(3000)
        assertEquals(3000, scroller.scrollY)
        assertFalse("off screen: no timer", view.autoSwiping)
        advance(20_000)
        assertEquals(0, view.currentIndex)
        scrollTo(0)
        assertTrue(view.autoSwiping)
        // Less than half of it showing counts as off screen
        scrollTo(60)
        assertFalse(view.autoSwiping)
        // Even if nothing told it, a carousel that is off screen when its timer fires doesn't move
        scrollTo(0)
        assertTrue(view.autoSwiping)
        scroller.scrollTo(0, 3000)
        idle()
        advance(20_000)
        assertEquals(0, view.currentIndex)
        assertFalse(view.autoSwiping)
    }

    @Test
    fun withAnimationsOffOrAScreenReaderItNeverMovesByItself() {
        animations(false)
        val still = carousel(3, "interval_seconds" to 3)
        assertFalse(still.autoSwiping)
        advance(20_000)
        assertEquals(0, still.currentIndex)
        // Next and previous still work, without moving
        still.next()
        idle()
        assertEquals(1, still.currentIndex)
        animations(true)

        val manager = app.getSystemService(Context.ACCESSIBILITY_SERVICE) as AccessibilityManager
        val view = carousel(3, "interval_seconds" to 3)
        assertTrue(view.autoSwiping)
        // The person turns a screen reader on while the carousel is up
        shadowOf(manager).setEnabled(true)
        shadowOf(manager).setTouchExplorationEnabled(true)
        idle()
        assertFalse(view.autoSwiping)
        advance(20_000)
        assertEquals(0, view.currentIndex)
        shadowOf(manager).setTouchExplorationEnabled(false)
        shadowOf(manager).setEnabled(false)
        idle()
        assertTrue(view.autoSwiping)
    }

    @Test
    fun aPeekCarouselShowsTheEdgeOfTheNextSlide() {
        val view = carousel(3, "slide_size" to "peek", "movement" to "swipe")
        val list = pager(view)
        val first = list.getChildAt(0)
        assertEquals(640, first.width)
        assertEquals(0, first.left)
        val second = list.getChildAt(1)
        // An 8 dp gap, then 32 dp of the next slide
        assertEquals(640 + 16, second.left)
        assertEquals(720 - 656, minOf(second.right, 720) - second.left)
        animations(false)
        view.show(1)
        idle()
        assertEquals(0, (0 until list.childCount).map { list.getChildAt(it) }.first { it.width == 640 && it.left >= 0 }.left)
    }

    @Test
    fun theIndicatorSitsUnderTheSlidesAndFollowsThem() {
        val seen = ArrayList<String>()
        val bar = object : CarouselIndicator {
            override val view: View = View(app)
            override val heightPx: Int = 24
            override fun onPage(index: Int, count: Int) { seen.add("$index/$count") }
        }
        val view = carousel(3, "movement" to "swipe", bar = bar)
        assertEquals(97 + 24, view.height)
        assertEquals(listOf(97, 121), listOf(bar.view.top, bar.view.bottom))
        animations(false)
        view.show(2)
        idle()
        assertEquals(listOf("0/3", "2/3"), seen)
    }

    @Test
    fun aSlideCanBeTakenOutWhileTheCarouselIsUp() {
        val view = carousel(3, "movement" to "swipe")
        animations(false)
        view.show(2)
        idle()
        val plan = plan(3, "movement" to "swipe")
        val extra = CarouselSlide(plan.frames[0], MountContext(session, plan.frames[0], plan.env, Layouts.TEXTS, emptyMap()) { _, _ -> })
        assertEquals("a slide it doesn't have changes nothing", 3, view.removeSlide(extra))
        // Rebuild with known slides to take one out
        val slides = plan.frames.map { CarouselSlide(it, MountContext(session, it, plan.env, Layouts.TEXTS, emptyMap()) { _, _ -> }) }
        view.setSlides(slides, CarouselSettings(false, false, 5, false, "none", false), 720, 97, null)
        idle()
        view.show(2)
        idle()
        assertEquals(2, view.removeSlide(slides[2]))
        idle()
        assertEquals(1, view.currentIndex)
        assertEquals(1, view.removeSlide(slides[0]))
        assertEquals(0, view.removeSlide(slides[1]))
        idle()
        assertEquals(0, pager(view).childCount)
    }

    @Test
    fun aSlideThatFailsToBuildEndsTheMessageNotTheApp() {
        com.clikgate.messages.internal.safety.Guard.faults = com.clikgate.messages.internal.safety.FaultHook { site ->
            if (site == com.clikgate.messages.internal.safety.GuardSite.CREATE_VIEW) throw IllegalStateException("bad slide")
        }
        val view = carousel(3)
        idle()
        assertFalse(session.alive)
        assertFalse(view.autoSwiping)
    }

    @Test
    fun aTapJustAboveTheIndicatorIsATapOnTheIndicator() {
        val taps = ArrayList<Float>()
        val bar = object : CarouselIndicator {
            override val view: View = View(app)
            // 20 dp, as the module's own indicator
            override val heightPx: Int = 40
            override fun onPage(index: Int, count: Int) {}
            override fun tapNear(x: Float) { taps.add(x) }
        }
        val view = carousel(3, "movement" to "swipe", bar = bar)
        val row = pager(view)
        assertEquals("the carousel is no higher for it", row.height + 40, view.height)
        // A finger needs 48 dp: the strip's 20 dp and the 28 dp of the slides just above it (56 px here)
        touch(row, MotionEvent.ACTION_DOWN, 500f, row.height - 10f)
        touch(row, MotionEvent.ACTION_UP, 500f, row.height - 10f)
        assertEquals(listOf(500f), taps)
        touch(row, MotionEvent.ACTION_DOWN, 120f, row.height - 55f)
        touch(row, MotionEvent.ACTION_UP, 121f, row.height - 54f)
        assertEquals(listOf(500f, 121f), taps)
        // Higher up a tap is the slide's
        touch(row, MotionEvent.ACTION_DOWN, 500f, row.height - 60f)
        touch(row, MotionEvent.ACTION_UP, 500f, row.height - 60f)
        assertEquals(2, taps.size)
        // And a finger that moves is a swipe, wherever it started
        touch(row, MotionEvent.ACTION_DOWN, 600f, row.height - 10f)
        touch(row, MotionEvent.ACTION_MOVE, 450f, row.height - 10f)
        touch(row, MotionEvent.ACTION_MOVE, 300f, row.height - 10f)
        touch(row, MotionEvent.ACTION_UP, 300f, row.height - 10f)
        idle()
        assertEquals(2, taps.size)
    }

    @Test
    fun aCentredCarouselThatLoopsMovesOnByItselfPastItsLastSlide() {
        val view = carousel(3, "slide_size" to "centered_peek", "interval_seconds" to 3)
        assertTrue(view.autoSwiping)
        for (expected in listOf(1, 2, 0, 1)) {
            advance(3_500)
            assertEquals(expected, view.currentIndex)
        }
        assertEquals(listOf(1, 2, 0, 1), pages)
        // At rest the slide in front is centred, and both neighbours are there
        val lefts = (0 until pager(view).childCount).map { pager(view).getChildAt(it).left }.sorted()
        assertEquals(listOf(-544, 64, 672), lefts)
    }

    @Test
    fun aCornerRadiusClipsEachSlideCell() {
        val view = carousel(3, "slide_size" to "peek", "slide_corner_radius" to 12, "movement" to "swipe")
        val list = pager(view)
        assertTrue(list.childCount >= 2)
        for (cell in (0 until list.childCount).map { list.getChildAt(it) }) {
            // L49: the whole cell, its background included, to 12 dp at two pixels a dp
            assertTrue(cell.clipToOutline)
            val outline = android.graphics.Outline()
            cell.outlineProvider.getOutline(cell, outline)
            assertEquals(24f, outline.radius, 0f)
            val r = android.graphics.Rect()
            assertTrue(outline.getRect(r))
            assertEquals(android.graphics.Rect(0, 0, cell.width, cell.height), r)
        }
        // Without a radius nothing is clipped
        val plain = carousel(3, "slide_size" to "peek", "movement" to "swipe")
        assertFalse(pager(plain).getChildAt(0).clipToOutline)
    }
}
