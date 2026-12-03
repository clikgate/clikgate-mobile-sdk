package com.clikgate.messages.carousel

import android.app.Activity
import android.graphics.Rect
import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import com.clikgate.messages.ClikgatePlaceView
import com.clikgate.messages.internal.carousel.CarouselSlide
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.layout.CarouselSettings
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MessagePlan
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.runtime.PlaceContent
import com.clikgate.messages.internal.runtime.RenderRequest
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.FaultHook
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.SkipReporter
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.internal.view.Mounter
import com.clikgate.messages.testkit.FakeSource
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import com.clikgate.messages.testkit.TestComponents
import com.clikgate.messages.testkit.TestStyles
import java.util.concurrent.CopyOnWriteArrayList
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowChoreographer

/**
 * The carousel's row of slides under a finger, a flick, a screen reader and a slide that ends while the row moves:
 * it follows the finger, comes to rest on one slide, leaves up-and-down drags to the screen, and nothing that
 * happens to a slide breaks the row.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class PagerTest : MessageTest() {
    private val components = TestComponents.all()
    private val engine = LayoutEngine(components, TestStyles)
    private val mounter = Mounter(components)
    private lateinit var controller: ActivityController<Activity>
    private lateinit var holder: FrameLayout
    private lateinit var scroller: ScrollView
    private lateinit var session: MessageSession
    private lateinit var slides: List<CarouselSlide>
    private val pages = ArrayList<Int>()

    private fun plan(count: Int, vararg settings: Pair<String, Any?>): MessagePlan =
        engine.plan(Rig.input(Layouts.carousel(count, *settings), MessageFormat.INLINE_CAROUSEL), Deadline(10_000))

    /** A carousel at the top of a long page that scrolls up and down, on a screen in front. */
    private fun carousel(count: Int = 4, vararg settings: Pair<String, Any?>, rtl: Boolean = false): CarouselView {
        controller = Robolectric.buildActivity(Activity::class.java)
        val activity = controller.get()
        holder = FrameLayout(activity)
        scroller = ScrollView(activity)
        val page = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        if (rtl) page.layoutDirection = View.LAYOUT_DIRECTION_RTL
        page.addView(holder, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        page.addView(View(activity), ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, 5000))
        scroller.addView(page)
        activity.setContentView(scroller)
        controller.setup().windowFocusChanged(true)
        idle()
        val plan = plan(count, *settings)
        session = MessageSession(MessageRef("iam_c", 1))
        val view = CarouselView(activity, mounter)
        view.session = session
        slides = plan.frames.map { CarouselSlide(it, MountContext(session, it, plan.env, Layouts.TEXTS, emptyMap()) { _, _ -> }) }
        view.setSlides(slides, plan.carousel!!, plan.frames[0].widthPx, plan.heightPx, null)
        view.onPage = { pages.add(it) }
        holder.addView(view, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        idle()
        return view
    }

    private fun row(view: CarouselView): ViewGroup = view.getChildAt(0) as ViewGroup

    /** The cell on screen whose left edge is nearest the row's own. */
    private fun cellAt(view: CarouselView, left: Int): View? = row(view).let { r -> (0 until r.childCount).map { r.getChildAt(it) }.firstOrNull { it.left == left } }

    private fun lefts(view: CarouselView): List<Int> = row(view).let { r -> (0 until r.childCount).map { r.getChildAt(it).left }.sorted() }

    /** Frames come only as the test lets time pass, so a test can act while the row is moving. */
    private fun framesByTheClock() {
        ShadowChoreographer.setPaused(true)
        ShadowChoreographer.setFrameDelay(java.time.Duration.ofMillis(16))
    }

    private fun frames(ms: Long) {
        repeat((ms / 16).toInt()) { advance(16) }
    }

    private var downAt = 0L

    private fun touch(view: View, action: Int, x: Float, y: Float) {
        val now = SystemClock.uptimeMillis()
        if (action == MotionEvent.ACTION_DOWN) downAt = now
        val event = MotionEvent.obtain(downAt, now, action, x, y, 0)
        view.dispatchTouchEvent(event)
        event.recycle()
    }

    /** A finger down at [fromX], moved to [toX] in [steps] moves [stepMs] apart, and lifted. */
    private fun swipe(view: View, fromX: Float, toX: Float, steps: Int = 8, stepMs: Long = 16, y: Float = 30f) {
        touch(view, MotionEvent.ACTION_DOWN, fromX, y)
        for (i in 1..steps) {
            advance(stepMs)
            touch(view, MotionEvent.ACTION_MOVE, fromX + (toX - fromX) * i / steps, y)
        }
        touch(view, MotionEvent.ACTION_UP, toX, y)
    }

    @Test
    fun theRowFollowsTheFingerAndAFlickMovesOneSlideOn() {
        val view = carousel(4, "movement" to "swipe")
        assertEquals(listOf(0, 720), lefts(view))
        // The finger moves left: after the first few pixels (the platform's slop) the row moves with it
        touch(view, MotionEvent.ACTION_DOWN, 600f, 30f)
        advance(16)
        touch(view, MotionEvent.ACTION_MOVE, 500f, 30f)
        advance(16)
        touch(view, MotionEvent.ACTION_MOVE, 400f, 30f)
        val moved = cellAt(view, lefts(view).first())!!.left
        assertTrue("the first slide has moved left with the finger: $moved", moved < -60 && moved >= -200)
        advance(16)
        touch(view, MotionEvent.ACTION_MOVE, 300f, 30f)
        assertEquals("pixel for pixel once it moves", moved - 100, lefts(view).first())
        assertEquals("not at rest yet: the slide in front is still the first", 0, view.currentIndex)
        // Lifted while moving fast: one slide on, however short the drag was
        advance(16)
        touch(view, MotionEvent.ACTION_UP, 200f, 30f)
        advance(700)
        assertEquals(1, view.currentIndex)
        assertEquals(listOf(1), pages)
        assertEquals("at rest exactly on the second slide", 0, cellAt(view, 0)!!.left)
        assertTrue((cellAt(view, 0) as ViewGroup).getChildAt(0) is MessageSurfaceView)
        // And back with a flick the other way
        swipe(view, 100f, 400f, steps = 4)
        advance(700)
        assertEquals(0, view.currentIndex)
        assertEquals(listOf(1, 0), pages)
    }

    @Test
    fun aSlowDragSettlesOnTheNearestSlide() {
        val view = carousel(4, "movement" to "swipe")
        // Less than half a slide, slowly, then held still before lifting: back where it was
        touch(view, MotionEvent.ACTION_DOWN, 600f, 30f)
        for (x in listOf(560f, 520f, 480f, 440f, 400f)) {
            advance(120)
            touch(view, MotionEvent.ACTION_MOVE, x, 30f)
        }
        advance(400)
        touch(view, MotionEvent.ACTION_MOVE, 400f, 30f)
        advance(400)
        touch(view, MotionEvent.ACTION_UP, 400f, 30f)
        advance(700)
        assertEquals(0, view.currentIndex)
        assertEquals(0, cellAt(view, 0)!!.left)
        assertTrue(pages.isEmpty())
        // More than half a slide, as slowly: the next one
        touch(view, MotionEvent.ACTION_DOWN, 700f, 30f)
        for (x in listOf(600f, 500f, 400f, 300f, 200f)) {
            advance(120)
            touch(view, MotionEvent.ACTION_MOVE, x, 30f)
        }
        advance(400)
        touch(view, MotionEvent.ACTION_MOVE, 200f, 30f)
        advance(400)
        touch(view, MotionEvent.ACTION_UP, 200f, 30f)
        advance(700)
        assertEquals(1, view.currentIndex)
        assertEquals(listOf(1), pages)
    }

    @Test
    fun theRowStopsAtItsEnds() {
        val view = carousel(3, "movement" to "swipe")
        // Before the first slide there is nothing: the row doesn't move that way
        swipe(view, 100f, 600f)
        advance(700)
        assertEquals(0, view.currentIndex)
        assertEquals(0, lefts(view).first())
        animations(false)
        view.show(2)
        idle()
        animations(true)
        swipe(view, 600f, 100f)
        advance(700)
        assertEquals("nor past the last", 2, view.currentIndex)
        assertEquals(0, cellAt(view, 0)!!.left)
    }

    @Test
    fun anUpAndDownDragIsThePagesAndASidewaysOneIsTheRows() {
        val view = carousel(4, "movement" to "swipe")
        // Down the page: the carousel doesn't move, the page scrolls
        touch(scroller, MotionEvent.ACTION_DOWN, 300f, 60f)
        for (y in listOf(50f, 20f, -40f, -100f, -160f)) {
            advance(16)
            touch(scroller, MotionEvent.ACTION_MOVE, 302f, y)
        }
        touch(scroller, MotionEvent.ACTION_UP, 302f, -160f)
        advance(700)
        assertEquals(0, view.currentIndex)
        assertEquals(listOf(0, 720), lefts(view))
        assertTrue("the page scrolled: ${scroller.scrollY}", scroller.scrollY > 0)
        scroller.scrollTo(0, 0)
        idle()
        // Sideways, drifting a little up and down as fingers do: the row moves and the page stays where it is
        touch(scroller, MotionEvent.ACTION_DOWN, 600f, 40f)
        var y = 40f
        for (x in listOf(520f, 440f, 360f, 280f, 200f)) {
            advance(16)
            y += 14f
            touch(scroller, MotionEvent.ACTION_MOVE, x, y)
        }
        touch(scroller, MotionEvent.ACTION_UP, 200f, y)
        advance(700)
        assertEquals(1, view.currentIndex)
        assertEquals("the page didn't scroll under a sideways swipe", 0, scroller.scrollY)
    }

    @Test
    fun aFingerCatchesARowThatIsStillMoving() {
        val view = carousel(4, "movement" to "swipe")
        framesByTheClock()
        view.show(1)
        frames(64)
        val midway = lefts(view).first()
        assertTrue("on its way: $midway", midway < 0 && midway > -720)
        assertEquals(0, view.currentIndex)
        // A finger comes down: the row stops where it is, under the finger
        touch(view, MotionEvent.ACTION_DOWN, 300f, 30f)
        frames(160)
        assertEquals(midway, lefts(view).first())
        // Lifted without moving: the row goes to rest on the slide that is nearest
        touch(view, MotionEvent.ACTION_UP, 300f, 30f)
        frames(700)
        assertTrue(lefts(view).contains(0))
        assertEquals(if (midway < -360) 1 else 0, view.currentIndex)
    }

    @Test
    fun onARightToLeftScreenTheRowRunsTheOtherWay() {
        // An app that supports right-to-left layouts (android:supportsRtl), showing a right-to-left language
        val flags = app.applicationInfo.flags
        app.applicationInfo.flags = flags or android.content.pm.ApplicationInfo.FLAG_SUPPORTS_RTL
        try {
            rightToLeft()
        } finally {
            app.applicationInfo.flags = flags
        }
    }

    private fun rightToLeft() {
        val view = carousel(3, "slide_size" to "peek", "movement" to "swipe", rtl = true)
        val r = row(view)
        assertEquals(View.LAYOUT_DIRECTION_RTL, r.layoutDirection)
        // The first slide sits at the right edge; the gap and the edge of the next one are to its left
        val first = (0 until r.childCount).map { r.getChildAt(it) }.maxByOrNull { it.left }!!
        assertEquals(listOf(720 - 640, 720), listOf(first.left, first.right))
        val second = (0 until r.childCount).map { r.getChildAt(it) }.minByOrNull { it.left }!!
        assertEquals("an 8 dp gap, then the next slide", 80 - 16, second.right)
        // The finger moves right to bring the next slide in
        swipe(view, 100f, 500f)
        advance(700)
        assertEquals(1, view.currentIndex)
        assertEquals(720, (0 until r.childCount).map { r.getChildAt(it) }.first { it.right == 720 }.right)
    }

    @Test
    fun aScreenReaderIsToldItIsAPagerAndCanTurnThePages() {
        val view = carousel(3, "movement" to "swipe")
        animations(false)
        val r = row(view)
        val info = r.createAccessibilityNodeInfo()
        assertEquals("androidx.viewpager.widget.ViewPager", info.className.toString())
        assertTrue(info.isScrollable)
        assertEquals(3, info.collectionInfo.columnCount)
        val actions = info.actionList.map { it.id }
        assertTrue("next page is offered", AccessibilityNodeInfo.ACTION_SCROLL_FORWARD in actions)
        assertFalse("no previous page on the first", AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD in actions)
        assertTrue(r.performAccessibilityAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD, null))
        idle()
        assertEquals(1, view.currentIndex)
        assertTrue(r.performAccessibilityAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD, null))
        idle()
        assertEquals(2, view.currentIndex)
        assertFalse("the last page has no next one", r.performAccessibilityAction(AccessibilityNodeInfo.ACTION_SCROLL_FORWARD, null))
        assertTrue(r.performAccessibilityAction(AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD, null))
        idle()
        assertEquals(1, view.currentIndex)
        // Only the slide in front is in view for a screen reader; the others are outside the row
        val seen = Rect()
        val inView = (0 until r.childCount).map { r.getChildAt(it) }.filter { it.getGlobalVisibleRect(seen) && seen.width() > 0 }
        assertEquals(1, inView.size)
        assertEquals(0, inView[0].left)
    }

    @Test
    fun focusMovingIntoASlideThatIsNotInFrontBringsItThere() {
        val view = carousel(3, "slide_size" to "peek", "movement" to "swipe")
        animations(false)
        val r = row(view)
        val next = (0 until r.childCount).map { r.getChildAt(it) }.first { it.left > 0 }
        // A screen reader's focus lands on what shows of the next slide and asks for it to be on screen
        assertTrue(next.requestRectangleOnScreen(Rect(0, 0, next.width, next.height), true))
        idle()
        assertEquals(1, view.currentIndex)
        assertEquals(0, cellAt(view, 0)!!.left)
    }

    @Test
    fun aSlideTakenOutIsRemovedBetweenPassesNeverInsideOne() {
        val view = carousel(4, "movement" to "swipe")
        val r = row(view)
        val before = r.childCount
        // From inside a touch on the row itself (a slide's own close button does this)
        r.getChildAt(0).setOnTouchListener { _, _ ->
            view.removeSlide(slides[0])
            assertEquals("the row's children are untouched inside its own pass", before, r.childCount)
            false
        }
        val escaped = try {
            touch(view, MotionEvent.ACTION_DOWN, 100f, 30f)
            touch(view, MotionEvent.ACTION_UP, 100f, 30f)
            null
        } catch (t: Throwable) {
            t
        }
        assertNull(escaped)
        assertEquals(3, view.count)
        idle()
        assertEquals("the slide that was second is in front now", 0, view.currentIndex)
        assertEquals(listOf(0, 720), lefts(view))
        assertEquals(listOf(0), pages)
    }

    // ------------------------------------------------------------------------------------ a place that rotates

    private val card = message(
        container("root", heading(), text(), button(action = obj("type" to "close")), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")),
    )

    @Test
    fun aMessageThatFailsWhileTheRowIsMovingGoesAndTheOthersStay() {
        val reports = CopyOnWriteArrayList<Pair<String, SkipReason>>()
        resetModule()
        Safety.setReporter(SkipReporter { ref, reason -> reports.add(ref.messageId to reason) })
        startModule()
        val source = FakeSource()
        MessagesRuntime.source = source
        // A place that rotates four messages, each with its own session
        source.answer = { place, width ->
            PlaceContent(
                (1..4).map { RenderRequest(MessageRef("iam_r$it", 1, placeKey = place), Rig.input(card, MessageFormat.INLINE_CARD, env = Rig.env(widthPx = width))) },
                // Moved by hand in this test: no timer of its own
                CarouselSettings(false, false, 3, true, "pill", true),
            )
        }
        controller = Robolectric.buildActivity(Activity::class.java)
        val activity = controller.get()
        val root = FrameLayout(activity)
        val place = ClikgatePlaceView(activity)
        place.placeKey = "home_top"
        root.addView(place, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        activity.setContentView(root)
        controller.setup().windowFocusChanged(true)
        quiesce()
        val view = place.getChildAt(0) as CarouselView
        assertEquals(4, view.count)
        framesByTheClock()
        // The row starts to move to the second message; the third one's views are built when it gets there, and break
        var builds = 0
        Guard.faults = FaultHook { site ->
            if (site == GuardSite.CREATE_VIEW && ++builds == 1) throw IllegalStateException("injected")
        }
        val escaped = try {
            view.next()
            repeat(80) {
                advance(16)
                shadowOf(Looper.getMainLooper()).idle()
            }
            null
        } catch (t: Throwable) {
            t
        } finally {
            Guard.faults = null
        }
        assertNull("nothing escapes from the moving row", escaped)
        assertTrue("a slide's views were built while the row moved", builds >= 1)
        assertEquals("the message whose slide broke is gone, the other three stay", 3, view.count)
        assertEquals(listOf("iam_r3" to SkipReason.RENDER_FAILED), reports.toList())
        assertEquals(1, place.childCount)
        assertEquals(3, Safety.liveSessions().size)
        assertEquals(0, Guard.depth)
        // The row still works: on to the next message
        val at = view.currentIndex
        view.next()
        repeat(80) { advance(16) }
        assertEquals((at + 1) % 3, view.currentIndex)
    }

    // ------------------------------------------------------------------------------------ slide sizes (L5, L49)

    /** Each cell on the row, left to right: its left edge and the slide it shows. */
    private fun shown(view: CarouselView): List<Pair<Int, String?>> = row(view).let { r ->
        (0 until r.childCount).map { r.getChildAt(it) }.sortedBy { it.left }.map { it.left to ((it as ViewGroup).getChildAt(0) as MessageSurfaceView).frame.slideId }
    }

    @Test
    fun aCentredRowCentresTheSlideInFrontWithANeighbourOnEachSide() {
        // On a 360 dp place at two pixels a dp: slides 296 dp wide and 8 dp apart, the one in front 32 dp from each edge
        val view = carousel(3, "slide_size" to "centered_peek", "movement" to "swipe")
        assertEquals(592, row(view).getChildAt(0).width)
        // L49, loop off: nothing before the first slide, the next one 8 dp after it
        assertEquals(listOf(64 to "s0", 672 to "s1"), shown(view))
        swipe(view, 600f, 100f)
        advance(700)
        assertEquals(1, view.currentIndex)
        assertEquals(listOf(-544 to "s0", 64 to "s1", 672 to "s2"), shown(view))
        swipe(view, 600f, 100f)
        advance(700)
        assertEquals(listOf(-544 to "s1", 64 to "s2"), shown(view))
        // Past the last slide of a row that doesn't loop: it stays, the drag is the screen's
        swipe(view, 600f, 100f)
        advance(700)
        assertEquals(2, view.currentIndex)
        assertEquals(listOf(-544 to "s1", 64 to "s2"), shown(view))
        assertEquals(listOf(1, 2), pages)
    }

    @Test
    fun aSlowDragOnACentredRowSettlesWithTheNearestSlideCentred() {
        val view = carousel(3, "slide_size" to "centered_peek", "movement" to "swipe")
        // Less than half a pitch (304 px), slowly: back, centred
        touch(view, MotionEvent.ACTION_DOWN, 600f, 30f)
        for (x in listOf(560f, 520f, 480f, 440f, 400f)) {
            advance(120)
            touch(view, MotionEvent.ACTION_MOVE, x, 30f)
        }
        advance(400)
        touch(view, MotionEvent.ACTION_MOVE, 400f, 30f)
        advance(400)
        touch(view, MotionEvent.ACTION_UP, 400f, 30f)
        advance(700)
        assertEquals(0, view.currentIndex)
        assertEquals(listOf(64 to "s0", 672 to "s1"), shown(view))
        // More than half, as slowly: the next one, centred
        touch(view, MotionEvent.ACTION_DOWN, 700f, 30f)
        for (x in listOf(620f, 540f, 460f, 380f, 300f)) {
            advance(120)
            touch(view, MotionEvent.ACTION_MOVE, x, 30f)
        }
        advance(400)
        touch(view, MotionEvent.ACTION_MOVE, 300f, 30f)
        advance(400)
        touch(view, MotionEvent.ACTION_UP, 300f, 30f)
        advance(700)
        assertEquals(1, view.currentIndex)
        assertEquals(64, shown(view).single { it.second == "s1" }.first)
    }

    @Test
    fun aLoopingRowShowsTheWrappedNeighbourAndMovesOnToIt() {
        val view = carousel(3, "slide_size" to "centered_peek", "movement" to "swipe", "loop" to true)
        // L49: on the first slide the last one shows before it
        assertEquals(listOf(-544 to "s2", 64 to "s0", 672 to "s1"), shown(view))
        // Back from the first slide: the last one comes in from the start side
        swipe(view, 100f, 600f)
        advance(700)
        assertEquals(2, view.currentIndex)
        assertEquals(listOf(-544 to "s1", 64 to "s2", 672 to "s0"), shown(view))
        // On from the last: forward to the first, never back across the row
        framesByTheClock()
        view.next()
        frames(96)
        val midway = shown(view)
        val last = midway.single { it.second == "s2" }.first
        assertTrue("on its way forward: $midway", last < 64 && last > 64 - 608)
        assertTrue("the first slide comes in after the last: $midway", midway.any { it.second == "s0" && it.first > last })
        frames(700)
        assertEquals(0, view.currentIndex)
        assertEquals(listOf(-544 to "s2", 64 to "s0", 672 to "s1"), shown(view))
        assertEquals(listOf(2, 0), pages)
    }

    @Test
    fun aLoopingPeekRowShowsTheFirstSlideAfterTheLast() {
        val view = carousel(3, "slide_size" to "peek", "movement" to "swipe", "loop" to true)
        // Peek shows no neighbour at the start: nothing before the first slide, even when it loops
        assertEquals(listOf(0 to "s0", 656 to "s1"), shown(view).filter { it.first > -640 })
        animations(false)
        view.show(2)
        idle()
        assertEquals(listOf(-656 to "s1", 0 to "s2", 656 to "s0"), shown(view))
        // On from the last: the first, from the end side
        animations(true)
        swipe(view, 600f, 100f)
        advance(700)
        assertEquals(0, view.currentIndex)
        assertEquals(0, shown(view).single { it.second == "s0" }.first)
    }

    @Test
    fun aCentredRowOnARightToLeftScreenIsMirrored() {
        val flags = app.applicationInfo.flags
        app.applicationInfo.flags = flags or android.content.pm.ApplicationInfo.FLAG_SUPPORTS_RTL
        try {
            val view = carousel(3, "slide_size" to "centered_peek", "movement" to "swipe", "loop" to true, rtl = true)
            // The next slide on the left, the wrapped last one on the right
            assertEquals(listOf(-544 to "s1", 64 to "s0", 672 to "s2"), shown(view))
            // The finger moves right to bring the next slide in
            swipe(view, 100f, 600f)
            advance(700)
            assertEquals(1, view.currentIndex)
            assertEquals(listOf(-544 to "s2", 64 to "s1", 672 to "s0"), shown(view))
            // And left, twice, back past the first slide to the last
            swipe(view, 600f, 100f)
            advance(700)
            swipe(view, 600f, 100f)
            advance(700)
            assertEquals(2, view.currentIndex)
            assertEquals(listOf(-544 to "s0", 64 to "s2", 672 to "s1"), shown(view))
        } finally {
            app.applicationInfo.flags = flags
        }
    }
}
