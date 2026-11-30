package com.clikgate.messages.stress

import android.app.Activity
import android.content.ComponentCallbacks2
import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import com.clikgate.messages.ClikgatePlaceView
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.host.OverlayRequest
import com.clikgate.messages.internal.layout.ImageSource
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.FaultHook
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MainBudget
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.SkipReporter
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.testkit.FakeSource
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.image
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.LeakCheck
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import com.clikgate.messages.testkit.TestHooks
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import java.util.concurrent.CopyOnWriteArrayList

/**
 * Stress tests for what a crash guard can't catch: memory, freezes and leaks. Low memory with large images, a
 * freeze watchdog over every flow (no call of message code may hold the main thread for 100 ms), rotation loops,
 * background and foreground loops, and open-and-close loops checked for anything left behind.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class StressTest : MessageTest() {
    private val source = FakeSource()
    private lateinit var controller: ActivityController<Activity>
    private lateinit var place: ClikgatePlaceView
    private lateinit var picture: ImageSource

    private val card = message(
        container("root", heading(), text(), image(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")),
    )
    private val plain = message(container("root", heading(), text(), style = obj("padding" to 16, "background" to "#FFFFFF")))

    private fun start() {
        startModule()
        MessagesRuntime.source = source
        picture = Rig.image(app, 1080, 540)
        animations(false)
    }

    private fun screen(): Activity {
        controller = Robolectric.buildActivity(Activity::class.java)
        val activity = controller.get()
        val root = FrameLayout(activity)
        place = ClikgatePlaceView(activity)
        place.placeKey = "home_top"
        root.addView(place, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        activity.setContentView(root)
        controller.setup().windowFocusChanged(true)
        idle()
        return activity
    }

    private fun content(activity: Activity): ViewGroup = activity.findViewById(android.R.id.content)

    private fun frame(activity: Activity): OverlayFrameView? =
        content(activity).let { c -> (0 until c.childCount).map { c.getChildAt(it) }.filterIsInstance<OverlayFrameView>().lastOrNull() }

    private fun sheet(id: String = Layouts.MESSAGE_ID) = OverlayRequest(MessageRef(id, 1), MessageFormat.BOTTOM_SHEET) { width, minHeight ->
        Rig.input(card, MessageFormat.BOTTOM_SHEET, images = mapOf(Layouts.ASSET to picture), env = Rig.env(widthPx = width, minHeight = minHeight))
    }

    private fun draw(activity: Activity) {
        val c = content(activity)
        val bitmap = Bitmap.createBitmap(c.width, c.height, Bitmap.Config.ARGB_8888)
        c.draw(Canvas(bitmap))
        bitmap.recycle()
    }

    private fun back(frame: OverlayFrameView) {
        frame.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_BACK))
        frame.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_BACK))
    }

    /** Nothing of any message is left: no session, no image memory, no screen or view held, no pile of threads. */
    private fun assertNothingLeft(what: String) {
        quiesce()
        advance(500)
        assertTrue("$what: sessions", Safety.liveSessions().isEmpty())
        assertEquals("$what: image memory", 0L, MessagesRuntime.memory.usedBytes)
        assertEquals("$what: decoded images", 0, MessagesRuntime.memory.count)
        assertEquals("$what: screens or views still held", emptyList<String>(), LeakCheck.screensHeld())
        assertTrue("$what: threads started: ${MessageThreads.threadsStarted}", MessageThreads.threadsStarted <= 8)
        assertEquals("$what: guard nesting", 0, Guard.depth)
        assertFalse(Safety.tripped)
    }

    @Test
    fun openingAndClosingAMessageHundredsOfTimesLeavesNothingBehind() {
        start()
        val activity = screen()
        val baseline = content(activity).childCount
        val host = MessagesRuntime.overlay
        repeat(150) { round ->
            // A sheet with an image comes up and is closed with the back button
            assertTrue("round $round", host.show(sheet()))
            await(what = "the sheet, round $round") { frame(activity) != null }
            if (round % 10 == 0) draw(activity)
            back(frame(activity)!!)
            await(what = "the sheet to close, round $round") { !host.showing }
            assertEquals(baseline, content(activity).childCount)
            // The place shows a message, another one, then nothing
            source.show(if (round % 2 == 0) card else plain, id = if (round % 2 == 0) Layouts.MESSAGE_ID else "iam_01ARZ3NDEKTSV4RRFFQ69G5FAZ", images = mapOf(Layouts.ASSET to picture))
            MessagesRuntime.invalidate()
            await(what = "the place, round $round") { place.childCount == 1 }
            source.answer = { _, _ -> null }
            MessagesRuntime.invalidate()
            await(what = "the place to empty, round $round") { place.childCount == 0 }
        }
        controller.pause().stop().destroy()
        assertNothingLeft("after 150 rounds")
        assertTrue("the same few threads did all of it: ${MessageThreads.threadsStarted}", MessageThreads.threadsStarted <= 6)
    }

    @Test
    fun rotatingAgainAndAgainKeepsOneMessageAndNoOldScreen() {
        start()
        source.show(card, images = mapOf(Layouts.ASSET to picture))
        var activity = screen()
        assertTrue(MessagesRuntime.overlay.show(sheet("iam_01ARZ3NDEKTSV4RRFFQ69G5FAZ")))
        await { frame(activity) != null && place.childCount == 1 }
        repeat(25) { round ->
            controller.recreate()
            activity = controller.get()
            // The new screen has a new place; the app sets it up again as it would
            val root = FrameLayout(activity)
            place = ClikgatePlaceView(activity)
            place.placeKey = "home_top"
            root.addView(place, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
            activity.setContentView(root)
            await(what = "both messages after rotation $round") { frame(activity) != null && place.childCount == 1 }
            assertEquals("rotation $round: one sheet and one inline message, not a pile", 2, Safety.liveSessions().size)
            assertEquals(1, MessagesRuntime.places.size)
            assertTrue(MessagesRuntime.memory.usedBytes <= MessagesRuntime.memory.totalLimit)
        }
        assertTrue("images are held once per size, not once per rotation", MessagesRuntime.memory.count <= 2)
        back(frame(activity)!!)
        await { !MessagesRuntime.overlay.showing }
        controller.pause().stop().destroy()
        assertNothingLeft("after 25 rotations")
    }

    @Test
    fun goingToTheBackgroundAndBackAgainAndAgain() {
        start()
        animations(true)
        source.show(Layouts.carousel(3, "interval_seconds" to 3), format = MessageFormat.INLINE_CAROUSEL)
        val activity = screen()
        await { place.childCount == 1 }
        val carousel = place.getChildAt(0) as CarouselView
        assertTrue(carousel.autoSwiping)
        assertTrue(MessagesRuntime.overlay.show(sheet("iam_01ARZ3NDEKTSV4RRFFQ69G5FAZ")))
        await { frame(activity) != null }
        assertFalse("a pop-up is open: the carousel waits", carousel.autoSwiping)
        repeat(60) { round ->
            controller.pause().stop()
            idle()
            assertFalse("in the background, round $round", MessagesRuntime.tracker.foreground)
            assertFalse("in the background, round $round", carousel.autoSwiping)
            advance(10_000)
            assertEquals(0, carousel.currentIndex)
            controller.restart().resume()
            idle()
            // Back in front, the pop-up is still there, so the carousel still waits
            assertFalse(carousel.autoSwiping)
            assertNotNull(frame(activity))
        }
        back(frame(activity)!!)
        await { !MessagesRuntime.overlay.showing }
        assertTrue("with the pop-up gone it moves again", carousel.autoSwiping)
        advance(3_500)
        assertEquals(1, carousel.currentIndex)
        controller.pause().stop()
        idle()
        assertFalse(MessagesRuntime.tracker.foreground)
        assertFalse(carousel.autoSwiping)
        controller.destroy()
        assertNothingLeft("after 60 trips to the background")
    }

    @Test
    @Suppress("DEPRECATION") // the memory levels phones before Android 14 send
    fun largeImagesOnAPhoneWithLittleMemory() {
        val reports = CopyOnWriteArrayList<SkipReason>()
        Safety.setReporter(SkipReporter { _, reason -> reports.add(reason) })
        start()
        val memory = MessagesRuntime.memory
        assertTrue("the test phone is a low-memory phone", memory.lowMemoryPhone)
        // Three large photos (3000 x 2000 each: 24 MB apiece if decoded whole) in one message
        val photos = (0 until 3).map { Rig.image(app, 3000, 2000 - it, name = "photo$it", unitsW = 360f, unitsH = 240f) }
        val assets = listOf(Layouts.ASSET, Layouts.ASSET_2, "ias_01ARZ3NDEKTSV4RRFFQ69G5FAX")
        val gallery = message(container("root", image("i0", assets[0]), image("i1", assets[1]), image("i2", assets[2])))
        source.show(gallery, images = assets.zip(photos).toMap())
        val activity = screen()
        await(what = "the gallery") { place.childCount == 1 || reports.isNotEmpty() }
        assertTrue(reports.isEmpty())
        // Shown, and within the limits: nothing was ever decoded at full size
        assertTrue("used ${memory.usedBytes} of ${memory.messageLimit}", memory.usedBytes <= memory.messageLimit)
        assertTrue(memory.usedBytes < 24L * 1024 * 1024)
        draw(activity)

        // The system says memory is critically low: everything comes down and all image memory is given back
        app.onTrimMemory(ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL)
        idle()
        assertEquals(0, place.childCount)
        assertEquals(0L, memory.usedBytes)
        assertEquals(listOf(SkipReason.MEMORY_LOW), reports.toList())
        // Not shown again straight away, but later it may
        MessagesRuntime.invalidate()
        settle()
        assertEquals(0, place.childCount)
        Safety.clock = { System.currentTimeMillis() + Safety.MEMORY_PAUSE_MS + 1000 }
        MessagesRuntime.invalidate()
        await(what = "the gallery to come back") { place.childCount == 1 }

        // Memory "running low" (not critical): what is up stays, new images come in smaller
        app.onTrimMemory(ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW)
        assertEquals(1, place.childCount)
        assertTrue(memory.tightUntil > System.currentTimeMillis())

        // Running out of memory in the middle of decoding never reaches the app
        source.answer = { _, _ -> null }
        MessagesRuntime.invalidate()
        await { place.childCount == 0 }
        Guard.faults = FaultHook { site -> if (site == GuardSite.DECODE) throw OutOfMemoryError() }
        source.show(gallery, id = "iam_01ARZ3NDEKTSV4RRFFQ69G5FAZ", images = assets.zip(photos).toMap())
        MessagesRuntime.invalidate()
        await(what = "the refusal") { reports.contains(SkipReason.MEMORY_LOW) }
        Guard.faults = null
        assertEquals(0, place.childCount)
        assertEquals(View.GONE, place.visibility)
        controller.pause().stop().destroy()
        assertNothingLeft("after the memory tests")
    }

    @Test
    fun theFreezeWatchdogNoCallOfMessageCodeHoldsTheMainThreadForAHundredMilliseconds() {
        start()
        MainBudget.reset()
        animations(true)
        val seen = CopyOnWriteArrayList<String>()
        Safety.setReporter(SkipReporter { ref, reason -> seen.add("${ref.messageId.takeLast(3)}:${reason.code}") })
        // Every kind of message, with images, shown, drawn, swiped, rotated and closed
        source.show(card, images = mapOf(Layouts.ASSET to picture))
        var activity = screen()
        await(what = "the card in the place ($seen)") { place.childCount == 1 }
        draw(activity)
        for (format in listOf(MessageFormat.BOTTOM_SHEET, MessageFormat.DIALOG, MessageFormat.FULL_SCREEN)) {
            val request = OverlayRequest(MessageRef(Layouts.MESSAGE_ID, 1), format) { width, minHeight ->
                Rig.input(card, format, images = mapOf(Layouts.ASSET to picture), env = Rig.env(widthPx = width, minHeight = minHeight))
            }
            assertTrue(MessagesRuntime.overlay.show(request))
            await(what = "$format to come up ($seen, sessions ${Safety.liveSessions().size}, showing ${MessagesRuntime.overlay.showing})") { frame(activity) != null }
            draw(activity)
            back(frame(activity)!!)
            await(what = "$format to close") { !MessagesRuntime.overlay.showing }
        }
        source.show(Layouts.carousel(8, "interval_seconds" to 3), id = "iam_01ARZ3NDEKTSV4RRFFQ69G5FAZ", format = MessageFormat.INLINE_CAROUSEL)
        MessagesRuntime.invalidate()
        await(what = "the carousel (reports: $seen, tripped: ${Safety.tripped}, worst: ${MainBudget.worstNanos / 1_000_000} ms at ${MainBudget.worstSite})") { place.getChildAt(0) is CarouselView }
        repeat(10) {
            advance(3_500)
            draw(activity)
        }
        controller.recreate()
        activity = controller.get()
        // The largest message there can be: thirty blocks
        val biggest = message(container("root", *Array(29) { text("t$it") }, style = obj("padding" to 16, "background" to "#FFFFFF")))
        source.show(biggest, id = "iam_01ARZ3NDEKTSV4RRFFQ69G5FAY")
        val root = FrameLayout(activity)
        place = ClikgatePlaceView(activity)
        place.placeKey = "home_top"
        root.addView(place, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        activity.setContentView(root)
        await(what = "the largest message ($seen; place has ${place.childCount})") { (place.getChildAt(0) as? MessageSurfaceView)?.childCount == 30 }
        draw(activity)

        val worstMs = MainBudget.worstNanos / 1_000_000.0
        assertTrue("the longest call was $worstMs ms at ${MainBudget.worstSite}", MainBudget.worstNanos < MainBudget.HARD_MS * 1_000_000)
        assertTrue("nothing was measured on the main thread", TestHooks.measuredOnMain.get() == 0)
        assertTrue(Safety.liveSessions().isNotEmpty())
        assertFalse(Safety.tripped)
        // And when a call does take that long, its message is taken down, so it can't do it again
        val reports = CopyOnWriteArrayList<SkipReason>()
        Safety.setReporter(SkipReporter { _, reason -> reports.add(reason) })
        TestHooks.slowCreateMs = MainBudget.HARD_MS + 20
        source.show(plain, id = "iam_01ARZ3NDEKTSV4RRFFQ69G5FAX")
        MessagesRuntime.invalidate()
        await(what = "the slow message to be refused") { reports.contains(SkipReason.RENDER_TIMEOUT) }
        TestHooks.slowCreateMs = 0
        idle()
        assertFalse(place.getChildAt(0).let { it is MessageSurfaceView && it.childCount in 1..3 })
    }

    @Test
    fun aFloodOfChangesEndsWithExactlyOneMessage() {
        start()
        val activity = screen()
        val ids = listOf(Layouts.MESSAGE_ID, "iam_01ARZ3NDEKTSV4RRFFQ69G5FAZ", "iam_01ARZ3NDEKTSV4RRFFQ69G5FAY")
        repeat(120) { round ->
            when (round % 4) {
                3 -> source.answer = { _, _ -> null }
                else -> source.show(if (round % 2 == 0) card else plain, id = ids[round % 3], images = mapOf(Layouts.ASSET to picture))
            }
            MessagesRuntime.invalidate()
            // Sometimes the next change comes before the last one was even answered
            if (round % 3 == 0) idle()
        }
        source.show(plain, id = ids[0])
        MessagesRuntime.invalidate()
        quiesce()
        assertEquals(1, place.childCount)
        assertEquals(1, Safety.liveSessions().size)
        assertNull(frame(activity))
        controller.pause().stop().destroy()
        assertNothingLeft("after the flood")
    }
}
