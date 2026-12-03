package com.clikgate.messages.features

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.view.View
import com.clikgate.messages.internal.blocks.Blocks
import com.clikgate.messages.internal.blocks.Chrome
import com.clikgate.messages.internal.carousel.CarouselSlide
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.image.ImageMemory
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.ImageSource
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.runtime.PreviewRenderer
import com.clikgate.messages.internal.runtime.PreviewResult
import com.clikgate.messages.internal.runtime.Prepared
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
import java.io.File
import java.io.FileOutputStream
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Golden screenshots: every block, the three design modes, light and dark, right-to-left, a carousel and a
 * bottom sheet with its controls, drawn by the real components on a 360 dp phone at two pixels per dp. A picture
 * that changes fails the test; `CLIKGATE_RECORD_GOLDENS=1` records them again.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class GoldenTest : MessageTest() {
    private val dir = File(System.getProperty("user.dir"), "src/test/resources/goldens/android")
    private val theme = AppTheme()
    private val results = ArrayList<PreviewResult>()

    @After
    fun close() {
        for (r in results) r.session.close()
    }

    private fun render(content: JSONObject, format: MessageFormat = MessageFormat.INLINE_CARD, env: RenderEnvironment = Rig.env(),
                       images: Map<String, ImageSource> = emptyMap(), texts: Map<String, String> = Layouts.TEXTS): PreviewResult {
        val components = BlockComponents()
        Blocks.registerInto(components)
        val r = PreviewRenderer.render(
            app, Rig.input(content, format, texts, images, env = env), LayoutEngine(components, Styles { theme }), Mounter(components),
            ImageMemory(64L * 1024 * 1024, false),
        )
        results.add(r)
        assertNull("drawn, not skipped", r.skipped)
        return r
    }

    private fun picture(view: View, w: Int, h: Int, margin: Int = 16): Bitmap {
        view.measure(View.MeasureSpec.makeMeasureSpec(w, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(h, View.MeasureSpec.EXACTLY))
        view.layout(0, 0, w, h)
        val bitmap = Bitmap.createBitmap(w + 2 * margin, h + 2 * margin, Bitmap.Config.ARGB_8888)
        bitmap.eraseColor(0xFFF2F2F2.toInt())
        val canvas = Canvas(bitmap)
        canvas.translate(margin.toFloat(), margin.toFloat())
        view.draw(canvas)
        return bitmap
    }

    private fun frames(r: PreviewResult): List<Bitmap> = r.frames.map { (f, s) -> picture(s, f.widthPx, f.heightPx) }

    private fun check(name: String, bitmap: Bitmap) {
        val file = File(dir, "$name.png")
        if (System.getenv("CLIKGATE_RECORD_GOLDENS") == "1" || !file.exists()) {
            dir.mkdirs()
            FileOutputStream(file).use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            if (System.getenv("CLIKGATE_RECORD_GOLDENS") != "1") fail("$name: no golden yet, recorded it (run the tests again)")
            return
        }
        val golden = BitmapFactory.decodeFile(file.path)
        if (golden.width != bitmap.width || golden.height != bitmap.height) {
            fail("$name: ${bitmap.width} x ${bitmap.height}, the golden is ${golden.width} x ${golden.height}")
        }
        var off = 0
        for (y in 0 until golden.height) for (x in 0 until golden.width) {
            val a = golden.getPixel(x, y)
            val b = bitmap.getPixel(x, y)
            var d = 0
            for (shift in intArrayOf(0, 8, 16, 24)) d = maxOf(d, Math.abs(((a ushr shift) and 0xFF) - ((b ushr shift) and 0xFF)))
            if (d > CHANNEL) off++
        }
        val share = off.toDouble() / (golden.width * golden.height)
        if (share > SHARE) {
            File(dir.parentFile, "failed").mkdirs()
            FileOutputStream(File(dir.parentFile, "failed/$name.png")).use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
            fail("$name: ${"%.2f".format(share * 100)}% of pixels differ from the golden")
        }
    }

    private val photo get() = Rig.image(app, 640, 320)

    @Test
    fun customDesignCard() {
        val root = container(
            "root", block("badge", "bd", "text" to "button"), heading(), text(), image(), button(),
            style = obj("padding" to 16, "spacing" to 10, "background" to "#FFFFFF", "corner_radius" to 16, "border" to obj("width" to 1, "color" to "#E5E7EB")),
        )
        check("custom_card", frames(render(message(root), images = mapOf(Layouts.ASSET to photo)))[0])
    }

    @Test
    fun matchMyAppCardLightAndDark() {
        theme.set(mapOf("primary" to 0xFF0B5FFF.toInt(), "accent" to 0xFFF59E0B.toInt()), emptyMap())
        val root = container("root", block("badge", "bd", "text" to "button"), heading(), text(), button(), button("b2", action = obj("type" to "close")).put("variant", "secondary"))
        check("match_card_light", frames(render(message(root, "match_app")))[0])
        check("match_card_dark", frames(render(message(root, "match_app"), env = Rig.env(dark = true)))[0])
    }

    @Test
    fun bannerWithIconsInARowAndRightToLeft() {
        val row = container(
            "root", block("icon", "ic", "name" to "wallet"), text(), button(action = obj("type" to "close")).put("variant", "text"),
            direction = "horizontal", style = obj("padding" to 12, "spacing" to 8, "background" to "#EEF2FF"),
        )
        check("banner_ltr", frames(render(message(row), MessageFormat.INLINE_BANNER))[0])
        check("banner_rtl", frames(render(message(row), MessageFormat.INLINE_BANNER, Rig.env(rtl = true)))[0])
    }

    @Test
    fun everyIcon() {
        val names = com.clikgate.messages.internal.layout.LayoutParser.ICONS.sorted()
        val rows = names.chunked(6).mapIndexed { i, chunk ->
            container("r$i", *chunk.map { n -> block("icon", "i_$n", "name" to n, "style" to obj("size" to "large")) }.toTypedArray(),
                direction = "horizontal", style = obj("spacing" to 12))
        }
        check("icons", frames(render(message(container("root", *rows.toTypedArray(), style = obj("padding" to 12, "spacing" to 12, "background" to "#FFFFFF")))))[0])
    }

    @Test
    fun countdownAndProgress() {
        val clock = 1_767_225_600_000L
        val root = container(
            "root", block("countdown", "cd", "to" to "2026-01-02T02:03:04Z", "label" to "body"),
            block("progress", "pg", "goal_keys" to arr("a", "b", "c"), "label" to "heading"),
            style = obj("padding" to 16, "spacing" to 12, "background" to "#FFFFFF"),
        )
        check("countdown_progress", frames(render(message(root), env = Rig.env(clock = clock, goals = setOf("a"))))[0])
    }

    @Test
    fun layersWithAGradientAndAShadow() {
        val root = container(
            "root",
            block("container", "card", "children" to arr(heading()), "style" to obj(
                "position" to obj("x" to 24, "y" to 40, "w" to 312, "h" to 90), "background" to "#FFFFFF", "corner_radius" to 14,
                "padding" to 16, "shadow" to obj("x" to 0, "y" to 4, "blur" to 12, "color" to "#00000040"),
            )),
            block("text", "t", "text" to "body", "style" to obj("position" to obj("x" to 24, "y" to 150, "w" to 312), "color" to "#FFFFFF")),
            direction = "layered",
            style = obj("height" to 200, "background" to obj("gradient" to obj("angle" to 160, "stops" to arr(obj("color" to "#1E3A8A"), obj("color" to "#6D28D9"))))),
        )
        check("layers_gradient_shadow", frames(render(message(root)))[0])
    }

    @Test
    fun aCarouselHasAFramePerSlide() {
        val r = render(Layouts.carousel(3), MessageFormat.INLINE_CAROUSEL)
        val pictures = frames(r)
        assertTrue(pictures.size == 3)
        pictures.forEachIndexed { i, b -> check("carousel_slide_$i", b) }
    }

    @Test
    fun aCentredCarouselThatLoopsShowsBothNeighbours() {
        // L5, L49: the slide in front centred, the next one after it and the last one, wrapped, before it
        val colours = listOf("#DBEAFE", "#FDE68A", "#BBF7D0")
        val slides = colours.mapIndexed { i, c ->
            obj("id" to "s$i", "design_mode" to "custom", "root" to container("r$i", heading("h$i"), text("t$i"), style = obj("padding" to 16, "spacing" to 8, "background" to c)))
        }
        val content = obj(
            "schema_version" to 1, "slides" to arr(*slides.toTypedArray()),
            "carousel" to obj("slide_size" to "centered_peek", "slide_corner_radius" to 12, "movement" to "swipe", "loop" to true),
        )
        val components = BlockComponents()
        Blocks.registerInto(components)
        val plan = LayoutEngine(components, Styles { theme }).plan(Rig.input(content, MessageFormat.INLINE_CAROUSEL), Deadline(10_000))
        val session = MessageSession(MessageRef("iam_golden", 1))
        val view = CarouselView(app, Mounter(components))
        view.session = session
        view.setSlides(plan.frames.map { CarouselSlide(it, MountContext(session, it, plan.env, Layouts.TEXTS, emptyMap()) { _, _ -> }) }, plan.carousel!!, plan.frames[0].widthPx, plan.heightPx, null)
        picture(view, 720, plan.heightPx)
        idle()
        try {
            check("carousel_centered_loop", picture(view, 720, plan.heightPx))
        } finally {
            session.close()
        }
    }

    @Test
    fun aBottomSheetWithItsHandleAndCloseButton() {
        val r = render(Layouts.card("match_app"), MessageFormat.BOTTOM_SHEET)
        val (plan, surface) = r.frames[0]
        val frame = OverlayFrameView(app, MessageFormat.BOTTOM_SHEET, r.plan!!.dismiss)
        frame.session = r.session
        frame.setContent(surface, plan.widthPx, plan.heightPx, 0)
        val input = Rig.input(Layouts.card("match_app"), MessageFormat.BOTTOM_SHEET)
        Chrome.decorate(frame, Prepared(r.session, input, r.plan, emptyMap()), {})
        check("bottom_sheet", picture(frame, 720, 1600, 0))
    }

    private companion object {
        /** A pixel differs when a channel is off by more than this (anti-aliasing on another machine). */
        const val CHANNEL = 24
        /** At most this share of pixels may differ. */
        const val SHARE = 0.01
    }
}
