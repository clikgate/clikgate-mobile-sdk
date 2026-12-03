package com.clikgate.messages.features

import android.view.View
import android.view.ViewGroup
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts.block
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import java.time.Instant
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * L40: a countdown that hides at its end, reaching its end while its message is up. The countdown and its gap go
 * and the message is drawn again as the same showing, in its place or over the screen: it stays up, no second view
 * is counted, nothing is dismissed and nothing is reported.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class CountdownEndTest : FeatureTest() {
    /** A card whose countdown ends [inMs] from now and hides then. */
    private fun design(inMs: Long) = message(
        container(
            "root", heading(), block("countdown", "cd", "to" to Instant.ofEpochMilli(now + inMs).toString()), text(),
            style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF"),
        ),
    )

    private fun frame(): OverlayFrameView? {
        val c = content()
        return (0 until c.childCount).map { c.getChildAt(it) }.filterIsInstance<OverlayFrameView>().lastOrNull()
    }

    private fun <T : View> find(v: View, type: Class<T>): T? {
        if (type.isInstance(v)) return type.cast(v)
        if (v is ViewGroup) for (i in 0 until v.childCount) find(v.getChildAt(i), type)?.let { return it }
        return null
    }

    private fun drawn(f: OverlayFrameView): MessageSurfaceView = find(f, MessageSurfaceView::class.java)!!

    private fun has(s: MessageSurfaceView, id: String) = s.frame.blocks.any { it.block.id == id }

    private fun y(s: MessageSurfaceView, id: String) = s.frame.blocks.first { it.block.id == id }.y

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

    private fun counted(messageId: String) {
        assertEquals("one view", 1, eventsMade("inapp_view").count { it.getString("message_id") == messageId })
        assertEquals("nothing dismissed", 0, eventsMade("inapp_dismiss").size)
        assertEquals("nothing reported", 0, eventsMade("inapp_render_skipped").size)
    }

    @Test
    fun aCardWhoseCountdownEndsIsDrawnAgainWithoutItAsTheSameShowing() {
        backend.publish(entry(id(1), "inline_card", design(20_000), "home_top"))
        start()
        awaitMessage()
        val first = surface()
        assertTrue("the countdown is up", has(first, "cd"))
        watch(1_500)
        assertEquals(1, eventsMade("inapp_view").size)
        watch(20_000)
        await(what = "the card without its countdown") { place.childCount == 1 && surface() !== first }
        idle()
        val after = surface()
        assertTrue("the countdown went", !has(after, "cd"))
        assertTrue("and its gap: the text moved up", y(after, "b") < y(first, "b"))
        assertEquals("the card stays", View.VISIBLE, place.visibility)
        watch(1_500)
        assertTrue("drawn once more, not again and again", surface() === after)
        counted(id(1))
    }

    @Test
    fun aDialogWhoseCountdownEndsIsDrawnAgainWithoutItAsTheSameShowing() {
        backend.publish(entry(id(2), "dialog", design(20_000), null, "trigger" to obj("type" to "app_open")))
        start()
        await(15_000, "the dialog") { frame() != null && MessagesRuntime.overlayShowing }
        idle()
        val first = frame()!!
        assertTrue(has(drawn(first), "cd"))
        watch(1_500)
        assertEquals(1, eventsMade("inapp_view").size)
        watch(20_000)
        await(what = "the dialog without its countdown") { frame().let { it != null && it !== first } }
        idle()
        val after = frame()
        assertNotNull("the dialog stays", after)
        assertTrue(MessagesRuntime.overlayShowing)
        assertTrue("the countdown went", !has(drawn(after!!), "cd"))
        assertTrue("and its gap", y(drawn(after), "b") < y(drawn(first), "b"))
        watch(1_500)
        assertTrue(frame() === after)
        counted(id(2))
    }

    @Test
    fun aCountdownThatShowsZeroAtItsEndKeepsTheMessageAsItIs() {
        val zero = design(5_000)
        zero.getJSONObject("root").getJSONArray("children").getJSONObject(1).put("on_end", "show_zero")
        backend.publish(entry(id(1), "inline_card", zero, "home_top"))
        start()
        awaitMessage()
        val first = surface()
        watch(8_000)
        assertTrue("the same drawing: nothing to lay out again", surface() === first)
        counted(id(1))
    }
}
