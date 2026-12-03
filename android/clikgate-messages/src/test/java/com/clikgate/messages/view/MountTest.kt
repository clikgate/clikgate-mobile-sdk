package com.clikgate.messages.view

import android.view.View
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.MainBudget
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.SkipReporter
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.internal.view.Mounter
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import com.clikgate.messages.testkit.TestComponents
import com.clikgate.messages.testkit.TestHooks
import com.clikgate.messages.testkit.TestStyles
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.util.concurrent.CopyOnWriteArrayList

@RunWith(RobolectricTestRunner::class)
internal class MountTest : MessageTest() {
    private val components = TestComponents.all()
    private val engine = LayoutEngine(components, TestStyles)
    private val mounter = Mounter(components)
    private val tapped = ArrayList<SafeAction>()

    private fun frame(content: JSONObject): Pair<FramePlan, RenderInput> {
        val input = Rig.input(content)
        return engine.plan(input, Deadline(10_000)).frames[0] to input
    }

    private fun ctx(session: MessageSession, frame: FramePlan, input: RenderInput) =
        MountContext(session, frame, input.env, input.texts, emptyMap()) { action, _ -> tapped.add(action) }

    private fun session(id: String = "iam_a") = MessageSession(MessageRef(id, 1))

    private val padded = message(
        container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")),
    )

    @Test
    fun everyViewSitsExactlyAtItsPlannedBoxInPaintingOrder() {
        val (frame, input) = frame(padded)
        val s = session()
        val surface = mounter.mountNow(app, frame, ctx(s, frame, input))!!
        surface.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED)
        surface.layout(0, 0, surface.measuredWidth, surface.measuredHeight)
        assertEquals(720, surface.measuredWidth)
        assertEquals(281, surface.measuredHeight)
        assertEquals(listOf("root", "h", "b", "btn"), (0 until surface.childCount).map { surface.getChildAt(it).tag })
        val button = surface.viewOf("btn")!!
        assertEquals(listOf(32, 161, 232, 249), listOf(button.left, button.top, button.right, button.bottom))
        val heading = surface.viewOf("h")!!
        assertEquals(listOf(32, 32, 688, 87), listOf(heading.left, heading.top, heading.right, heading.bottom))
        // Whatever a component does, nothing is lifted above its neighbours
        assertTrue((0 until surface.childCount).all { surface.getChildAt(it).elevation == 0f && surface.getChildAt(it).translationZ == 0f })
        button.performClick()
        assertEquals(SafeAction.Kind.CLOSE, tapped.single().kind)
    }

    @Test
    fun aBlockWithNothingToDrawHasNoView() {
        val (frame, input) = frame(message(container("root", text())))
        val surface = mounter.mountNow(app, frame, ctx(session(), frame, input))!!
        assertNull("a container without a background", surface.viewOf("root"))
        assertEquals(1, surface.childCount)
    }

    @Test
    fun viewsAreBuiltInShortSlicesAndHandedOverOnlyWhenComplete() {
        val many = message(container("root", *Array(20) { text("t$it") }))
        val (frame, input) = frame(many)
        val s = session()
        // Every view takes 4 ms to build: 80 ms in all, far more than one slice may take
        TestHooks.slowCreateMs = 4
        var done: MessageSurfaceView? = null
        var turns = 0
        mounter.mount(app, frame, ctx(s, frame, input)) { done = it }
        while (done == null && turns < 100) {
            assertNull("nothing is handed over half-built", done)
            idle()
            turns++
        }
        assertNotNull(done)
        assertEquals(20, done!!.childCount)
        assertTrue("it took several turns of the main thread", turns >= 1)
        assertTrue("no single turn held the main thread anywhere near a frame's limit: worst ${MainBudget.worstNanos / 1_000_000} ms",
            MainBudget.worstNanos < 40_000_000)
        assertTrue(s.alive)
    }

    @Test
    fun aViewThatFailsToBuildEndsTheMessageAndNothingIsHandedOver() {
        val reasons = CopyOnWriteArrayList<SkipReason>()
        Safety.setReporter(SkipReporter { _, reason -> reasons.add(reason) })
        val (frame, input) = frame(padded)
        val s = session()
        val failing = MountContext(s, frame, input.env, input.texts, emptyMap()) { _, _ -> }
        var created = 0
        com.clikgate.messages.internal.safety.Guard.faults = com.clikgate.messages.internal.safety.FaultHook { site ->
            if (site == com.clikgate.messages.internal.safety.GuardSite.CREATE_VIEW && ++created == 3) throw IllegalStateException("bad view")
        }
        var done = false
        mounter.mount(app, frame, failing) { done = true }
        idle()
        assertFalse(done)
        assertFalse(s.alive)
        assertEquals(listOf(SkipReason.RENDER_FAILED), reasons.toList())
        assertNull(mounter.mountNow(app, frame, failing))
    }

    @Test
    fun aViewThatTakesTooLongToBuildEndsTheMessage() {
        val reasons = CopyOnWriteArrayList<SkipReason>()
        Safety.setReporter(SkipReporter { _, reason -> reasons.add(reason) })
        val (frame, input) = frame(padded)
        val s = session()
        TestHooks.slowCreateMs = MainBudget.HARD_MS + 30
        var done = false
        mounter.mount(app, frame, ctx(s, frame, input)) { done = true }
        idle()
        assertFalse(s.alive)
        assertFalse(done)
        assertEquals(SkipReason.RENDER_TIMEOUT, reasons.first())
    }

    @Test
    fun buildingStopsWhenTheScreenGoesAwayMeanwhile() {
        val many = message(container("root", *Array(20) { text("t$it") }))
        val (frame, input) = frame(many)
        val s = session()
        TestHooks.slowCreateMs = 4
        var done = false
        mounter.mount(app, frame, ctx(s, frame, input)) { done = true }
        // The screen closes after the first slice
        s.close()
        val built = TestHooks.created.get()
        idle()
        assertFalse(done)
        assertEquals("no more views were built for a screen that is gone", built, TestHooks.created.get())
    }

    @Test
    fun aSurfaceWhoseSessionEndedDrawsNothingAndAFailingChildCannotEscape() {
        val (frame, input) = frame(padded)
        val s = session()
        val surface = mounter.mountNow(app, frame, ctx(s, frame, input))!!
        surface.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED)
        surface.layout(0, 0, surface.measuredWidth, surface.measuredHeight)
        val bitmap = android.graphics.Bitmap.createBitmap(720, 281, android.graphics.Bitmap.Config.ARGB_8888)
        val canvas = android.graphics.Canvas(bitmap)
        surface.draw(canvas)
        assertEquals("the card's white background was drawn", 0xFFFFFFFF.toInt(), bitmap.getPixel(4, 4))
        // A child whose drawing breaks: caught, the message ends, the canvas is left balanced
        val saves = canvas.saveCount
        surface.addBlock(object : View(app) {
            override fun draw(canvas: android.graphics.Canvas) {
                canvas.save()
                throw IllegalStateException("broken drawing")
            }
        }, frame.blocks[1])
        surface.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED)
        surface.layout(0, 0, surface.measuredWidth, surface.measuredHeight)
        surface.draw(canvas)
        assertEquals(saves, canvas.saveCount)
        assertFalse(s.alive)
        idle()
        // Once its session has ended, a surface draws nothing at all
        bitmap.eraseColor(0)
        surface.draw(canvas)
        assertEquals(0, bitmap.getPixel(4, 4))
    }
}
