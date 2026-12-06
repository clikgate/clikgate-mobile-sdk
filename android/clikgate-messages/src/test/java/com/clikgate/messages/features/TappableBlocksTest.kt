package com.clikgate.messages.features

import android.app.Activity
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.layout.LayoutParser
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.SkipReporter
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.block
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicReference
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

/**
 * Blocks that take a tap without being buttons: which layouts are read, where a touch lands, what a screen reader
 * is told, and what becomes of a tap that may not be opened. The taps are real touches given to the message's views.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class TappableBlocksTest : MessageTest() {
    private val tapped = CopyOnWriteArrayList<String>()
    private val reports = CopyOnWriteArrayList<String>()
    private val kyc = obj("type" to "custom", "key" to "open_kyc")
    private val policy = ActionPolicy(customKeys = setOf("open_kyc"))
    private var session: MessageSession? = null

    private fun JSONObject.tap(action: JSONObject = kyc, label: String? = "alt"): JSONObject = apply {
        put("tap_action", action)
        if (label != null) put("tap_label", label)
    }

    /** A tappable box 20 by 16 units that draws nothing, and under it (no gap) a heading and a text. */
    private fun small() = container("small", block("spacer", "sp"), style = obj("width" to 20)).tap()
    private fun layout(vararg more: JSONObject, first: JSONObject = small()) =
        message(container("root", first, heading(), text(), *more, style = obj("padding" to 16, "background" to "#FFFFFF")))

    /** [content] prepared and built as a phone does it, laid out; null when the message was refused. */
    private fun mounted(content: JSONObject): MessageSurfaceView? {
        startModule()
        Safety.setReporter(object : SkipReporter {
            override fun renderSkipped(ref: MessageRef, reason: SkipReason) { reports.add(reason.code) }
            override fun renderSkipped(ref: MessageRef, reason: SkipReason, detail: String?) { reports.add(reason.code + (detail?.let { "/$it" } ?: "")) }
        })
        val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
        val s = MessageSession(MessageRef(Layouts.MESSAGE_ID, 1))
        session = s
        val out = AtomicReference<MessageSurfaceView>()
        MessagesRuntime.pipeline.prepare(s, Rig.input(content, MessageFormat.INLINE_CARD, policy = policy)) { prepared ->
            val frame = prepared.plan.frames[0]
            val ctx = MountContext(s, frame, prepared.input.env, prepared.input.texts, prepared.bitmaps) { _, block -> tapped.add(block?.block?.id ?: "whole") }
            out.set(MessagesRuntime.mounter.mountNow(activity, frame, ctx))
        }
        await(what = "the message, or its refusal") { out.get() != null || !s.alive }
        val surface = out.get() ?: return null
        // On a screen, as a place holds it: a tap is carried out by the window the view is in
        (activity.findViewById(android.R.id.content) as android.view.ViewGroup).addView(surface)
        idle()
        return surface
    }

    private fun touch(surface: MessageSurfaceView, x: Float, y: Float, up: Boolean = true) {
        val t = SystemClock.uptimeMillis()
        val down = MotionEvent.obtain(t, t, MotionEvent.ACTION_DOWN, x, y, 0)
        surface.dispatchTouchEvent(down)
        down.recycle()
        if (up) lift(surface, x, y)
    }

    private fun lift(surface: MessageSurfaceView, x: Float, y: Float) {
        val t = SystemClock.uptimeMillis()
        val event = MotionEvent.obtain(t, t + 40, MotionEvent.ACTION_UP, x, y, 0)
        surface.dispatchTouchEvent(event)
        event.recycle()
        idle()
        advance(200)
    }

    private fun refusal(content: JSONObject): SkipReason? = try {
        LayoutParser.parse(MessageFormat.INLINE_CARD, content)
        null
    } catch (e: Refused) {
        e.reason
    }

    @Test
    fun anyBlockCanTakeATapAndIsAButtonWithItsNameForAScreenReader() {
        val surface = mounted(layout(first = small(), more = arrayOf(container("card", text("t2")).tap(label = "button"))))!!
        // A box that draws nothing still has a view, to take its tap
        val box = surface.viewOf("small")!!
        assertTrue(box.isClickable && box.isFocusable)
        assertEquals("A wallet", box.contentDescription)
        assertEquals("android.widget.Button", box.accessibilityClassName)
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_YES, box.importantForAccessibility)
        val card = surface.viewOf("card")!!
        assertEquals("Fund now", card.contentDescription)
        assertEquals("android.widget.Button", card.accessibilityClassName)
        // What is inside a tappable box is that box for a screen reader; what is outside is read as ever
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO, surface.viewOf("t2")!!.importantForAccessibility)
        assertFalse(surface.viewOf("h")!!.importantForAccessibility == View.IMPORTANT_FOR_ACCESSIBILITY_NO)
        assertFalse(surface.viewOf("h")!!.isClickable)
        // A touch on the words inside the box is the box's tap
        val words = surface.viewOf("t2")!!
        touch(surface, (words.left + words.right) / 2f, (words.top + words.bottom) / 2f)
        assertEquals(listOf("card"), tapped.toList())
        assertTrue(reports.isEmpty())
    }

    @Test
    fun aSmallTappableBlockTakesTouchesAroundItAndNeverOneThatLandedOnAnother() {
        val surface = mounted(layout(first = small(), more = arrayOf()).also {
            it.getJSONObject("root").getJSONArray("children").getJSONObject(1).tap(obj("type" to "close"), "heading")
        })!!
        val box = surface.viewOf("small")!!
        assertTrue("smaller than a finger: ${box.width} x ${box.height}", box.width < 96 && box.height < 96)
        val midY = (box.top + box.bottom) / 2f
        // 20 pixels to its right: still its own (the area is 48 dp across, around its middle)
        touch(surface, box.right + 20f, midY)
        assertEquals(listOf("small"), tapped.toList())
        // Beyond the area: nobody's
        touch(surface, box.right + 40f, box.top - 30f)
        assertEquals(1, tapped.size)
        // Above it, inside the area
        touch(surface, box.left + 5f, box.top - 20f)
        assertEquals(listOf("small", "small"), tapped.toList())
        // The area never reaches outside the message
        touch(surface, -2f, midY)
        assertEquals(2, tapped.size)
        // Just under it lies the heading, tappable too: a finger on the heading is the heading's, however near the box
        val h = surface.viewOf("h")!!
        assertEquals("the heading starts where the box ends", box.bottom, h.top)
        touch(surface, box.left + 10f, h.top + 4f)
        assertEquals(listOf("small", "small", "h"), tapped.toList())
    }

    @Test
    fun aTappableBlockDimsWithWhatIsInsideItWhileAFingerIsOnIt() {
        val surface = mounted(layout(container("card", text("t2"), style = obj("background" to "#EEEEEE", "padding" to 12)).tap()))!!
        val card = surface.viewOf("card")!!
        val words = surface.viewOf("t2")!!
        val outside = surface.viewOf("h")!!
        val x = card.left + 4f
        val y = card.top + 4f
        touch(surface, x, y, up = false)
        assertEquals(0.6f, card.alpha, 0.001f)
        assertEquals(0.6f, words.alpha, 0.001f)
        assertEquals(1f, outside.alpha, 0.001f)
        lift(surface, x, y)
        assertEquals(1f, card.alpha, 0.001f)
        assertEquals(1f, words.alpha, 0.001f)
        assertEquals(listOf("card"), tapped.toList())
    }

    @Test
    fun aTapThatMayNotBeOpenedLeavesOnlyThatBlockUntappableAndIsReported() {
        // "open_loans" is not an action this app registered
        val bad = obj("type" to "custom", "key" to "open_loans")
        val content = layout(first = small()).also { it.getJSONObject("root").getJSONArray("children").getJSONObject(1).tap(bad, "heading") }
        val surface = mounted(content)
        assertNotNull("the message is still shown", surface)
        val h = surface!!.viewOf("h")!!
        assertFalse(h.isClickable)
        assertFalse(h.hasOnClickListeners())
        assertEquals(listOf("action_unavailable/tap:h"), reports.toList())
        assertTrue(session!!.alive)
        touch(surface, (h.left + h.right) / 2f, (h.top + h.bottom) / 2f)
        assertTrue(tapped.isEmpty())
        // The other tappable block works as ever
        val box = surface.viewOf("small")!!
        touch(surface, (box.left + box.right) / 2f, (box.top + box.bottom) / 2f)
        assertEquals(listOf("small"), tapped.toList())
    }

    @Test
    fun aButtonThatMayNotBeOpenedStillStopsTheWholeMessage() {
        val content = message(container("root", heading(), button(action = obj("type" to "custom", "key" to "open_loans"))))
        assertNull(mounted(content))
        assertEquals(listOf("action_unavailable"), reports.toList())
    }

    @Test
    fun everyTapHasOneClearMeaning() {
        fun root(vararg children: JSONObject) = message(container("root", *children))
        assertNull(refusal(root(heading().tap(), text().tap(), button("b1"), button("b2"))))
        assertEquals("five things that take a tap", SkipReason.LIMIT_EXCEEDED, refusal(root(heading().tap(), text().tap(), text("t2").tap(), button("b1"), button("b2"))))
        assertEquals("five tappable blocks", SkipReason.LIMIT_EXCEEDED, refusal(root(heading().tap(), text().tap(), text("t2").tap(), text("t3").tap(), text("t4").tap())))
        assertEquals("a tappable block inside another", SkipReason.INVALID_LAYOUT, refusal(root(container("card", heading().tap()).tap())))
        assertEquals("a button inside a tappable box", SkipReason.INVALID_LAYOUT, refusal(root(container("card", button()).tap())))
        assertEquals("deeper down too", SkipReason.INVALID_LAYOUT, refusal(root(container("card", container("inner", button())).tap())))
        assertEquals("no name for a screen reader", SkipReason.UNKNOWN_FIELD, refusal(root(heading().tap(label = null))))
        assertEquals("a name without a tap", SkipReason.INVALID_LAYOUT, refusal(root(heading().put("tap_label", "alt"))))
        assertEquals("a tap that isn't an action", SkipReason.INVALID_LAYOUT, refusal(root(heading().put("tap_action", "close").put("tap_label", "alt"))))
        assertEquals("a button has its action, nothing else", SkipReason.UNKNOWN_FIELD, refusal(root(button().tap())))
        assertEquals("a message that opens as a whole has no tappable block", SkipReason.INVALID_LAYOUT, refusal(root(heading().tap()).put("tap_action", kyc)))
        // The root itself may be the tappable box, with nothing tappable inside
        assertNull(refusal(message(container("root", heading(), text()).tap())))
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(message(container("root", heading(), button()).tap())))
    }

    @Test
    fun aLayoutWithoutTappableBlocksIsBuiltAsBefore() {
        val surface = mounted(message(container("root", heading(), text(), button(), style = obj("padding" to 16))))!!
        assertFalse(surface.viewOf("h")!!.isClickable)
        assertFalse(surface.viewOf("b")!!.isClickable)
        val btn = surface.viewOf("btn")!!
        assertTrue(btn.isClickable)
        // A touch on the words is nobody's; one on the button is the button's, and nothing dims
        touch(surface, surface.viewOf("h")!!.left + 4f, surface.viewOf("h")!!.top + 4f)
        assertTrue(tapped.isEmpty())
        touch(surface, (btn.left + btn.right) / 2f, (btn.top + btn.bottom) / 2f, up = false)
        assertEquals(1f, btn.alpha, 0.001f)
        lift(surface, (btn.left + btn.right) / 2f, (btn.top + btn.bottom) / 2f)
        assertEquals(listOf("btn"), tapped.toList())
        assertTrue(reports.isEmpty())
    }
}
