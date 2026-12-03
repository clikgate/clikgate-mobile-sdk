package com.clikgate.messages.layout

import com.clikgate.messages.internal.blocks.Blocks
import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.ImageSource
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.LayoutParser
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MessagePlan
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.theme.AppTheme
import com.clikgate.messages.internal.theme.Styles
import com.clikgate.messages.testkit.Layouts.arr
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

    /** The reason [content] is refused for, or null when it is read. */
    private fun refusal(content: JSONObject, format: MessageFormat = MessageFormat.INLINE_CARD): SkipReason? = try {
        LayoutParser.parse(format, content)
        null
    } catch (e: Refused) {
        e.reason
    }

    @Test
    fun aWidthOrHeightOfZeroOnAnImageAnIconOrADividerIsRefused() {
        // L9: a width or a height is at least 1
        val image = block("image", "img", "asset_id" to "ias_01JFIXTUREWIDE000000000000", "alt" to "alt", "style" to obj("width" to 200, "height" to 0))
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(message(container("root", image))))
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(message(container("root", block("icon", "ic", "name" to "bell", "style" to obj("width" to 0))))))
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(message(container("root", block("divider", "line", "style" to obj("height" to 0))))))
        val row = container("row", block("divider", "bar", "style" to obj("width" to 0)), block("text", "t", "text" to "t"), direction = "horizontal")
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(message(container("root", row))))
        // From 1 they are read, and laid out as given
        val one = message(container("root", block("divider", "line", "style" to obj("height" to 1, "width" to 1))))
        assertEquals(listOf(0.0, 0.0, 1.0, 1.0), box(plan(one, emptyMap()), "line"))
    }

    @Test
    fun theParserRefusesWhatTheApiRefuses() {
        fun text(style: JSONObject) = message(container("root", block("text", "t", "text" to "t", "style" to style)))
        fun layer(position: JSONObject) = message(container("root", block("text", "t", "text" to "t", "style" to obj("position" to position)), direction = "layered"))
        // L13: a style the block doesn't read
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(message(container("root", block("image", "i", "asset_id" to "ias_01JFIXTUREWIDE000000000000", "alt" to "t", "style" to obj("padding" to 4))))))
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(message(container("root", block("spacer", "s", "style" to obj("height" to 20))))))
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(text(obj("emphasis" to "high"))))
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(message(container("root", block("text", "t", "text" to "t"), direction = "layered", style = obj("padding" to 10)))))
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(message(container("root", block("text", "t", "text" to "t"), style = obj("justify" to "end")))))
        assertEquals(null, refusal(message(container("root", block("text", "t", "text" to "t"), direction = "horizontal", style = obj("justify" to "between")))))
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(message(container("root", block("text", "t", "text" to "t"), direction = "horizontal", style = obj("justify" to "around")))))
        // L9: a layer ends inside the frame
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(layer(obj("x" to 300, "y" to 0, "w" to 100))))
        assertEquals(null, refusal(layer(obj("x" to 260, "y" to 0, "w" to 100))))
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(layer(obj("x" to 360, "y" to 0))))
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(layer(obj("x" to 0, "y" to 3990, "h" to 20))))
        // L9: letter spacing at least -0.1 x the font size (the block's own, else its default)
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(text(obj("font_size" to 8, "letter_spacing" to -5))))
        assertEquals(null, refusal(text(obj("font_size" to 8, "letter_spacing" to -0.8))))
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(text(obj("letter_spacing" to -1.6))))
        assertEquals(null, refusal(text(obj("letter_spacing" to -1.5))))
        // L8: one stored date form
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(message(container("root", block("countdown", "c", "to" to "2026-12-24")))))
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(message(container("root", block("countdown", "c", "to" to "2026-12-24T10:00:00+01:00")))))
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(message(container("root", block("countdown", "c", "to" to "2026-12-24T10:00:00.000Z")))))
        assertEquals(null, refusal(message(container("root", block("countdown", "c", "to" to "2026-12-24T10:00:00Z")))))
        // L41: each goal once
        assertEquals(SkipReason.INVALID_LAYOUT, refusal(message(container("root", block("progress", "p", "goal_keys" to arr("a", "a"))))))
    }

    @Test
    fun aLabelIsCentredUnlessItSetsItsOwnAlignmentAndARowsAlignNeverSetsTextAlignment() {
        val root = container(
            "root",
            block("button", "go", "text" to "go", "action" to obj("type" to "close")),
            block("badge", "tag", "text" to "tag", "style" to obj("text_align" to "end")),
            container("row", block("button", "ok", "text" to "ok", "action" to obj("type" to "close")), block("text", "t", "text" to "t"), direction = "horizontal", style = obj("align" to "end")),
            container("column", block("text", "u", "text" to "t"), style = obj("align" to "end")),
        )
        val plan = plan(message(root), mapOf("go" to "Go", "tag" to "New", "ok" to "OK", "t" to "Text"))
        fun align(id: String, rtl: Boolean = false) = Blocks.textAlign(plan.frames[0].blocks.first { it.block.id == id }, rtl).name.lowercase()
        // L18: a badge or button is centred unless it sets its own text_align
        assertEquals("center", align("go"))
        assertEquals("center", align("go", rtl = true))
        assertEquals("end", align("tag"))
        assertEquals("start", align("tag", rtl = true))
        assertEquals("center", align("ok"))
        // In a row, align is the vertical alignment: it never sets a child's text alignment
        assertEquals("start", align("t"))
        // Elsewhere a block takes its container's align
        assertEquals("end", align("u"))
    }
}
