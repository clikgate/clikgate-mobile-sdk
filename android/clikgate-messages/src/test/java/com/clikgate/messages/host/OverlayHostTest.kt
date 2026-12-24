package com.clikgate.messages.host

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.SystemClock
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.widget.Button
import android.widget.FrameLayout
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.host.OverlayHost
import com.clikgate.messages.internal.host.OverlayRequest
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.runtime.ActionPerformer
import com.clikgate.messages.internal.runtime.ActionSource
import com.clikgate.messages.internal.runtime.DisplayListener
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.SkipReporter
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.arr
import com.clikgate.messages.testkit.Layouts.block
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.LeakCheck
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.Rig
import com.clikgate.messages.testkit.TestHooks
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class OverlayHostTest : MessageTest() {
    private lateinit var controller: ActivityController<Activity>
    private lateinit var appButton: Button
    private val events = CopyOnWriteArrayList<String>()
    private val builds = AtomicInteger()
    private val padded = message(
        container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")),
    )

    private val host: OverlayHost get() = MessagesRuntime.overlay

    private fun screen(): Activity {
        controller = Robolectric.buildActivity(Activity::class.java)
        val activity = controller.get()
        val root = FrameLayout(activity)
        appButton = Button(activity).apply { isFocusableInTouchMode = true }
        root.addView(appButton, FrameLayout.LayoutParams(200, 100))
        activity.setContentView(root)
        controller.setup()
        idle()
        appButton.requestFocus()
        return activity
    }

    private fun start() {
        startModule()
        MessagesRuntime.display = object : DisplayListener {
            override fun onShown(ref: MessageRef, showId: Long, view: View) { events.add("shown:$showId") }
            override fun onHidden(ref: MessageRef, showId: Long, reason: String) { events.add("hidden:$showId:$reason") }
            override fun onRedrawn(ref: MessageRef, showId: Long, view: View) { events.add("redrawn:$showId") }
        }
    }

    private fun request(format: MessageFormat, content: JSONObject = padded, id: String = Layouts.MESSAGE_ID) =
        OverlayRequest(MessageRef(id, 1), format) { width ->
            builds.incrementAndGet()
            Rig.input(content, format, env = Rig.env(widthPx = width))
        }

    private fun content(activity: Activity): ViewGroup = activity.findViewById(android.R.id.content)

    private fun frame(activity: Activity): OverlayFrameView? =
        content(activity).let { c -> (0 until c.childCount).map { c.getChildAt(it) }.filterIsInstance<OverlayFrameView>().lastOrNull() }

    private fun shown(activity: Activity, format: MessageFormat, content: JSONObject = padded): OverlayFrameView {
        assertTrue(host.show(request(format, content)))
        await(what = "the message to be up") { frame(activity) != null }
        idle()
        return frame(activity)!!
    }

    private fun touch(view: View, action: Int, x: Float, y: Float) {
        val now = SystemClock.uptimeMillis()
        val event = MotionEvent.obtain(now, now, action, x, y, 0)
        view.dispatchTouchEvent(event)
        event.recycle()
    }

    private fun back(frame: OverlayFrameView) {
        frame.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_BACK))
        frame.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_BACK))
        idle()
    }

    @Test
    fun aBottomSheetSitsAtTheBottomAboveTheScreensOwnContent() {
        start()
        val activity = screen()
        val c = content(activity)
        val frame = shown(activity, MessageFormat.BOTTOM_SHEET)
        assertSame("on top of everything in the screen", frame, c.getChildAt(c.childCount - 1))
        assertTrue(frame.elevation > 0)
        assertEquals(listOf(c.width, c.height), listOf(frame.width, frame.height))
        val panel = frame.panelBounds()
        assertEquals(listOf(0, c.height - 281, c.width, c.height), listOf(panel.left, panel.top, panel.right, panel.bottom))
        assertTrue(host.showing)
        assertFalse("one at a time", host.show(request(MessageFormat.DIALOG)))
        assertFalse(host.canShow())
        assertEquals(listOf("shown:1"), events.toList())
        // The screen underneath is hidden from screen readers and the message has the focus
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, c.getChildAt(0).importantForAccessibility)
        assertTrue(frame.hasFocus())
    }

    @Test
    fun theBackButtonClosesEveryFormatAndTheScreenIsPutBackAsItWas() {
        start()
        val activity = screen()
        for ((i, format) in listOf(MessageFormat.BOTTOM_SHEET, MessageFormat.DIALOG, MessageFormat.FULL_SCREEN).withIndex()) {
            val was = content(activity).getChildAt(0).importantForAccessibility
            val frame = shown(activity, format)
            back(frame)
            await(what = "$format to close") { !host.showing }
            assertNull(frame(activity))
            assertNull(frame.parent)
            assertEquals(was, content(activity).getChildAt(0).importantForAccessibility)
            assertTrue("focus is back where it was", appButton.hasFocus())
            assertTrue(events.contains("hidden:${i + 1}:back"))
            assertTrue(Safety.liveSessions().isEmpty())
        }
        assertTrue(host.canShow())
    }

    @Test
    fun aDialogIsCentredAndClosesOnATapOutsideOnlyWhenItMay() {
        start()
        val activity = screen()
        val c = content(activity)
        val frame = shown(activity, MessageFormat.DIALOG)
        val panel = frame.panelBounds()
        // 24 dp of margin each side on a 360 dp screen: 312 dp, 624 px
        assertEquals(624, panel.width())
        assertEquals((c.width - 624) / 2, panel.left)
        assertEquals((c.height - panel.height()) / 2, panel.top)
        // A tap that lands as the message comes up was meant for the screen under it: it does nothing
        touch(frame, MotionEvent.ACTION_DOWN, 5f, 5f)
        touch(frame, MotionEvent.ACTION_UP, 5f, 5f)
        idle()
        assertTrue(host.showing)
        advance(300)
        // A tap on the message itself doesn't close it
        touch(frame, MotionEvent.ACTION_DOWN, panel.exactCenterX(), panel.exactCenterY())
        touch(frame, MotionEvent.ACTION_UP, panel.exactCenterX(), panel.exactCenterY())
        idle()
        assertTrue(host.showing)
        // A tap outside does
        touch(frame, MotionEvent.ACTION_DOWN, 5f, 5f)
        touch(frame, MotionEvent.ACTION_UP, 5f, 5f)
        await { !host.showing }
        assertTrue(events.contains("hidden:1:outside"))

        // ...unless the message says it may not
        val strict = shown(activity, MessageFormat.DIALOG, JSONObject(padded.toString()).put("dismiss", obj("tap_outside" to false)))
        advance(300)
        touch(strict, MotionEvent.ACTION_DOWN, 5f, 5f)
        touch(strict, MotionEvent.ACTION_UP, 5f, 5f)
        settle()
        assertTrue(host.showing)
        // The screen underneath never gets the touch
        var appTapped = false
        appButton.setOnClickListener { appTapped = true }
        touch(c, MotionEvent.ACTION_DOWN, 50f, 50f)
        touch(c, MotionEvent.ACTION_UP, 50f, 50f)
        idle()
        assertFalse(appTapped)
    }

    @Test
    fun aFullScreenMessageFillsTheScreenAndItsButtonsAct() {
        start()
        val performed = ArrayList<SafeAction>()
        MessagesRuntime.actions = object : ActionPerformer {
            override fun perform(action: SafeAction, source: ActionSource): Boolean {
                performed.add(action)
                return true
            }
        }
        val activity = screen()
        val c = content(activity)
        val content = message(container("root", heading(), button(action = obj("type" to "deep_link", "path" to "/wallet/fund")), style = obj("background" to "#102030")))
        val frame = shown(activity, MessageFormat.FULL_SCREEN, content)
        // The message keeps the height of its design, at the top; the frame around it covers the whole screen in
        // the message's own colour, so nothing of the app shows
        val panel = frame.panelBounds()
        assertEquals(listOf(0, 0, c.width), listOf(panel.left, panel.top, panel.right))
        assertTrue("the height of its design, not the screen's: ${panel.height()}", panel.height() in 1 until c.height / 2)
        val designed = panel.bottom
        assertEquals(listOf(c.width, c.height), listOf(frame.width, frame.height))
        val picture = Bitmap.createBitmap(c.width, c.height, Bitmap.Config.ARGB_8888)
        frame.draw(Canvas(picture))
        for ((x, y) in listOf(c.width / 2 to c.height - 3, 3 to c.height - 3, c.width - 3 to designed + 5, c.width / 2 to c.height / 2)) {
            assertEquals("the message's colour at $x, $y", 0xFF102030.toInt(), picture.getPixel(x, y))
        }
        picture.recycle()
        // There is no "outside" to tap: not inside the message, and not under it
        touch(frame, MotionEvent.ACTION_DOWN, 5f, 5f)
        touch(frame, MotionEvent.ACTION_UP, 5f, 5f)
        touch(frame, MotionEvent.ACTION_DOWN, c.width / 2f, c.height - 5f)
        touch(frame, MotionEvent.ACTION_UP, c.width / 2f, c.height - 5f)
        settle()
        assertTrue(host.showing)
        val surface = generateSequence<View>(frame) { v -> (v as? ViewGroup)?.let { g -> (0 until g.childCount).map { g.getChildAt(it) }.firstOrNull { it is MessageSurfaceView || it is ViewGroup } } }
            .filterIsInstance<MessageSurfaceView>().first()
        surface.viewOf("btn")!!.performClick()
        await { !host.showing }
        assertEquals(SafeAction.Kind.APP_PATH, performed.single().kind)
        assertTrue(events.contains("hidden:1:action"))
    }

    @Test
    fun aSheetIsSwipedAwayOnlyByARealSwipeDown() {
        start()
        val activity = screen()
        val frame = shown(activity, MessageFormat.BOTTOM_SHEET)
        val panel = frame.panelBounds()
        val x = panel.exactCenterX()
        val y = panel.top + 20f
        // A small drag settles back
        touch(frame, MotionEvent.ACTION_DOWN, x, y)
        for (step in 1..3) touch(frame, MotionEvent.ACTION_MOVE, x, y + step * 12)
        touch(frame, MotionEvent.ACTION_UP, x, y + 36)
        settle()
        assertTrue(host.showing)
        // A long one closes the sheet
        touch(frame, MotionEvent.ACTION_DOWN, x, y)
        for (step in 1..10) touch(frame, MotionEvent.ACTION_MOVE, x, y + step * 25)
        touch(frame, MotionEvent.ACTION_UP, x, y + 250)
        await { !host.showing }
        assertTrue(events.contains("hidden:1:swipe"))
        // A sheet that may not be swiped stays
        val fixed = shown(activity, MessageFormat.BOTTOM_SHEET, JSONObject(padded.toString()).put("dismiss", obj("swipe" to false)))
        touch(fixed, MotionEvent.ACTION_DOWN, x, y)
        for (step in 1..10) touch(fixed, MotionEvent.ACTION_MOVE, x, y + step * 25)
        touch(fixed, MotionEvent.ACTION_UP, x, y + 250)
        settle()
        assertTrue(host.showing)
    }

    @Test
    fun aMessageThatCannotBeDrawnNeverTouchesTheScreen() {
        start()
        val reports = CopyOnWriteArrayList<SkipReason>()
        Safety.setReporter(SkipReporter { _, reason -> reports.add(reason) })
        val activity = screen()
        val children = content(activity).childCount
        assertTrue(host.show(request(MessageFormat.DIALOG, message(container("root", block("hologram", "x"))))))
        // The report comes from the work thread; the host is free again once the main thread has heard of it
        await(what = "the refusal") { reports.isNotEmpty() && !host.showing }
        assertEquals(listOf(SkipReason.UNKNOWN_BLOCK), reports.toList())
        assertEquals(children, content(activity).childCount)
        assertFalse(host.showing)
        assertTrue(events.isEmpty())
        // The same for a request that gives up, and for one whose builder breaks
        assertTrue(host.show(OverlayRequest(MessageRef("iam_none", 1), MessageFormat.DIALOG) { _ -> null }))
        await { !host.showing }
        assertTrue(host.show(OverlayRequest(MessageRef("iam_broken", 1), MessageFormat.DIALOG) { _ -> error("builder broke") }))
        await { !host.showing }
        assertEquals(children, content(activity).childCount)
    }

    @Test
    fun whenTheScreenClosesTheMessageGoesWithItAndNothingIsHeld() {
        start()
        val activity = screen()
        val frame = shown(activity, MessageFormat.BOTTOM_SHEET)
        assertNotNull(frame)
        controller.pause().stop().destroy()
        idle()
        assertFalse(host.showing)
        assertTrue(Safety.liveSessions().isEmpty())
        assertTrue(events.contains("hidden:1:gone"))
        assertEquals("nothing in the module still holds the screen or its views", emptyList<String>(), LeakCheck.screensHeld())
        // With no screen in front nothing can be shown
        assertFalse(host.show(request(MessageFormat.DIALOG)))
    }

    @Test
    fun aScreenThatClosesWhileTheMessageIsStillBeingPreparedGetsNothing() {
        start()
        val activity = screen()
        TestHooks.slowMeasureMs = 40
        assertTrue(host.show(request(MessageFormat.DIALOG)))
        controller.pause().stop().destroy()
        TestHooks.slowMeasureMs = 0
        settle(400)
        assertFalse(host.showing)
        assertNull(frame(activity))
        assertTrue(Safety.liveSessions().isEmpty())
        assertEquals(0, TestHooks.created.get())
        assertEquals(emptyList<String>(), LeakCheck.screensHeld())
    }

    @Test
    fun afterARotationTheMessageComesBackOnTheNewScreenAsTheSameShowing() {
        start()
        val first = screen()
        shown(first, MessageFormat.DIALOG)
        // The system rebuilds the screen for the new orientation
        controller.recreate()
        val second = controller.get()
        assertTrue(second !== first)
        await(what = "the message on the new screen") { frame(second) != null }
        assertTrue(host.showing)
        assertEquals("the same showing: one view, not two", listOf("shown:1", "hidden:1:gone", "shown:1"), events.toList())
        assertEquals(1, Safety.liveSessions().size)
        // A screen that is really closed doesn't bring it back
        back(frame(second)!!)
        await { !host.showing }
        controller.pause().stop().destroy()
        val third = screen()
        settle()
        assertNull(frame(third))
    }

    @Test
    fun whenTheScreenChangesSizeTheMessageIsPlannedAgainAndSwappedIn() {
        start()
        val activity = screen()
        val frame = shown(activity, MessageFormat.BOTTOM_SHEET)
        val before = builds.get()
        // Split screen: the content is now half as wide
        val c = content(activity)
        c.layoutParams = c.layoutParams.apply { width = 360 }
        c.requestLayout()
        await(what = "the message at the new width") { frame(activity).let { it != null && it !== frame } }
        idle()
        assertEquals(before + 1, builds.get())
        assertEquals(360, frame(activity)!!.panelBounds().width())
        assertNull("the old drawing is gone", frame.parent)
        assertEquals(1, Safety.liveSessions().size)
        assertEquals("still one showing, drawn again", listOf("shown:1", "redrawn:1"), events.toList())
        // The screen underneath is still hidden from screen readers, and comes back when the message closes
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, c.getChildAt(0).importantForAccessibility)
        back(frame(activity)!!)
        await { !host.showing }
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_AUTO, c.getChildAt(0).importantForAccessibility)
    }

    @Test
    fun aFullScreenMessageWithoutOneColourOfItsOwnDimsTheScreenAroundIt() {
        start()
        val activity = screen()
        val c = content(activity)
        val gradient = obj("background" to obj("gradient" to obj("stops" to arr(obj("color" to "#102030"), obj("color" to "#405060")))))
        val frame = shown(activity, MessageFormat.FULL_SCREEN, message(container("root", heading(), button(), style = gradient)))
        val panel = frame.panelBounds()
        assertTrue(panel.bottom < c.height / 2)
        val picture = Bitmap.createBitmap(c.width, c.height, Bitmap.Config.ARGB_8888)
        picture.eraseColor(0xFFFFFFFF.toInt())
        frame.draw(Canvas(picture))
        // Under the message the screen is dimmed, as around a sheet or a dialog: never left as it was
        val under = picture.getPixel(c.width / 2, c.height - 3)
        assertTrue("dimmed: ${Integer.toHexString(under)}", under != 0xFFFFFFFF.toInt() && (under and 0xFF) in 0x60..0xC0)
        picture.recycle()
        back(frame)
        await { !host.showing }
    }

    @Test
    fun aMessageThatIsUpIsDrawnAgainInPlaceAsTheSameShowing() {
        start()
        val activity = screen()
        var words = Layouts.TEXTS
        val request = OverlayRequest(MessageRef(Layouts.MESSAGE_ID, 1), MessageFormat.DIALOG) { width ->
            builds.incrementAndGet()
            Rig.input(padded, MessageFormat.DIALOG, texts = words, env = Rig.env(widthPx = width))
        }
        assertFalse("nothing is up: nothing to draw again", host.redraw())
        assertTrue(host.show(request))
        await { frame(activity) != null }
        idle()
        val first = frame(activity)!!
        val c = content(activity)
        val children = c.childCount
        // The app switched language: the same message, asked for again, in the new words
        words = Layouts.TEXTS + ("heading" to "Rechargez votre portefeuille")
        assertTrue(host.redraw())
        assertFalse("one drawing at a time", host.redraw())
        await(what = "the new drawing") { frame(activity).let { it != null && it !== first } }
        idle()
        assertNull("the old drawing is gone", first.parent)
        assertEquals("nothing piled up", children, c.childCount)
        assertEquals(2, builds.get())
        assertEquals("one showing: not hidden, not shown again", listOf("shown:1", "redrawn:1"), events.toList())
        assertEquals(1, Safety.liveSessions().size)
        assertTrue(host.showing)
        // What the first drawing knew about the screen passed on: the app is still hidden from screen readers,
        // and gets its focus back when the message closes
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, c.getChildAt(0).importantForAccessibility)
        back(frame(activity)!!)
        await { !host.showing }
        assertEquals(listOf("shown:1", "redrawn:1", "hidden:1:back"), events.toList())
        assertTrue(appButton.hasFocus())
        assertFalse(host.redraw())
        // What is up is what the message is now, or nothing: a request that gives up when asked again (no words
        // in the new language), or a drawing that can't be made, takes the message down, cleanly
        for ((id, again) in listOf<Pair<String, (Int) -> com.clikgate.messages.internal.layout.RenderInput?>>(
            "iam_01ARZ3NDEKTSV4RRFFQ69G5FAY" to { _ -> null },
            "iam_01ARZ3NDEKTSV4RRFFQ69G5FAX" to { width -> Rig.input(padded, MessageFormat.DIALOG, texts = mapOf("heading" to "only this"), env = Rig.env(widthPx = width)) },
        )) {
            events.clear()
            var changed = false
            assertTrue(host.show(OverlayRequest(MessageRef(id, 1), MessageFormat.DIALOG) { width ->
                if (changed) again(width) else Rig.input(padded, MessageFormat.DIALOG, env = Rig.env(widthPx = width))
            }))
            await { frame(activity) != null }
            idle()
            changed = true
            assertTrue(host.redraw())
            await(what = "the message to close") { !host.showing }
            idle()
            assertNull(frame(activity))
            assertEquals(children - 1, c.childCount)
            assertEquals(listOf("shown", "hidden"), events.map { it.substringBefore(':') })
            assertTrue(events.last().endsWith(":gone"))
            assertTrue(Safety.liveSessions().isEmpty())
            assertTrue("the app has its focus back", appButton.hasFocus())
        }
    }

    @Test
    fun aScreenThatGoesDarkWithoutBeingRebuiltGetsTheMessageDrawnAgainAndOnlyThen() {
        start()
        val activity = screen()
        var dark = false
        assertTrue(host.show(OverlayRequest(MessageRef(Layouts.MESSAGE_ID, 1), MessageFormat.DIALOG) { width ->
            builds.incrementAndGet()
            Rig.input(padded, MessageFormat.DIALOG, env = Rig.env(widthPx = width, dark = dark))
        }))
        await { frame(activity) != null }
        idle()
        val first = frame(activity)!!
        // The screen is told of a change that makes no difference to the message: it is asked again, and stays
        first.dispatchConfigurationChanged(activity.resources.configuration)
        await(what = "the request to be asked again") { builds.get() == 2 }
        settle()
        assertTrue("the same drawing", frame(activity) === first)
        assertTrue(host.showing)
        assertEquals(1, Safety.liveSessions().size)
        assertEquals(listOf("shown:1"), events.toList())
        // The phone goes dark and the app handles that itself (the screen isn't rebuilt)
        dark = true
        first.dispatchConfigurationChanged(activity.resources.configuration)
        await(what = "the dark drawing") { frame(activity).let { it != null && it !== first } }
        idle()
        assertNull(first.parent)
        assertEquals(3, builds.get())
        assertEquals(listOf("shown:1", "redrawn:1"), events.toList())
        assertEquals(1, Safety.liveSessions().size)
        back(frame(activity)!!)
        await { !host.showing }
    }

    @Test
    fun theOffSwitchTakesAMessageDownAtOnce() {
        start()
        val activity = screen()
        val frame = shown(activity, MessageFormat.DIALOG)
        ClikgateMessages.setEnabled(false)
        idle()
        assertNull(frame.parent)
        assertFalse(host.showing)
        assertTrue(appButton.hasFocus())
    }

    @Test
    fun aMessageTallerThanItsRoomScrollsInsideIt() {
        start()
        val activity = screen()
        val c = content(activity)
        val tall = message(container("root", *Array(25) { text("t$it") }, style = obj("padding" to 16, "spacing" to 40)))
        val frame = shown(activity, MessageFormat.BOTTOM_SHEET, tall)
        val panel = frame.panelBounds()
        assertEquals("a sheet takes at most nine tenths of the height", (c.height * OverlayFrameView.SHEET_MAX_HEIGHT).toInt(), panel.height())
        assertEquals(c.height, panel.bottom)
    }

    @Test
    fun theFrameHoldsTheFocusButAScreenReaderIsNotOfferedItAsAControl() {
        start()
        val activity = screen()
        val f = shown(activity, MessageFormat.DIALOG)
        // The frame itself: it takes the focus (for the back key) and every touch and hovering pointer
        assertTrue(f.isFocusable && f.isFocusableInTouchMode && f.isClickable)
        // What a screen reader is told about it: a plain container, so the message's own parts are offered one by one
        val info = f.createAccessibilityNodeInfo()
        assertFalse("not something to focus", info.isFocusable)
        assertFalse("not something to tap", info.isClickable)
        val actions = info.actionList.map { it.id }
        assertFalse(android.view.accessibility.AccessibilityNodeInfo.ACTION_CLICK in actions)
        assertFalse(android.view.accessibility.AccessibilityNodeInfo.ACTION_FOCUS in actions)
        // Nothing of the message is hidden from it
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_YES, f.importantForAccessibility)
    }

    // ------------------------------------------------------------------------------------ a message out of its place

    /** A message of an inline format shown out of its place, in a sheet ("Show it here" on a paired phone). */
    private fun outOfPlace(content: JSONObject = padded, format: MessageFormat = MessageFormat.INLINE_CARD, surface: Int = 0, dark: Boolean = false) =
        OverlayRequest.sheet(MessageRef(Layouts.MESSAGE_ID, 1, placeKey = "home_top", preview = true), surface) { width ->
            builds.incrementAndGet()
            Rig.input(content, format, env = Rig.env(widthPx = width, dark = dark))
        }

    private fun sheetShown(activity: Activity, request: OverlayRequest): OverlayFrameView {
        assertTrue(host.show(request))
        await(what = "the sheet to be up") { frame(activity) != null }
        idle()
        return frame(activity)!!
    }

    private fun pixel(view: View, x: Int, y: Int): Int {
        val picture = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
        view.draw(Canvas(picture))
        return picture.getPixel(x, y).also { picture.recycle() }
    }

    @Test
    fun anInlineMessageOutOfItsPlaceStandsInASheetUnderAStripForItsCloseButton() {
        start()
        val activity = screen()
        val c = content(activity)
        val blue = message(container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#3366CC")))
        val frame = sheetShown(activity, outOfPlace(blue))
        assertTrue(frame.outOfPlace)
        assertEquals(listOf("shown:1"), events.toList())
        // As wide as the screen, on its bottom edge
        val panel = frame.panelBounds()
        assertEquals(listOf(0, c.width, c.height), listOf(panel.left, panel.right, panel.bottom))
        val message = (0 until frame.childCount).map { frame.getChildAt(it) }.filterIsInstance<ViewGroup>().first { it.childCount == 1 && it.getChildAt(0) is MessageSurfaceView }.getChildAt(0)
        assertEquals("the message as wide as its sheet", c.width, message.width)
        // 52 dp of the sheet's own above the message: nothing covers the message itself
        val header = 104
        assertEquals(panel.height(), message.height + header)
        assertEquals(header, message.top)
        // The sheet is white where the message isn't, and the message is itself
        assertEquals(0xFFFFFFFF.toInt(), pixel(frame, 20, panel.top + 20))
        assertEquals(0xFF3366CC.toInt(), pixel(frame, 20, panel.top + header + 6))
        assertTrue("it has the room it needs", frame.fits)
    }

    @Test
    fun aSheetForAMessageOutOfItsPlaceTakesTheColourItIsGivenAndADarkOneOtherwise() {
        start()
        val activity = screen()
        val bare = message(container("root", heading(), text(), style = obj("padding" to 16)))
        val given = sheetShown(activity, outOfPlace(bare, surface = 0xFF102030.toInt()))
        assertEquals("the app's own background behind a message that has none", 0xFF102030.toInt(), pixel(given, 20, given.panelBounds().top + 20))
        back(given)
        await { !host.showing }
        val dark = sheetShown(activity, outOfPlace(bare, dark = true))
        assertEquals(0xFF1C1C1E.toInt(), pixel(dark, 20, dark.panelBounds().top + 20))
    }

    @Test
    fun aMessageOutOfItsPlaceCanAlwaysBeClosedWhateverItsOwnLayoutSays() {
        start()
        val activity = screen()
        // The message says it can't be closed in any way: that is about its place, not about the sheet
        val fixed = JSONObject(padded.toString()).put("dismiss", obj("close_button" to false, "tap_outside" to false, "swipe" to false))
        var frame = sheetShown(activity, outOfPlace(fixed))
        advance(300)
        touch(frame, MotionEvent.ACTION_DOWN, 5f, 5f)
        touch(frame, MotionEvent.ACTION_UP, 5f, 5f)
        await(what = "a tap outside to close it") { !host.showing }
        assertTrue(events.contains("hidden:1:outside"))

        frame = sheetShown(activity, outOfPlace(fixed))
        val panel = frame.panelBounds()
        val x = panel.exactCenterX()
        val y = panel.top + 20f
        advance(300)
        touch(frame, MotionEvent.ACTION_DOWN, x, y)
        for (step in 1..10) touch(frame, MotionEvent.ACTION_MOVE, x, y + step * 25)
        touch(frame, MotionEvent.ACTION_UP, x, y + 250)
        await(what = "a swipe down to close it") { !host.showing }
        assertTrue(events.contains("hidden:2:swipe"))

        frame = sheetShown(activity, outOfPlace(fixed))
        back(frame)
        await(what = "the back button to close it") { !host.showing }
        assertTrue(events.contains("hidden:3:back"))
        // The same message as a pop-up of its own keeps what its layout says
        val strict = shown(activity, MessageFormat.DIALOG, fixed)
        advance(300)
        touch(strict, MotionEvent.ACTION_DOWN, 5f, 5f)
        touch(strict, MotionEvent.ACTION_UP, 5f, 5f)
        settle()
        assertTrue(host.showing)
    }

    @Test
    fun aCarouselOutOfItsPlaceShowsEverySlideAndStaysOnItsSlideWhenItIsDrawnAgain() {
        start()
        val slides = CopyOnWriteArrayList<String>()
        MessagesRuntime.display = object : DisplayListener {
            override fun onShown(ref: MessageRef, showId: Long, view: View) { events.add("shown:$showId") }
            override fun onHidden(ref: MessageRef, showId: Long, reason: String) { events.add("hidden:$showId:$reason") }
            override fun onRedrawn(ref: MessageRef, showId: Long, view: View) { events.add("redrawn:$showId") }
            override fun onSlide(ref: MessageRef, showId: Long, slideId: String?, index: Int) { slides.add("$showId:$slideId:$index") }
        }
        val activity = screen()
        val c = content(activity)
        val frame = sheetShown(activity, outOfPlace(Layouts.carousel(3), MessageFormat.INLINE_CAROUSEL))
        fun carousel(f: OverlayFrameView): com.clikgate.messages.internal.carousel.CarouselView {
            fun find(g: ViewGroup): com.clikgate.messages.internal.carousel.CarouselView? {
                for (i in 0 until g.childCount) {
                    val child = g.getChildAt(i)
                    if (child is com.clikgate.messages.internal.carousel.CarouselView) return child
                    if (child is ViewGroup) find(child)?.let { return it }
                }
                return null
            }
            return find(f)!!
        }
        val row = carousel(frame)
        assertEquals("all three slides, not only the first", 3, row.count)
        assertEquals(c.width, row.width)
        assertEquals(c.height, frame.panelBounds().bottom)
        assertEquals("the first slide is seen as the sheet comes up", listOf("1:s0:0"), slides.toList())
        row.next()
        await(what = "the second slide") { row.current == 1 }
        await(what = "the second slide to be told") { slides.contains("1:s1:1") }
        // Drawn again (another language, another theme): the same showing, on the slide it was on
        assertTrue(host.redraw())
        await(what = "the new drawing") { events.contains("redrawn:1") }
        idle()
        val again = carousel(frame(activity)!!)
        assertTrue(again !== row)
        assertEquals(3, again.count)
        assertEquals(1, again.current)
        assertEquals("nothing is seen twice", listOf("1:s0:0", "1:s1:1"), slides.toList())
        back(frame(activity)!!)
        await { !host.showing }
        assertEquals(0, (0 until c.childCount).count { c.getChildAt(it) is OverlayFrameView })
    }

    @Test
    fun aPopUpOfItsOwnFormatIsFramedAsBeforeAndOnlyOneMessageIsUpAtATime() {
        start()
        val activity = screen()
        val sheet = shown(activity, MessageFormat.BOTTOM_SHEET)
        assertFalse(sheet.outOfPlace)
        assertFalse("one at a time, a message out of its place too", host.show(outOfPlace()))
        back(sheet)
        await { !host.showing }
        val out = sheetShown(activity, outOfPlace())
        assertFalse(host.show(request(MessageFormat.DIALOG)))
        assertTrue(out.outOfPlace)
    }

    // ------------------------------------------------------------------- an app whose host lets pop-ups through or not

    @Test
    fun whileTheAppsHostLetsNoPopUpThroughNothingIsPresentedHoweverItIsAskedFor() {
        start()
        val activity = screen()
        assertTrue("let through in an app that never says otherwise", host.canShow())
        MessagesRuntime.popUps = false
        assertFalse(host.canShow())
        assertFalse(host.show(request(MessageFormat.DIALOG)))
        assertFalse("a message out of its place neither", host.show(outOfPlace()))
        settle(200)
        assertNull(frame(activity))
        assertFalse(host.showing)
        assertEquals("nothing was even prepared", 0, builds.get())
        assertTrue(events.isEmpty())
        MessagesRuntime.popUps = true
        assertTrue(host.canShow())
        shown(activity, MessageFormat.DIALOG)
        assertEquals(listOf("shown:1"), events.toList())
    }

    @Test
    fun aMessageThatIsUpLeavesWhenTheHostTakesPopUpsBackAndIsGoneNotDismissed() {
        start()
        val activity = screen()
        val frame = shown(activity, MessageFormat.BOTTOM_SHEET)
        MessagesRuntime.popUps = false
        assertNull("nothing else was on its way", host.withdraw())
        await(what = "the message to leave") { !host.showing }
        assertNull(frame.parent)
        assertNull(frame(activity))
        assertEquals("gone, as when its screen closes: nobody dismissed it", listOf("shown:1", "hidden:1:gone"), events.toList())
        assertTrue(Safety.liveSessions().isEmpty())
        assertTrue("the screen is as it was", appButton.hasFocus())
        // Nothing of it is drawn again, and nothing comes up until the host says so
        assertFalse(host.redraw())
        assertFalse(host.show(request(MessageFormat.DIALOG)))
        MessagesRuntime.popUps = true
        shown(activity, MessageFormat.DIALOG)
    }

    @Test
    fun aMessageOnItsWayIsGivenUpWhenTheHostTakesPopUpsBackAndItsNameIsHandedBack() {
        start()
        val activity = screen()
        TestHooks.slowMeasureMs = 40
        assertTrue(host.show(request(MessageFormat.DIALOG)))
        assertTrue(host.showing)
        MessagesRuntime.popUps = false
        val pending = host.withdraw()
        TestHooks.slowMeasureMs = 0
        assertEquals("so that its moment can be kept", Layouts.MESSAGE_ID, pending?.messageId)
        settle(400)
        assertFalse(host.showing)
        assertNull(frame(activity))
        assertTrue(Safety.liveSessions().isEmpty())
        assertEquals("no view of it was made", 0, TestHooks.created.get())
        assertTrue("it never came up, so nobody is told it went", events.isEmpty())
    }

    @Test
    fun aMessageBeingPreparedWhenTheHostChangesItsMindNeverGoesUp() {
        start()
        val activity = screen()
        TestHooks.slowMeasureMs = 40
        assertTrue(host.show(request(MessageFormat.DIALOG)))
        // The host's word alone, with nobody taking anything down: the last look before the views go up stops it
        MessagesRuntime.popUps = false
        TestHooks.slowMeasureMs = 0
        settle(600)
        assertNull(frame(activity))
        assertFalse(host.showing)
        assertTrue(Safety.liveSessions().isEmpty())
        assertTrue(events.isEmpty())
        assertEquals(emptyList<String>(), LeakCheck.screensHeld())
    }

    @Test
    fun aMessageDoesNotComeBackOnARebuiltScreenWhileTheHostLetsNoneThrough() {
        start()
        val first = screen()
        shown(first, MessageFormat.DIALOG)
        MessagesRuntime.popUps = false
        // The system rebuilds the screen for a new orientation: the message would come back on the new one
        controller.recreate()
        val second = controller.get()
        settle(600)
        assertNull(frame(second))
        assertFalse(host.showing)
        assertEquals(listOf("shown:1", "hidden:1:gone"), events.toList())
        // Taken back with a rotation still under way: nothing waits to come back either
        MessagesRuntime.popUps = true
        shown(second, MessageFormat.DIALOG)
        MessagesRuntime.popUps = false
        host.withdraw()
        controller.recreate()
        MessagesRuntime.popUps = true
        settle(600)
        assertNull("what the host took back doesn't return by itself", frame(controller.get()))
        assertFalse(host.showing)
    }

    @Test
    fun aDrawingThatWouldTakeThePlaceOfTheMessageThatIsUpClosesItWhenTheHostLetsNoneThrough() {
        start()
        val activity = screen()
        shown(activity, MessageFormat.DIALOG)
        TestHooks.slowMeasureMs = 40
        assertTrue(host.redraw())
        MessagesRuntime.popUps = false
        TestHooks.slowMeasureMs = 0
        await(what = "the message to go") { !host.showing }
        assertNull(frame(activity))
        assertEquals(listOf("shown:1", "hidden:1:gone"), events.toList())
        assertTrue(Safety.liveSessions().isEmpty())
    }
}
