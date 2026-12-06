package com.clikgate.messages.layout

import com.clikgate.messages.internal.layout.Block
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.LayoutParser
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MessagePlan
import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.Rig
import com.clikgate.messages.testkit.TestComponents
import com.clikgate.messages.testkit.TestHooks
import com.clikgate.messages.testkit.TestStyles
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * Taps on any block, as layout version 2 writes them (`tap: {action, label, press_effect}`): a tap this version
 * can't read or do leaves only that block without its tap, never the message.
 */
@RunWith(RobolectricTestRunner::class)
internal class TapWireTest {
    private val engine = LayoutEngine(TestComponents.all(), TestStyles)
    private val close = obj("type" to "close")

    @Before
    fun reset() = TestHooks.reset()

    private fun v2(root: JSONObject, vararg extra: Pair<String, Any?>) = message(root, "custom", *extra).put("schema_version", 2)

    private fun tappable(block: JSONObject, action: JSONObject = close, vararg extra: Pair<String, Any?>): JSONObject =
        block.put("tap", obj("action" to action, "label" to "heading", *extra))

    private fun plan(content: JSONObject, policy: ActionPolicy = ActionPolicy()): MessagePlan =
        engine.plan(Rig.input(content, MessageFormat.INLINE_CARD, policy = policy), Deadline(10_000))

    private fun find(b: Block, id: String): Block? = if (b.id == id) b else b.children.firstNotNullOfOrNull { find(it, id) }

    @Test
    fun aBlockWithATapTakesItAndAnswersToAnAreaAFingerCanHit() {
        val frame = plan(v2(container("root", heading(), tappable(text("b"))))).frames[0]
        assertTrue(frame.actions.containsKey("b"))
        val area = frame.hitAreas.single()
        assertEquals("b", area.id)
        val density = 2.0
        assertTrue("at least 44 dp each way", area.w * frame.pxPerUnit / density >= 44 - 1e-6 && area.h * frame.pxPerUnit / density >= 44 - 1e-6)
        val parsed = LayoutParser.parse(MessageFormat.INLINE_CARD, v2(container("root", tappable(text("b")))))
        val b = find(parsed.frames[0].root, "b")!!
        assertTrue(b.tapResolved && b.pressEffect && !b.tapIgnored)
        assertEquals("heading", b.tapLabelId)
    }

    @Test
    fun aTapWithoutAPressEffectIsStillATap() {
        val parsed = LayoutParser.parse(MessageFormat.INLINE_CARD, v2(container("root", tappable(text("b"), close, "press_effect" to "none"))))
        val b = find(parsed.frames[0].root, "b")!!
        assertTrue(b.tapResolved)
        assertFalse(b.pressEffect)
    }

    @Test
    fun aTapThisVersionCantReadLeavesOnlyThatBlockWithoutIt() {
        val odd = listOf(
            text("b").put("tap", obj("action" to close, "label" to "heading", "haptics" to true)),
            text("b").put("tap", obj("action" to close)),
            text("b").put("tap", obj("action" to close, "label" to "heading", "press_effect" to "bounce")),
            text("b").put("tap", "close"),
        )
        for (block in odd) {
            val content = v2(container("root", heading(), block))
            val b = find(LayoutParser.parse(MessageFormat.INLINE_CARD, content).frames[0].root, "b")!!
            assertTrue("$block", b.tapIgnored && !b.tapResolved)
            val frame = plan(content).frames[0]
            assertFalse("$block", frame.actions.containsKey("b"))
            assertTrue(frame.hitAreas.isEmpty())
        }
    }

    @Test
    fun aKindOfActionThisVersionDoesntKnowLeavesTheBlockUntappableAndTheMessageShown() {
        val frame = plan(v2(container("root", heading(), tappable(text("b"), obj("type" to "teleport"))))).frames[0]
        assertFalse(frame.actions.containsKey("b"))
        assertEquals(SkipReason.UNKNOWN_ACTION, frame.untappable["b"])
    }

    @Test
    fun aTapOnTheWholeMessageIsNamedByItsLabel() {
        val frame = plan(v2(container("root", heading(), text()), "tap_action" to close, "tap_label" to "body")).frames[0]
        assertEquals("body", frame.tapLabel)
        val unknown = plan(v2(container("root", heading(), text()), "tap_action" to obj("type" to "teleport"), "tap_label" to "body")).frames[0]
        assertNull("a whole-message tap that can't be done is left out", unknown.tapAction)
        assertEquals(SkipReason.UNKNOWN_ACTION, unknown.untappable[LayoutEngine.WHOLE])
    }

    @Test
    fun aFrameKeepsFourTapsAtMostTheFirstFour() {
        val rows = Array(5) { tappable(text("t$it")) }
        val frame = plan(v2(container("root", *rows, style = obj("spacing" to 8)))).frames[0]
        assertEquals(listOf("t0", "t1", "t2", "t3"), frame.hitAreas.map { it.id })
        assertEquals(listOf("t4"), frame.tapDropped)
        assertFalse(frame.actions.containsKey("t4"))
    }

    @Test
    fun ofTwoTapsOneInsideTheOtherTheInnerOneWins() {
        val inner = tappable(text("b"))
        val outer = tappable(container("c", heading(), inner))
        val frame = plan(v2(container("root", outer))).frames[0]
        assertEquals(listOf("b"), frame.hitAreas.map { it.id })
        assertEquals(listOf("c"), frame.tapDropped)
    }

    @Test
    fun noTwoAreasOverlap() {
        val frame = plan(v2(container("root", tappable(text("t0")), tappable(text("t1"))))).frames[0]
        val (a, b) = frame.hitAreas
        val shared = minOf(a.y + a.h, b.y + b.h) - maxOf(a.y, b.y)
        assertTrue("they meet at most: $shared", shared <= 0.01)
    }
}
