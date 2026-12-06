package com.clikgate.messages.story

import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.MainBudget
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.story.Story
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.LeakCheck
import com.clikgate.messages.testkit.TestHooks
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The story player under load: what it leaves behind, what its timers do unseen, and how long it holds a frame. */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class StoryStressTest : StoryRig() {

    /** Nothing of any story is left: no session, no image memory, no screen or view held, no pile of threads. */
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
    fun fiftyStoriesOpenedAndClosedInARowLeaveNothingBehind() {
        start()
        val activity = screen()
        val base = content(activity).childCount
        repeat(50) { round ->
            val parts = List(3) { part("p$it", content = withPicture, images = picture("s${round % 4}$it")) }
            val story = Story(MessageRef(id(round % 5), round + 1), parts)
            val frame = open(activity, story)
            tap(frame, 0.9f)
            awaitPart(1)
            // Closed every way a story closes
            when (round % 5) {
                0 -> back(frame)
                1 -> drag(frame, 0.5f, 0.3f, 0.5f, 0.8f)
                2 -> controls!!.close()
                3 -> host.dismiss("gone")
                else -> {
                    tap(frame, 0.9f)
                    awaitPart(2)
                    tap(frame, 0.9f)
                }
            }
            await(what = "story $round to close") { !host.showing }
            assertEquals("round $round", base, content(activity).childCount)
        }
        assertEquals(50, events.count { it.startsWith("shown:") })
        assertEquals(50, events.count { it.startsWith("hidden:") })
        assertTrue("nothing failed: $reports", reports.isEmpty())
        controller.pause().stop().destroy()
        assertNothingLeft("after 50 stories")
        assertTrue("the same few threads did all of it: ${MessageThreads.threadsStarted}", MessageThreads.threadsStarted <= 6)
    }

    @Test
    fun timersStopInTheBackgroundAndNoneIsLeftWhenTheStoryIsGone() = timers(plenty = true)

    @Test
    fun timersStopInTheBackgroundOnAPhoneWithLittleMemoryToo() = timers(plenty = false)

    private fun timers(plenty: Boolean) {
        start(plenty)
        val activity = screen()
        open(activity, story(0, parts = 10))
        repeat(20) { round ->
            advance(1_000)
            controller.pause().stop()
            assertFalse("round $round: the part's time stands still", host.running)
            val before = host.part
            // A day in the background: no part moves on, nothing runs for the story
            advance(86_400_000)
            assertEquals(before, host.part)
            controller.start().resume()
            // Back in front its time runs again (once the part that was being got ready, if one was, is up)
            await(what = "round $round: the time to run again (showing ${host.showing}, paused for ${host.pausedFor}, $events $reports)") { host.running }
        }
        assertTrue("twenty seconds in front, in all: at part ${host.part}", host.part in 3..4)
        host.dismiss("gone")
        idle()
        controller.pause().stop().destroy()
        assertNothingLeft("after the story")
    }

    @Test
    fun noCallOfStoryCodeHoldsTheMainThreadForAHundredMilliseconds() {
        start()
        MainBudget.reset()
        var activity = screen()
        // The largest story there can be: ten parts of thirty blocks, with a picture each
        val biggest = message(container("root", Layouts.image(), *Array(28) { text("t$it") }, style = obj("padding" to 16, "background" to "#FFFFFF")))
        val parts = List(10) { part("p$it", content = biggest, images = picture("big$it")) }
        var frame = open(activity, Story(MessageRef(id(0), 1), parts), story(1))
        for (index in 1..9) {
            tap(frame, 0.9f)
            awaitPart(index)
            if (index == 4) {
                controller.recreate()
                activity = controller.get()
                await(what = "the story on the new screen") { frame(activity)?.part != null && host.part == 4 && !loading() }
                frame = frame(activity)!!
            }
            if (index % 3 == 0) {
                tap(frame, 0.1f)
                awaitPart(index - 1)
                tap(frame, 0.9f)
                awaitPart(index)
            }
        }
        tap(frame, 0.9f)
        await(what = "the next story") { host.shown?.messageId == id(1) && host.part == 0 && !loading() }
        drag(frame(activity)!!, 0.5f, 0.3f, 0.5f, 0.8f)
        await(what = "the story to close") { !host.showing }
        val worstMs = MainBudget.worstNanos / 1_000_000.0
        assertTrue("the longest call was $worstMs ms at ${MainBudget.worstSite}", MainBudget.worstNanos < MainBudget.HARD_MS * 1_000_000)
        assertTrue("nothing was measured on the main thread", TestHooks.measuredOnMain.get() == 0)
        assertTrue("nothing was taken down for being slow: $reports", reports.isEmpty())
        assertFalse(Safety.tripped)
        controller.pause().stop().destroy()
        assertNothingLeft("after the largest story")
    }
}
