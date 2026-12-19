package com.clikgate.messages.layout

import com.clikgate.messages.internal.blocks.Blocks
import com.clikgate.messages.internal.blocks.Gauge
import com.clikgate.messages.internal.blocks.Words
import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.DesignMode
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.ImageSource
import com.clikgate.messages.internal.layout.IsoTime
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.LayoutParser
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MessagePlan
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.layout.TapAreas
import com.clikgate.messages.internal.story.StoryHost
import com.clikgate.messages.internal.manifest.Languages
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.theme.AppTheme
import com.clikgate.messages.internal.theme.Styles
import com.clikgate.messages.testkit.MessageTest
import java.io.File
import java.security.MessageDigest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * The layout engine against the shared layout conformance suite every renderer passes (L65): the same designs, the
 * same font-free text measure (every code point half an em wide, L50), every frame and box compared with the
 * reference engine's, every refused layout refused, and every table row given. The suite
 * (`resources/layout/layout_conformance.json`) is the same file the other platforms run. A difference is this
 * engine's mistake, never the suite's.
 */
@RunWith(RobolectricTestRunner::class)
@Config(shadows = [HalfEmPaint::class])
internal open class LayoutConformanceTest : MessageTest() {

    /**
     * True where the optional blocks of section 10 are drawn. Clikgate Engage by itself draws none: it passes the
     * suite by refusing every layout that holds one (L87). The blocks add-on runs the same tests with them drawn.
     */
    protected open val blocks: Boolean get() = false

    /** Runs [work] as the renderer of a case that draws only the optional blocks [names] (null: what is drawn here). */
    protected open fun drawing(names: List<String>?, work: () -> String?): String? = work()

    /** The largest difference from the suite of any x, y, w, h, font size or frame value (L65 allows 0.002). */
    private var largest = 0.0
    private var largestAt = ""
    protected val differences = ArrayList<String>()
    protected var compared = 0
    protected var matched = 0

    @Test
    fun theSuiteIsTheOneEveryPlatformRuns() {
        val hash = MessageDigest.getInstance("SHA-256").digest(resource()).joinToString("") { "%02x".format(it) }
        assertEquals(SUITE_SHA256, hash)
        assertEquals("1.6.0", suite().getString("engine"))
    }

    @Test
    fun everyFrameAndBoxIsWhereTheReferenceEnginePutsIt() {
        val suite = suite()
        var expected = 0
        var areas = 0
        var variants = 0
        var notDrawn = 0
        val cases = suite.getJSONArray("cases")
        for (i in 0 until cases.length()) {
            val case = cases.getJSONObject(i)
            val list = case.getJSONArray("variants")
            for (v in 0 until list.length()) {
                val variant = list.getJSONObject(v)
                val label = label(case, variant)
                if (case.has("state") && !blocks) {
                    // L87: a design with a block that isn't drawn here is refused whole, in every state of it
                    notDrawn++
                    val got = try {
                        plan(case, variant)
                        "laid out"
                    } catch (e: Refused) {
                        e.reason.code
                    }
                    if (got != "block_not_drawn") differences.add("$label: $got, and its block isn't drawn here")
                    continue
                }
                variants++
                val frames = variant.getJSONArray("frames")
                expected += boxes(frames)
                areas += hitAreas(frames)
                val plan = try {
                    plan(case, variant)
                } catch (e: Refused) {
                    differences.add("$label: refused (${e.reason.code})")
                    continue
                }
                compareFrames(label, plan.frames, plan, frames, null)
            }
        }
        // L63: rotating places, each message laid out alone and the slides sharing the tallest height
        val rotations = suite.getJSONArray("rotations")
        for (i in 0 until rotations.length()) {
            val rotation = rotations.getJSONObject(i)
            val list = rotation.getJSONArray("variants")
            for (v in 0 until list.length()) {
                val variant = list.getJSONObject(v)
                variants++
                val frames = variant.getJSONArray("frames")
                expected += boxes(frames)
                areas += hitAreas(frames)
                val plans = rotation(rotation, variant)
                compareFrames(label(rotation, variant), plans.map { it.frames.single() }, plans.firstOrNull(), frames, plans.indices.map { "m${it + 1}" })
            }
        }
        expected += areas
        println("LAYOUT CONFORMANCE: $matched of $compared boxes and hit areas match ($expected in the suite, $variants cases)")
        println("LAYOUT CONFORMANCE: largest difference ${String.format(java.util.Locale.ROOT, "%.3e", largest)} ($largestAt)")
        for (d in differences) println("DIFF $d")
        println("LAYOUT CONFORMANCE: $notDrawn cases refused for a block that isn't drawn here")
        assertTrue("$variants cases: at least 247 expected", variants >= 247)
        assertTrue("$expected boxes: at least 2,246 expected", expected >= 2246)
        // 1.6.0: 163 cases hold a Question or a Reveal block
        assertEquals(if (blocks) 0 else 163, notDrawn)
        if (blocks) assertTrue("$variants cases: at least 577 expected", variants >= 577)
        if (differences.isNotEmpty() || compared < expected) {
            fail("$matched of $expected boxes match; ${differences.size} differences:\n" + differences.joinToString("\n"))
        }
    }

    @Test
    fun aCaptionWithoutWordsIsShownEmptyAndAPictureNotOnThePhoneWaits() {
        // As a phone gets them: a caption's id has no words (an empty caption, L39), a picture isn't on the phone
        val cases = cases()
        val reasons = HashMap<String, String>()
        for (i in 0 until cases.length()) {
            val case = cases.getJSONObject(i)
            val name = case.getString("name")
            if (name != "countdown_states" && name != "sizes_and_clamps") continue
            val variant = case.getJSONArray("variants").getJSONObject(0)
            reasons[name] = try {
                engine().plan(input(case, MessageFormat.of(case.getString("format"))!!, variant.getDouble("text_setting"), variant.getDouble("text_cap"), false, false), Deadline(60_000))
                "shown"
            } catch (e: Refused) {
                e.reason.code
            }
        }
        assertEquals(mapOf("countdown_states" to "shown", "sizes_and_clamps" to "asset_missing"), reasons)
    }

    @Test
    fun everyRefusedLayoutIsRefusedForItsReason() {
        val refused = suite().getJSONArray("refused")
        assertTrue(refused.length() >= 37)
        val wrong = ArrayList<String>()
        for (i in 0 until refused.length()) {
            val case = refused.getJSONObject(i)
            val name = case.getString("name")
            val reason = case.getString("reason")
            val format = MessageFormat.of(case.getString("format"))!!
            // The optional blocks the renderer of the case draws (not given: what is drawn here)
            val drawn = case.optJSONArray("blocks")?.let { b -> (0 until b.length()).map { b.getString(it) } }
            var parser = false
            val got = drawing(drawn) {
                parser = parserRefuses(case, format)
                try {
                    engine().plan(input(case, format, case.getDouble("text_setting"), 1.3, case.getString("direction") == "rtl", false), Deadline(60_000))
                    null
                } catch (e: Refused) {
                    e.reason.code
                }
            }
            // A layout the API refuses is refused by the parser, with Android's own reason; the shared limits of L9
            // by their names. L87: one that holds a block that isn't drawn here is refused for that before anything else
            val ok = when {
                !blocks && holdsBlock(case.getJSONObject("layout")) -> got == "block_not_drawn"
                reason == "invalid_layout" -> got != null && parser
                else -> got == reason
            }
            println("REFUSED $name: ${got ?: "laid out"} (suite: $reason)")
            if (!ok) wrong.add("$name: ${got ?: "laid out"}, the suite says $reason")
        }
        if (wrong.isNotEmpty()) fail(wrong.joinToString("\n"))
    }

    @Test
    fun everyTableRowIsGiven() {
        val tables = suite().getJSONObject("tables")
        val wrong = ArrayList<String>()
        // L62
        val directions = tables.getJSONArray("directions")
        for (i in 0 until directions.length()) {
            val row = directions.getJSONArray(i)
            val rtl = Languages.rtl(row.getString(0))
            if (rtl != (row.getString(1) == "rtl")) wrong.add("direction of ${row.getString(0)}: rtl $rtl")
        }
        // L3: the width a pop-up gets; L2: the scale of a design frame at a width
        val widths = tables.getJSONArray("available_widths")
        for (i in 0 until widths.length()) {
            val row = widths.getJSONObject(i)
            val format = MessageFormat.of(row.getString("format"))!!
            val available = row.getDouble("available_width")
            if (format.overlay) {
                val got = OverlayFrameView.availableWidth(format, Math.round(row.getDouble("screen_width")).toInt(), 1f)
                if (Math.abs(got - available) > 0.5) wrong.add("available width of ${format.wire} on ${row.getDouble("screen_width")}: $got, the suite $available")
            }
            // At one pixel a dp a width in whole pixels: a fractional width (a place at a share of the screen) isn't one
            if (Math.abs(Math.round(available) - available) < 1e-9) {
                val env = RenderEnvironment(Math.round(available).toInt(), 1f, 1.0, 1.0, false, false, 0L, emptySet())
                val scale = env.scale(DesignMode.CUSTOM)
                if (Math.abs(scale - row.getDouble("design_scale")) > 0.000001) wrong.add("design scale at $available: $scale, the suite ${row.getDouble("design_scale")}")
                // L5: a carousel's slide width at each slide size, with the default spacing
                row.optJSONObject("slide_width")?.let { sizes ->
                    for (size in sizes.keys()) {
                        val got = LayoutEngine.slideWidth(env.availableWidthPx, LayoutParser.carouselSettings(JSONObject().put("slide_size", size)), 1f)
                        if (Math.abs(got - sizes.getDouble(size)) > 1e-9) wrong.add("$size slide width at $available: $got, the suite ${sizes.getDouble(size)}")
                    }
                }
            }
        }
        // L5: the settings as read (never refused) and the track they give
        val slides = tables.getJSONArray("slide_widths")
        assertTrue(slides.length() >= 41)
        for (i in 0 until slides.length()) {
            val row = slides.getJSONObject(i)
            val read = LayoutParser.carouselSettings(row.getJSONObject("carousel"))
            val place = row.getInt("place_width")
            val count = row.getInt("slides")
            val slide = LayoutEngine.slideWidth(place, read, 1f, count)
            val gap = if (count < 2) 0 else LayoutEngine.slideGap(place, slide, read, 1f)
            val sides = if (count < 2) 0 else read.slideSize
            val got = listOf(
                listOf("full", "peek", "centered_peek")[read.slideSize], read.gapDp, read.insetDp, read.radiusDp,
                slide.toDouble(), gap.toDouble(), if (sides == 0) 0.0 else ((place - slide) / sides - gap).toDouble(),
                if (sides == 2) ((place - slide) / 2).toDouble() else 0.0, (slide + gap).toDouble(),
            )
            val want = listOf(
                row.getString("slide_size"), row.getInt("slide_gap"), row.getInt("side_inset"), row.getInt("slide_corner_radius"),
                row.getDouble("slide_width"), row.getDouble("gap"), row.getDouble("inset"), row.getDouble("x"), row.getDouble("pitch"),
            )
            if (got != want) wrong.add("slide widths of ${row.getJSONObject("carousel")} on $place with $count slides: $got, the suite $want")
        }
        // L15
        val scales = tables.getJSONArray("text_scales")
        for (i in 0 until scales.length()) {
            val row = scales.getJSONArray(i)
            val setting = if (row.isNull(1)) Float.NaN else row.getDouble(1).toFloat()
            val cap = row.getDouble(2).toFloat()
            val got = if (row.getString(0) == "match_app") RenderEnvironment.matchTextScale(setting) else RenderEnvironment.textScale(setting, cap)
            if (Math.abs(got - row.getDouble(3)) > 1e-9) wrong.add("text scale ${row.getString(0)} $setting cap $cap: $got, the suite ${row.getDouble(3)}")
        }
        // L7: one pass, left to right
        val placeholders = tables.getJSONObject("placeholders")
        val values = HashMap<String, String>()
        placeholders.getJSONObject("values").let { o -> for (key in o.keys()) values[key] = o.getString(key) }
        val rows = placeholders.getJSONArray("rows")
        for (i in 0 until rows.length()) {
            val row = rows.getJSONArray(i)
            val got = Languages.fill(row.getString(0), values, null)
            if (got != row.getString(1)) wrong.add("placeholders of \"${row.getString(0)}\": \"$got\", the suite \"${row.getString(1)}\"")
        }
        // L8, L20, L40
        val digits = tables.getJSONArray("countdown_digits")
        val clock = IsoTime.stored("2026-06-01T12:00:00Z")!!
        for (i in 0 until digits.length()) {
            val row = digits.getJSONObject(i)
            if (row.has("stored_form")) {
                val got = IsoTime.stored(row.getString("to")) != null
                if (got != row.getBoolean("stored_form")) wrong.add("stored form of ${row.getString("to")}: $got")
                continue
            }
            val to = clock + Math.round(row.getDouble("seconds_left") * 1000)
            val visible = !(row.getString("on_end") == "hide" && to <= clock)
            val got = if (visible) Blocks.countdown(to, clock) else null
            val want = if (row.isNull("digits")) null else row.getString("digits")
            if (visible != row.getBoolean("visible") || got != want) wrong.add("countdown ${row.getDouble("seconds_left")} ${row.getString("on_end")}: $visible $got")
        }
        // L9: each limit at its edge
        val limits = tables.getJSONArray("limits")
        val pictures = suite().getJSONArray("cases").getJSONObject(0).getJSONObject("images")
        for (i in 0 until limits.length()) {
            val row = limits.getJSONObject(i)
            val case = JSONObject().put("layout", row.getJSONObject("layout")).put("texts", row.getJSONObject("texts"))
                .put("images", pictures).put("frame_width", 360).put("clock", "2026-01-01T00:00:00Z").put("goals_done", JSONArray())
            val got = try {
                engine().plan(input(case, MessageFormat.DIALOG, 1.0, 1.3, false, false), Deadline(60_000))
                null
            } catch (e: Refused) {
                e.reason.code
            }
            val want = if (row.isNull("refused")) null else row.getString("refused")
            if (got != want) wrong.add("limit ${row.getString("name")}: ${got ?: "laid out"}, the suite ${want ?: "laid out"}")
        }
        if (wrong.isNotEmpty()) fail(wrong.joinToString("\n"))
    }

    @Test
    fun everyWindowPlacementSlideTrackAndHitAreaIsGiven() {
        val tables = suite().getJSONObject("tables")
        val wrong = ArrayList<String>()
        // L76 to L80: a message in windows of every shape
        val screens = tables.getJSONArray("screens")
        assertTrue(screens.length() >= 49)
        val styles = Styles { AppTheme() }
        for (i in 0 until screens.length()) {
            val row = screens.getJSONObject(i)
            val wire = row.getString("format")
            val story = wire == "story_part"
            val format = if (story) MessageFormat.FULL_SCREEN else MessageFormat.of(wire)!!
            val window = row.getDouble("window_width")
            val windowHeight = row.getDouble("window_height")
            val ratio = if (row.isNull("place_width_ratio")) null else row.getDouble("place_width_ratio")
            val windowPx = Math.round(window).toInt()
            val column = when {
                story -> minOf(windowPx, StoryHost.MAX_COLUMN_DP.toInt())
                format.overlay -> OverlayFrameView.availableWidth(format, windowPx, 1f)
                // The app gives the place its width; the message takes at most a column of it
                else -> RenderEnvironment.column(format, Math.round(if (ratio != null && ratio in 0.2..1.0) window * ratio else window - 32).toInt(), 1f)
            }
            val mode = DesignMode.values().first { it.wire == row.getString("mode") }
            val env = RenderEnvironment(column, 1f, 1.0, 1.0, false, false, 0L, emptySet())
            val scale = env.scale(mode)
            val drawn = env.frameWidth(mode) * scale
            val content = row.getDouble("frame_height") * scale
            val most = when (format) {
                MessageFormat.BOTTOM_SHEET -> OverlayFrameView.SHEET_MAX_HEIGHT * windowHeight
                MessageFormat.DIALOG -> windowHeight - 2 * OverlayFrameView.DIALOG_MARGIN_DP
                MessageFormat.FULL_SCREEN -> windowHeight
                else -> Double.MAX_VALUE
            }
            val scrolls = content > most + LayoutEngine.EPSILON
            val got = listOf(column.toDouble(), scale, drawn, (column - drawn) / 2, content)
            val want = listOf("column_width", "scale", "frame_width", "frame_x", "content_height").map { row.getDouble(it) }
                .toMutableList().also { it[3] = it[3] - row.getDouble("column_x") }
            val at = "${row.getString("case")} $wire in $window x $windowHeight"
            if (got.indices.any { !near(got[it], want[it], 0.0001) }) wrong.add("$at: $got, the suite $want")
            if (scrolls != row.getBoolean("scrolls")) wrong.add("$at: scrolls $scrolls")
            // L79: the colour around the frame, light and dark
            val case = (0 until cases().length()).map { cases().getJSONObject(it) }.first { it.getString("name") == row.getString("case") }
            for (dark in listOf(false, true)) {
                val plan = engine().plan(input(case, format, 1.0, 1.3, false, dark), Deadline(60_000))
                val fill = OverlayFrameView.fillOf(plan.frames.first(), if (format.overlay) styles.surface(dark) else 0)
                val shown = if (fill == 0) null else String.format("#%06X", fill and 0xFFFFFF)
                val key = if (dark) "fill_dark" else "fill"
                val expected = if (row.isNull(key)) null else row.getString(key)
                if (shown != expected) wrong.add("$at: $key $shown, the suite $expected")
            }
        }
        // L78: slides on places wider than a slide may be
        val wide = tables.getJSONArray("wide_slides")
        assertTrue(wide.length() >= 21)
        for (i in 0 until wide.length()) {
            val row = wide.getJSONObject(i)
            val read = LayoutParser.carouselSettings(row.getJSONObject("carousel"))
            val place = row.getInt("place_width")
            val track = LayoutEngine.track(place, read, 1f, row.getInt("slides"))
            val got = track.map { it.toDouble() }
            val want = listOf("slide_width", "gap", "inset", "x", "pitch").map { row.getDouble(it) }
            if (got != want) wrong.add("wide slides of ${row.getJSONObject("carousel")} on $place with ${row.getInt("slides")}: $got, the suite $want")
        }
        // L82 to L85
        val hits = tables.getJSONArray("hit_areas")
        assertTrue(hits.length() >= 22)
        for (i in 0 until hits.length()) {
            val row = hits.getJSONObject(i)
            val boxes = row.getJSONArray("boxes").let { b ->
                (0 until b.length()).map { k -> b.getJSONArray(k).let { TapAreas.Area(it.getString(0), it.getDouble(1), it.getDouble(2), it.getDouble(3), it.getDouble(4)) } }
            }
            val kept = TapAreas.resolve(boxes)
            val ids = kept.map { it.id }
            val frame = row.getJSONArray("frame")
            val areas = TapAreas.areas(kept, frame.getDouble(0), frame.getDouble(1), row.getDouble("scale"))
            val want = row.getJSONArray("areas")
            val tappable = row.getJSONArray("tappable").let { t -> (0 until t.length()).map { t.getString(it) } }
            val dropped = row.getJSONArray("dropped").let { t -> (0 until t.length()).map { t.getString(it) } }
            val name = row.getString("name")
            if (ids != tappable) wrong.add("$name: tappable $ids, the suite $tappable")
            if (boxes.map { it.id }.filter { it !in ids } != dropped) wrong.add("$name: dropped, the suite $dropped")
            if (areas.size != want.length()) {
                wrong.add("$name: ${areas.size} areas, the suite ${want.length()}")
                continue
            }
            for ((k, a) in areas.withIndex()) {
                val w = want.getJSONArray(k)
                val same = a.id == w.getString(0) && listOf(a.x, a.y, a.w, a.h).withIndex().all { (j, v) -> near(v, w.getDouble(j + 1)) }
                if (!same) wrong.add("$name: area ${a.id} ${a.x} ${a.y} ${a.w} ${a.h}, the suite $w")
            }
        }
        if (wrong.isNotEmpty()) fail(wrong.joinToString("\n"))
    }

    @Test
    fun aLayoutWithABlockThatIsNotDrawnIsRefusedForThatFirst() {
        // L87: `block_not_drawn` comes before every other reason, whatever else is wrong with the layout
        val rows = suite().getJSONObject("tables").getJSONArray("blocks_not_drawn")
        assertTrue(rows.length() >= 4)
        val wrong = ArrayList<String>()
        var checked = 0
        for (i in 0 until rows.length()) {
            val row = rows.getJSONObject(i)
            val drawn = row.getJSONArray("blocks").let { b -> (0 until b.length()).map { b.getString(it) } }
            // A renderer that draws none of them is this one as it is; one that draws some is the add-on's to show
            if (!blocks && drawn.isNotEmpty()) continue
            checked++
            val case = JSONObject().put("layout", row.getJSONObject("layout")).put("texts", row.getJSONObject("texts"))
                .put("images", JSONObject()).put("frame_width", 360).put("clock", "2026-01-01T00:00:00Z").put("goals_done", JSONArray())
            val format = MessageFormat.of(row.getString("format"))!!
            var parser = false
            val got = drawing(drawn) {
                parser = parserRefuses(case, format)
                try {
                    engine().plan(input(case, format, 1.0, 1.3, false, false), Deadline(60_000))
                    null
                } catch (e: Refused) {
                    e.reason.code
                }
            }
            val want = row.getString("reason")
            val ok = if (want == "invalid_layout") got != null && got != "block_not_drawn" && parser else got == want
            if (!ok) wrong.add("drawing $drawn: ${got ?: "laid out"}, the suite says $want")
        }
        assertTrue(checked >= 1)
        if (wrong.isNotEmpty()) fail(wrong.joinToString("\n"))
    }

    /** L87: any object anywhere in [node] whose type is `question` or `reveal`. */
    private fun holdsBlock(node: Any?): Boolean = when (node) {
        is JSONObject -> node.opt("type") == "question" || node.opt("type") == "reveal" || node.keys().asSequence().any { holdsBlock(node.opt(it)) }
        is JSONArray -> (0 until node.length()).any { holdsBlock(node.opt(it)) }
        else -> false
    }

    private fun hitAreas(frames: JSONArray): Int = (0 until frames.length()).sumOf { frames.getJSONObject(it).optJSONArray("hit_areas")?.length() ?: 0 }

    private fun boxes(frames: JSONArray): Int = (0 until frames.length()).sumOf { frames.getJSONObject(it).getJSONArray("boxes").length() }

    private fun parserRefuses(case: JSONObject, format: MessageFormat): Boolean = try {
        LayoutParser.parse(format, case.getJSONObject("layout"))
        false
    } catch (e: Refused) {
        true
    }

    private fun note(value: Double, expected: Double, at: String) {
        val d = Math.abs(value - expected)
        if (d > largest) {
            largest = d
            largestAt = at
        }
    }

    protected fun compareFrames(label: String, got: List<FramePlan>, plan: MessagePlan?, frames: JSONArray, ids: List<String>?) {
        if (got.size != frames.length()) differences.add("$label: ${got.size} frames, the suite has ${frames.length()}")
        for (f in 0 until minOf(got.size, frames.length())) {
            val frame = got[f]
            val want = frames.getJSONObject(f)
            val at = "$label frame $f"
            val env = plan!!.env
            val slide = ids?.get(f) ?: frame.slideId
            val wantSlide = if (want.isNull("slide_id")) null else want.getString("slide_id")
            if (slide != wantSlide) differences.add("$at: slide $slide, the suite has $wantSlide")
            if (frame.mode.wire != want.getString("mode")) differences.add("$at: mode ${frame.mode.wire}, the suite has ${want.getString("mode")}")
            for ((name, value) in listOf(
                // A frame's scale from its own pixels a unit (a "peek" carousel's slides are narrower than the place)
                "width" to frame.widthUnits, "scale" to frame.pxPerUnit / env.density, "text_scale" to env.textScale(frame.mode), "height" to frame.heightUnits,
            )) {
                note(value, want.getDouble(name), "$at $name")
                if (!near(value, want.getDouble(name))) differences.add("$at: $name ${round(value)}, the suite has ${want.getDouble(name)}")
            }
            // L82 to L85: where each tappable box answers to taps, and the taps left out
            val areas = want.optJSONArray("hit_areas") ?: JSONArray()
            if (frame.hitAreas.size != areas.length()) {
                differences.add("$at: hit areas ${frame.hitAreas.joinToString { it.id }}, the suite has $areas")
            } else {
                for (a in 0 until areas.length()) {
                    val area = areas.getJSONArray(a)
                    val mine = frame.hitAreas[a]
                    compared++
                    val same = mine.id == area.getString(0) && listOf(mine.x, mine.y, mine.w, mine.h).withIndex().all { (k, v) -> near(v, area.getDouble(k + 1)) }
                    if (same) matched++ else differences.add("$at: hit area ${mine.id} ${mine.x} ${mine.y} ${mine.w} ${mine.h}, the suite has $area")
                }
            }
            val dropped = want.optJSONArray("tap_dropped")?.let { d -> (0 until d.length()).map { d.getString(it) } } ?: emptyList()
            if (frame.tapDropped != dropped) differences.add("$at: taps left out ${frame.tapDropped}, the suite has $dropped")
            // L94: what waits
            val dimmed = want.optJSONArray("dimmed")?.let { d -> (0 until d.length()).map { d.getString(it) } } ?: emptyList()
            if (frame.dimmed != dimmed) differences.add("$at: waiting ${frame.dimmed}, the suite has $dimmed")
            val boxes = want.getJSONArray("boxes")
            if (frame.blocks.size != boxes.length()) {
                differences.add("$at: ${frame.blocks.size} boxes (${frame.blocks.joinToString { it.block.id }}), the suite has ${boxes.length()}")
            }
            for (b in 0 until boxes.length()) {
                val box = boxes.getJSONArray(b)
                val placed = frame.blocks.getOrNull(b)
                compared++
                val wrong = if (placed == null) listOf("missing") else compare(placed, box, env.rtl, env.textScale(frame.mode), "$at box ${box.getString(0)}")
                if (wrong.isEmpty()) matched++ else differences.add("$at box ${box.getString(0)}: ${wrong.joinToString("; ")}")
            }
        }
    }

    /** Every field of the suite's box [want] that [got] doesn't have (empty when they are the same). */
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
        same("type", got.block.extra?.type ?: got.block.kind.wire, want.getString(1))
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
        /** The suite the other platforms hold, by its SHA-256. */
        const val SUITE_SHA256 = "50ad49075921113c9b58c7a50ecaaa50417d5bc1fb28654847eb50e64f023dcb"

        private fun resource(): ByteArray {
            val stream = LayoutConformanceTest::class.java.classLoader!!.getResourceAsStream("layout/layout_conformance.json")
                ?: throw AssertionError("the layout conformance suite isn't in the test resources")
            return stream.use { it.readBytes() }
        }

        fun suite(): JSONObject = JSONObject(String(resource(), Charsets.UTF_8))

        fun cases(): JSONArray = suite().getJSONArray("cases")

        fun label(case: JSONObject, variant: JSONObject): String =
            "${case.getString("name")} at ${case.getDouble("frame_width")} text ${variant.getDouble("text_setting")} cap ${variant.getDouble("text_cap")} " +
                "${variant.getString("direction")} ${variant.getString("appearance")}"

        fun engine(): LayoutEngine {
            val components = BlockComponents()
            Blocks.registerInto(components)
            return LayoutEngine(components, Styles { AppTheme() })
        }

        /**
         * [case] at its `frame_width` in dp ([density] pixels a dp; a peeking carousel's place is wider than its
         * slides by the side space its settings give, L5), at a text setting and cap, in a direction and appearance.
         */
        fun input(
            case: JSONObject, format: MessageFormat, setting: Double, cap: Double, rtl: Boolean, dark: Boolean,
            density: Float = 1f, sharedHeight: Double = Double.NaN,
        ): RenderInput {
            val layout = case.getJSONObject("layout")
            val carousel = if (format == MessageFormat.INLINE_CAROUSEL) LayoutParser.carouselSettings(layout.opt("carousel")) else null
            val width = case.getDouble("frame_width") + (carousel?.let { it.slideSize * (it.insetDp + it.gapDp) } ?: 0)
            val goals = HashSet<String>()
            case.optJSONArray("goals_done")?.let { for (i in 0 until it.length()) goals.add(it.getString(i)) }
            val env = RenderEnvironment(
                Math.round(width * density).toInt(), density, RenderEnvironment.textScale(setting.toFloat(), cap.toFloat()),
                RenderEnvironment.matchTextScale(setting.toFloat()), rtl, dark, java.time.Instant.parse(case.optString("clock", "2026-01-01T00:00:00Z")).toEpochMilli(), goals,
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
            // The reference lays out every tap a layout has: the app here handles each custom action it names
            val keys = Regex("\"type\": ?\"custom\", ?\"key\": ?\"([a-z0-9_]+)\"").findAll(layout.toString()).map { it.groupValues[1] }.toSet()
            return RenderInput(format, layout, texts, images, ActionPolicy(customKeys = keys), env, sharedHeight)
        }

        fun plan(case: JSONObject, variant: JSONObject, density: Float = 1f): MessagePlan {
            val input = input(
                asTheReferenceHasThem(case), MessageFormat.of(case.getString("format"))!!, variant.getDouble("text_setting"), variant.getDouble("text_cap"),
                variant.getString("direction") == "rtl", variant.getString("appearance") == "dark", density,
            )
            // L88: a design with a Question or a Reveal block is in the suite once for each state of the block
            if (case.has("state")) inState?.invoke(input, case.getString("state"))
            return engine().plan(input, Deadline(60_000))
        }

        /** Puts the block of a message into a state before it is laid out; set by the tests of what draws the blocks. */
        @JvmField
        var inState: ((RenderInput, String) -> Unit)? = null

        /**
         * A phone shows a message only with all its pictures (it waits with `asset_missing` before layout), where
         * the reference lays out a picture whose size it doesn't know. One design pins that, and gets here what the
         * reference assumes: in `sizes_and_clamps` a picture the phone doesn't have is 16 : 9 (L35), so the reader
         * gives it a 16 x 9 picture. (A caption whose text id has no words is an empty caption on a phone as in the
         * reference, L39, so `countdown_states` is read as it is.)
         */
        fun asTheReferenceHasThem(case: JSONObject): JSONObject {
            if (case.getString("name") != "sizes_and_clamps") return case
            val out = JSONObject(case.toString())
            val layout = out.getJSONObject("layout").toString()
            val images = out.getJSONObject("images")
            for (id in Regex("\"asset_id\": ?\"([A-Za-z0-9_]+)\"").findAll(layout).map { it.groupValues[1] }) if (!images.has(id)) images.put(id, JSONArray().put(16).put(9))
            return out
        }

        /**
         * L63: a rotating place: each message laid out alone (one refused on its own is left out), then again at the
         * tallest height in device units, as a place does it.
         */
        fun rotation(rotation: JSONObject, variant: JSONObject, density: Float = 1f): List<MessagePlan> {
            val messages = rotation.getJSONArray("messages")
            val pictures = rotation.optJSONObject("images") ?: cases().getJSONObject(0).getJSONObject("images")
            fun one(i: Int, shared: Double): MessagePlan? {
                val message = messages.getJSONObject(i)
                val case = JSONObject().put("layout", message.getJSONObject("layout")).put("texts", message.getJSONObject("texts"))
                    .put("images", pictures).put("frame_width", rotation.getDouble("frame_width")).put("clock", rotation.getString("clock"))
                    .put("goals_done", rotation.getJSONArray("goals_done"))
                return try {
                    engine().plan(
                        input(case, MessageFormat.of(message.getString("format"))!!, variant.getDouble("text_setting"), variant.getDouble("text_cap"),
                            variant.getString("direction") == "rtl", variant.getString("appearance") == "dark", density, shared),
                        Deadline(60_000),
                    )
                } catch (e: Refused) {
                    null
                }
            }
            val alone = (0 until minOf(5, messages.length())).mapNotNull { i -> one(i, Double.NaN)?.let { i to it } }
            val tallest = alone.maxOfOrNull { (_, p) -> p.frames.single().let { it.heightUnits * p.env.scale(it.mode) } } ?: return emptyList()
            return alone.map { (i, _) -> one(i, tallest)!! }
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
