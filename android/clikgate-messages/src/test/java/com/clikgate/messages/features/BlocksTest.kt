package com.clikgate.messages.features

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Typeface
import android.view.View
import androidx.core.view.ViewCompat
import com.clikgate.messages.internal.blocks.BlockView
import com.clikgate.messages.internal.blocks.Blocks
import com.clikgate.messages.internal.blocks.Fonts
import com.clikgate.messages.internal.blocks.Gauge
import com.clikgate.messages.internal.image.ImageMemory
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.DesignMode
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.ImageSource
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.runtime.PreviewRenderer
import com.clikgate.messages.internal.runtime.PreviewResult
import com.clikgate.messages.internal.theme.AppTheme
import com.clikgate.messages.internal.theme.Styles
import com.clikgate.messages.internal.view.Mounter
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.arr
import com.clikgate.messages.testkit.Layouts.block
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.image
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The block components and the design modes, against the design-frame rules every renderer follows. */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class BlocksTest : MessageTest() {
    private val theme = AppTheme()
    private var result: PreviewResult? = null

    @After
    fun close() {
        result?.session?.close()
        Fonts.faces = null
        BlockView.sdk = android.os.Build.VERSION.SDK_INT
    }

    /**
     * Draws as a hardware canvas before Android 9 does: shapes without their shadow layer (only text keeps it).
     * The rest is an ordinary canvas over a bitmap, so what was drawn can be read back.
     */
    private class OldHardwareCanvas(bitmap: Bitmap) : Canvas(bitmap) {
        override fun isHardwareAccelerated(): Boolean = true

        override fun drawPath(path: Path, paint: Paint) {
            super.drawPath(path, Paint(paint).also { it.clearShadowLayer() })
        }
    }

    /** The box [id] drawn alone into a bitmap with [margin] pixels around it, on [canvas]. */
    private fun drawn(r: PreviewResult, id: String, margin: Int, canvas: (Bitmap) -> Canvas): Pair<Bitmap, View> {
        val surface = r.frames[0].second
        surface.measure(View.MeasureSpec.UNSPECIFIED, View.MeasureSpec.UNSPECIFIED)
        surface.layout(0, 0, surface.measuredWidth, surface.measuredHeight)
        val v = surface.viewOf(id)!!
        val bitmap = Bitmap.createBitmap(v.width + 2 * margin, v.height + 2 * margin, Bitmap.Config.ARGB_8888)
        val c = canvas(bitmap)
        c.translate(margin.toFloat(), margin.toFloat())
        v.draw(c)
        return bitmap to v
    }

    private fun render(
        content: JSONObject,
        format: MessageFormat = MessageFormat.INLINE_CARD,
        texts: Map<String, String> = Layouts.TEXTS,
        env: RenderEnvironment = Rig.env(),
        images: Map<String, ImageSource> = emptyMap(),
    ): PreviewResult {
        val components = BlockComponents()
        Blocks.registerInto(components)
        val r = PreviewRenderer.render(
            app, Rig.input(content, format, texts, images, env = env), LayoutEngine(components, Styles { theme }), Mounter(components),
            ImageMemory(64L * 1024 * 1024, false),
        )
        result = r
        return r
    }

    private fun frame(r: PreviewResult, i: Int = 0): FramePlan = r.plan!!.frames[i]

    private fun box(r: PreviewResult, id: String, frame: Int = 0): PlacedBlock = frame(r, frame).blocks.first { it.block.id == id }

    private fun near(expected: Float, actual: Float, what: String) = assertEquals(what, expected.toDouble(), actual.toDouble(), 0.01)

    private fun near(expected: Float, actual: Double, what: String) = assertEquals(what, expected.toDouble(), actual, 0.01)

    private fun near(expected: Double, actual: Double, what: String) = assertEquals(what, expected, actual, 0.01)

    @Test
    fun aCustomCardFollowsTheDesignFrameDefaults() {
        val r = render(message(container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8))))
        assertNull(r.skipped)
        val h = box(r, "h")
        near(16f, h.x, "heading x")
        near(16f, h.y, "heading y")
        near(328f, h.w, "the heading fills its width")
        near(27.5f, h.h, "22 x 1.25")
        assertEquals(700, h.text!!.fontWeight)
        near(21f, box(r, "b").h, "15 x 1.4")
        val btn = box(r, "btn")
        near(44f, btn.h, "a button is at least 44 tall")
        assertTrue("a button is as wide as its label plus 20 each side", btn.w > 40f && btn.w < 200f)
        near(16f, btn.x, "and lines up at the start")
        near(16 + 27.5f + 8 + 21 + 8 + 44 + 16, frame(r).heightUnits, "the card's height")
        // Pixels: the frame is scaled evenly to 720 px
        assertEquals(2.0, frame(r).pxPerUnit, 0.0)
        assertEquals(Math.round(h.y * 2).toInt(), h.top)
    }

    @Test
    fun badgesIconsSpacersAndDividersKeepTheirSizes() {
        val root = container(
            "root",
            block("badge", "bd", "text" to "heading"),
            block("icon", "i1", "name" to "gift", "style" to obj("size" to "small")),
            block("icon", "i2", "name" to "star"),
            block("icon", "i3", "name" to "trophy", "style" to obj("size" to "large")),
            block("spacer", "sp", "size" to "large"),
            block("divider", "dv"),
        )
        val r = render(message(root))
        val badge = box(r, "bd")
        near(12 * 1.25f + 8f, badge.h, "badge height")
        assertTrue(badge.style.pill)
        assertEquals(600, badge.text!!.fontWeight)
        near(16f, box(r, "i1").w, "small icon")
        near(24f, box(r, "i2").w, "medium icon")
        near(32f, box(r, "i3").h, "large icon")
        near(24f, box(r, "sp").h, "large spacer")
        near(1f, box(r, "dv").h, "a divider is one unit")
        assertEquals(0xFFE0E0E0.toInt(), box(r, "dv").style.background)
    }

    @Test
    fun aCountdownShowsDaysHoursMinutesAndSecondsAndHidesWhenItEnds() {
        val clock = 1_767_225_600_000L // 2026-01-01T00:00:00Z
        val to = "2026-01-02T02:03:04Z"
        val root = container("root", block("countdown", "cd", "to" to to, "label" to "body"))
        val r = render(message(root), env = Rig.env(clock = clock))
        val cd = box(r, "cd")
        assertEquals("1d 02:03:04", (cd.payload as Gauge).digits!!.lines[0])
        near(13 * 1.4f + 4f + 28 * 1.2f, cd.h, "caption, gap, digits")
        assertEquals("1d 02:03:04", Blocks.countdown(clock + 93_784_000L, clock))
        val ended = render(message(container("root", heading(), block("countdown", "cd", "to" to "2025-12-31T00:00:00Z"))), env = Rig.env(clock = clock))
        assertTrue("an ended countdown that hides isn't there", frame(ended).blocks.none { it.block.id == "cd" })
    }

    @Test
    fun aProgressBarCountsTheGoalsReached() {
        val root = container("root", block("progress", "pg", "goal_keys" to arr("signed_up", "kyc_done", "funded")))
        val r = render(message(root), env = Rig.env(goals = setOf("signed_up", "kyc_done")))
        val g = box(r, "pg").payload as Gauge
        assertEquals(2, g.done)
        assertEquals(3, g.total)
        near(8f, box(r, "pg").h, "the bar alone")
    }

    @Test
    fun longTextInAFixedBoxShrinksDownTo85PercentWhenTheDesignSaysSo() {
        val long = "Add money to your wallet in a minute and pay every bill without leaving the app at all"
        val layered = container(
            "root",
            block("text", "t", "text" to "body", "style" to obj("position" to obj("x" to 0, "y" to 0, "w" to 120, "h" to 30))),
            direction = "layered",
        )
        val wrap = render(message(layered), texts = mapOf("body" to long))
        val shrink = render(message(layered, "custom", "text_overflow" to "shrink"), texts = mapOf("body" to long))
        val normal = box(wrap, "t").text!!.fontSize
        val small = box(shrink, "t").text!!.fontSize
        near(15f, normal, "wrap keeps the size")
        assertTrue("shrunk: $small", small < 15f && small >= 15f * 0.85f - 0.001f)
        assertTrue("text is never cut: the box grows", box(wrap, "t").h > 30f)
    }

    @Test
    fun matchMyAppTakesSizesWeightsColoursAndCornersFromTheTheme() {
        theme.set(mapOf("primary" to 0xFF0B5FFF.toInt(), "surface" to 0xFFFAFAFA.toInt()), emptyMap())
        theme.corner = 20f
        val r = render(Layouts.card("match_app"))
        val root = box(r, "root")
        assertEquals(0xFFFAFAFA.toInt(), root.style.background)
        near(20f, root.style.cornerRadius, "the app's corner radius")
        near(16f, root.style.padLeft, "medium padding")
        val h = box(r, "h")
        near(20f * 1.25f, h.h, "a medium heading")
        assertEquals(600, h.text!!.fontWeight)
        val btn = box(r, "btn")
        assertEquals(0xFF0B5FFF.toInt(), btn.style.background)
        assertEquals(0xFFFFFFFF.toInt(), btn.style.color)
        // Dark: the brand colour stays, the surface takes the dark palette
        val dark = render(Layouts.card("match_app"), env = Rig.env(dark = true))
        assertEquals(0xFF1F2937.toInt(), box(dark, "root").style.background)
        assertEquals(0xFF0B5FFF.toInt(), box(dark, "btn").style.background)
    }

    @Test
    fun rightToLeftLanguagesMirrorEveryBox() {
        val row = container("root", block("icon", "ic", "name" to "gift"), text(), direction = "horizontal", style = obj("padding" to 16, "spacing" to 8))
        val ltr = render(message(row))
        val rtl = render(message(row), env = Rig.env(rtl = true))
        near(16f, box(ltr, "ic").x, "the icon starts on the left")
        near(360f - 16f - 24f, box(rtl, "ic").x, "and on the right for right-to-left")
        near(360f - box(ltr, "b").x - box(ltr, "b").w, box(rtl, "b").x, "the text mirrors")
    }

    @Test
    fun eachWeightIsDrawnWithTheNearestWeightTheAppIncludes() {
        Fonts.faces = mapOf(400 to Typeface.DEFAULT, 700 to Typeface.DEFAULT_BOLD)
        assertEquals(700, Fonts.picked(600))
        assertEquals(400, Fonts.picked(300))
        assertEquals(400, Fonts.picked(500))
        assertEquals(700, Fonts.picked(900))
        val r = render(message(container("root", block("text", "t", "text" to "body", "style" to obj("font_weight" to 600)))))
        assertEquals(700, box(r, "t").text!!.fontWeight)
    }

    @Test
    fun screenReadersGetHeadingsButtonsAndImageDescriptionsButNotDecoration() {
        val picture = Rig.image(app, 400, 200)
        val root = container("root", heading(), image(), block("icon", "ic", "name" to "bell"), button(), style = obj("background" to "#FFFFFF"))
        val r = render(message(root), images = mapOf(Layouts.ASSET to picture))
        val surface = r.frames[0].second
        assertTrue(ViewCompat.isAccessibilityHeading(surface.viewOf("h")!!))
        assertEquals("A wallet", surface.viewOf("img")!!.contentDescription)
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO, surface.viewOf("ic")!!.importantForAccessibility)
        assertEquals("android.widget.Button", surface.viewOf("btn")!!.accessibilityClassName)
        assertTrue(surface.viewOf("btn")!!.hasOnClickListeners())
    }

    @Test
    fun aGradientIsReadAsCssDrawsIt() {
        val root = container("root", heading(), style = obj("background" to obj("gradient" to obj("stops" to arr(obj("color" to "#1E3A8A"), obj("color" to "#6D28D9"))))))
        val r = render(message(root))
        val s = box(r, "root").style
        assertEquals(180f, s.gradientAngle)
        assertEquals(listOf(0f, 1f), s.gradientStops!!.map { it.at })
        assertEquals(DesignMode.CUSTOM, frame(r).mode)
    }

    @Test
    fun aShadowsSpreadIsReadFromTheLayoutAndKeptWithItsStyle() {
        val root = container("root", heading(), style = obj("background" to "#FFFFFF", "shadow" to obj("y" to 4, "blur" to 12, "spread" to 2, "color" to "#00000040")))
        val r = render(message(root))
        near(2f, box(r, "root").style.shadowSpread, "the spread")
        near(0f, box(r, "h").style.shadowSpread, "no shadow, no spread")
    }

    @Test
    fun aShadowIsDrawnOnPhonesWhoseHardwareCanvasLeavesShadowsOfShapesOut() {
        val shadow = obj("y" to 8, "blur" to 16, "color" to "#000000CC")
        val root = container("root", container("box", heading(), style = obj("background" to "#FFFFFF", "corner_radius" to 8, "shadow" to shadow)), style = obj("padding" to 24))
        val margin = 60
        // A phone from Android 9 on: the platform draws the shadow layer
        val (modern, view) = drawn(render(message(root)), "box", margin) { Canvas(it) }
        result?.session?.close()
        // Android 8 with hardware drawing
        BlockView.sdk = 26
        val (old, _) = drawn(render(message(root)), "box", margin) { OldHardwareCanvas(it) }
        // Just below the box, where the shadow falls (8 units down: 16 pixels)
        val x = margin + view.width / 2
        val y = margin + view.height + 10
        val expected = Color.alpha(modern.getPixel(x, y))
        val got = Color.alpha(old.getPixel(x, y))
        assertTrue("there is a shadow on a newer phone: $expected", expected > 40)
        assertTrue("and on an older one, about as dark: $got against $expected", Math.abs(got - expected) <= expected / 4 + 8)
        // Above the box the shadow is lighter (it falls downwards), and inside the box nothing of it shows
        assertTrue(Color.alpha(old.getPixel(x, margin - 6)) < got)
        assertEquals(Color.WHITE, old.getPixel(x, margin + view.height / 2))
    }

    @Test
    fun theWordsAroundAMessageAreInTheAppsLanguageForYorubaHausaIgboAndPidgin() {
        for (lang in listOf("yo", "ha", "ig", "pcm")) {
            val config = android.content.res.Configuration(app.resources.configuration)
            config.setLocale(java.util.Locale.forLanguageTag(lang))
            val c = app.createConfigurationContext(config)
            val close = c.getString(com.clikgate.messages.R.string.clikgate_msg_close)
            val slide = c.getString(com.clikgate.messages.R.string.clikgate_msg_slide, 2, 4)
            assertFalse("$lang: $close", close == "Close")
            assertFalse("$lang: $slide", slide == "Slide 2 of 4")
            assertTrue("$lang: $slide", slide.contains("2") && slide.contains("4"))
        }
    }

    @Test
    fun aSpreadShadowShowsAroundTheBoxNotTheBoxsOwnColour() {
        val shadow = obj("blur" to 0, "spread" to 6, "color" to "#FF0000")
        val root = container("root", container("box", heading(), style = obj("background" to "#FFFFFF", "shadow" to shadow)), style = obj("padding" to 24))
        val (bitmap, view) = drawn(render(message(root)), "box", 40) { Canvas(it) }
        // 6 units of spread are 12 pixels all round: the ring is the shadow's colour
        assertEquals(Color.RED, bitmap.getPixel(40 + view.width / 2, 40 + view.height + 6))
        assertEquals(Color.RED, bitmap.getPixel(40 - 6, 40 + view.height / 2))
        assertEquals(Color.WHITE, bitmap.getPixel(40 + view.width / 2, 40 + view.height / 2))
    }
}
