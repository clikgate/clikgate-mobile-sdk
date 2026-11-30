package com.clikgate.messages.host

import android.app.Activity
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
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger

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
        }
    }

    private fun request(format: MessageFormat, content: JSONObject = padded, id: String = Layouts.MESSAGE_ID) =
        OverlayRequest(MessageRef(id, 1), format) { width, minHeight ->
            builds.incrementAndGet()
            Rig.input(content, format, env = Rig.env(widthPx = width, minHeight = minHeight))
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
        val panel = frame.panelBounds()
        assertEquals(listOf(0, 0, c.width, c.height), listOf(panel.left, panel.top, panel.right, panel.bottom))
        // A tap outside can't exist, and isn't a way to close it anyway
        touch(frame, MotionEvent.ACTION_DOWN, 5f, 5f)
        touch(frame, MotionEvent.ACTION_UP, 5f, 5f)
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
        assertTrue(host.show(OverlayRequest(MessageRef("iam_none", 1), MessageFormat.DIALOG) { _, _ -> null }))
        await { !host.showing }
        assertTrue(host.show(OverlayRequest(MessageRef("iam_broken", 1), MessageFormat.DIALOG) { _, _ -> error("builder broke") }))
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
        assertEquals("still one showing", listOf("shown:1"), events.toList())
        // The screen underneath is still hidden from screen readers, and comes back when the message closes
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS, c.getChildAt(0).importantForAccessibility)
        back(frame(activity)!!)
        await { !host.showing }
        assertEquals(View.IMPORTANT_FOR_ACCESSIBILITY_AUTO, c.getChildAt(0).importantForAccessibility)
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
}
