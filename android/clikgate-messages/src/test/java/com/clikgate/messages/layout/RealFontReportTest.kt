package com.clikgate.messages.layout

import android.graphics.Typeface
import android.view.View
import com.clikgate.messages.internal.blocks.Blocks
import com.clikgate.messages.internal.blocks.Fonts
import com.clikgate.messages.internal.blocks.Gauge
import com.clikgate.messages.internal.blocks.Words
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.MainBudget
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.internal.view.Mounter
import com.clikgate.messages.testkit.MessageTest
import java.io.File
import java.security.MessageDigest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * The real-font report (L70, L74): every case and variant of the layout suite laid out with this platform's own
 * text engine and drawn as views, written to `build/reports/layout/real-font-<font>.json` in the report format the
 * reference's `compare_layout_report.py` reads. Once with the phone's own font (`system`), once with the stand-in
 * font every platform draws with (`stand_in`: Inter 4.1 Regular and Bold, checked by their SHA-256).
 *
 * Boxes are in frame units, as the engine laid them out; `drawn` is each view as it was laid out, in device pixels
 * from the frame's top-left.
 */
@RunWith(RobolectricTestRunner::class)
internal open class RealFontReportTest : MessageTest() {

    /** True where the optional blocks are drawn (the blocks add-on's own report); Clikgate Engage alone draws none. */
    protected open val blocks: Boolean get() = false

    /** L70 (1.6.0): the texts of the states a frame's block doesn't show; none without such a block. */
    protected open fun otherStates(frame: FramePlan, scale: Double): JSONObject? = null

    /** What a box of an optional block reports besides. */
    protected open fun more(placed: PlacedBlock, box: JSONObject) {}

    @After
    fun systemFontAgain() {
        Fonts.faces = null
    }

    @Test
    fun theReportWithThePhonesFont() {
        Fonts.faces = null
        write("system")
    }

    @Test
    fun theReportWithTheStandInFont() {
        Fonts.faces = mapOf(400 to standIn("Inter-Regular.ttf", REGULAR_SHA256), 700 to standIn("Inter-Bold.ttf", BOLD_SHA256))
        write("stand_in")
    }

    private fun standIn(name: String, sha256: String): Typeface {
        val bytes = javaClass.classLoader!!.getResourceAsStream("layout/stand-in-font/$name")!!.use { it.readBytes() }
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
        assertEquals("$name is the stand-in font file", sha256, digest)
        val file = File.createTempFile("stand-in", ".ttf").also { it.deleteOnExit() }
        file.writeBytes(bytes)
        return Typeface.createFromFile(file)
    }

    private fun write(font: String) {
        MainBudget.enforce = false
        val cases = LayoutConformanceTest.cases()
        val out = JSONArray()
        val problems = ArrayList<String>()
        var boxes = 0
        var wanted = 0
        for (i in 0 until cases.length()) {
            val case = LayoutConformanceTest.asTheReferenceHasThem(cases.getJSONObject(i))
            // L87: the designs with a Question or a Reveal block are in the report of what draws them
            if (case.has("state") && !blocks) continue
            wanted += case.getJSONArray("variants").length()
            val format = MessageFormat.of(case.getString("format"))!!
            val variants = case.getJSONArray("variants")
            for (v in 0 until variants.length()) {
                val variant = variants.getJSONObject(v)
                val label = LayoutConformanceTest.label(case, variant)
                val input = LayoutConformanceTest.input(
                    case, format, variant.getDouble("text_setting"), variant.getDouble("text_cap"),
                    variant.getString("direction") == "rtl", variant.getString("appearance") == "dark", DENSITY,
                )
                if (case.has("state")) LayoutConformanceTest.inState?.invoke(input, case.getString("state"))
                val frames = JSONArray()
                try {
                    val plan = LayoutConformanceTest.engine().plan(input, Deadline(60_000))
                    for (frame in plan.frames) {
                        val drawn = draw(frame, input)
                        if (drawn == null) problems.add("$label frame ${frame.index}: its views couldn't be built")
                        val entry = JSONObject().put("slide_id", frame.slideId ?: JSONObject.NULL).put("boxes", boxes(frame, drawn, input))
                        otherStates(frame, input.env.textScale(frame.mode))?.let { entry.put("other_states", it) }
                        frames.put(entry)
                        boxes += frame.blocks.size
                    }
                } catch (e: Refused) {
                    problems.add("$label: refused (${e.reason.code})")
                }
                out.put(
                    JSONObject().put("name", case.getString("name")).put("frame_width", case.getDouble("frame_width"))
                        .put("text_setting", variant.getDouble("text_setting")).put("text_cap", variant.getDouble("text_cap"))
                        .put("direction", variant.getString("direction")).put("appearance", variant.getString("appearance"))
                        .put("frames", frames),
                )
            }
        }
        val report = JSONObject().put("platform", "android").put("font", font).put("density", DENSITY.toDouble()).put("cases", out)
        val file = File("build/reports/layout/real-font-${if (blocks) "blocks-" else ""}$font.json")
        file.parentFile!!.mkdirs()
        file.writeText(report.toString(1))
        println("REAL FONT REPORT $font: ${out.length()} cases, $boxes boxes, ${problems.size} problems: ${file.absolutePath}")
        // L74: every case and variant of the suite, every box drawn
        assertEquals(wanted, out.length())
        assertTrue("$wanted cases", wanted >= if (blocks) 577 else 414)
        assertTrue("$boxes boxes", boxes >= 2_000)
        assertTrue(problems.joinToString("\n"), problems.isEmpty())
    }

    private fun boxes(frame: FramePlan, surface: MessageSurfaceView?, input: RenderInput): JSONArray {
        val list = JSONArray()
        val scale = input.env.textScale(frame.mode)
        for (placed in frame.blocks) {
            val box = facts(placed, scale).put("x", placed.x).put("y", placed.y).put("w", placed.w).put("h", placed.h)
            (placed.payload as? Gauge)?.caption?.let { box.put("caption_lines", JSONArray(it.lines)).put("caption_widths", JSONArray(it.widths.toList())) }
            // The view as it was laid out; a block drawn by its container (no view of its own) at its planned pixels
            val view: View? = surface?.viewOf(placed.block.id)
            val drawn = if (view != null) {
                JSONObject().put("x", view.left).put("y", view.top).put("w", view.width).put("h", view.height)
            } else {
                JSONObject().put("x", placed.left).put("y", placed.top).put("w", placed.widthPx).put("h", placed.heightPx)
            }
            list.put(box.put("drawn", drawn))
        }
        return list
    }

    /** The text facts of [placed]: its id, and for a box that lists lines, the lines, their widths and their size. */
    protected fun facts(placed: PlacedBlock, scale: Double): JSONObject {
        val box = JSONObject().put("id", placed.block.id)
        val words = placed.payload as? Words
        if (words != null && placed.block.kind in TEXT_BEARING) {
            box.put("lines", JSONArray(words.lines)).put("line_widths", JSONArray(words.widths.toList()))
            val styled = placed.style.fontSize * scale
            box.put("shrink", if (styled > 0.0) words.size / styled else 1.0)
        }
        placed.text?.let { if (it.fontSize > 0.0) box.put("font_size", it.fontSize) }
        more(placed, box)
        return box
    }

    /** [frame]'s views, measured and laid out as a screen would. */
    private fun draw(frame: FramePlan, input: RenderInput): MessageSurfaceView? {
        val session = MessageSession(MessageRef("iam_real_font", 1))
        val components = BlockComponents()
        Blocks.registerInto(components)
        val ctx = MountContext(session, frame, input.env, input.texts, emptyMap()) { _, _ -> }
        val surface = Mounter(components).mountNow(app, frame, ctx) ?: return null
        surface.measure(
            View.MeasureSpec.makeMeasureSpec(frame.widthPx, View.MeasureSpec.EXACTLY),
            View.MeasureSpec.makeMeasureSpec(frame.heightPx, View.MeasureSpec.EXACTLY),
        )
        surface.layout(0, 0, frame.widthPx, frame.heightPx)
        session.close()
        return surface
    }

    private companion object {
        /** A phone of 3 pixels a dp: every frame width of the suite is a whole number of pixels on it. */
        const val DENSITY = 3f
        const val REGULAR_SHA256 = "40d692fce188e4471e2b3cba937be967878f631ad3ebbbdcd587687c7ebe0c82"
        const val BOLD_SHA256 = "288316099b1e0a47a4716d159098005eef7c0066921f34e3200393dbdb01947f"
        val TEXT_BEARING = arrayOf(BlockKind.HEADING, BlockKind.TEXT, BlockKind.BADGE, BlockKind.BUTTON)
    }
}
