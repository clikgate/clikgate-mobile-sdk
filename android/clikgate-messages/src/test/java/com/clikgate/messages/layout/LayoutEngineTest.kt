package com.clikgate.messages.layout

import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.ImageSource
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MessagePlan
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.manifest.Languages
import com.clikgate.messages.internal.safety.BudgetExceeded
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.WorkClock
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
import com.clikgate.messages.testkit.Rig
import com.clikgate.messages.testkit.TestComponents
import com.clikgate.messages.testkit.TestHooks
import com.clikgate.messages.testkit.TestStyles
import com.clikgate.messages.testkit.runningNanos
import com.clikgate.messages.testkit.spin
import java.io.File
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * The layout engine against boxes worked out by hand from the design-frame rules. The test components use a
 * fixed-width "font" (half an em per letter), so every number below can be checked on paper.
 */
@RunWith(RobolectricTestRunner::class)
internal class LayoutEngineTest {
    private val engine = LayoutEngine(TestComponents.all(), TestStyles)
    private val pad = obj("padding" to 16, "spacing" to 8)

    @Before
    fun reset() = TestHooks.reset()

    private fun plan(
        content: JSONObject,
        format: MessageFormat = MessageFormat.INLINE_CARD,
        env: RenderEnvironment = Rig.env(),
        images: Map<String, ImageSource> = emptyMap(),
        policy: ActionPolicy = ActionPolicy(),
        texts: Map<String, String> = Layouts.TEXTS,
        deadline: Deadline = Deadline(10_000),
    ): MessagePlan = engine.plan(Rig.input(content, format, texts, images, policy, env), deadline)

    private fun refused(content: JSONObject, format: MessageFormat = MessageFormat.INLINE_CARD, env: RenderEnvironment = Rig.env(),
                        texts: Map<String, String> = Layouts.TEXTS, policy: ActionPolicy = ActionPolicy(), custom: LayoutEngine = engine): SkipReason = try {
        custom.plan(Rig.input(content, format, texts, emptyMap(), policy, env), Deadline(10_000))
        fail("planned")
        throw IllegalStateException()
    } catch (e: Refused) {
        e.reason
    }

    private fun FramePlan.box(id: String): PlacedBlock = blocks.first { it.block.id == id }
    private fun PlacedBlock.units(): List<Double> = listOf(x, y, w, h)
    private fun PlacedBlock.pixels(): List<Int> = listOf(left, top, right, bottom)

    private fun assertBox(expected: List<Number>, actual: PlacedBlock) {
        for (i in 0 until 4) assertEquals("${actual.block.id}[$i] of ${actual.units()}", expected[i].toDouble(), actual.units()[i], 0.001)
    }

    private fun image(aspectW: Float, aspectH: Float) = ImageSource(File("unused"), "a".repeat(64), aspectW, aspectH)

    @Test
    fun aVerticalContainerStacksItsChildrenWithSpacingAndPadding() {
        val card = message(container("root", heading(), text(), button(), style = pad))
        val frame = plan(card).frames.single()
        // 360 units wide; text is 328 wide (16 padding each side)
        assertBox(listOf(0f, 0f, 360f, 140.5f), frame.box("root"))
        assertBox(listOf(16f, 16f, 328f, 27.5f), frame.box("h"))
        assertBox(listOf(16f, 51.5f, 328f, 21f), frame.box("b"))
        // A button is as wide as its label plus padding, and at least 44 tall
        assertBox(listOf(16f, 80.5f, 100f, 44f), frame.box("btn"))
        // 720 pixels for 360 units: every unit is two pixels
        assertEquals(listOf(0, 0, 720, 281), frame.box("root").pixels())
        assertEquals(listOf(32, 32, 688, 87), frame.box("h").pixels())
        assertEquals(listOf(32, 161, 232, 249), frame.box("btn").pixels())
        assertEquals(720, frame.widthPx)
        assertEquals(281, frame.heightPx)
        assertEquals("root", frame.rootId)
        assertEquals(listOf("root", "h", "b", "btn"), frame.blocks.map { it.block.id })
        assertEquals(1, frame.box("h").text!!.lines)
    }

    @Test
    fun theWholeMessageScalesEvenlyToTheWidthItGets() {
        val card = message(container("root", heading(), text(), button(), style = pad))
        val small = plan(card, env = Rig.env(widthPx = 360, density = 1f)).frames[0]
        val large = plan(card, env = Rig.env(widthPx = 1080, density = 3f)).frames[0]
        // The same boxes on the frame, whatever the screen
        for (id in listOf("root", "h", "b", "btn")) assertBox(small.box(id).units(), large.box(id))
        assertEquals(3.0, large.pxPerUnit, 0.0)
        assertEquals(listOf(48, 48, 1032, 131), large.box("h").pixels())
        assertEquals(1080, large.widthPx)
        // "Match my app" isn't scaled: it is laid out at the width itself (411.43 dp on this phone)
        val match = plan(message(container("root", heading(), text()), "match_app"), env = Rig.env(widthPx = 1080, density = 2.625f)).frames[0]
        assertEquals(411.4286, match.widthUnits, 0.001)
        assertEquals(2.625, match.pxPerUnit, 0.0)
        assertEquals(411.4286 - 32.0, match.box("h").w, 0.001)
        assertEquals(1080, match.widthPx)
    }

    @Test
    fun largerTextGrowsTheTextButNotThePaddingOrSpacing() {
        val card = message(container("root", heading(), text(), style = pad))
        val frame = plan(card, env = Rig.env(textScale = 1.3f)).frames[0]
        assertBox(listOf(16f, 16f, 328f, 27.5f * 1.3f), frame.box("h"))
        assertBox(listOf(16f, 16f + 27.5f * 1.3f + 8f, 328f, 21f * 1.3f), frame.box("b"))
        assertEquals(22.0 * 1.3, frame.box("h").text!!.fontSize, 0.001)
    }

    @Test
    fun aHorizontalContainerGivesFixedChildrenTheirWidthAndSharesTheRest() {
        val row = container(
            "row", block("icon", "ic", "name" to "gift"), text("t"), button("go", "go"),
            direction = "horizontal", style = obj("spacing" to 10),
        )
        val texts = Layouts.TEXTS + mapOf("go" to "Go")
        val frame = plan(message(container("root", row)), texts = texts).frames[0]
        // icon 24, button 2 x 7.5 + 40 = 55, two gaps of 10: the text gets 360 - 24 - 55 - 20 = 261
        assertBox(listOf(0f, 10f, 24f, 24f), frame.box("ic"))
        assertBox(listOf(34f, 11.5f, 261f, 21f), frame.box("t"))
        assertBox(listOf(305f, 0f, 55f, 44f), frame.box("go"))
        assertBox(listOf(0f, 0f, 360f, 44f), frame.box("row"))
    }

    @Test
    fun fixedChildrenThatDoNotFitShareTheRowEqually() {
        val long = "x".repeat(60)
        val row = container(
            "row", block("badge", "a", "text" to "long"), block("badge", "b2", "text" to "long"), block("badge", "c", "text" to "long"),
            direction = "horizontal",
        )
        val frame = plan(message(container("root", row)), texts = mapOf("long" to long)).frames[0]
        assertEquals(listOf(0.0, 120.0, 240.0), listOf("a", "b2", "c").map { frame.box(it).x })
        assertTrue(listOf("a", "b2", "c").all { frame.box(it).w == 120.0 })
    }

    @Test
    fun dividersAndSpacersStretchToTheRowsHeight() {
        val row = container("row", text("t1"), block("divider", "dv"), block("spacer", "sp", "size" to "small"), text("t2"), direction = "horizontal")
        val frame = plan(message(container("root", row, block("divider", "line"), block("spacer", "gap")))).frames[0]
        assertBox(listOf(175.5f, 0f, 1f, 21f), frame.box("dv"))
        assertBox(listOf(176.5f, 0f, 8f, 21f), frame.box("sp"))
        assertEquals(175.5, frame.box("t1").w, 0.001)
        // In a vertical container a divider is one unit high and a spacer 16
        assertBox(listOf(0f, 21f, 360f, 1f), frame.box("line"))
        assertBox(listOf(0f, 22f, 360f, 16f), frame.box("gap"))
    }

    @Test
    fun aLayeredContainerPutsEachChildAtItsPositionAndPaintsByZ() {
        fun at(id: String, position: JSONObject?) = block("text", id, "text" to "body").also {
            if (position != null) it.put("style", obj("position" to position))
        }
        val layers = container(
            "layers",
            at("top", obj("x" to 10, "y" to 20, "w" to 100, "h" to 50, "z" to 2)),
            at("back", obj("x" to 0, "y" to 0, "w" to 360, "h" to 30)),
            at("plain", null),
            direction = "layered",
        )
        val frame = plan(message(container("root", layers))).frames[0]
        assertBox(listOf(10f, 20f, 100f, 50f), frame.box("top"))
        assertBox(listOf(0f, 0f, 360f, 30f), frame.box("back"))
        assertBox(listOf(0f, 0f, 360f, 21f), frame.box("plain"))
        // As tall as its lowest child
        assertBox(listOf(0f, 0f, 360f, 70f), frame.box("layers"))
        assertEquals("painted from the back", listOf("root", "layers", "back", "plain", "top"), frame.blocks.map { it.block.id })
        assertEquals(2, frame.box("top").z)
    }

    @Test
    fun alignmentWidthsHeightsAndOpacity() {
        val root = container(
            "root",
            button("b1").put("style", obj("align" to "end")),
            block("text", "narrow", "text" to "body", "style" to obj("width" to 100, "align" to "center", "opacity" to 0.5)),
            container("tall", text("t"), style = obj("height" to 200, "opacity" to 0.5)),
            style = obj("align" to "center"),
        )
        val frame = plan(message(root)).frames[0]
        assertEquals(260.0, frame.box("b1").x, 0.001)
        assertEquals(130.0, frame.box("narrow").x, 0.001)
        assertEquals(100.0, frame.box("narrow").w, 0.001)
        assertEquals(0.5f, frame.box("narrow").opacity, 0f)
        // A height is a minimum, and opacity multiplies down the tree
        assertEquals(200.0, frame.box("tall").h, 0.001)
        assertEquals(0.5f, frame.box("t").opacity, 0f)
    }

    @Test
    fun rightToLeftMirrorsEveryBox() {
        val card = message(container("root", heading(), text(), button(), style = pad))
        val frame = plan(card, env = Rig.env(rtl = true)).frames[0]
        assertBox(listOf(244f, 80.5f, 100f, 44f), frame.box("btn"))
        assertBox(listOf(16f, 16f, 328f, 27.5f), frame.box("h"))
        assertEquals(listOf(488, 161, 688, 249), frame.box("btn").pixels())
    }

    @Test
    fun imagesTakeTheirShapeFromTheFileUnlessGiven() {
        val images = mapOf(Layouts.ASSET to image(200f, 100f))
        val frame = plan(message(container("root", image())), images = images).frames[0]
        assertBox(listOf(0f, 0f, 360f, 180f), frame.box("img"))
        val shaped = plan(message(container("root", image().put("aspect", 3))), images = images).frames[0]
        assertEquals(120.0, shaped.box("img").h, 0.001)
    }

    @Test
    fun aFullScreenMessageKeepsTheHeightOfItsDesignAndADarkDesignIsUsedInTheDark() {
        // Every format has the height its design gives it (as the preview service draws it): the screen around a
        // full-screen message is the frame's to fill, the message itself isn't stretched
        val card = plan(Layouts.card()).frames[0]
        val full = plan(Layouts.card(), MessageFormat.FULL_SCREEN).frames[0]
        assertEquals(card.box("root").h, full.box("root").h, 0.0)
        assertEquals(card.heightPx, full.heightPx)
        assertTrue("far less than a screen", full.box("root").h < 300f)
        for (id in listOf("h", "b", "btn")) assertBox(card.box(id).let { listOf(it.x, it.y, it.w, it.h) }, full.box(id))
        val design = message(container("root", text())).put("dark", obj("mode" to "custom", "root" to container("night", heading())))
        assertEquals("root", plan(design).frames[0].rootId)
        assertEquals("night", plan(design, env = Rig.env(dark = true)).frames[0].rootId)
    }

    @Test
    fun aCountdownThatHasEndedAndHidesTakesNoSpace() {
        val past = block("countdown", "cd", "to" to "2020-01-01T00:00:00Z")
        val frame = plan(message(container("root", text(), past, heading(), style = obj("spacing" to 8)))).frames[0]
        assertNull(frame.blocks.firstOrNull { it.block.id == "cd" })
        assertEquals(29.0, frame.box("h").y, 0.001)
        val shown = plan(message(container("root", text(), past.put("on_end", "show_zero")))).frames[0]
        assertNotNull(shown.box("cd"))
    }

    // ------------------------------------------------------------------------------------------ carousels

    @Test
    fun everySlideIsAsTallAsTheTallestAndAnImageBannerIsCentred() {
        val content = obj(
            "schema_version" to 1,
            "slides" to arr(
                slide("a", heading("h0"), text("t0")),
                slide("b", heading("h1")),
                slide("c", heading("h2"), text("t2"), text("t3")),
                slide("d", image(), mode = "image_banner"),
            ),
        )
        // The image is 12 times as wide as it is high: 30 units on the frame
        val plan = plan(content, MessageFormat.INLINE_CAROUSEL, images = mapOf(Layouts.ASSET to image(120f, 10f)))
        assertEquals(4, plan.frames.size)
        assertTrue(plan.frames.all { it.heightUnits == 69.5 && it.heightPx == 139 })
        assertEquals(139, plan.heightPx)
        assertEquals(listOf("a", "b", "c", "d"), plan.frames.map { it.slideId })
        assertEquals(0.0, plan.frames[1].box("h1").y, 0.0)
        assertBox(listOf(0f, 19.75f, 360f, 30f), plan.frames[3].box("img"))
        assertNotNull(plan.carousel)
    }

    @Test
    fun aPeekCarouselsSlidesAreNarrowerThanThePlace() {
        val plan = plan(Layouts.carousel(3, "slide_size" to "peek"), MessageFormat.INLINE_CAROUSEL)
        // 32 dp of the next slide and an 8 dp gap, at two pixels per dp
        assertEquals(640, plan.frames[0].widthPx)
        assertEquals(640.0 / 360.0, plan.frames[0].pxPerUnit, 0.0001)
        assertEquals(720, plan.env.availableWidthPx)
        assertEquals(720, LayoutEngine.slideWidth(720, false, 2f))
    }

    @Test
    fun slidesThatAreNotForNowAreLeftOut() {
        val now = Rig.env().clockMs
        fun iso(ms: Long) = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", java.util.Locale.US)
            .apply { timeZone = java.util.TimeZone.getTimeZone("UTC") }.format(java.util.Date(ms))
        val content = obj(
            "schema_version" to 1,
            "slides" to arr(
                slide("now", text("t0")),
                slide("later", text("t1")).put("starts_at", iso(now + 3_600_000)),
                slide("over", text("t2")).put("ends_at", iso(now - 3_600_000)),
                slide("done", text("t3")).put("hide_when_goal", "kyc_completed"),
                slide("todo", text("t4")).put("hide_when_goal", "funded_wallet"),
                slide("loading", image("i5", Layouts.ASSET_2)),
                slide("old_app", button("b6", action = obj("type" to "custom", "key" to "open_loans"))),
            ),
        )
        val plan = plan(content, MessageFormat.INLINE_CAROUSEL, env = Rig.env(goals = setOf("kyc_completed")), policy = ActionPolicy(customKeys = setOf("open_kyc")))
        // Not started, ended, goal reached, image not on the phone yet, and an action this app version lacks
        assertEquals(listOf("now", "todo"), plan.frames.map { it.slideId })
        assertEquals(listOf(0, 1), plan.frames.map { it.index })
        // When nothing is left there is simply nothing to show
        val none = obj("schema_version" to 1, "slides" to arr(slide("a", text()).put("hide_when_goal", "kyc_completed"), slide("b", text("t")).put("hide_when_goal", "kyc_completed")))
        assertTrue(plan(none, MessageFormat.INLINE_CAROUSEL, env = Rig.env(goals = setOf("kyc_completed"))).frames.isEmpty())
    }

    // ------------------------------------------------------------------------------------------ actions

    @Test
    fun everyActionIsCheckedBeforeAMessageIsPlanned() {
        val policy = ActionPolicy(ownsUri = { it.startsWith("payease://") })
        val content = message(container("root", button(action = obj("type" to "deep_link", "path" to "/wallet/fund?amount=5000")))).put("tap_action", obj("type" to "close"))
        val frame = plan(content, policy = policy).frames[0]
        assertEquals(SafeAction.Kind.APP_PATH, frame.actions.getValue("btn").kind)
        assertEquals(SafeAction.Kind.CLOSE, frame.tapAction!!.kind)
        // One unsafe button and the whole message isn't shown
        for (unsafe in listOf(
            obj("type" to "web", "url" to "javascript:alert(1)"), obj("type" to "web", "url" to "http://x.example"),
            obj("type" to "deep_link", "path" to "otherapp://steal"), obj("type" to "web", "url" to "https://10.0.0.1/"),
        )) {
            assertEquals(SkipReason.ACTION_UNSAFE, refused(message(container("root", text(), button(action = unsafe))), policy = policy))
            assertEquals(SkipReason.ACTION_UNSAFE, refused(Layouts.card().put("tap_action", unsafe), policy = policy))
            // In a carousel too: an unsafe slide stops the whole carousel, it isn't just left out
            val slides = obj("schema_version" to 1, "slides" to arr(slide("a", text()), slide("b", button(action = unsafe))))
            assertEquals(SkipReason.ACTION_UNSAFE, refused(slides, MessageFormat.INLINE_CAROUSEL, policy = policy))
        }
        // A kind of action this SDK doesn't know stops the message the same way, wherever it sits
        val unknown = obj("type" to "run", "code" to "x")
        assertEquals(SkipReason.UNKNOWN_ACTION, refused(message(container("root", text(), button(action = unknown))), policy = policy))
        assertEquals(SkipReason.UNKNOWN_ACTION, refused(Layouts.card().put("tap_action", unknown), policy = policy))
        val unknownSlide = obj("schema_version" to 1, "slides" to arr(slide("a", text()), slide("b", button(action = unknown))))
        assertEquals(SkipReason.UNKNOWN_ACTION, refused(unknownSlide, MessageFormat.INLINE_CAROUSEL, policy = policy))
        assertEquals(SkipReason.ACTION_UNAVAILABLE, refused(message(container("root", button(action = obj("type" to "custom", "key" to "open_kyc"))))))
    }

    // ------------------------------------------------------------------------------------------ hard limits

    @Test
    fun aMessageNeedsItsTextsItsImagesAndAComponentForEveryBlock() {
        assertEquals(SkipReason.TEXT_MISSING, refused(Layouts.card(), texts = mapOf("heading" to "x", "body" to "y")))
        // An image's description isn't drawn: without one in this language the message is shown all the same
        // (a screen reader passes the image by), as on the other platforms and in previews
        val pictured = message(container("root", heading(), image()))
        val picture = mapOf(Layouts.ASSET to image(200f, 100f))
        assertEquals(1, plan(pictured, texts = mapOf("heading" to "x"), images = picture).frames.size)
        assertEquals(1, plan(pictured, texts = mapOf("heading" to "x", "alt" to "A wallet"), images = picture).frames.size)
        // L9: and its words don't count towards the most a block may say (only a block's text and caption do)
        assertEquals(1, plan(pictured, texts = mapOf("heading" to "x", "alt" to "y".repeat(2001)), images = picture).frames.size)
        assertEquals(SkipReason.ASSET_MISSING, refused(message(container("root", image()))))
        val fill = message(container("root", text(), style = obj("background" to obj("image" to Layouts.ASSET))))
        assertEquals(SkipReason.ASSET_MISSING, refused(fill))
        val some = BlockComponents().also { it.register(BlockKind.TEXT, TestComponents.text) }
        assertEquals(SkipReason.UNKNOWN_BLOCK, refused(Layouts.card(), custom = LayoutEngine(some, TestStyles)))
    }

    @Test
    fun aCaptionWithoutWordsIsEmptyAndEveryOtherTextNeedsItsWords() {
        // A heading, a text, a badge and a button whose text id has no words: refused before layout, also on a
        // carousel slide that isn't shown yet
        val badge = block("badge", "bg", "text" to "gone")
        for (one in listOf(heading("h2", "gone"), text("b2", "gone"), badge, button("btn2", "gone"))) {
            assertEquals(one.getString("type"), SkipReason.TEXT_MISSING, refused(message(container("root", heading(), one))))
        }
        val later = slide("b", heading("h2", "gone")).put("starts_at", "2099-01-01T00:00:00Z")
        assertEquals(SkipReason.TEXT_MISSING, refused(obj("schema_version" to 1, "slides" to arr(slide("a", heading()), later)), MessageFormat.INLINE_CAROUSEL))
        // L7, L39: a countdown's or a progress bar's caption whose id has no words is an empty caption: no lines,
        // its gap kept, the same boxes as with empty words
        val real = LayoutEngine(BlockComponents().also { com.clikgate.messages.internal.blocks.Blocks.registerInto(it) },
            com.clikgate.messages.internal.theme.Styles { com.clikgate.messages.internal.theme.AppTheme() })
        val gauges = message(container("root",
            block("countdown", "cd", "to" to "2099-01-01T00:00:00Z", "label" to "ends"),
            block("progress", "pg", "goal_keys" to arr("signed_up"), "label" to "steps"),
        ))
        fun laid(texts: Map<String, String>) = real.plan(Rig.input(gauges, texts = texts), Deadline(10_000)).frames[0]
        val missing = laid(emptyMap())
        val empty = laid(mapOf("ends" to "", "steps" to ""))
        val said = laid(mapOf("ends" to "Ends in", "steps" to "Your steps"))
        for (id in listOf("cd", "pg")) {
            assertEquals(id, empty.box(id).h, missing.box(id).h, 0.0)
            assertEquals(id, empty.box(id).y, missing.box(id).y, 0.0)
            assertTrue("$id: a caption with words is taller", said.box(id).h > missing.box(id).h)
        }
    }

    @Test
    fun aBlocksTextHoldsAtMost2000CodePointsCountedAfterFillingAndCleaning() {
        val one = message(container("root", heading()))
        fun words(text: String) = mapOf("heading" to text)
        assertEquals(1, plan(one, texts = words("x".repeat(2000))).frames.size)
        assertEquals(SkipReason.TEXT_TOO_LONG, refused(one, texts = words("x".repeat(2001))))
        // Code points, not UTF-16 units
        assertEquals(1, plan(one, texts = words("\uD83D\uDE00".repeat(2000))).frames.size)
        // After cleaning (L57): a control character goes, a carriage return and line feed are one line break
        assertEquals(1, plan(one, texts = words("x".repeat(1999) + "\u0007\r\n")).frames.size)
        assertEquals(SkipReason.TEXT_TOO_LONG, refused(one, texts = words("x".repeat(2000) + "\r\n")))
        // After filling (L7): the value counts, not the placeholder
        val short = Languages.fill("{campaign_name}" + "x".repeat(1990), mapOf("campaign_name" to "Sale"), null)
        assertEquals(1, plan(one, texts = words(short)).frames.size)
        val long = Languages.fill("{campaign_name}" + "x".repeat(1990), mapOf("campaign_name" to "Black Fridays"), null)
        assertEquals(SkipReason.TEXT_TOO_LONG, refused(one, texts = words(long)))
    }

    @Test
    fun aBlockHasAtMost200Lines() {
        // One word a line in a block one unit wide
        val narrow = message(container("root", block("text", "t", "text" to "t", "style" to obj("width" to 1, "font_size" to 8))))
        assertEquals(1, plan(narrow, texts = mapOf("t" to List(200) { "a" }.joinToString(" "))).frames.size)
        assertEquals(SkipReason.TOO_MANY_LINES, refused(narrow, texts = mapOf("t" to List(201) { "a" }.joinToString(" "))))
    }

    @Test
    fun textAndSizeLimits() {
        // L9: the limit is per block, not per message
        val much = mapOf("heading" to "x".repeat(900), "body" to "y".repeat(900), "button" to "z".repeat(300))
        assertEquals(1, plan(Layouts.card(), texts = much).frames.size)
        // Three containers of the greatest height stacked: taller than a frame may be
        val tall = obj("height" to 2000)
        val towers = message(container("root", container("a", text("t1"), style = tall), container("b2", text("t2"), style = tall), container("c", text("t3"), style = tall)))
        assertEquals(SkipReason.FRAME_TOO_TALL, refused(towers))
        // A component that answers nonsense can't get nonsense onto the screen
        for (nonsense in listOf(Double.NaN, Double.POSITIVE_INFINITY, -5.0, 1e9)) {
            TestHooks.forcedHeight = nonsense
            assertEquals("$nonsense", SkipReason.LAYOUT_FAILED, refused(Layouts.card()))
        }
        TestHooks.forcedHeight = null
        assertEquals(SkipReason.LAYOUT_FAILED, refused(Layouts.card(), env = Rig.env(widthPx = 0)))
    }

    @Test
    fun twoInputsLookTheSameUnlessSomethingDrawnDiffers() {
        fun look(texts: Map<String, String> = Layouts.TEXTS, env: RenderEnvironment = Rig.env(), images: Map<String, ImageSource> = emptyMap()) =
            Rig.input(Layouts.card(), MessageFormat.INLINE_CARD, texts, images, env = env).look()
        val base = look()
        assertEquals(base, look())
        assertEquals("the clock isn't a look: a countdown moves by itself", base, look(env = Rig.env(clock = 5L)))
        assertEquals("nor is the width", base, look(env = Rig.env(widthPx = 540)))
        val different = listOf(
            look(texts = Layouts.TEXTS + ("heading" to "Rechargez votre portefeuille")),
            look(env = Rig.env(dark = true)),
            look(env = Rig.env(rtl = true)),
            look(env = Rig.env(textScale = 1.15f)),
            look(env = Rig.env(goals = setOf("kyc_completed"))),
            look(images = mapOf(Layouts.ASSET to ImageSource(File("a"), "a".repeat(64), 10f, 10f))),
            look(images = mapOf(Layouts.ASSET to ImageSource(File("b"), "b".repeat(64), 10f, 10f))),
        )
        assertEquals("each of them is its own look", different.size + 1, (different + base).toSet().size)
    }

    @Test
    fun planningStopsWhenItsTimeIsUp() {
        try {
            plan(Layouts.card(), deadline = Deadline.clock(0).also { Thread.sleep(2) })
            fail("should have run out of time")
        } catch (e: BudgetExceeded) {
        }
        // Slow measuring is cut off at the next block, however many blocks are left
        TestHooks.slowMeasureMs = 30
        val many = message(container("root", *Array(25) { text("t$it") }))
        val start = runningNanos()
        try {
            plan(many, deadline = Deadline.clock(80))
            fail("should have run out of time")
        } catch (e: BudgetExceeded) {
        }
        assertTrue("stopped early, not after all 25 blocks", (runningNanos() - start) / 1_000_000 < 400)
        // The same by the work's own running time
        try {
            plan(many, deadline = Deadline(80))
            fail("should have run out of time")
        } catch (e: BudgetExceeded) {
        }
        TestHooks.slowMeasureMs = 0
        // A limit on work counts the time the thread itself ran: waiting for a processor on a busy phone isn't
        // the layout being slow
        assertTrue(WorkClock.running)
        val limit = Deadline(50)
        Thread.sleep(120)
        assertFalse("waiting isn't working", limit.expired)
        assertEquals(1, plan(Layouts.card(), deadline = limit).frames.size)
        spin(60)
        assertTrue(limit.expired)
        try {
            plan(Layouts.card(), deadline = limit)
            fail("should have run out of time")
        } catch (e: BudgetExceeded) {
        }
    }

    @Test
    fun aLayoutOfTheGreatestAllowedSizePlansWellWithinItsTime() {
        // 30 blocks, containers three deep, rows and layers: the most a message may hold
        val leaves = Array(8) { text("x$it") }
        val row = container("row", *Array(6) { block("badge", "bd$it", "text" to "heading") }, direction = "horizontal")
        val inner = container("inner", *leaves, row)
        val layered = container("layered", *Array(10) { block("text", "l$it", "text" to "body", "style" to obj("position" to obj("x" to it * 10, "y" to it * 20, "w" to 200, "z" to it))) }, direction = "layered")
        val content = message(container("root", inner, layered, button(), image()))
        val start = System.nanoTime()
        val frame = plan(content, images = mapOf(Layouts.ASSET to image(2f, 1f))).frames[0]
        val ms = (System.nanoTime() - start) / 1_000_000
        assertEquals(30, frame.blocks.size)
        assertTrue("planned in $ms ms", ms < Deadline.PLAN_MS)
    }

    @Test
    fun slideWidthsFollowTheCarouselsSpacing() {
        fun settings(vararg s: Pair<String, Any?>) = com.clikgate.messages.internal.layout.LayoutParser.carouselSettings(obj(*s))
        // L5 at two pixels a dp on a 360 dp place: centred, 2 x (24 + 8) dp less, and the slide in its middle
        val centred = plan(Layouts.carousel(3, "slide_size" to "centered_peek"), MessageFormat.INLINE_CAROUSEL)
        assertEquals(592, centred.frames[0].widthPx)
        assertEquals(720, centred.env.availableWidthPx)
        assertEquals(16, LayoutEngine.slideGap(720, 592, centred.carousel!!, 2f))
        // Peek with its own spacing: 40 + 16 dp at the end
        val peek = plan(Layouts.carousel(3, "slide_size" to "peek", "slide_gap" to 16, "side_inset" to 40), MessageFormat.INLINE_CAROUSEL)
        assertEquals(720 - 112, peek.frames[0].widthPx)
        // The floor: never narrower than half the place; the inset gives way first, then the gap
        val wide = settings("slide_size" to "centered_peek", "slide_gap" to 32, "side_inset" to 64)
        assertEquals(360, LayoutEngine.slideWidth(720, wide, 2f))
        assertEquals(64, LayoutEngine.slideGap(720, 360, wide, 2f))
        assertEquals(64, LayoutEngine.slideWidth(128, settings("slide_size" to "centered_peek"), 1f))
        assertEquals(32, LayoutEngine.slideGap(128, 64, settings("slide_size" to "centered_peek", "slide_gap" to 32, "side_inset" to 64), 1f))
        // Full is the place, whatever the spacing; so is any carousel with one slide shown
        assertEquals(720, LayoutEngine.slideWidth(720, settings("slide_size" to "full", "slide_gap" to 32, "side_inset" to 64), 2f))
        assertEquals(0, LayoutEngine.slideGap(720, 720, settings("slide_size" to "full", "slide_gap" to 32), 2f))
        assertEquals(720, LayoutEngine.slideWidth(720, settings("slide_size" to "centered_peek"), 2f, slides = 1))
    }

    @Test
    fun aPeekingCarouselWithOneSlideLeftIsAsWideAsThePlace() {
        val now = Rig.env().clockMs
        fun iso(ms: Long) = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", java.util.Locale.US)
            .apply { timeZone = java.util.TimeZone.getTimeZone("UTC") }.format(java.util.Date(ms))
        for (size in listOf("peek", "centered_peek")) {
            val content = obj(
                "schema_version" to 1,
                "slides" to arr(slide("now", heading("h0"), text("t0")), slide("over", text("t1")).put("ends_at", iso(now - 3_600_000))),
                "carousel" to obj("slide_size" to size),
            )
            val plan = plan(content, MessageFormat.INLINE_CAROUSEL)
            assertEquals(listOf("now"), plan.frames.map { it.slideId })
            assertEquals(size, 720, plan.frames[0].widthPx)
            assertEquals(2.0, plan.frames[0].pxPerUnit, 0.0001)
        }
    }
}
