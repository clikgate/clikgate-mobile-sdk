package com.clikgate.messages.story

import android.view.MotionEvent
import android.view.View
import com.clikgate.messages.internal.host.OverlayRequest
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.CrashSentinel
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.story.Pause
import com.clikgate.messages.internal.story.Story
import com.clikgate.messages.internal.story.StoryPart
import com.clikgate.messages.internal.story.StoryRequest
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.Rig
import com.clikgate.messages.testkit.TestHooks
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The story player on a screen: its parts, its time, its touches, and what the screen can do to it. */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class StoryHostTest : StoryRig() {

    @Test
    fun aStoryPlaysItsPartsInOrderForTheirTimeAndClosesAfterTheLast() {
        start()
        val activity = screen()
        val base = content(activity).childCount
        val story = Story(MessageRef(id(0), 1), listOf(part("a"), part("b", seconds = 3), part("c", seconds = 60)))
        val frame = open(activity, story)
        assertSame("on top of everything in the screen", frame, content(activity).getChildAt(content(activity).childCount - 1))
        assertTrue(host.running)
        assertEquals("0/3:5000:true", progress)
        // Five seconds unless set
        advance(4_800)
        assertEquals(0, host.part)
        advance(300)
        awaitPart(1)
        advance(2_700)
        assertEquals("three seconds, as set", 1, host.part)
        advance(400)
        awaitPart(2)
        // Never more than fifteen
        advance(14_500)
        assertEquals(2, host.part)
        advance(600)
        await(what = "the story to close") { !host.showing }
        assertEquals(base, content(activity).childCount)
        assertEquals(
            listOf("shown:V:1", "part:V:a:0/3:true", "part:V:b:1/3:true", "part:V:c:2/3:true", "left:V:c:end:true", "hidden:V:1:end"),
            events.toList(),
        )
        assertTrue(reports.isEmpty())
        assertTrue(Safety.liveSessions().isEmpty())
    }

    @Test
    fun aTapOnTheRightGoesOnOneOnTheLeftGoesBackAndTheFirstPartStartsAgain() {
        start()
        val activity = screen()
        val frame = open(activity, story(0))
        tap(frame, 0.8f)
        awaitPart(1)
        tap(frame, 0.5f)
        awaitPart(2)
        tap(frame, 0.1f)
        awaitPart(1)
        tap(frame, 0.1f)
        awaitPart(0)
        advance(3_000)
        tap(frame, 0.1f)
        await(what = "the first part to start again") { progress == "0/3:5000:true" && !loading() }
        advance(4_000)
        assertEquals("its time began again", 0, host.part)
        assertEquals("each part's reach is counted once", 3, events.count { it.startsWith("part:") && it.endsWith(":true") })
        assertEquals(1, events.count { it.startsWith("shown:") })
        // A tap past the last part closes, and counts as watched to the end
        tap(frame, 0.9f)
        awaitPart(1)
        tap(frame, 0.9f)
        awaitPart(2)
        tap(frame, 0.9f)
        await(what = "the story to close") { !host.showing }
        assertEquals("left:V:p2:end:true", events[events.size - 2])
    }

    @Test
    fun holdingStopsTheTimeAndLettingGoStartsItAgainWithoutMovingOn() {
        start()
        val activity = screen()
        val frame = open(activity, story(0))
        advance(1_000)
        val t = android.os.SystemClock.uptimeMillis()
        event(frame, MotionEvent.ACTION_DOWN, 500f, 800f, t, t)
        advance(250)
        assertFalse(host.running)
        assertEquals(Pause.HOLD, host.pausedFor)
        advance(30_000)
        assertEquals(0, host.part)
        event(frame, MotionEvent.ACTION_UP, 500f, 800f, t)
        idle()
        assertTrue(host.running)
        assertEquals("letting go is not a tap", 0, host.part)
        advance(3_500)
        assertEquals("four seconds were left, not five", 0, host.part)
        advance(600)
        awaitPart(1)
    }

    @Test
    fun aPullDownClosesAShortOneGoesBackAndBackCloses() {
        start()
        val activity = screen()
        var frame = open(activity, story(0))
        drag(frame, 0.5f, 0.3f, 0.5f, 0.4f, ms = 2_000)
        assertTrue("a short, slow pull goes back", host.showing && host.running)
        assertEquals(0f, frame.translationY, 0.01f)
        drag(frame, 0.5f, 0.3f, 0.52f, 0.7f)
        await(what = "the story to close") { !host.showing }
        assertEquals("hidden:V:1:swipe", events.last())
        assertNull(frame(activity))
        frame = open(activity, story(1))
        back(frame)
        await(what = "the story to close") { !host.showing }
        assertEquals("hidden:W:2:back", events.last())
        frame = open(activity, story(2))
        controls!!.close()
        await(what = "the story to close") { !host.showing }
        assertEquals("left:X:p0:close:false", events[events.size - 2])
    }

    @Test
    fun theTimeStandsStillWhileTheAppIsAwayOrSomethingIsOverTheWindow() {
        start()
        val activity = screen()
        val frame = open(activity, story(0))
        advance(1_000)
        controller.pause()
        assertFalse(host.running)
        assertEquals(Pause.AWAY, host.pausedFor)
        controller.stop()
        advance(60_000)
        assertEquals(0, host.part)
        controller.start().resume()
        idle()
        assertTrue(host.running)
        // A call, the notification shade, a system dialog: the window loses the focus
        frame.dispatchWindowFocusChanged(false)
        assertEquals(Pause.FOCUS, host.pausedFor)
        advance(60_000)
        assertEquals(0, host.part)
        frame.dispatchWindowFocusChanged(true)
        assertTrue(host.running)
        advance(3_800)
        assertEquals(0, host.part)
        advance(400)
        awaitPart(1)
    }

    @Test
    fun withAnimationsRemovedPartsNeverMoveOnByThemselvesAndButtonsAreAskedFor() {
        start()
        animations(false)
        try {
            val activity = screen()
            open(activity, story(0))
            assertEquals(true, assist)
            assertFalse(host.running)
            advance(120_000)
            assertEquals(0, host.part)
            controls!!.next()
            awaitPart(1)
            controls!!.previous()
            awaitPart(0)
            advance(120_000)
            assertEquals(0, host.part)
            assertTrue(host.showing)
        } finally {
            animations(true)
        }
    }

    @Test
    fun aTapOnAPartsButtonStopsTheTimeUntilTheNextTouchOnTheStory() {
        start()
        val activity = screen()
        val withButton = message(container("root", heading(), button(action = obj("type" to "custom", "key" to "open_kyc")), style = obj("padding" to 16)))
        val story = Story(MessageRef(id(0), 1), listOf(part("a", content = withButton), part("b")))
        val frame = open(activity, story)
        val button = frame.part!!.viewOf("btn")!!
        val at = IntArray(2).also { button.getLocationInWindow(it) }
        val mine = IntArray(2).also { frame.getLocationInWindow(it) }
        val x = at[0] - mine[0] + button.width / 2f
        val y = at[1] - mine[1] + button.height / 2f
        val t = android.os.SystemClock.uptimeMillis()
        event(frame, MotionEvent.ACTION_DOWN, x, y, t, t)
        event(frame, MotionEvent.ACTION_UP, x, y, t, t + 50)
        idle()
        assertEquals("the button's own action ran, for this part", listOf("a:btn"), taps.toList())
        assertEquals("the tap on the button did not move the story on", 0, host.part)
        assertEquals(Pause.ACTION, host.pausedFor)
        advance(30_000)
        assertEquals(0, host.part)
        // The next touch on the story takes it up again
        tap(frame, 0.9f)
        awaitPart(1)
        assertTrue(host.running)
    }

    @Test
    fun afterTheLastPartTheNextStoryNotSeenOpensAsAShowingOfItsOwn() {
        start()
        val activity = screen()
        val frame = open(activity, story(0, parts = 1), story(1, parts = 2, seen = true), story(2, parts = 1), story(3, parts = 1, seen = true))
        advance(5_100)
        await(what = "the next unseen story ($events)") { host.shown?.messageId == id(2) && host.part == 0 && !loading() }
        assertFalse("the first story's frame is gone", frame.isAttachedToWindow)
        assertEquals(1, (0 until content(activity).childCount).count { content(activity).getChildAt(it) is com.clikgate.messages.internal.story.StoryFrameView })
        advance(5_100)
        await(what = "the row to end") { !host.showing }
        assertEquals(
            listOf(
                "shown:V:1", "part:V:p0:0/1:true", "left:V:p0:next:true", "hidden:V:1:next",
                "shown:X:2", "part:X:p0:0/1:true", "left:X:p0:end:true", "hidden:X:2:end",
            ),
            events.toList(),
        )
    }

    @Test
    fun aSwipeSidewaysGoesToTheNextAndThePreviousStoryOfTheRow() {
        start()
        val activity = screen()
        open(activity, story(0), story(1, seen = true), story(2), at = 1)
        drag(frame(activity)!!, 0.8f, 0.5f, 0.3f, 0.51f)
        await(what = "the next story") { host.shown?.messageId == id(2) && host.part == 0 && !loading() }
        drag(frame(activity)!!, 0.2f, 0.5f, 0.7f, 0.51f)
        await(what = "the story before, seen or not") { host.shown?.messageId == id(1) && host.part == 0 && !loading() }
        drag(frame(activity)!!, 0.2f, 0.5f, 0.7f, 0.51f)
        await(what = "the first story") { host.shown?.messageId == id(0) && host.part == 0 && !loading() }
        // There is none before the first: the story stays
        drag(frame(activity)!!, 0.2f, 0.5f, 0.7f, 0.51f)
        settle()
        assertEquals(id(0), host.shown?.messageId)
        assertEquals(4, events.count { it.startsWith("shown:") })
        assertEquals("each is a showing of its own", setOf("1", "2", "3", "4"), events.filter { it.startsWith("shown:") }.map { it.substringAfterLast(':') }.toSet())
    }

    @Test
    fun aStoryOpensOnlyWhenEveryPartCanBeDrawn() {
        start()
        val activity = screen()
        val base = content(activity).childCount
        // Its third part's picture isn't on the phone
        val story = Story(MessageRef(id(0), 1), listOf(part("a"), part("b"), part("c", content = withPicture)))
        assertTrue(host.show(StoryRequest(listOf(story))))
        await(what = "the story to be given up") { !host.showing }
        assertEquals(listOf("V:asset_missing"), reports.toList())
        assertEquals(base, content(activity).childCount)
        assertTrue("nothing was shown and nothing counted", events.isEmpty())
        // More parts than a story may have, or none
        assertFalse(host.show(StoryRequest(listOf(Story(MessageRef(id(1), 1), List(11) { part("p$it") })))))
        assertFalse(host.show(StoryRequest(listOf(Story(MessageRef(id(2), 1), emptyList())))))
        assertFalse(host.show(StoryRequest(listOf(story(3)), 4)))
        assertFalse(host.showing)
        // A part with a button that may not be opened stops the whole story too
        val unsafe = message(container("root", heading(), button(action = obj("type" to "custom", "key" to "open_loans"))))
        assertTrue(host.show(StoryRequest(listOf(Story(MessageRef(id(3), 1), listOf(part("a"), part("b", content = unsafe)))))))
        await(what = "the story to be given up") { !host.showing }
        assertTrue(reports.contains("Y:action_unavailable"))
        assertNull(frame(activity))
    }

    @Test
    fun aPartThatCanNoLongerBeDrawnEndsTheStory() {
        start()
        val activity = screen()
        val calls = AtomicInteger()
        val fickle = StoryPart("b", 0) { width ->
            if (calls.incrementAndGet() > 1) null else Rig.input(plain, MessageFormat.FULL_SCREEN, env = Rig.env(widthPx = width))
        }
        val frame = open(activity, Story(MessageRef(id(0), 1), listOf(part("a"), fickle, part("c"))))
        // Made ahead or not, the part can't be built when it is its turn
        settle()
        assertTrue("a part that can't be made ahead ends nothing yet", host.showing)
        tap(frame, 0.9f)
        await(what = "the story to end") { !host.showing }
        assertEquals("hidden:V:1:gone", events.last())
        assertNull(frame(activity))
        assertTrue(Safety.liveSessions().isEmpty())
    }

    @Test
    fun onlyThePartThatIsUpAndTheNextHoldPicturesAndLowMemoryGivesTheNextBack() {
        start()
        val activity = screen()
        val memory = MessagesRuntime.memory
        val parts = List(6) { part("p$it", content = withPicture, images = picture("pic$it", it)) }
        val frame = open(activity, Story(MessageRef(id(0), 1), parts))
        await(what = "the next part made ahead") { host.partsHeld == 2 }
        assertEquals(2, memory.count)
        val two = memory.usedBytes
        assertTrue("decoded at the size shown, not the file's: $two", two in 1..(2L * 688 * 516 * 4))
        for (index in 1..3) {
            tap(frame, 0.9f)
            awaitPart(index)
            await(what = "part ${index + 1} made ahead") { host.partsHeld == 2 }
            advance(300)
            assertEquals("after part $index came up", 2, memory.count)
            assertTrue("two parts' pictures, never more: ${memory.usedBytes}", memory.usedBytes <= 2L * 688 * 516 * 4)
        }
        // The system says memory is getting low: what was made ahead goes back, and nothing more is made ahead
        host.onMemory(false)
        advance(300)
        assertEquals(1, host.partsHeld)
        assertEquals(1, memory.count)
        tap(frame, 0.9f)
        awaitPart(4)
        settle()
        assertEquals(1, host.partsHeld)
        assertEquals(1, memory.count)
        // Critically low: the story goes like every message, and all of it is given back
        Safety.lowMemory(report = true)
        await(what = "the story to go") { !host.showing }
        advance(300)
        assertEquals(0, memory.count)
        assertEquals(0L, memory.usedBytes)
        assertTrue(reports.contains("V:memory_low"))
    }

    @Test
    fun aScreenRebuiltForARotationBringsTheStoryBackAtItsPartAsTheSameShowing() {
        start()
        var activity = screen()
        val frame = open(activity, story(0))
        tap(frame, 0.9f)
        awaitPart(1)
        advance(3_000)
        controller.recreate()
        activity = controller.get()
        await(what = "the story on the new screen ($events)") { frame(activity)?.part != null && host.part == 1 && !loading() }
        assertFalse(frame.isAttachedToWindow)
        assertEquals(
            listOf("shown:V:1", "part:V:p0:0/3:true", "part:V:p1:1/3:true", "left:V:p1:gone:false", "hidden:V:1:gone", "shown:V:1", "part:V:p1:1/3:false"),
            events.toList(),
        )
        // Its time went on from where it was: two seconds were left
        advance(1_700)
        assertEquals(1, host.part)
        advance(500)
        awaitPart(2)
        // A screen that is really closed takes the story with it
        controller.pause().stop().destroy()
        idle()
        assertFalse(host.showing)
        assertTrue(Safety.liveSessions().isEmpty())
    }

    @Test
    @Config(qualifiers = "w900dp-h700dp-xhdpi")
    fun onAWideWindowThePartSitsInAColumnOfSixHundredInTheMiddle() {
        start()
        val activity = screen()
        val native = message(container("root", heading(), text()), "match_app")
        val frame = open(activity, Story(MessageRef(id(0), 1), listOf(part("a"), part("b", content = native))))
        assertEquals(1800, frame.width)
        assertEquals("planned for 600 dp, not for the window's 900", setOf(1200), widths.toSet())
        // A design frame is drawn as large as the layout rules let one be at that width, in the middle
        val cap = minOf(1200, (com.clikgate.messages.internal.layout.RenderEnvironment.MAX_DESIGN_WIDTH * 2).toInt())
        var column = frame.columnBounds()
        assertEquals(cap, column.width())
        assertEquals("in the middle", (1800 - cap) / 2, column.left)
        val part = frame.part!!
        assertEquals(cap, part.width)
        assertEquals(cap / 360.0, part.frame.pxPerUnit, 0.0001)
        // The frame around the part takes the part's own colour
        assertEquals(0xFF102030.toInt(), (frame.getChildAt(0).background as android.graphics.drawable.ColorDrawable).color)
        // A part laid out at the width itself takes the whole column, and no more
        tap(frame, 0.9f)
        awaitPart(1)
        column = frame.columnBounds()
        assertEquals(1200, column.width())
        assertEquals(300, column.left)
        assertEquals(1200, frame.part!!.width)
    }

    @Test
    fun onAPhoneWithLittleMemoryNoPartIsMadeAhead() {
        start(plenty = false)
        val activity = screen()
        val frame = open(activity, Story(MessageRef(id(0), 1), List(4) { part("p$it", content = withPicture, images = picture("few$it", it)) }))
        settle()
        assertEquals(1, host.partsHeld)
        assertEquals(1, MessagesRuntime.memory.count)
        tap(frame, 0.9f)
        awaitPart(1)
        settle()
        advance(300)
        assertEquals(1, host.partsHeld)
        assertEquals(1, MessagesRuntime.memory.count)
    }

    @Test
    fun aWindowThatChangesSizeHasThePartDrawnAgainForItsNewWidthWithItsTimeKept() {
        start()
        val activity = screen()
        val frame = open(activity, story(0))
        await(what = "the next part made ahead") { host.partsHeld == 2 }
        advance(2_000)
        assertEquals(setOf(720), widths.toSet())
        val first = frame.part
        // Split screen: the window is 300 dp wide now
        val c = content(activity)
        c.layoutParams = c.layoutParams.apply { width = 600 }
        c.requestLayout()
        await(what = "the part drawn again") { frame.part !== first && frame.part?.width == 600 && !loading() }
        assertSame("the same frame, the same showing", frame, frame(activity))
        assertEquals(0, host.part)
        assertEquals(1, events.count { it.startsWith("shown:") })
        assertEquals("not counted as reached twice", listOf("part:V:p0:0/3:true", "part:V:p0:0/3:false"), events.filter { it.startsWith("part:") })
        advance(2_700)
        assertEquals("its time went on from where it was", 0, host.part)
        advance(500)
        awaitPart(1)
        assertEquals("what was made ahead was made again for the new width", 600, frame.part!!.width)
    }

    @Test
    @Config(qualifiers = "w800dp-h360dp-land-xhdpi")
    fun aPartTallerThanTheWindowScrollsAndIsNeverCutOrScaledDown() {
        start()
        val activity = screen()
        val tall = message(container("root", *Array(24) { text("t$it") }, style = obj("padding" to 16, "spacing" to 24, "background" to "#FFFFFF")))
        val frame = open(activity, Story(MessageRef(id(0), 1), listOf(part("a", content = tall))))
        val part = frame.part!!
        assertFalse(frame.fits)
        val scroller = part.parent as android.widget.ScrollView
        assertTrue("the part keeps its own height: ${part.height} in ${scroller.height}", part.height > scroller.height)
        assertTrue(scroller.height <= frame.height)
        assertEquals("as wide as a design frame may be, not narrower for being too tall", (com.clikgate.messages.internal.layout.RenderEnvironment.MAX_DESIGN_WIDTH * 2).toInt(), part.width)
        assertTrue(scroller.canScrollVertically(1))
        // Scrolled down, a drag down scrolls the part back instead of pulling the story away
        scroller.scrollTo(0, 200)
        drag(frame, 0.5f, 0.3f, 0.5f, 0.9f)
        assertTrue(host.showing)
        assertEquals(0f, frame.translationY, 0.01f)
    }

    @Test
    fun aStoryAndAPopUpAreNeverUpTogetherAndNothingOpensOverAStory() {
        start()
        val activity = screen()
        val sheet = OverlayRequest(MessageRef(Layouts.MESSAGE_ID, 1), MessageFormat.BOTTOM_SHEET) { width ->
            Rig.input(plain, MessageFormat.BOTTOM_SHEET, env = Rig.env(widthPx = width))
        }
        open(activity, story(1))
        assertFalse(MessagesRuntime.overlay.canShow())
        assertFalse(MessagesRuntime.overlay.show(sheet))
        assertFalse("one story at a time", host.show(StoryRequest(listOf(story(2)))))
        assertTrue("what the places show is under it", MessagesRuntime.overlayCovering)
        host.dismiss("close")
        idle()
        assertFalse(MessagesRuntime.overlayShowing)
        assertTrue(MessagesRuntime.overlay.show(sheet))
        assertFalse(host.canShow())
        await(what = "the sheet to be up") { MessagesRuntime.overlay.covering }
        assertFalse(host.show(StoryRequest(listOf(story(2)))))
        // And when the app's host lets nothing over the app, no story opens
        MessagesRuntime.overlay.dismiss("close")
        await(what = "the sheet to close") { !MessagesRuntime.overlay.showing }
        MessagesRuntime.popUps = false
        assertFalse(host.show(StoryRequest(listOf(story(2)))))
    }

    @Test
    fun aScreenClosedWhileTheStoryIsStillLoadingLeavesNothing() {
        start()
        val activity = screen()
        assertTrue(host.show(StoryRequest(listOf(Story(MessageRef(id(0), 1), List(10) { part("p$it", content = withPicture, images = picture("load$it")) })))))
        assertTrue(host.showing)
        controller.pause().stop().destroy()
        quiesce()
        advance(500)
        assertFalse(host.showing)
        assertNull(frame(activity))
        assertTrue(events.isEmpty())
        assertTrue(Safety.liveSessions().isEmpty())
        assertEquals(0, MessagesRuntime.memory.count)
        // The story's own moment is asked at the last moment, on a new screen
        val later = screen()
        var asked = 0
        val shy = Story(MessageRef(id(1), 1), listOf(part("a")), allowed = { asked++; false })
        assertTrue(host.show(StoryRequest(listOf(shy))))
        await(what = "the story to be given up") { !host.showing }
        assertEquals(1, asked)
        assertNull(frame(later))
        assertTrue("given up without a report", reports.isEmpty() && events.isEmpty())
        assertNotNull(later)
    }

    /** The messages noted as "being drawn" in what the phone has saved, as the next launch would read them. */
    private fun noted(): Set<String> {
        val file = java.io.File(app.noBackupFilesDir, "clikgate_messages/state.json")
        val armed = try {
            org.json.JSONObject(file.readText()).optJSONObject("armed")
        } catch (_: Throwable) {
            null
        }
        return armed?.keys()?.asSequence()?.toSet() ?: emptySet()
    }

    /** Waits, without letting the main thread's time pass, until the saved notes are [wanted] and stay so. */
    private fun awaitNoted(wanted: Set<String>, what: String) {
        val end = System.nanoTime() + 10_000_000_000L
        var same = 0
        while (same < 20) {
            idle()
            same = if (noted() == wanted) same + 1 else 0
            if (System.nanoTime() > end) org.junit.Assert.fail("$what: the notes are ${noted()}, not $wanted")
            Thread.sleep(5)
        }
    }

    /** Waits for [done] while the main thread's own time stands still (what waits for a later moment keeps waiting). */
    private fun awaitStill(what: String, done: () -> Boolean) {
        val end = System.nanoTime() + 10_000_000_000L
        while (true) {
            idle()
            if (done()) return
            if (System.nanoTime() > end) org.junit.Assert.fail("timed out waiting for $what")
            Thread.sleep(2)
        }
    }

    @Test
    fun everyPartIsNotedAsBeingDrawnUntilItHasBeenUpForAMomentAndAPartMadeAheadIsNot() {
        start()
        val activity = screen()
        val story = story(0, parts = 3)
        val key = story.ref.key
        val frame = open(activity, story)
        // The first part has been up for a moment, and the second is made ahead: nothing is being drawn
        advance(CrashSentinel.SETTLE_MS + 50)
        await(what = "the next part made ahead") { host.partsHeld == 2 }
        awaitNoted(emptySet(), "with the first part settled and the second only made ahead")
        // The second part comes up: it is noted while its first frames are drawn, though the first part has left
        tap(frame, 0.9f)
        awaitStill("the second part") { host.part == 1 }
        awaitNoted(setOf(key), "as the second part is first drawn")
        advance(CrashSentinel.SETTLE_MS + 50)
        awaitNoted(emptySet(), "once the second part has been up for a moment")
        // The same for a part drawn again (the window changed its size)
        frame.onConfigured?.invoke()
        awaitStill("the part drawn again") { !loading() }
        awaitNoted(setOf(key), "as the part is drawn again")
        advance(CrashSentinel.SETTLE_MS + 50)
        awaitNoted(emptySet(), "once it has been up for a moment again")
        host.dismiss("close")
        await(what = "the story to close") { !host.showing }
        awaitNoted(emptySet(), "after the story")
    }

    @Test
    fun aPartMadeAheadLongAfterTheOneInFrontCameUpLeavesNoNoteStanding() {
        start()
        val activity = screen()
        // The second part takes its time to get ready (a slow phone, large pictures)
        val builds = AtomicInteger()
        val slow = java.util.concurrent.CountDownLatch(1)
        val second = StoryPart("b", 0) { width ->
            // Built once before the story opens, then when it is made ahead
            if (builds.incrementAndGet() == 2) slow.await(10, java.util.concurrent.TimeUnit.SECONDS)
            Rig.input(plain, MessageFormat.FULL_SCREEN, env = Rig.env(widthPx = width))
        }
        val story = Story(MessageRef(id(0), 1), listOf(part("a", seconds = 15), second))
        open(activity, story)
        advance(CrashSentinel.SETTLE_MS + 50)
        awaitNoted(emptySet(), "with the first part settled")
        slow.countDown()
        awaitStill("the second part made ahead") { host.partsHeld == 2 }
        // Nothing is being drawn: a process that ends now (the app is swiped away, the system takes its memory)
        // must not be blamed on the story
        awaitNoted(emptySet(), "with the first part settled and the second made ahead late")
        assertEquals(0, host.part)
    }

    @Test
    fun goingOnTwiceWhileAPartsViewsAreBuiltNeverHasThreePartsHoldPictures() {
        start()
        val activity = screen()
        val memory = MessagesRuntime.memory
        val parts = List(5) { part("p$it", content = withPicture, images = picture("pic$it", it)) }
        open(activity, Story(MessageRef(id(0), 1), parts))
        await(what = "the next part made ahead") { host.partsHeld == 2 }
        assertEquals(2, memory.count)
        // Views that take longer than a slice of the main thread's time each: a part's views are built over several turns
        TestHooks.slowCreateMs = 8
        val main = org.robolectric.Shadows.shadowOf(android.os.Looper.getMainLooper())
        val built = TestHooks.created.get()
        controls!!.next()
        val end = System.nanoTime() + 10_000_000_000L
        while (TestHooks.created.get() == built) {
            assertTrue("the second part's views are being built", System.nanoTime() < end)
            main.runOneTask()
            Thread.sleep(1)
        }
        assertEquals("still on its way", 0, host.part)
        // And on again, at once
        controls!!.next()
        // The third part is got ready off the main thread, while nothing more happens on it
        var most = memory.count
        var calm = 0
        while (calm < 40) {
            most = maxOf(most, memory.count)
            calm = if (com.clikgate.messages.internal.safety.MessageThreads.quietForTests()) calm + 1 else 0
            Thread.sleep(5)
            assertTrue(System.nanoTime() < end)
        }
        TestHooks.slowCreateMs = 0
        awaitPart(2)
        most = maxOf(most, memory.count)
        assertTrue("never more than two parts' pictures: $most", most <= 2)
        await(what = "the part after it made ahead") { host.partsHeld == 2 }
        assertEquals(2, memory.count)
        assertTrue(reports.isEmpty())
    }
}
