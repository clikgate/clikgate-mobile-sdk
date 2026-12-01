package com.clikgate.messages.layout

import com.clikgate.messages.internal.blocks.Blocks
import com.clikgate.messages.internal.blocks.Gauge
import com.clikgate.messages.internal.blocks.Words
import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.ImageSource
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MessagePlan
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.theme.AppTheme
import com.clikgate.messages.internal.theme.Styles
import com.clikgate.messages.testkit.MessageTest
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * The layout engine against the shared layout conformance suite every renderer passes: the same designs, the same
 * font-free text measure (every character half an em wide), every box compared with the reference engine's. The
 * suite (`resources/layout/layout_conformance.json`) is the same file the other platforms run. A difference is this
 * engine's mistake, never the suite's.
 */
@RunWith(RobolectricTestRunner::class)
@Config(shadows = [HalfEmPaint::class])
internal class LayoutConformanceTest : MessageTest() {

    /** One planned frame, for the comparison and for the real-font check. */
    internal class Laid(val plan: MessagePlan?, val refused: String?)

    /** The largest difference from the suite of any x, y, w, h, font size or frame height (L65 allows 0.002). */
    private var largest = 0.0
    private var largestAt = ""

    @Test
    fun everyBoxOfEveryDesignIsWhereTheReferenceEnginePutsIt() {
        val cases = suite()
        val differences = ArrayList<String>()
        var variants = 0
        var expected = 0
        var compared = 0
        var matched = 0
        for (i in 0 until cases.length()) {
            val case = cases.getJSONObject(i)
            val name = case.getString("name")
            val list = case.getJSONArray("variants")
            for (v in 0 until list.length()) {
                val variant = list.getJSONObject(v)
                variants++
                val label = label(name, variant)
                val laid = plan(case, variant)
                val frames = variant.getJSONArray("frames")
                val want = (0 until frames.length()).sumOf { frames.getJSONObject(it).getJSONArray("boxes").length() }
                expected += want
                val plan = laid.plan
                if (plan == null) {
                    differences.add("$label: not laid out (${laid.refused}): all $want boxes differ")
                    continue
                }
                if (plan.frames.size != frames.length()) differences.add("$label: ${plan.frames.size} frames, the suite has ${frames.length()}")
                for (f in 0 until minOf(plan.frames.size, frames.length())) {
                    val frame = plan.frames[f]
                    val wantFrame = frames.getJSONObject(f)
                    val at = "$label frame $f"
                    val slide = if (wantFrame.isNull("slide_id")) null else wantFrame.getString("slide_id")
                    if (frame.slideId != slide) differences.add("$at: slide ${frame.slideId}, the suite has $slide")
                    if (frame.mode.wire != wantFrame.getString("mode")) differences.add("$at: mode ${frame.mode.wire}, the suite has ${wantFrame.getString("mode")}")
                    if (!near(frame.widthUnits, 360.0)) differences.add("$at: width ${frame.widthUnits}, the suite has 360")
                    note(frame.heightUnits, wantFrame.getDouble("height"), "$at height")
                    if (!near(frame.heightUnits, wantFrame.getDouble("height"))) {
                        differences.add("$at: height ${frame.heightUnits}, the suite has ${wantFrame.getDouble("height")}")
                    }
                    val boxes = wantFrame.getJSONArray("boxes")
                    if (frame.blocks.size != boxes.length()) {
                        differences.add("$at: ${frame.blocks.size} boxes (${frame.blocks.joinToString { it.block.id }}), the suite has ${boxes.length()}")
                    }
                    for (b in 0 until boxes.length()) {
                        val box = boxes.getJSONArray(b)
                        val got = frame.blocks.getOrNull(b)
                        compared++
                        val wrong = if (got == null) listOf("missing") else compare(got, box, plan.env.rtl, plan.env.textScale(frame.mode), "$at box ${box.getString(0)}")
                        if (wrong.isEmpty()) matched++ else differences.add("$at box ${box.getString(0)}: ${wrong.joinToString("; ")}")
                    }
                }
            }
        }
        println("LAYOUT CONFORMANCE: $matched of $compared boxes match ($expected in the suite, $variants variants)")
        println("LAYOUT CONFORMANCE: largest difference ${String.format(java.util.Locale.ROOT, "%.3e", largest)} ($largestAt)")
        for (d in differences) println("DIFF $d")
        assertTrue("the suite has $variants variants: at least 112 expected", variants >= 112)
        assertTrue("the suite has $expected boxes: at least 712 expected", expected >= 712)
        if (differences.isNotEmpty() || compared < expected) {
            fail("$matched of $expected boxes match the reference engine; ${differences.size} differences:\n" + differences.joinToString("\n"))
        }
    }

    /** Every field of the suite's box [want] that [got] doesn't have (empty when they are the same). */
    private fun note(value: Double, expected: Double, at: String) {
        val d = Math.abs(value - expected)
        if (d > largest) {
            largest = d
            largestAt = at
        }
    }

    private fun compare(got: PlacedBlock, want: JSONArray, rtl: Boolean, scale: Double, at: String): List<String> {
        val out = ArrayList<String>()
        fun number(field: String, value: Double, index: Int, within: Double = 0.002) {
            val expected = want.getDouble(index)
            if (within == 0.002) note(value, expected, "$at $field")
            if (!near(value, expected, within)) out.add("$field ${round(value)} (suite ${round(expected)})")
        }
        fun same(field: String, value: Any?, expected: Any?) {
            if (value != expected) out.add("$field $value (suite $expected)")
        }
        same("id", got.block.id, want.getString(0))
        same("type", got.block.kind.wire, want.getString(1))
        number("x", got.x, 2)
        number("y", got.y, 3)
        number("w", got.w, 4)
        number("h", got.h, 5)
        same("z", got.z, want.getInt(6))
        number("opacity", got.opacity.toDouble(), 7, 0.0002)
        val kind = got.block.kind
        val words = got.payload as? Words
        val gauge = got.payload as? Gauge
        same("lines", words?.lines, strings(want, 8))
        if (!want.isNull(9)) {
            val size = got.text?.fontSize
            if (size == null) out.add("font size none (suite ${want.getDouble(9)})") else number("font size", size, 9)
        }
        same("text align", Blocks.textAlign(got, rtl).name.lowercase(), want.getString(10))
        val shrink = if (words != null && got.style.fontSize > 0.0 && scale > 0.0) words.size / (got.style.fontSize * scale) else 1.0
        number("shrink", shrink, 11, 0.0001)
        same("digits", if (kind == BlockKind.COUNTDOWN) gauge?.digits?.lines?.singleOrNull() else null, if (want.isNull(12)) null else want.getString(12))
        same("caption", gauge?.caption?.lines, strings(want, 13))
        if (!want.isNull(15)) {
            same("goals done", gauge?.done, want.getInt(14))
            same("goals", gauge?.total, want.getInt(15))
        }
        return out
    }

    companion object {
        /** The suite as the other platforms hold it. */
        fun suite(): JSONArray {
            val stream = LayoutConformanceTest::class.java.classLoader!!.getResourceAsStream("layout/layout_conformance.json")
                ?: throw AssertionError("the layout conformance suite isn't in the test resources")
            return JSONArray(stream.use { String(it.readBytes(), Charsets.UTF_8) })
        }

        fun label(name: String, variant: JSONObject): String =
            "$name scale ${variant.getDouble("text_scale")} ${variant.getString("direction")} ${variant.getString("appearance")}"

        /**
         * [case] in [variant], laid out by the module's own engine, block components and styles, on the 360-unit
         * design frame (a "Match my app" frame too: 360 dp at one pixel a dp).
         */
        fun plan(case: JSONObject, variant: JSONObject): Laid {
            val components = BlockComponents()
            Blocks.registerInto(components)
            val engine = LayoutEngine(components, Styles { AppTheme() })
            val layout = case.getJSONObject("layout")
            val format = MessageFormat.of(case.getString("format")) ?: return Laid(null, "unknown format")
            // The reference lays every slide out 360 wide: a "peek" carousel's slides are that wide in a wider place
            val peek = layout.optJSONObject("carousel")?.optString("slide_size") == "peek"
            val width = if (peek) 360 + Math.round(LayoutEngine.PEEK_DP + LayoutEngine.SLIDE_GAP_DP) else 360
            val scale = variant.getDouble("text_scale")
            val goals = HashSet<String>()
            case.getJSONArray("goals_done").let { for (i in 0 until it.length()) goals.add(it.getString(i)) }
            val env = RenderEnvironment(
                width, 1f, scale, scale, variant.getString("direction") == "rtl", variant.getString("appearance") == "dark",
                java.time.Instant.parse(case.getString("clock")).toEpochMilli(), goals,
            )
            val texts = HashMap<String, String>()
            val given = case.getJSONObject("texts")
            for (key in given.keys()) texts[key] = given.getString(key)
            val images = HashMap<String, ImageSource>()
            val sizes = case.getJSONObject("images")
            // Laying out reads an image's size only, never its file
            for (key in sizes.keys()) {
                val size = sizes.getJSONArray(key)
                images[key] = ImageSource(File("unused"), "0".repeat(64), size.getDouble(0).toFloat(), size.getDouble(1).toFloat())
            }
            return try {
                Laid(engine.plan(RenderInput(format, layout, texts, images, ActionPolicy(), env), Deadline(60_000)), null)
            } catch (t: Throwable) {
                Laid(null, t.toString())
            }
        }

        fun strings(array: JSONArray, index: Int): List<String>? {
            if (array.isNull(index)) return null
            val list = array.getJSONArray(index)
            return (0 until list.length()).map { list.getString(it) }
        }

        fun near(value: Double, expected: Double, within: Double = 0.002): Boolean = Math.abs(value - expected) <= within

        fun round(value: Double): String = String.format(java.util.Locale.ROOT, "%.4f", value)
    }
}
