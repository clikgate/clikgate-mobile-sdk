package com.clikgate.messages.layout

import com.clikgate.messages.internal.blocks.Blocks
import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.ImageSource
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MessagePlan
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.theme.AppTheme
import com.clikgate.messages.internal.theme.Styles
import com.clikgate.messages.testkit.Layouts.block
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.MessageTest
import java.io.File
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Layout rules the shared suite has no design for, with the boxes the reference engine gives for them (half an em a
 * character, on the 360-unit frame).
 */
@RunWith(RobolectricTestRunner::class)
@Config(shadows = [HalfEmPaint::class])
internal class LayoutRulesTest : MessageTest() {
    private fun plan(content: JSONObject, texts: Map<String, String>, images: Map<String, Pair<Float, Float>> = emptyMap()): MessagePlan {
        val components = BlockComponents()
        Blocks.registerInto(components)
        val sources = images.mapValues { (_, size) -> ImageSource(File("unused"), "0".repeat(64), size.first, size.second) }
        val env = RenderEnvironment(360, 1f, 1.0, 1.0, false, false, 1_767_225_600_000L, emptySet())
        return LayoutEngine(components, Styles { AppTheme() })
            .plan(RenderInput(MessageFormat.INLINE_CARD, content, texts, sources, ActionPolicy(), env), Deadline(10_000))
    }

    private fun box(plan: MessagePlan, id: String): List<Double> = plan.frames[0].blocks.first { it.block.id == id }.let { listOf(it.x, it.y, it.w, it.h) }

    @Test
    fun aWidthOrHeightOfZeroOnAnImageAnIconOrADividerCountsAsNotSet() {
        val root = container(
            "root",
            block("image", "img", "asset_id" to "ias_01JFIXTUREWIDE000000000000", "alt" to "alt", "style" to obj("width" to 200, "height" to 0)),
            block("icon", "ic", "name" to "bell", "style" to obj("width" to 0, "height" to 0)),
            block("divider", "line", "style" to obj("height" to 0)),
            container("row", block("divider", "bar", "style" to obj("width" to 0)), block("text", "t", "text" to "t"), direction = "horizontal"),
        )
        val plan = plan(message(root), mapOf("t" to "Hello", "alt" to "A picture"), mapOf("ias_01JFIXTUREWIDE000000000000" to (1080f to 540f)))
        // L35: an image's height of 0 is its aspect's height
        assertEquals(listOf(0.0, 0.0, 200.0, 100.0), box(plan, "img"))
        // L36: an icon's width and height of 0 are its size
        assertEquals(listOf(0.0, 100.0, 24.0, 24.0), box(plan, "ic"))
        // L37: a divider's height of 0 is 1, and its width of 0 in a row is 1
        assertEquals(listOf(0.0, 124.0, 360.0, 1.0), box(plan, "line"))
        assertEquals(listOf(0.0, 125.0, 1.0, 21.0), box(plan, "bar"))
        assertEquals(listOf(1.0, 125.0, 359.0, 21.0), box(plan, "t"))
        assertEquals(146.0, plan.frames[0].heightUnits, 0.002)
    }

    @Test
    fun aLabelReportsTheAlignmentOfL18AndIsDrawnCentredUnlessItSetsItsOwn() {
        val root = container(
            "root",
            block("button", "go", "text" to "go", "action" to obj("type" to "close")),
            block("badge", "tag", "text" to "tag", "style" to obj("text_align" to "end")),
            container("row", block("button", "ok", "text" to "ok", "action" to obj("type" to "close")), direction = "horizontal", style = obj("align" to "end")),
        )
        val plan = plan(message(root), mapOf("go" to "Go", "tag" to "New", "ok" to "OK"))
        val go = plan.frames[0].blocks.first { it.block.id == "go" }
        val tag = plan.frames[0].blocks.first { it.block.id == "tag" }
        val ok = plan.frames[0].blocks.first { it.block.id == "ok" }
        assertEquals("start", Blocks.textAlign(go, false).name.lowercase())
        assertEquals("end", Blocks.textAlign(go, true).name.lowercase())
        assertEquals("end", Blocks.textAlign(tag, false).name.lowercase())
        assertEquals("its container's align", "end", Blocks.textAlign(ok, false).name.lowercase())
        // Drawn: a label's lines are centred unless it sets its own text_align
        assertEquals("center", Blocks.lineAlign(go, false).name.lowercase())
        assertEquals("center", Blocks.lineAlign(ok, false).name.lowercase())
        assertEquals("end", Blocks.lineAlign(tag, false).name.lowercase())
        assertEquals("start", Blocks.lineAlign(tag, true).name.lowercase())
    }
}
