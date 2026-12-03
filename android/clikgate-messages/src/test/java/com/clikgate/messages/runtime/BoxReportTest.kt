package com.clikgate.messages.runtime

import android.util.TypedValue
import android.view.View
import android.widget.FrameLayout
import com.clikgate.messages.internal.image.ImageMemory
import com.clikgate.messages.internal.layout.FontWeights
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.runtime.BoxReport
import com.clikgate.messages.internal.runtime.PreviewRenderer
import com.clikgate.messages.internal.view.MessageTextView
import com.clikgate.messages.internal.view.Mounter
import com.clikgate.messages.testkit.Layouts.arr
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import com.clikgate.messages.testkit.TestComponents
import com.clikgate.messages.testkit.TestStyles
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment

/**
 * What the module says it drew (for the preview service and the setup check): every block's box on screen after
 * every transform, in device units, with the values it was drawn with; and the text rules every platform shares.
 */
@RunWith(RobolectricTestRunner::class)
internal class BoxReportTest : MessageTest() {
    private val components = TestComponents.all()
    private val engine = LayoutEngine(components, TestStyles)
    private val mounter = Mounter(components)

    private class Drawn(val frame: FramePlan, val surface: View, val root: FrameLayout)

    private val padded = message(
        container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")),
    )

    /** Plans and builds [content], and puts it [left], [top] pixels into a 1080 x 1920 picture. */
    private fun draw(content: JSONObject, env: RenderEnvironment = Rig.env(), left: Int = 0, top: Int = 0): Drawn {
        // Drawn the way the preview service's harness and the setup check draw: in one call, off any screen
        val result = PreviewRenderer.render(app, Rig.input(content, env = env), engine, mounter, ImageMemory(256L * 1024 * 1024, false))
        assertNull("drawn, not skipped", result.skipped)
        val (frame, surface) = result.frames[0]
        val root = FrameLayout(app)
        root.addView(surface, FrameLayout.LayoutParams(frame.widthPx, frame.heightPx).apply { leftMargin = left; topMargin = top })
        root.measure(View.MeasureSpec.makeMeasureSpec(1080, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(1920, View.MeasureSpec.EXACTLY))
        root.layout(0, 0, 1080, 1920)
        return Drawn(frame, surface, root)
    }

    private fun boxes(d: Drawn, density: Float = 2f): Map<String, JSONObject> =
        BoxReport.of(d.frame, d.surface, d.root, density).associate { it.id to it.json() }

    private fun rect(box: JSONObject) = listOf(box.getDouble("x"), box.getDouble("y"), box.getDouble("w"), box.getDouble("h"))

    @Test
    fun everyBlockIsReportedWhereItIsOnScreenInDeviceUnits() {
        val d = draw(padded, left = 40, top = 100)
        val list = BoxReport.of(d.frame, d.surface, d.root, 2f)
        assertEquals("in painting order", listOf("root", "h", "b", "btn"), list.map { it.id })
        assertEquals(listOf("container", "heading", "text", "button"), list.map { it.type })
        val boxes = boxes(d)
        // The surface sits 40 x 100 pixels (20 x 50 units) into the picture
        assertEquals(listOf(20.0, 50.0, 360.0, 140.5), rect(boxes.getValue("root")))
        assertEquals(listOf(36.0, 66.0, 328.0, 27.5), rect(boxes.getValue("h")))
        assertEquals(listOf(36.0, 130.5, 100.0, 44.0), rect(boxes.getValue("btn")))

        val root = boxes.getValue("root")
        assertEquals("#FFFFFF", root.getString("background"))
        assertEquals(1.0, root.getDouble("opacity"), 0.0)
        assertFalse("a container has no text", root.has("text_color") || root.has("font_size") || root.has("lines"))

        val heading = boxes.getValue("h")
        assertFalse(heading.has("background"))
        assertEquals("#1A1A1A", heading.getString("text_color"))
        assertEquals(22.0, heading.getDouble("font_size"), 0.0)
        assertEquals(700, heading.getInt("font_weight"))
        assertEquals(1, heading.getInt("lines"))
        assertEquals("Fund your wallet: 16 letters of half an em", 176.0, heading.getDouble("text_width"), 0.0)
        assertFalse(heading.has("truncated"))

        val button = boxes.getValue("btn")
        assertEquals("#1A1A1A", button.getString("background"))
        assertEquals("#FFFFFF", button.getString("text_color"))
        assertEquals(12.0, button.getDouble("corner_radius"), 0.0)
        assertEquals(15.0, button.getDouble("font_size"), 0.0)
        assertEquals(600, button.getInt("font_weight"))
    }

    @Test
    fun aDesignScaledToANarrowerPlaceReportsTheSizesItWasDrawnAt() {
        // 540 pixels at 2 pixels a unit: the 360-unit design is drawn at three quarters of its size
        val d = draw(padded, env = Rig.env(widthPx = 540))
        val boxes = boxes(d)
        assertEquals(listOf(0.0, 0.0, 270.0), rect(boxes.getValue("root")).take(3))
        assertEquals(listOf(12.0, 12.0, 246.0), rect(boxes.getValue("h")).take(3))
        assertEquals(16.5, boxes.getValue("h").getDouble("font_size"), 0.0)
        assertEquals(132.0, boxes.getValue("h").getDouble("text_width"), 0.0)
        assertEquals(9.0, boxes.getValue("btn").getDouble("corner_radius"), 0.0)
        assertEquals(75.0, boxes.getValue("btn").getDouble("w"), 0.0)
    }

    @Test
    fun rightToLeftAndMovedOrScaledSurfacesAreReportedAsTheyAppear() {
        // Mirrored: the button that starts 16 units from the left ends 16 units from the right
        val mirrored = boxes(draw(padded, env = Rig.env(rtl = true)))
        assertEquals(listOf(244.0, 80.5, 100.0, 44.0), rect(mirrored.getValue("btn")))

        // A surface that is moved and scaled (an overlay settling into place) is reported after the transform
        val d = draw(padded, left = 40, top = 100)
        d.surface.translationY = 30f
        assertEquals(listOf(20.0, 65.0, 360.0, 140.5), rect(boxes(d).getValue("root")))
        d.surface.translationY = 0f
        d.surface.pivotX = 0f
        d.surface.pivotY = 0f
        d.surface.scaleX = 0.5f
        d.surface.scaleY = 0.5f
        assertEquals(listOf(20.0, 50.0, 180.0, 70.25), rect(boxes(d).getValue("root")))
        assertEquals(listOf(28.0, 90.25, 50.0, 22.0), rect(boxes(d).getValue("btn")))

        // A surface that isn't inside the picture has no boxes at all (never wrong ones)
        assertTrue(BoxReport.of(d.frame, d.surface, FrameLayout(app), 2f).isEmpty())
        assertTrue(BoxReport.of(d.frame, d.surface, d.root, 0f).isEmpty())
    }

    @Test
    fun gradientsShadowsAndOpacityAreReportedAsDrawn() {
        val content = message(
            container(
                "root",
                container(
                    "card", text(),
                    style = obj(
                        "background" to "#FFFFFF80", "opacity" to 0.5, "corner_radius" to 200,
                        "shadow" to obj("x" to 0, "y" to 4, "blur" to 8, "spread" to 2, "color" to "#00000040"),
                    ),
                ),
                style = obj(
                    "padding" to 16, "opacity" to 0.8,
                    // No angle, no places: top to bottom, spread evenly
                    "background" to obj("gradient" to obj("stops" to arr(obj("color" to "#1E3A8A"), obj("color" to "#6D28D9"), obj("color" to "#ffffff")))),
                ),
            ),
        )
        val boxes = boxes(draw(content))
        val root = boxes.getValue("root")
        assertEquals("gradient", root.getString("background"))
        val gradient = root.getJSONObject("gradient")
        assertEquals("linear", gradient.getString("type"))
        assertEquals(180.0, gradient.getDouble("angle"), 0.0)
        val stops = gradient.getJSONArray("stops")
        assertEquals(listOf("#1E3A8A" to 0.0, "#6D28D9" to 0.5, "#FFFFFF" to 1.0), (0 until stops.length()).map { stops.getJSONObject(it).let { s -> s.getString("color") to s.getDouble("offset") } })
        assertEquals(0.8, root.getDouble("opacity"), 0.0)
        assertFalse(root.has("shadow"))

        val card = boxes.getValue("card")
        assertEquals("a colour that isn't opaque keeps its alpha", "#FFFFFF80", card.getString("background"))
        assertEquals("its own opacity, not multiplied by its container's", 0.5, card.getDouble("opacity"), 0.0)
        val shadow = card.getJSONObject("shadow")
        assertEquals("#00000040", shadow.getString("color"))
        assertEquals(listOf(0.0, 4.0, 8.0, 2.0), listOf(shadow.getDouble("x"), shadow.getDouble("y"), shadow.getDouble("blur"), shadow.getDouble("spread")))
        // Drawn at three quarters of its size, the shadow is reported at three quarters too
        val small = boxes(draw(content, env = Rig.env(widthPx = 540))).getValue("card").getJSONObject("shadow")
        assertEquals(listOf(0.0, 3.0, 6.0, 1.5), listOf(small.getDouble("x"), small.getDouble("y"), small.getDouble("blur"), small.getDouble("spread")))
        // A corner is never rounder than half the box
        assertEquals(card.getDouble("h") / 2, card.getDouble("corner_radius"), 0.001)
    }

    @Test
    fun onlyTheListedControlsAreReportedAsChrome() {
        val d = draw(padded)
        val close = View(app)
        d.root.addView(close, FrameLayout.LayoutParams(64, 64).apply { leftMargin = 600; topMargin = 20 })
        d.root.measure(View.MeasureSpec.makeMeasureSpec(1080, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(1920, View.MeasureSpec.EXACTLY))
        d.root.layout(0, 0, 1080, 1920)
        val reported = BoxReport.chrome("\$close", MessageFormat.DIALOG, close, d.root, 2f)!!
        val box = reported.json()
        assertEquals("chrome", box.getString("type"))
        assertEquals(listOf(300.0, 10.0, 32.0, 32.0), rect(box))
        assertEquals("nothing but its place", setOf("id", "type", "x", "y", "w", "h"), box.keys().asSequence().toSet())

        // Each kind of message has its own controls, and no others
        val overlay = setOf("\$close", "\$handle")
        val carousel = setOf("\$indicator", "\$previous", "\$next", "\$peek", "\$peek_previous")
        for (format in MessageFormat.values()) {
            val allowed = when (format) {
                MessageFormat.BOTTOM_SHEET, MessageFormat.DIALOG, MessageFormat.FULL_SCREEN -> overlay
                MessageFormat.INLINE_CAROUSEL -> carousel
                MessageFormat.INLINE_BANNER, MessageFormat.INLINE_CARD -> emptySet()
            }
            assertEquals(format.name, allowed, BoxReport.chromeOf(format))
            for (id in overlay + carousel) {
                assertEquals("$id for $format", id in allowed, BoxReport.chrome(id, format, close, d.root, 2f) != null)
            }
            // A scrim, a sheet or a dialog card is what sits under the message: never reported
            assertNull(BoxReport.chrome("\$scrim", format, close, d.root, 2f))
            assertNull(BoxReport.chrome("close", format, close, d.root, 2f))
        }
        assertNull("not in the picture", BoxReport.chrome("\$close", MessageFormat.DIALOG, View(app), d.root, 2f))

        // The size rules: one control, and all of them together
        assertNull(BoxReport.chromeProblem(listOf(reported), 328f, 200f))
        assertNull(BoxReport.chromeProblem(emptyList(), 328f, 200f))
        fun control(id: String, format: MessageFormat, w: Int, h: Int): com.clikgate.messages.internal.runtime.ReportedBox {
            val view = View(app)
            d.root.addView(view, FrameLayout.LayoutParams(w * 2, h * 2))
            d.root.measure(View.MeasureSpec.makeMeasureSpec(1080, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(1920, View.MeasureSpec.EXACTLY))
            d.root.layout(0, 0, 1080, 1920)
            return BoxReport.chrome(id, format, view, d.root, 2f)!!
        }
        assertNull(BoxReport.chromeProblem(listOf(control("\$indicator", MessageFormat.INLINE_CAROUSEL, 160, 64)), 328f, 200f))
        assertNotNull("too long", BoxReport.chromeProblem(listOf(control("\$indicator", MessageFormat.INLINE_CAROUSEL, 161, 10)), 328f, 200f))
        assertNotNull("too thick", BoxReport.chromeProblem(listOf(control("\$handle", MessageFormat.BOTTOM_SHEET, 65, 65)), 328f, 2000f))
        assertNull(BoxReport.chromeProblem(listOf(control("\$peek", MessageFormat.INLINE_CAROUSEL, 32, 64)), 328f, 200f))
        assertNotNull("a wide peek", BoxReport.chromeProblem(listOf(control("\$peek", MessageFormat.INLINE_CAROUSEL, 66, 64)), 328f, 200f))
        // A quarter of the message at most, all together: 3 controls of 100 x 60 over a 328 x 200 message is more
        val three = (0 until 3).map { control("\$next", MessageFormat.INLINE_CAROUSEL, 100, 60) }
        assertNull(BoxReport.chromeProblem(three.take(2), 328f, 200f))
        assertNotNull(BoxReport.chromeProblem(three, 328f, 200f))
    }

    // ------------------------------------------------------------------------------------------ text rules

    @Test
    fun aWeightIsDrawnWithTheSameFontOnEveryPlatform() {
        fun pick(wanted: Int, vararg available: Int) = FontWeights.pick(wanted, available)
        // The exact weight when the font has it
        assertEquals(600, pick(600, 400, 600, 700))
        // Above 500: the next heavier, else the heaviest lighter one
        assertEquals(700, pick(600, 400, 700))
        assertEquals(700, pick(600, 100, 500, 700, 900))
        assertEquals(500, pick(600, 400, 500))
        assertEquals(400, pick(900, 400))
        // Below 400: the next lighter, else the lightest heavier one
        assertEquals(100, pick(300, 100, 400))
        assertEquals(400, pick(300, 400, 700))
        assertEquals(900, pick(100, 900))
        // From 400 to 500: the closest, the heavier of two equally close
        assertEquals(500, pick(400, 300, 500))
        assertEquals(600, pick(500, 400, 600))
        assertEquals(500, pick(450, 400, 500))
        assertEquals(300, pick(500, 300, 900))
        assertEquals(400, pick(500, 400, 700))
        // Whatever order the weights are listed in
        assertEquals(700, pick(600, 900, 700, 400))
    }

    @Test
    fun textGrowsWithThePhonesSettingEvenlyAndOnlyUpToTheCap() {
        assertEquals(1.0, RenderEnvironment.textScale(1f, 1.15f), 0.0)
        assertEquals(1.15, RenderEnvironment.textScale(1.3f, 1.15f), 0.0)
        assertEquals(1.1, RenderEnvironment.textScale(1.1f, 1.15f), 0.0)
        assertEquals(1.3, RenderEnvironment.textScale(2f, 1.3f), 0.0)
        assertEquals("a setting below 1.0 lays out at 1.0", 1.0, RenderEnvironment.textScale(0.85f, 1.15f), 0.0)
        assertEquals("no cap is ever above 1.3", 1.3, RenderEnvironment.textScale(2f, 5f), 0.0)
        assertEquals("a cap below 1.15 counts as 1.15", 1.15, RenderEnvironment.textScale(1.5f, 0.5f), 0.0)
        assertEquals(1.0, RenderEnvironment.textScale(Float.NaN, 1.15f), 0.0)
        assertEquals("a cap that is not a number is the most, 1.3", 1.2, RenderEnvironment.textScale(1.2f, Float.NaN), 0.0)
        assertEquals(1.0, RenderEnvironment.textScale(0f, 1.15f), 0.0)

        // On a phone set to very large text
        RuntimeEnvironment.setFontScale(1.5f)
        assertEquals(1.15, RenderEnvironment.textScale(app, 1.15f), 0.0)
        assertEquals(1.3, RenderEnvironment.textScale(app, 1.3f), 0.0)
        // The planned size is the size on screen: the system doesn't scale message text a second time
        val view = MessageTextView(app)
        view.textSize = 20f
        assertEquals(20f, view.paint.textSize, 0f)
        view.setTextSize(TypedValue.COMPLEX_UNIT_PX, 31f)
        assertEquals(31f, view.paint.textSize, 0f)
        val density = app.resources.displayMetrics.density
        view.setTextSize(TypedValue.COMPLEX_UNIT_SP, 10f)
        assertEquals("sp is taken as dp", 10f * density, view.paint.textSize, 0.001f)
    }

    @Test
    fun aCentredCarouselReportsTheEdgesOfBothNeighbours() {
        val root = FrameLayout(app)
        fun edge(id: String, w: Int): com.clikgate.messages.internal.runtime.ReportedBox {
            val view = View(app)
            root.addView(view, FrameLayout.LayoutParams(w * 2, 200))
            root.measure(View.MeasureSpec.makeMeasureSpec(1080, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(1920, View.MeasureSpec.EXACTLY))
            root.layout(0, 0, 1080, 1920)
            return BoxReport.chrome(id, MessageFormat.INLINE_CAROUSEL, view, root, 2f)!!
        }
        assertTrue("\$peek_previous" in BoxReport.chromeOf(MessageFormat.INLINE_CAROUSEL))
        assertNull(BoxReport.chrome("\$peek_previous", MessageFormat.INLINE_CARD, View(app), root, 2f))
        // The widest inset (64) shows on each side, and the edges don't count towards the controls' share
        assertNull(BoxReport.chromeProblem(listOf(edge("\$peek_previous", 64), edge("\$peek", 64)), 328f, 100f))
        assertNotNull("wider than any inset", BoxReport.chromeProblem(listOf(edge("\$peek_previous", 66)), 328f, 100f))
        assertNull(BoxReport.chromeProblem(listOf(edge("\$peek", 65), edge("\$indicator", 60)), 328f, 100f))
    }
}
