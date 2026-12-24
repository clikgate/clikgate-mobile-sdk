package com.clikgate.messages.features

import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.runtime.MessagePicture
import com.clikgate.messages.internal.runtime.MessagePictures
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReporter
import com.clikgate.messages.internal.view.MessageScrollView
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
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
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * What a phone paired with the dashboard reports back for "Preview on my phone": a picture of the message alone,
 * and whether it fits, whether any text is cut off and whether its pictures are there.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class MessagePictureTest : FeatureTest() {
    private val testKey = "cg_sdk_test_0123456789"

    /** A message in one plain colour, so what is the message and what isn't can be told apart pixel by pixel. */
    private fun plain(vararg children: JSONObject, height: Int? = null): JSONObject {
        val style = obj("background" to "#3366CC")
        if (height != null) style.put("height", height)
        return message(container("root", *children, style = style))
    }

    private val showNow = { n: Int -> obj("show_now" to obj("message_id" to id(n), "mode" to "preview", "honour_rules" to false)) }

    private fun frame(): OverlayFrameView? {
        val c = content()
        return (0 until c.childCount).map { c.getChildAt(it) }.filterIsInstance<OverlayFrameView>().lastOrNull()
    }

    private fun awaitOverlay(): OverlayFrameView {
        await(15_000, "the pop-up message") { frame() != null && MessagesRuntime.overlayShowing }
        idle()
        return frame()!!
    }

    /** The app's own screen, painted red all over: none of it may ever be in a picture. */
    private fun redScreen() {
        content().setBackgroundColor(RED)
        (place.parent as View).setBackgroundColor(RED)
        idle()
    }

    /** The module on a phone paired with the dashboard: the only kind of phone a picture is ever taken on. */
    private fun startPaired(sdkKey: String = testKey) {
        start(sdkKey = sdkKey)
        pairPhone()
    }

    private fun pixels(b: Bitmap): IntArray = IntArray(b.width * b.height).also { b.getPixels(it, 0, b.width, 0, 0, b.width, b.height) }

    private fun take(view: View): MessagePicture {
        val p = MessagePictures.take(view)
        assertNotNull("a picture", p)
        return p!!
    }

    private fun touch(view: View, action: Int, x: Float, y: Float) {
        val now = SystemClock.uptimeMillis()
        val event = MotionEvent.obtain(now, now, action, x, y, 0)
        view.dispatchTouchEvent(event)
        event.recycle()
    }

    @Test
    fun aPictureOfAMessageInAPlaceIsTheMessageAloneAndItsChecksPass() {
        backend.publish(entry(id(1), "inline_card", plain(heading(), text(), button()), "home_top"))
        startPaired()
        redScreen()
        val view = awaitMessage()
        val p = take(view)
        assertEquals("as large as the message", view.width to view.height, p.bitmap.width to p.bitmap.height)
        assertTrue("it fits its place", p.fits)
        assertTrue("no text is cut off", p.textNotCutOff)
        assertTrue("it has no picture that could be missing", p.imagesLoaded)
        assertFalse(p.dark)
        assertEquals(1f, p.textScale, 0f)
        val all = pixels(p.bitmap)
        assertFalse("nothing of the app's screen is in the picture", all.any { it == RED })
        assertTrue("the message is", all.count { it == BLUE } > all.size / 2)
        // Taking a picture changes nothing about the message, and reports nothing
        assertEquals(1, place.childCount)
        assertTrue(Safety.liveSessions().isNotEmpty())
        assertTrue(eventsMade("inapp_render_skipped").isEmpty())
    }

    @Test
    fun onAPhoneThatIsNotPairedThereIsNeverAPicture() {
        backend.publish(entry(id(1), "inline_card", plain(heading(), text()), "home_top"))
        start()
        val view = awaitMessage()
        assertNull(MessagePictures.take(view))
        // Nor for a view that shows no message at all
        assertNull(MessagePictures.take(place))
    }

    @Test
    fun inATestBuildThatIsNotPairedThereIsNeverAPictureEither() {
        backend.publish(entry(id(1), "inline_card", plain(heading(), text()), "home_top"))
        start(sdkKey = testKey)
        assertNull(MessagePictures.take(awaitMessage()))
    }

    @Test
    fun aPairedPhoneWithTheAppFromTheStoreTakesThePictureToo() {
        backend.publish(entry(id(1), "inline_card", plain(heading(), text(), button()), "home_top"))
        startPaired(sdkKey = "cg_sdk_live_0123456789")
        redScreen()
        val view = awaitMessage()
        val p = take(view)
        assertEquals(view.width to view.height, p.bitmap.width to p.bitmap.height)
        assertTrue(p.fits && p.textNotCutOff && p.imagesLoaded)
        assertFalse("nothing of the app's screen is in the picture", pixels(p.bitmap).any { it == RED })
    }

    @Test
    fun aPlaceTooLowForItsMessageIsReportedAsNotFitting() {
        backend.publish(entry(id(1), "inline_card", plain(heading(), text(), button()), "home_top"))
        startPaired()
        val view = awaitMessage()
        assertTrue(take(view).fits)
        // The app's layout gives the place less height than the message needs
        place.layoutParams = place.layoutParams.also { it.height = view.height / 2 }
        idle()
        assertEquals(view.height / 2, place.height)
        val p = take(view)
        assertFalse("the message doesn't fit", p.fits)
        assertTrue("its text is whole all the same", p.textNotCutOff)
        assertEquals("the picture is still the whole message", view.height, p.bitmap.height)
    }

    @Test
    fun textThatReachesOutsideTheMessageIsReportedAsCutOff() {
        // A text box put so far right that it ends outside the 360-unit frame: each layer ends inside its own
        // container (L9), and the nested one carries the text past the frame's edge
        val wide = block("text", "t", "text" to "body", "style" to obj("position" to obj("x" to 300, "y" to 0, "w" to 60)))
        val inner = container("inner", wide, direction = "layered", style = obj("position" to obj("x" to 300, "y" to 0, "w" to 60)))
        val layout = message(container("root", container("layers", inner, direction = "layered"), heading()))
        backend.publish(entry(id(1), "inline_card", layout, "home_top"))
        startPaired()
        val p = take(awaitMessage())
        assertFalse("text is cut off", p.textNotCutOff)
        assertTrue("the message itself fits", p.fits)
    }

    @Test
    fun aMessageWithItsPicturesReportsThemLoadedAndACarouselMissingASlidesPictureDoesNot() {
        val one = backend.image(Layouts.ASSET, 200, 100)
        backend.publish(entry(id(1), "inline_card", message(container("root", image(), heading())), "home_top", "assets" to arr(one)))
        startPaired()
        assertTrue(take(awaitMessage()).imagesLoaded)
        // A carousel whose second slide's picture never arrives: the slide is left out, and the check says so
        val two = backend.image(Layouts.ASSET_2, 200, 100, 0xFF993311.toInt())
        backend.assets.remove(two.getJSONObject("variants").getJSONObject("2x").getString("sha256"))
        val slides = obj(
            "schema_version" to 1,
            "slides" to arr(slide("s0", image("i0"), heading("h0")), slide("s1", image("i1", Layouts.ASSET_2), heading("h1")), slide("s2", heading("h2"))),
            "carousel" to obj("movement" to "swipe"),
        )
        backend.publish(entry(id(2), "inline_carousel", slides, "home_top", "assets" to arr(one, two)))
        refetch()
        await(15_000, "the carousel") { (place.getChildAt(0) as? CarouselView)?.count == 2 }
        idle()
        val p = take(place.getChildAt(0))
        assertFalse("a slide's picture is missing", p.imagesLoaded)
        assertTrue(p.fits)
        assertTrue(p.textNotCutOff)
    }

    @Test
    fun aPictureOfAPopUpLeavesOutTheDimmedScreenAndIsTheSameWhileItIsDragged() {
        backend.publish(entry(id(1), "bottom_sheet", plain(heading(), text(), button(), height = 300), null, "trigger" to obj("type" to "app_open")))
        startPaired()
        redScreen()
        val f = awaitOverlay()
        val p = take(f)
        val box = f.messageBounds()
        assertEquals(box.width() to box.height(), p.bitmap.width to p.bitmap.height)
        assertTrue("smaller than the screen", p.bitmap.height < f.height)
        assertTrue(p.fits)
        assertTrue(p.textNotCutOff)
        val all = pixels(p.bitmap)
        assertFalse("nothing of the app's screen", all.any { it == RED })
        assertFalse("nothing of the dimmed layer over it", all.any { it == SCRIM })
        assertTrue("the sheet is", all.count { it == BLUE } > all.size / 2)
        // The sheet is dragged half-way down: the picture is still the sheet where it belongs, whole
        val panel = f.panelBounds()
        advance(300)
        touch(f, MotionEvent.ACTION_DOWN, panel.exactCenterX(), panel.top + 40f)
        touch(f, MotionEvent.ACTION_MOVE, panel.exactCenterX(), panel.top + 140f)
        touch(f, MotionEvent.ACTION_MOVE, panel.exactCenterX(), panel.top + 240f)
        val sheet = (0 until f.childCount).map { f.getChildAt(it) }.filterIsInstance<MessageScrollView>().single()
        assertTrue("it is being dragged", sheet.translationY > 100f)
        val dragged = take(f)
        assertTrue("the same picture", p.bitmap.sameAs(dragged.bitmap))
        touch(f, MotionEvent.ACTION_CANCEL, panel.exactCenterX(), panel.top + 240f)
    }

    @Test
    fun aPopUpTallerThanItsRoomIsReportedAsNotFittingAndNeverPaintsOutsideItsRoom() {
        backend.publish(entry(id(1), "dialog", plain(heading(), text(), height = 1800), null, "trigger" to obj("type" to "app_open")))
        startPaired()
        val f = awaitOverlay()
        val p = take(f)
        assertFalse("it has to be scrolled", p.fits)
        val panel = f.panelBounds()
        assertTrue("the picture is what is in view", p.bitmap.height <= f.height)
        // The screen as it is drawn: around the dialog there is only the dimmed layer, also once it is scrolled
        val scroller = (0 until f.childCount).map { f.getChildAt(it) }.filterIsInstance<MessageScrollView>().single()
        fun drawn(): Bitmap = Bitmap.createBitmap(f.width, f.height, Bitmap.Config.ARGB_8888).also { f.draw(Canvas(it)) }
        val x = panel.centerX()
        for (scrollY in intArrayOf(0, 300)) {
            scroller.scrollTo(0, scrollY)
            idle()
            val screen = drawn()
            assertEquals("above the dialog, scrolled by $scrollY", SCRIM, screen.getPixel(x, panel.top - 10))
            assertEquals("below the dialog, scrolled by $scrollY", SCRIM, screen.getPixel(x, panel.bottom + 10))
            assertEquals("the dialog itself", BLUE, screen.getPixel(x, panel.bottom - 10))
            screen.recycle()
        }
    }

    @Test
    fun aPreviewCarriesNoPreviewMarkOnThePhoneOrInItsPicture() {
        startPaired()
        backend.publish(entry(id(3), "inline_card", plain(heading(), text(), button()), "home_top", "preview" to true), extra = showNow(3))
        refetch()
        val view = awaitMessage()
        assertTrue(Safety.liveSessions().single().ref.preview)
        // The top corner of the message, where a mark would sit, is the message's own colour on the phone
        val d = view.resources.displayMetrics.density
        val x = view.width - (6 * d).toInt() - 12
        val y = (16 * d).toInt()
        val screen = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888).also { view.draw(Canvas(it)) }
        assertEquals("no mark on the phone", BLUE, screen.getPixel(x, y))
        val p = take(view)
        assertEquals("nor in the picture", BLUE, p.bitmap.getPixel(x, y))
        // The phone goes on showing it
        val after = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888).also { view.draw(Canvas(it)) }
        assertTrue(screen.sameAs(after))
    }

    @Test
    fun aMessageThatFailsWhileItsPictureIsDrawnHasNoPictureAndComesDownLikeAnyOther() {
        backend.publish(entry(id(1), "inline_card", plain(heading(), text()), "home_top"))
        startPaired()
        val view = awaitMessage()
        val reports = ArrayList<String>()
        Safety.setReporter(SkipReporter { _, reason -> reports.add(reason.code) })
        com.clikgate.messages.internal.safety.Guard.faults = com.clikgate.messages.internal.safety.FaultHook { site ->
            if (site == com.clikgate.messages.internal.safety.GuardSite.VIEW_DRAW) throw IllegalStateException("injected")
        }
        val p = try {
            MessagePictures.take(view)
        } finally {
            com.clikgate.messages.internal.safety.Guard.faults = null
        }
        assertNull("no picture of a message that failed", p)
        idle()
        assertEquals("the message is gone", 0, place.childCount)
        assertEquals(listOf("render_failed"), reports)
    }

    private companion object {
        const val RED = 0xFFFF0000.toInt()
        const val BLUE = 0xFF3366CC.toInt()

        /** The dimmed layer, as it comes out on a clear picture. */
        const val SCRIM = 0x66000000
    }
}
