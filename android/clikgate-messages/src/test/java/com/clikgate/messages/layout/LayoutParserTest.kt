package com.clikgate.messages.layout

import com.clikgate.messages.internal.layout.Align
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.DesignMode
import com.clikgate.messages.internal.layout.Direction
import com.clikgate.messages.internal.layout.IsoTime
import com.clikgate.messages.internal.layout.LayoutParser
import com.clikgate.messages.internal.layout.Limits
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.ParsedMessage
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.arr
import com.clikgate.messages.testkit.Layouts.block
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.image
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.slide
import com.clikgate.messages.testkit.Layouts.text
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** The layout description, read as strictly as the API that saved it. */
@RunWith(RobolectricTestRunner::class)
internal class LayoutParserTest {
    private fun parse(content: JSONObject, format: MessageFormat = MessageFormat.INLINE_CARD): ParsedMessage =
        LayoutParser.parse(format, content)

    private fun refused(content: JSONObject, format: MessageFormat = MessageFormat.INLINE_CARD): SkipReason = try {
        LayoutParser.parse(format, content)
        fail("accepted: $content")
        throw IllegalStateException()
    } catch (e: Refused) {
        e.reason
    }

    /** A message whose root holds [children]. */
    private fun with(vararg children: JSONObject, mode: String = "custom") = message(container("root", *children), mode)

    private fun styled(style: JSONObject, mode: String = "custom") =
        message(container("root", block("text", "t", "text" to "body", "style" to style)), mode)

    @Test
    fun everyBlockTypeOfSchemaVersionOne() {
        val content = with(
            heading(), text(),
            block("badge", "bd", "text" to "badge", "translation_key" to "home.badge_new"),
            image(),
            button(action = obj("type" to "deep_link", "path" to "/wallet/fund")),
            block("icon", "ic", "name" to "gift", "style" to obj("size" to "large")),
            block("divider", "dv"),
            block("spacer", "sp", "size" to "large"),
            block("countdown", "cd", "to" to "2026-12-25T09:00:00Z", "label" to "ends", "on_end" to "show_zero"),
            block("progress", "pg", "goal_keys" to arr("signed_up", "kyc_completed"), "label" to "steps"),
            container("row", text("t2"), direction = "horizontal"),
        )
        val root = parse(content).frames.single().root
        assertEquals(BlockKind.values().toSet(), (root.children.map { it.kind } + root.kind).toSet())
        val byId = root.children.associateBy { it.id }
        assertEquals("heading", byId.getValue("h").textId)
        assertEquals("home.badge_new", byId.getValue("bd").translationKey)
        assertEquals(Layouts.ASSET, byId.getValue("img").assetId)
        assertEquals("alt", byId.getValue("img").altId)
        assertTrue(byId.getValue("img").cover)
        assertEquals("deep_link", byId.getValue("btn").action!!.getString("type"))
        assertEquals("gift", byId.getValue("ic").icon)
        assertEquals(2, byId.getValue("ic").style.size)
        assertEquals(2, byId.getValue("sp").size)
        assertEquals(1_798_189_200_000L, byId.getValue("cd").toMs)
        assertFalse(byId.getValue("cd").hideAtEnd)
        assertEquals(listOf("signed_up", "kyc_completed"), byId.getValue("pg").goalKeys)
        assertEquals(Direction.HORIZONTAL, byId.getValue("row").direction)
        assertEquals(22, LayoutParser.ICONS.size)
    }

    @Test
    fun aNewerSchemaVersionOrAnUnknownBlockShowsNothing() {
        assertEquals(SkipReason.SCHEMA_VERSION_UNSUPPORTED, refused(Layouts.card().put("schema_version", 2)))
        assertEquals(SkipReason.SCHEMA_VERSION_UNSUPPORTED, refused(Layouts.card().put("schema_version", 0)))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(JSONObject()))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(Layouts.card().put("schema_version", "1")))
        assertEquals(SkipReason.UNKNOWN_BLOCK, refused(with(block("video", "v", "url" to "https://x.example/v.mp4"))))
        assertEquals(SkipReason.UNKNOWN_BLOCK, refused(with(block("webview", "w"))))
        assertEquals(SkipReason.UNKNOWN_BLOCK, refused(with(obj("id" to "x"))))
        // 1.0 is the same version as 1
        assertNotNull(parse(Layouts.card().put("schema_version", 1.0)))
    }

    @Test
    fun theLimitsAreTheSameAsTheApis() {
        fun texts(n: Int) = Array(n) { text("t$it") }
        assertNotNull(parse(with(*texts(Limits.MAX_BLOCKS - 1))))
        assertEquals(SkipReason.LIMIT_EXCEEDED, refused(with(*texts(Limits.MAX_BLOCKS))))
        // Containers nest three deep; a fourth level is refused
        val three = container("root", container("c2", container("c3", text())))
        assertNotNull(parse(message(three)))
        val four = container("root", container("c2", container("c3", container("c4", text()))))
        assertEquals(SkipReason.LIMIT_EXCEEDED, refused(message(four)))
        assertNotNull(parse(with(button("b1"), button("b2"))))
        assertEquals(SkipReason.LIMIT_EXCEEDED, refused(with(button("b1"), button("b2"), button("b3"))))
        assertNotNull(parse(with(image("i1"), image("i2"), image("i3"))))
        assertEquals(SkipReason.LIMIT_EXCEEDED, refused(with(image("i1"), image("i2"), image("i3"), image("i4"))))
        // Carousels: 2 to 8 slides, one image per slide
        assertEquals(SkipReason.LIMIT_EXCEEDED, refused(Layouts.carousel(1), MessageFormat.INLINE_CAROUSEL))
        assertEquals(SkipReason.LIMIT_EXCEEDED, refused(Layouts.carousel(9), MessageFormat.INLINE_CAROUSEL))
        assertEquals(8, parse(Layouts.carousel(8), MessageFormat.INLINE_CAROUSEL).frames.size)
        val twoImages = obj("schema_version" to 1, "slides" to arr(slide("a", image("i1"), image("i2")), slide("b", text())))
        assertEquals(SkipReason.LIMIT_EXCEEDED, refused(twoImages, MessageFormat.INLINE_CAROUSEL))
    }

    @Test
    fun anUnknownFieldAnywhereStopsTheMessage() {
        assertEquals(SkipReason.UNKNOWN_FIELD, refused(Layouts.card().put("script", "alert(1)")))
        assertEquals(SkipReason.UNKNOWN_FIELD, refused(with(text().put("on_click", "x"))))
        assertEquals(SkipReason.UNKNOWN_FIELD, refused(with(heading().put("html", "<b>x</b>"))))
        assertEquals(SkipReason.UNKNOWN_STYLE, refused(styled(obj("transform" to "rotate(3deg)"))))
        assertEquals(SkipReason.UNKNOWN_FIELD, refused(Layouts.card().put("dismiss", obj("close_button" to true, "after_ms" to 100))))
        // Whatever the unknown field holds
        assertEquals(SkipReason.UNKNOWN_FIELD, refused(Layouts.card().put("dismiss", obj("after_ms" to 100))))
        assertEquals(SkipReason.UNKNOWN_FIELD, refused(Layouts.carousel(2, "speed" to 5), MessageFormat.INLINE_CAROUSEL))
        val slides = obj("schema_version" to 1, "slides" to arr(slide("a", text()).put("script", "x"), slide("b", text("t2"))))
        assertEquals(SkipReason.UNKNOWN_FIELD, refused(slides, MessageFormat.INLINE_CAROUSEL))
        val dark = message(container("root", text())).put("dark", obj("mode" to "same", "action" to obj("type" to "close")))
        assertEquals(SkipReason.UNKNOWN_FIELD, refused(dark))
        // A carousel's fields don't belong to a single message
        assertEquals(SkipReason.UNKNOWN_FIELD, refused(Layouts.card().put("slides", JSONArray())))
        // A known field with a value that isn't one of its values is a broken layout, not a newer one
        assertEquals(SkipReason.INVALID_LAYOUT, refused(Layouts.card().put("dismiss", obj("close_button" to "yes"))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(Layouts.carousel(2, "interval_seconds" to 7), MessageFormat.INLINE_CAROUSEL))
    }

    @Test
    fun actionsLiveOnlyOnButtonsAndWholeMessageTaps() {
        val action = obj("type" to "web", "url" to "javascript:alert(1)")
        assertEquals(SkipReason.UNKNOWN_FIELD, refused(with(text().put("action", action))))
        assertEquals(SkipReason.UNKNOWN_FIELD, refused(with(image().put("action", action))))
        assertEquals(SkipReason.UNKNOWN_FIELD, refused(message(container("root", text()).put("action", action))))
        assertEquals(SkipReason.UNKNOWN_FIELD, refused(with(text().put("tap_action", action))))
        // Nor inside a style: a border, a shadow, a position, a gradient and a colour stop have their own fields
        // and no others
        assertEquals(SkipReason.UNKNOWN_STYLE, refused(styled(obj("border" to obj("width" to 1, "color" to "#000000", "action" to action)))))
        assertEquals(SkipReason.UNKNOWN_STYLE, refused(styled(obj("shadow" to obj("blur" to 4, "tap_action" to action)))))
        assertEquals(SkipReason.UNKNOWN_STYLE, refused(styled(obj("background" to obj("gradient" to obj("stops" to arr(), "action" to action))))))
        // A button without an action, or with something that isn't one
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(block("button", "b", "text" to "button"))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(block("button", "b", "text" to "button", "action" to "close"))))
        // A tap on the whole message is for banners and cards
        val tap = Layouts.card().put("tap_action", obj("type" to "close"))
        assertNotNull(parse(tap, MessageFormat.INLINE_BANNER).frames[0].tapAction)
        assertEquals(SkipReason.INVALID_LAYOUT, refused(tap, MessageFormat.DIALOG))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(Layouts.card().put("tap_action", "close"), MessageFormat.INLINE_CARD))
    }

    @Test
    fun valuesOfTheWrongTypeOrOutOfRangeAreRefused() {
        val bad = listOf(
            obj("font_size" to 7), obj("font_size" to 97), obj("font_size" to "16"), obj("font_size" to true),
            obj("font_weight" to 450), obj("font_weight" to 1000), obj("font_weight" to "bold"),
            obj("line_height" to 0.5), obj("letter_spacing" to 21), obj("spacing" to -1), obj("corner_radius" to 201),
            obj("opacity" to 1.5), obj("width" to 2001), obj("height" to -5), obj("padding" to arr(1, 2, 3)),
            obj("padding" to arr(1, 2, 3, 4, 5)), obj("padding" to 201), obj("padding" to arr("a")),
            obj("color" to "red"), obj("color" to "#12345"), obj("color" to "#GGGGGG"), obj("color" to "primary"),
            obj("background" to obj("gradient" to obj("stops" to arr(obj("color" to "#000000", "at" to 0))))),
            obj("background" to obj("gradient" to obj("angle" to 400, "stops" to arr(obj("color" to "#000000"), obj("color" to "#ffffff"))))),
            obj("background" to obj("image" to "https://x.example/a.png")), obj("background" to obj("video" to "x")),
            obj("border" to obj("width" to 21, "color" to "#000000")), obj("border" to obj("width" to 1)), obj("border" to "1px"),
            obj("shadow" to obj("x" to 51)), obj("shadow" to obj("blur" to -1)), obj("align" to "left"), obj("text_align" to "justify"),
            obj("size" to "huge"), obj("emphasis" to "max"), obj("corner" to "round"),
        )
        for (style in bad) assertEquals(style.toString(), SkipReason.INVALID_LAYOUT, refused(styled(style)))
        // Messages always use the app's own font: a font is a style no message has
        for (font in listOf(obj("font" to "Comic Sans"), obj("font_family" to "Inter"), obj("font_url" to "https://x.example/f.ttf"), obj("typeface" to "x"))) {
            assertEquals(font.toString(), SkipReason.UNKNOWN_STYLE, refused(styled(font)))
        }
        assertEquals(SkipReason.INVALID_LAYOUT, refused(message(container("root", text()).put("style", "wide"))))
        // A position is for blocks inside a layered container, and stays on the frame
        assertEquals(SkipReason.INVALID_LAYOUT, refused(styled(obj("position" to obj("x" to 1, "y" to 1)))))
        fun layered(position: JSONObject) = message(
            container("root", block("text", "t", "text" to "body", "style" to obj("position" to position)), direction = "layered"),
        )
        assertEquals(SkipReason.INVALID_LAYOUT, refused(layered(obj("x" to 361))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(layered(obj("z" to 31))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(layered(obj("w" to 0))))
        val position = parse(layered(obj("x" to 10, "y" to 20, "w" to 100, "h" to 50, "z" to 2))).frames[0].root.children[0].style.position!!
        assertEquals(listOf(10.0, 20.0, 100.0, 50.0), listOf(position.x, position.y, position.w, position.h))
        assertEquals(2, position.z)
    }

    @Test
    fun stylesAreReadExactly() {
        val style = obj(
            "color" to "#11223380", "background" to "#AABBCC", "font_size" to 18.5, "font_weight" to 600, "line_height" to 1.2,
            "letter_spacing" to -0.5, "padding" to arr(4, 8), "corner_radius" to 12, "opacity" to 0.5, "width" to 200,
            "height" to 40, "align" to "center", "text_align" to "end", "border" to obj("width" to 2, "color" to "#000000"),
            "shadow" to obj("x" to 1, "y" to 2, "blur" to 8, "color" to "#00000040"),
        )
        val s = parse(styled(style)).frames[0].root.children[0].style
        assertEquals(0x80112233.toInt(), s.color!!.argb)
        assertEquals(0xFFAABBCC.toInt(), s.background!!.color!!.argb)
        assertEquals(18.5, s.fontSize, 0.0)
        assertEquals(600, s.fontWeight)
        assertEquals(listOf(4.0, 8.0, 4.0, 8.0), s.padding!!.toList())
        assertEquals(Align.CENTER, s.align)
        assertEquals(Align.END, s.textAlign)
        assertEquals(2f, s.border!!.width, 0f)
        assertEquals(0x40000000, s.shadow!!.color!!.argb)
        // L13: a text reads no spacing
        assertEquals(SkipReason.INVALID_LAYOUT, refused(styled(obj("spacing" to 6))))
        val gradient = obj("background" to obj("gradient" to obj("angle" to 90, "stops" to arr(obj("color" to "#000000", "at" to 0), obj("color" to "#FFFFFF", "at" to 1)))))
        val fill = parse(styled(gradient)).frames[0].root.children[0].style.background!!
        assertEquals(2, fill.gradientStops!!.size)
        assertEquals(90f, fill.gradientAngle, 0f)
        assertEquals(Layouts.ASSET, parse(styled(obj("background" to obj("image" to Layouts.ASSET)))).frames[0].root.children[0].style.background!!.imageAssetId)
    }

    @Test
    fun theObjectsInsideAStyleAreClosed() {
        val black = obj("color" to "#000000")
        val white = obj("color" to "#FFFFFF")
        // Everything a border, a shadow and a gradient may hold
        assertNotNull(parse(styled(obj("border" to obj("width" to 2, "color" to "#000000")))))
        assertNotNull(parse(styled(obj("shadow" to obj("x" to 1, "y" to 2, "blur" to 3, "spread" to 4, "color" to "#00000040")))))
        assertNotNull(parse(styled(obj("background" to obj("gradient" to obj("angle" to 90, "stops" to arr(black, white.put("at", 1))))))))
        assertNotNull(parse(styled(obj("background" to obj("image" to Layouts.ASSET)))))
        // One field more, anywhere, and the message isn't drawn
        val closed = listOf(
            obj("border" to obj("width" to 1, "color" to "#000000", "style" to "dashed")),
            obj("shadow" to obj("blur" to 4, "inset" to true)),
            obj("background" to obj("gradient" to obj("stops" to arr(obj("color" to "#000000"), obj("color" to "#FFFFFF")), "type" to "radial"))),
            obj("background" to obj("gradient" to obj("stops" to arr(obj("color" to "#000000", "hint" to 1), obj("color" to "#FFFFFF"))))),
            obj("background" to obj("gradient" to obj("stops" to arr(obj("color" to "#000000"), obj("color" to "#FFFFFF"))), "repeat" to true)),
            obj("background" to obj("image" to Layouts.ASSET, "fit" to "cover")),
            obj("background" to obj("image" to Layouts.ASSET, "gradient" to obj("stops" to arr(obj("color" to "#000000"), obj("color" to "#FFFFFF"))))),
        )
        for (style in closed) assertEquals(style.toString(), SkipReason.UNKNOWN_STYLE, refused(styled(style)))
        val layered = container("root", container("layers", text().put("style", obj("position" to obj("x" to 1, "y" to 2, "rotate" to 3))), direction = "layered"))
        assertEquals(SkipReason.UNKNOWN_STYLE, refused(message(layered)))
    }

    @Test
    fun aShadowMaySpread() {
        fun shadow(o: JSONObject) = parse(styled(obj("shadow" to o))).frames[0].root.children[0].style.shadow!!
        assertEquals("none unless the design says so", 0f, shadow(obj("y" to 4, "blur" to 12)).spread, 0f)
        assertEquals(2f, shadow(obj("y" to 4, "blur" to 12, "spread" to 2)).spread, 0f)
        assertEquals("a shadow may shrink too", -3.5f, shadow(obj("blur" to 12, "spread" to -3.5)).spread, 0f)
        assertEquals(50f, shadow(obj("spread" to 50)).spread, 0f)
        assertEquals(-50f, shadow(obj("spread" to -50)).spread, 0f)
        for (bad in listOf(obj("spread" to 51), obj("spread" to -50.5), obj("spread" to "2"), obj("spread" to true))) {
            assertEquals(bad.toString(), SkipReason.INVALID_LAYOUT, refused(styled(obj("shadow" to bad))))
        }
    }

    @Test
    fun aGradientIsReadTheWayEveryRendererDrawsIt() {
        fun fill(gradient: JSONObject) = parse(styled(obj("background" to obj("gradient" to gradient)))).frames[0].root.children[0].style.background!!
        fun stops(gradient: JSONObject) = fill(gradient).gradientStops!!.map { it.argb to it.at }
        val black = 0xFF000000.toInt()
        val white = 0xFFFFFFFF.toInt()
        val red = 0xFFFF0000.toInt()
        // No angle: top to bottom (the CSS angle 180). 360 is 0.
        assertEquals(180f, fill(obj("stops" to arr(obj("color" to "#000000"), obj("color" to "#FFFFFF")))).gradientAngle, 0f)
        assertEquals(0f, fill(obj("angle" to 0, "stops" to arr(obj("color" to "#000000"), obj("color" to "#FFFFFF")))).gradientAngle, 0f)
        assertEquals(0f, fill(obj("angle" to 360, "stops" to arr(obj("color" to "#000000"), obj("color" to "#FFFFFF")))).gradientAngle, 0f)
        assertEquals(45.5f, fill(obj("angle" to 45.5, "stops" to arr(obj("color" to "#000000"), obj("color" to "#FFFFFF")))).gradientAngle, 0f)
        // Stops without a place are spread evenly
        assertEquals(listOf(black to 0f, white to 1f), stops(obj("stops" to arr(obj("color" to "#000000"), obj("color" to "#FFFFFF")))))
        assertEquals(
            listOf(black to 0f, red to 0.5f, white to 1f),
            stops(obj("stops" to arr(obj("color" to "#000000"), obj("color" to "#FF0000"), obj("color" to "#FFFFFF")))),
        )
        assertEquals(
            listOf(0f, 0.25f, 0.5f, 0.75f, 1f),
            stops(obj("stops" to arr(*(0 until 5).map { obj("color" to "#000000") }.toTypedArray()))).map { it.second },
        )
        // A stop with a place keeps it; the stops are drawn in the order of their places
        assertEquals(
            listOf(white to 0.2f, red to 0.5f, black to 0.9f),
            stops(obj("stops" to arr(obj("color" to "#000000", "at" to 0.9), obj("color" to "#FF0000"), obj("color" to "#FFFFFF", "at" to 0.2)))),
        )
    }

    @Test
    fun eachDesignModeHasItsOwnRules() {
        // Match my app: theme tokens only, no exact values, no layers
        val tokens = styled(obj("color" to "primary", "size" to "large", "emphasis" to "high", "corner" to "pill"), "match_app")
        val s = parse(tokens).frames[0].root.children[0].style
        assertEquals("primary", s.color!!.token)
        assertEquals(2, s.size)
        assertEquals(DesignMode.MATCH_APP, parse(tokens).frames[0].mode)
        // A theme token as a background, on a block that reads one (L13: a Match my app badge)
        val badge = message(container("root", block("badge", "b", "text" to "body", "style" to obj("background" to "surface"))), "match_app")
        assertEquals("surface", parse(badge).frames[0].root.children[0].style.background!!.color!!.token)
        // L13: a Match my app text reads no background: the layout with one is refused now
        val withBackground = styled(obj("color" to "primary", "background" to "surface", "size" to "large", "emphasis" to "high", "corner" to "pill"), "match_app")
        assertEquals(SkipReason.INVALID_LAYOUT, refused(withBackground))
        assertEquals(DesignMode.MATCH_APP, parse(message(container("root", text())).also { it.remove("design_mode") }).frames[0].mode)
        assertEquals(SkipReason.INVALID_LAYOUT, refused(styled(obj("color" to "#112233"), "match_app")))
        assertEquals(SkipReason.UNKNOWN_STYLE, refused(styled(obj("font_size" to 20), "match_app")))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(styled(obj("color" to "brand"), "match_app")))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(styled(obj("background" to obj("gradient" to obj())), "match_app")))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(message(container("root", text(), direction = "layered"), "match_app")))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(message(container("root", text()), "fancy")))
        // Image banner: the image and buttons only, and it needs its image
        assertNotNull(parse(with(image(), button(), block("spacer", "sp"), mode = "image_banner")))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(image(), text(), mode = "image_banner")))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(button(), mode = "image_banner")))
        // A separate dark design is for Custom design
        val dark = message(container("root", text())).put("dark", obj("mode" to "custom", "root" to container("droot", text("dt"))))
        assertEquals("droot", parse(dark).frames[0].darkRoot!!.id)
        assertNull(parse(message(container("root", text())).put("dark", obj("mode" to "same"))).frames[0].darkRoot)
        assertEquals(SkipReason.INVALID_LAYOUT, refused(message(container("root", text()), "match_app").put("dark", obj("mode" to "same"))))
    }

    @Test
    fun blocksAreWellFormed() {
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(text("same"), heading("same"))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(block("text", "bad id", "text" to "body"))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(block("text", "t", "text" to "Body Text"))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(block("text", "t"))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(block("text", "t", "text" to "body", "translation_key" to "bad key!"))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(block("image", "i", "asset_id" to "https://x.example/a.png", "alt" to "alt"))))
        assertEquals("every image has a description", SkipReason.INVALID_LAYOUT, refused(with(block("image", "i", "asset_id" to Layouts.ASSET))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(image().put("fit", "stretch"))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(image().put("aspect", 11))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(button().put("variant", "ghost"))))
        assertEquals(SkipReason.UNKNOWN_ICON, refused(with(block("icon", "i", "name" to "skull"))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(block("icon", "i", "name" to 5))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(block("spacer", "s", "size" to 12))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(block("countdown", "c", "to" to "tomorrow"))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(block("countdown", "c", "to" to "2026-12-25T09:00:00Z", "on_end" to "explode"))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(block("progress", "p", "goal_keys" to arr()))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(with(block("progress", "p", "goal_keys" to arr("Bad Key")))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(message(container("root"))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(message(text())))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(message(container("root", text(), direction = "diagonal"))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(obj("schema_version" to 1, "root" to "container")))
    }

    @Test
    fun dismissSettingsAndTheirDefaults() {
        val sheet = parse(Layouts.card(), MessageFormat.BOTTOM_SHEET).dismiss
        assertEquals(listOf(true, true, true), listOf(sheet.closeButton, sheet.tapOutside, sheet.swipe))
        val dialog = parse(Layouts.card().put("dismiss", obj("tap_outside" to false)), MessageFormat.DIALOG).dismiss
        assertEquals(listOf(true, false, false), listOf(dialog.closeButton, dialog.tapOutside, dialog.swipe))
        val full = parse(Layouts.card(), MessageFormat.FULL_SCREEN).dismiss
        assertEquals(listOf(true, false, false), listOf(full.closeButton, full.tapOutside, full.swipe))
        // A full-screen message always has its close button
        assertEquals(SkipReason.INVALID_LAYOUT, refused(Layouts.card().put("dismiss", obj("close_button" to false)), MessageFormat.FULL_SCREEN))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(Layouts.card().put("dismiss", obj("swipe" to "yes"))))
        assertTrue(parse(Layouts.card().put("text_overflow", "shrink")).shrinkText)
        assertFalse(parse(Layouts.card()).shrinkText)
        assertEquals(SkipReason.INVALID_LAYOUT, refused(Layouts.card().put("text_overflow", "clip")))
    }

    @Test
    fun carouselSettingsAndSlides() {
        val defaults = parse(Layouts.carousel(3), MessageFormat.INLINE_CAROUSEL).carousel!!
        assertEquals(listOf(false, true, 5, true, "pill", false), listOf(defaults.peek, defaults.autoSwipe, defaults.intervalSeconds, defaults.loop, defaults.indicator, defaults.byPriority))
        val custom = parse(
            Layouts.carousel(2, "slide_size" to "peek", "movement" to "swipe", "interval_seconds" to 8, "indicator" to "counter", "order" to "priority"),
            MessageFormat.INLINE_CAROUSEL,
        ).carousel!!
        assertEquals(listOf(true, false, 8, false, "counter", true), listOf(custom.peek, custom.autoSwipe, custom.intervalSeconds, custom.loop, custom.indicator, custom.byPriority))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(Layouts.carousel(2, "interval_seconds" to 7), MessageFormat.INLINE_CAROUSEL))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(Layouts.carousel(2, "interval_seconds" to 1), MessageFormat.INLINE_CAROUSEL))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(Layouts.carousel(2, "loop" to "yes"), MessageFormat.INLINE_CAROUSEL))
        val slides = obj(
            "schema_version" to 1,
            "slides" to arr(
                slide("a", image(), mode = "image_banner").put("layout", "banner").put("tap_action", obj("type" to "close"))
                    .put("starts_at", "2026-12-01T00:00:00Z").put("ends_at", "2026-12-30T23:00:00Z").put("hide_when_goal", "kyc_completed")
                    .put("background", "#102030"),
                slide("b", text(), mode = "match_app"),
            ),
        )
        val frames = parse(slides, MessageFormat.INLINE_CAROUSEL).frames
        assertEquals(listOf(DesignMode.IMAGE_BANNER, DesignMode.MATCH_APP), frames.map { it.mode })
        assertTrue(frames[0].banner)
        assertEquals("kyc_completed", frames[0].hideWhenGoal)
        assertEquals(0xFF102030.toInt(), frames[0].background)
        assertEquals(IsoTime.parse("2026-12-30T23:00:00Z"), frames[0].endsAtMs)
        // L8: a slide's date in any other form than the stored one is refused now
        val offset = obj("schema_version" to 1, "slides" to arr(slide("a", text()).put("ends_at", "2026-12-31T00:00:00+01:00"), slide("b", text("t2"))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(offset, MessageFormat.INLINE_CAROUSEL))
        val twins = obj("schema_version" to 1, "slides" to arr(slide("a", text()), slide("a", text("t2"))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(twins, MessageFormat.INLINE_CAROUSEL))
        // A carousel's own "root" (a single message's field) is never read
        val stray = Layouts.carousel(2).put("root", obj("type" to "container", "evil" to true))
        assertEquals(2, parse(stray, MessageFormat.INLINE_CAROUSEL).frames.size)
    }

    @Test
    fun datesAndTimes() {
        assertEquals(0L, IsoTime.parse("1970-01-01T00:00:00Z"))
        assertEquals(1_798_189_200_000L, IsoTime.parse("2026-12-25T09:00:00Z"))
        assertEquals(1_798_189_200_000L, IsoTime.parse("2026-12-25T10:00:00+01:00"))
        assertEquals(1_798_189_200_000L, IsoTime.parse("2026-12-25T04:00:00-0500"))
        assertEquals(1_798_189_200_123L, IsoTime.parse("2026-12-25T09:00:00.123456Z"))
        assertEquals(1_798_189_200_000L, IsoTime.parse("2026-12-25 09:00"))
        assertEquals("no zone means UTC", 1_798_189_200_000L, IsoTime.parse("2026-12-25T09:00:00"))
        assertEquals(1_798_156_800_000L, IsoTime.parse("2026-12-25"))
        assertEquals(951_782_400_000L, IsoTime.parse("2000-02-29T00:00:00Z"))
        for (bad in listOf("", "2026", "25/12/2026", "2026-13-01", "2026-12-25T25:00:00Z", "2026-12-25T09:00:00X", "2026-12-25T09", "now", "2026-12-25T09:00:00Z "))
            assertNull(bad, IsoTime.parse(bad))
    }

    @Test
    fun carouselSpacingIsReadAndNeverRefusesTheCarousel() {
        fun read(vararg settings: Pair<String, Any?>) = parse(Layouts.carousel(2, *settings), MessageFormat.INLINE_CAROUSEL).carousel!!
        fun spacing(c: com.clikgate.messages.internal.layout.CarouselSettings) = listOf(c.slideSize, c.gapDp, c.insetDp, c.radiusDp)
        // L5: the defaults, and the inset's own default for a centred carousel
        assertEquals(listOf(0, 8, 32, 0), spacing(read()))
        assertEquals(listOf(1, 8, 32, 0), spacing(read("slide_size" to "peek")))
        assertEquals(listOf(2, 8, 24, 0), spacing(read("slide_size" to "centered_peek")))
        assertEquals(listOf(2, 16, 40, 12), spacing(read("slide_size" to "centered_peek", "slide_gap" to 16, "side_inset" to 40, "slide_corner_radius" to 12)))
        // Each end of each range, and a whole number written with a decimal point
        assertEquals(listOf(1, 0, 16, 0), spacing(read("slide_size" to "peek", "slide_gap" to 0, "side_inset" to 16, "slide_corner_radius" to 0)))
        assertEquals(listOf(1, 32, 64, 24), spacing(read("slide_size" to "peek", "slide_gap" to 32.0, "side_inset" to 64, "slide_corner_radius" to 24)))
        // A newer slide size is peek; a number out of range, not whole or not a number takes its default
        assertEquals(listOf(1, 8, 32, 0), spacing(read("slide_size" to "stacked")))
        assertEquals(listOf(1, 8, 32, 0), spacing(read("slide_size" to 2)))
        assertEquals(listOf(2, 8, 24, 0), spacing(read("slide_size" to "centered_peek", "slide_gap" to 33, "side_inset" to 8, "slide_corner_radius" to 25)))
        assertEquals(listOf(2, 8, 24, 0), spacing(read("slide_size" to "centered_peek", "slide_gap" to 4.5, "side_inset" to "40", "slide_corner_radius" to -1)))
        assertEquals(listOf(1, 8, 40, 0), spacing(read("slide_size" to "peek", "slide_gap" to true, "side_inset" to 40.0, "slide_corner_radius" to "12")))
        // A carousel key this version doesn't know is left unread, and so is a carousel that isn't an object
        assertEquals(listOf(2, 8, 24, 0), spacing(read("slide_size" to "centered_peek", "bounce" to true, "slide_shadow" to obj("blur" to 4))))
        assertEquals(listOf(0, 8, 32, 0), spacing(parse(Layouts.carousel(2).put("carousel", "wide"), MessageFormat.INLINE_CAROUSEL).carousel!!))
        // The other settings are read as before
        val other = read("slide_size" to "centered_peek", "movement" to "swipe", "indicator" to "dots")
        assertEquals(listOf(false, false, "dots"), listOf(other.autoSwipe, other.loop, other.indicator))
    }
}
