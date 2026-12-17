package com.clikgate.messages.layout

import android.view.View
import com.clikgate.messages.internal.blocks.Blocks
import com.clikgate.messages.internal.blocks.Fonts
import com.clikgate.messages.internal.blocks.Words
import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.layout.BlockAddOn
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.DesignMode
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.ImageSource
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.layout.TextRules
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.MainBudget
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.theme.AppTheme
import com.clikgate.messages.internal.theme.Styles
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.internal.view.Mounter
import com.clikgate.messages.testkit.MessageTest
import java.io.File
import org.json.JSONObject
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * The real-font check (L70 to L74) for the fonts this test runtime has: the suite's designs laid out with the
 * platform's own text measuring and drawn as views on Android screens, at normal and large text, left-to-right and
 * right-to-left, light and dark.
 *
 * The runtime's font is the phone's system font, which the reference engine can't read: as L71 says, the
 * platform's own text facts (lines, widest line, font size) then stand in for the reference's measure, and every
 * other rule is checked on top of them. Those rules are the ones the conformance suite checks box by box, so here
 * what is left is checked: every drawn box within 1 unit of its planned box on each edge after the views are
 * snapped to pixels (L72), every font size within 0.05, and no text cut off: each drawn line fits its box within
 * 1 unit (L74).
 */
@RunWith(RobolectricTestRunner::class)
internal open class RealFontLayoutTest : MessageTest() {

    /** A phone: its screen width (dp) and its density. */
    private class Phone(val name: String, val widthDp: Float, val density: Float)

    private val phones = listOf(Phone("360-wide Android", 360f, 2f), Phone("typical Android", 1080f / 2.625f, 2.625f))

    /** L3, L4: the width a message of [format] gets on a screen [screen] dp wide (a place: the screen less 16 a side). */
    private fun available(format: MessageFormat, screen: Float): Float = when (format) {
        MessageFormat.INLINE_BANNER, MessageFormat.INLINE_CARD, MessageFormat.INLINE_CAROUSEL -> screen - 32f
        MessageFormat.DIALOG -> minOf(screen - 48f, 400f)
        else -> screen
    }

    @Test
    fun everyDesignDrawnWithTheRuntimesFontStaysWithinOneUnitOfItsLayoutAndNoTextIsCutOff() {
        MainBudget.enforce = false
        val cases = LayoutConformanceTest.cases()
        val problems = ArrayList<String>()
        var boxes = 0
        var lines = 0
        var texts = 0
        var frames = 0
        var variants = 0
        for (i in 0 until cases.length()) {
            val case = LayoutConformanceTest.asTheReferenceHasThem(cases.getJSONObject(i))
            // L87: a design with a Question or a Reveal block is drawn only where the blocks add-on is installed
            if (case.has("state") && BlockAddOn.installed == null) continue
            val name = case.getString("name")
            val format = MessageFormat.of(case.getString("format"))!!
            val list = case.getJSONArray("variants")
            for (v in 0 until list.length()) {
                val variant = list.getJSONObject(v)
                for (phone in phones) {
                    variants++
                    val label = LayoutConformanceTest.label(case, variant) + " on a ${phone.name}"
                    val widthPx = Math.round(available(format, phone.widthDp) * phone.density)
                    val input = input(case, variant, format, widthPx, phone.density)
                    val plan = try {
                        engine().plan(input, Deadline(60_000))
                    } catch (t: Throwable) {
                        problems.add("$label: not laid out ($t)")
                        continue
                    }
                    for (frame in plan.frames) {
                        frames++
                        val drawn = draw(frame, input)
                        if (drawn == null) {
                            problems.add("$label frame ${frame.index}: its views couldn't be built")
                            continue
                        }
                        val unit = frame.pxPerUnit
                        for (placed in frame.blocks) {
                            val view = drawn.viewOf(placed.block.id) ?: continue
                            boxes++
                            val at = "$label frame ${frame.index} box ${placed.block.id}"
                            // L72: each edge within 1 unit, in design units (device pixels over the frame's scale)
                            edge(problems, at, "left", view.left / unit, placed.x)
                            edge(problems, at, "top", view.top / unit, placed.y)
                            edge(problems, at, "right", view.right / unit, placed.x + placed.w)
                            edge(problems, at, "bottom", view.bottom / unit, placed.y + placed.h)
                            val words = placed.payload as? Words ?: continue
                            texts++
                            val text = placed.text
                            if (text == null || Math.abs(text.fontSize - words.size) > 0.05) problems.add("$at: font size ${text?.fontSize}, drawn at ${words.size}")
                            // L74: no text cut off. Each line as it is drawn (the drawing paint at the drawn size, with the
                            // letter spacing after every letter, L51) fits its box's inner width within line_tolerance
                            // (L56), unless it is a single cluster; and all the lines fit the inner height within 0.01
                            val s = placed.style
                            val paint = Fonts.paint(words.weight, (words.size * unit).toFloat(), words.size.toFloat(), s.letterSpacing.toFloat())
                            val inner = placed.w - s.padLeft - s.padRight
                            for (line in words.lines) {
                                lines++
                                if (line.isEmpty()) continue
                                val width = paint.measureText(line) / unit + s.letterSpacing
                                val single = TextRules.clusters(line).size == 1
                                if (!single && width > inner + maxOf(1.0, 0.005 * inner)) problems.add("$at: the line \"$line\" is ${fmt(width)} wide in ${fmt(inner)}")
                            }
                            val tall = words.lines.size * words.lineH
                            if (tall > placed.h - s.padTop - s.padBottom + 0.01) problems.add("$at: ${words.lines.size} lines need ${fmt(tall)} in ${fmt(placed.h)}")
                        }
                    }
                }
            }
        }
        println("REAL FONT: $boxes boxes, $texts texts of $lines lines, $frames frames, $variants layouts; ${problems.size} problems")
        for (p in problems) println("PROBLEM $p")
        assertTrue("$variants layouts: every variant on both phones", variants >= 224)
        assertTrue("$boxes boxes drawn", boxes >= 712)
        assertTrue("$texts texts checked", texts >= 752)
        if (problems.isNotEmpty()) fail("${problems.size} problems:\n" + problems.joinToString("\n"))
    }

    @Test
    fun aFixedFrameKeepsTheSameLinesOnEveryPhone() {
        // L2: a Custom design or Image banner is laid out once on its 360-unit frame and only scaled, so its lines
        // are the same on every screen; with a real font as with the suite's measure
        val cases = LayoutConformanceTest.cases()
        val problems = ArrayList<String>()
        var compared = 0
        for (i in 0 until cases.length()) {
            val case = LayoutConformanceTest.asTheReferenceHasThem(cases.getJSONObject(i))
            val format = MessageFormat.of(case.getString("format"))!!
            val list = case.getJSONArray("variants")
            for (v in 0 until list.length()) {
                val variant = list.getJSONObject(v)
                // A design the engine refuses is reported by the other test
                val plans = try {
                    phones.map { p -> engine().plan(input(case, variant, format, Math.round(available(format, p.widthDp) * p.density), p.density), Deadline(60_000)) }
                } catch (e: Refused) {
                    continue
                }
                // L63: next to a Match my app slide, a carousel's height is shared in device units, so a design
                // slide's root takes a height that depends on the phone; its lines and widths still don't
                val sharedWithMatch = plans[0].frames.any { it.mode == DesignMode.MATCH_APP }
                for ((f, frame) in plans[0].frames.withIndex()) {
                    if (frame.mode == DesignMode.MATCH_APP) continue
                    val other = plans[1].frames[f]
                    for ((b, placed) in frame.blocks.withIndex()) {
                        compared++
                        val there = other.blocks[b]
                        val heights = sharedWithMatch || (Math.abs(placed.y - there.y) < 0.002 && Math.abs(placed.h - there.h) < 0.002)
                        val same = (placed.payload as? Words)?.lines == (there.payload as? Words)?.lines &&
                            Math.abs(placed.x - there.x) < 0.002 && Math.abs(placed.w - there.w) < 0.002 && heights
                        if (!same) problems.add("${LayoutConformanceTest.label(case, variant)} frame $f box ${placed.block.id}")
                    }
                }
            }
        }
        // Every box of the suite's Custom design and Image banner frames (664)
        assertTrue("$compared boxes compared", compared >= 664)
        if (problems.isNotEmpty()) fail("laid out differently on two phones:\n" + problems.joinToString("\n"))
    }

    private fun engine(): LayoutEngine {
        val components = BlockComponents()
        Blocks.registerInto(components)
        return LayoutEngine(components, Styles { AppTheme() })
    }

    private fun input(case: JSONObject, variant: JSONObject, format: MessageFormat, widthPx: Int, density: Float): RenderInput {
        val setting = variant.getDouble("text_setting").toFloat()
        val goals = HashSet<String>()
        case.getJSONArray("goals_done").let { for (i in 0 until it.length()) goals.add(it.getString(i)) }
        val env = RenderEnvironment(
            widthPx, density, RenderEnvironment.textScale(setting, variant.getDouble("text_cap").toFloat()), RenderEnvironment.matchTextScale(setting),
            variant.getString("direction") == "rtl", variant.getString("appearance") == "dark",
            java.time.Instant.parse(case.getString("clock")).toEpochMilli(), goals,
        )
        val texts = HashMap<String, String>()
        val given = case.getJSONObject("texts")
        for (key in given.keys()) texts[key] = given.getString(key)
        val images = HashMap<String, ImageSource>()
        val sizes = case.getJSONObject("images")
        for (key in sizes.keys()) {
            val size = sizes.getJSONArray(key)
            images[key] = ImageSource(File("unused"), "0".repeat(64), size.getDouble(0).toFloat(), size.getDouble(1).toFloat())
        }
        return RenderInput(format, case.getJSONObject("layout"), texts, images, ActionPolicy(), env).also {
            if (case.has("state")) LayoutConformanceTest.inState?.invoke(it, case.getString("state"))
        }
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

    private fun edge(problems: MutableList<String>, at: String, which: String, drawn: Double, planned: Double) {
        if (Math.abs(drawn - planned) > 1.0) problems.add("$at: $which edge drawn at ${fmt(drawn)}, laid out at ${fmt(planned)}")
    }

    private fun fmt(value: Double): String = String.format(java.util.Locale.ROOT, "%.3f", value)
}
