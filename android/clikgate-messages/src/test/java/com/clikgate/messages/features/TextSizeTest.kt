package com.clikgate.messages.features

import android.app.Activity
import android.content.res.Configuration
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import com.clikgate.messages.ClikgatePlaceView
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.layout.DesignMode
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.view.MessageScrollView
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.arr
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.slide
import com.clikgate.messages.testkit.Layouts.text
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * Text size and light or dark: Custom designs and Image banners grow with the phone's text size up to the
 * organisation's cap, "Match my app" grows as the app's own text does, and a message that is up is drawn again,
 * as the same showing, when the text size or light and dark change, whether the screen is rebuilt or handles the
 * change itself.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class TextSizeTest : FeatureTest() {
    private val custom = message(container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")))
    private val match = message(container("root", heading(), text(), button()), "match_app")

    private fun frame(): OverlayFrameView? {
        val c = content()
        return (0 until c.childCount).map { c.getChildAt(it) }.filterIsInstance<OverlayFrameView>().lastOrNull()
    }

    private fun awaitOverlay(what: String = "the pop-up message"): OverlayFrameView {
        await(15_000, what) { frame() != null && MessagesRuntime.overlayShowing }
        idle()
        return frame()!!
    }

    private fun <T : View> find(v: View, type: Class<T>): T? {
        if (type.isInstance(v)) return type.cast(v)
        if (v is ViewGroup) for (i in 0 until v.childCount) find(v.getChildAt(i), type)?.let { return it }
        return null
    }

    private fun drawn(f: OverlayFrameView): MessageSurfaceView = find(f, MessageSurfaceView::class.java)!!

    private fun scale(s: MessageSurfaceView): Double = s.ctx!!.env.textScale(s.frame.mode)

    private fun dark(s: MessageSurfaceView): Boolean = s.ctx!!.env.dark

    private fun root(s: MessageSurfaceView): PlacedBlock = s.frame.blocks.first { it.block.id == s.frame.rootId }

    /** How much a text block was grown: its size as drawn over its style's size. */
    private fun grown(b: PlacedBlock): Double = b.text!!.fontSize / b.style.fontSize

    /** Lets [ms] pass a quarter of a second at a time, as frames and timers would see it. */
    private fun watch(ms: Long) {
        var left = ms
        while (left > 0) {
            val step = minOf(left, 125L)
            pass(step)
            Thread.sleep(2)
            left -= step
        }
        settle(200)
    }

    private fun views(messageId: String) = eventsMade("inapp_view").filter { it.getString("message_id") == messageId }

    private fun night(c: Configuration) {
        c.uiMode = (c.uiMode and Configuration.UI_MODE_NIGHT_MASK.inv()) or Configuration.UI_MODE_NIGHT_YES
    }

    /** The phone's settings change and the app handles the change itself (`configChanges`): the screen stays. */
    private fun changeOnTheSameScreen(change: (Configuration) -> Unit) {
        val activity = controller.get()
        val config = Configuration(activity.resources.configuration).also(change)
        @Suppress("DEPRECATION")
        activity.resources.updateConfiguration(config, activity.resources.displayMetrics)
        activity.window.decorView.dispatchConfigurationChanged(config)
        idle()
    }

    /**
     * The phone's settings change ([change] sets them for the whole phone) and the system rebuilds the screen;
     * the app puts its place on it again.
     */
    private fun changeAndRebuild(change: () -> Unit): Activity {
        val before = controller.get()
        change()
        controller.recreate()
        val activity = controller.get()
        assertTrue("the screen was rebuilt", activity !== before)
        val column = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        place = ClikgatePlaceView(activity)
        place.placeKey = "home_top"
        column.addView(place, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        activity.setContentView(column)
        idle()
        return activity
    }

    @Test
    fun customDesignTextStopsAtTheOrganisationsCapWhileMatchMyAppFollowsThePhoneUpToTwice() {
        assertEquals(1.3, RenderEnvironment.textScale(2f, 1.3f), 0.0)
        assertEquals(1.15, RenderEnvironment.textScale(2f, 1.15f), 0.0)
        assertEquals("Match my app has no organisation's cap", 1.6, RenderEnvironment.matchTextScale(1.6f), 0.0)
        assertEquals("the largest text size Android offers", 2.0, RenderEnvironment.matchTextScale(2f), 0.0)
        assertEquals("never more than that", 2.0, RenderEnvironment.matchTextScale(3.5f), 0.0)
        assertEquals("a setting below 1.0 lays out at 1.0", 1.0, RenderEnvironment.matchTextScale(0.85f), 0.0)
        assertEquals(1.0, RenderEnvironment.matchTextScale(Float.NaN), 0.0)
        assertEquals(1.0, RenderEnvironment.matchTextScale(0f), 0.0)
        assertEquals("a setting below anything Android offers too", 1.0, RenderEnvironment.matchTextScale(0.1f), 0.0)
        assertEquals(1.0, RenderEnvironment.textScale(0.1f, 1.3f), 0.0)
        assertEquals(1.0, RenderEnvironment.textScale(0.85f, 1.3f), 0.0)
        RuntimeEnvironment.setFontScale(2f)
        assertEquals(2.0, RenderEnvironment.matchTextScale(app), 0.0)
        assertEquals(1.3, RenderEnvironment.textScale(app, 1.3f), 0.0)
    }

    @Test
    fun onAPhoneSetToTheLargestTextACustomDesignIsDrawnAtTheOrganisationsCap() {
        RuntimeEnvironment.setFontScale(2f)
        backend.publish(entry(id(1), "inline_card", custom, "home_top"))
        start()
        awaitMessage()
        assertEquals(1.3, scale(surface()), 0.001)
        assertEquals(1.3, grown(surface().frame.blocks.first { it.block.id == "h" }), 0.01)
    }

    /** Needs "Match my app" to be given its own text scale when a message is prepared. */
    @Test
    fun onAPhoneSetToTheLargestTextAMatchMyAppMessageIsDrawnAsLargeAsTheAppsOwnText() {
        RuntimeEnvironment.setFontScale(2f)
        backend.publish(entry(id(1), "inline_card", match, "home_top"))
        start()
        awaitMessage()
        assertEquals("not held to the organisation's cap", 2.0, scale(surface()), 0.001)
        val heading = surface().frame.blocks.first { it.block.id == "h" }
        assertEquals(2.0, grown(heading), 0.01)
        assertFalse("nothing is cut off", surface().frame.blocks.any { it.text?.truncated == true })
        assertTrue("and the card grew to hold it", surface().frame.heightPx > 0)
    }

    /** Needs "Match my app" to be given its own text scale when a message is prepared. */
    @Test
    fun eachSlideOfACarouselGrowsByItsOwnDesign() {
        RuntimeEnvironment.setFontScale(2f)
        val content = obj(
            "schema_version" to 1,
            "slides" to arr(slide("s0", heading("h0"), text("t0")), slide("s1", heading("h1"), text("t1"), mode = "match_app")),
            "carousel" to obj("movement" to "swipe"),
        )
        backend.publish(entry(id(1), "inline_carousel", content, "home_top"))
        start()
        val carousel = awaitMessage() as CarouselView
        val first = carousel.slideAt(0)!!.frame
        val second = carousel.slideAt(1)!!.frame
        assertEquals(DesignMode.CUSTOM, first.mode)
        assertEquals(DesignMode.MATCH_APP, second.mode)
        assertEquals("the Custom design slide stops at the cap", 1.3, grown(first.blocks.first { it.block.id == "h0" }), 0.01)
        assertEquals("the Match my app slide follows the phone", 2.0, grown(second.blocks.first { it.block.id == "h1" }), 0.01)
    }

    @Test
    fun aPlaceIsDrawnAgainForANewTextSizeOnAScreenThatHandlesTheChangeItselfAsTheSameShowing() {
        backend.publish(entry(id(1), "inline_card", custom, "home_top"))
        start()
        awaitMessage()
        val first = surface()
        assertEquals(1.0, scale(first), 0.001)
        watch(1_500)
        assertEquals(1, views(id(1)).size)
        changeOnTheSameScreen { it.fontScale = 1.2f }
        await(what = "the larger drawing") { place.childCount == 1 && surface() !== first }
        assertEquals(1.2, scale(surface()), 0.001)
        assertEquals(1.2, grown(surface().frame.blocks.first { it.block.id == "h" }), 0.01)
        assertTrue("the place grew with its text", surface().frame.heightPx > first.frame.heightPx)
        watch(1_500)
        assertEquals("drawn again, not seen again", 1, views(id(1)).size)
        assertEquals(0, eventsMade("inapp_dismiss").size)
    }

    @Test
    fun aPlaceIsDrawnAgainWhenThePhoneTurnsDarkOnAScreenThatHandlesTheChangeItselfAsTheSameShowing() {
        backend.publish(entry(id(1), "inline_card", match, "home_top"))
        start()
        awaitMessage()
        val first = surface()
        assertFalse(dark(first))
        watch(1_500)
        changeOnTheSameScreen { night(it) }
        await(what = "the dark drawing") { place.childCount == 1 && surface() !== first }
        assertTrue(dark(surface()))
        assertTrue("in the app's dark colours", root(surface()).style.background != root(first).style.background)
        watch(1_500)
        assertEquals("drawn again, not seen again", 1, views(id(1)).size)
    }

    @Test
    fun aPlaceOnAScreenRebuiltForANewTextSizeOrForDarkModeIsDrawnWithItAsTheSameShowing() {
        backend.publish(entry(id(1), "inline_card", match, "home_top"))
        start()
        awaitMessage()
        watch(1_500)
        assertEquals(1, views(id(1)).size)
        val larger = changeAndRebuild { RuntimeEnvironment.setFontScale(1.2f) }
        assertEquals("the rebuilt screen has the new text size", 1.2f, larger.resources.configuration.fontScale, 0f)
        awaitMessage("the message on the rebuilt screen")
        assertEquals(1.2, scale(surface()), 0.001)
        watch(1_500)
        val dark = changeAndRebuild { RuntimeEnvironment.setQualifiers("+night") }
        assertEquals(Configuration.UI_MODE_NIGHT_YES, dark.resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK)
        awaitMessage("the message on the dark screen")
        assertTrue(dark(surface()))
        watch(1_500)
        assertEquals("the same showing on every rebuilt screen", 1, views(id(1)).size)
    }

    @Test
    fun nothingIsDrawnAgainWhenTheScreenIsToldOfAChangeThatChangesNoMessage() {
        backend.publish(
            entry(id(1), "inline_card", custom, "home_top"),
            entry(id(2), "dialog", match, null, "trigger" to obj("type" to "app_open")),
        )
        start()
        awaitMessage()
        val f = awaitOverlay()
        val card = surface()
        val popUp = drawn(f)
        // Told of a change that is no change for messages (as an app with `configChanges` is told of many)
        changeOnTheSameScreen { it.keyboardHidden = if (it.keyboardHidden == Configuration.KEYBOARDHIDDEN_YES) Configuration.KEYBOARDHIDDEN_NO else Configuration.KEYBOARDHIDDEN_YES }
        quiesce()
        settle(300)
        assertTrue("the place keeps its drawing", surface() === card)
        assertTrue("the pop-up keeps its frame", frame() === f)
        assertTrue("and its drawing", drawn(f) === popUp)
    }

    @Test
    fun aPopUpIsDrawnAgainForANewTextSizeAndForDarkModeOnAScreenThatHandlesThemAsTheSameShowing() {
        backend.publish(entry(id(2), "dialog", match, null, "trigger" to obj("type" to "app_open")))
        start()
        val first = awaitOverlay()
        assertEquals(1.0, scale(drawn(first)), 0.001)
        watch(1_500)
        assertEquals(1, views(id(2)).size)
        changeOnTheSameScreen { it.fontScale = 1.2f }
        await(what = "the larger pop-up") { frame().let { it != null && it !== first } }
        idle()
        val larger = frame()!!
        assertEquals(1.2, scale(drawn(larger)), 0.001)
        changeOnTheSameScreen { night(it) }
        await(what = "the dark pop-up") { frame().let { it != null && it !== larger } }
        idle()
        assertTrue(dark(drawn(frame()!!)))
        assertEquals(1.2, scale(drawn(frame()!!)), 0.001)
        watch(1_500)
        assertEquals("drawn again, not seen again", 1, views(id(2)).size)
        assertEquals("and never dismissed", 0, eventsMade("inapp_dismiss").size)
    }

    @Test
    fun aPopUpOnAScreenRebuiltForDarkModeComesBackDarkAsTheSameShowing() {
        backend.publish(entry(id(2), "dialog", match, null, "trigger" to obj("type" to "app_open")))
        start()
        val first = awaitOverlay()
        assertFalse(dark(drawn(first)))
        watch(1_500)
        changeAndRebuild { RuntimeEnvironment.setQualifiers("+night") }
        val back = awaitOverlay("the pop-up on the dark screen")
        assertTrue(back !== first)
        assertTrue(dark(drawn(back)))
        watch(1_500)
        assertEquals(1, views(id(2)).size)
    }

    /** Needs "Match my app" to be given its own text scale when a message is prepared. */
    @Test
    fun aPopUpMadeTallerThanItsRoomByTheLargestTextScrollsInsideIt() {
        RuntimeEnvironment.setFontScale(2f)
        val words = "Add money to your wallet in a minute and pay for data, airtime and bills without leaving the app at all. "
        val texts = JSONObject(Layouts.TEXTS).put("body", (words + words).take(150))
        val blocks = (1..6).map { text("t$it") }.toTypedArray()
        val tall = message(container("root", heading(), *blocks, button()), "match_app")
        backend.publish(entry(id(2), "dialog", tall, null, "trigger" to obj("type" to "app_open"), "translations" to obj("en" to texts)))
        start()
        val f = awaitOverlay()
        val s = drawn(f)
        assertEquals(2.0, scale(s), 0.001)
        assertFalse("nothing is cut off", s.frame.blocks.any { it.text?.truncated == true })
        assertFalse("taller than its room", f.fits)
        val scroller = find(f, MessageScrollView::class.java)
        assertNotNull(scroller)
        assertTrue("it scrolls", scroller!!.canScrollVertically(1))
        val box = f.panelBounds()
        assertTrue("and stays inside the screen: $box", box.top >= 0 && box.bottom <= f.height)
    }
}
