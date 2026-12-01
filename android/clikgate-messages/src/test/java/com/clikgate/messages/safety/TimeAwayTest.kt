package com.clikgate.messages.safety

import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MainBudget
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.SkipReporter
import com.clikgate.messages.internal.safety.WorkClock
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.spin
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * Time that passes while the app is away is nobody's fault. The system may hold an app that isn't in front still
 * for as long as it likes, in the middle of anything, and the clock runs on. So a call or a piece of work that
 * only took long by the clock while the app was away isn't slow: its message isn't taken down, nothing is
 * reported, and the breaker hears nothing. Work the thread itself spent running is judged as ever, wherever the
 * app is.
 */
@RunWith(RobolectricTestRunner::class)
internal class TimeAwayTest : MessageTest() {
    private val reports = CopyOnWriteArrayList<Pair<String, SkipReason>>()

    private fun reporting() = Safety.setReporter(SkipReporter { ref, reason -> reports.add(ref.messageId to reason) })

    private fun session(id: String = "iam_a") = MessageSession(MessageRef(id, 1))

    /** The app has been in front for a long while. */
    private fun longInFront() {
        WorkClock.frontSince = System.nanoTime() - 60_000_000_000L
    }

    private val limit = MainBudget.HARD_MS * 1_000_000L

    @Test
    fun theClockCountsOnlyForACallMadeWhileTheAppWasInFrontAllTheWhile() {
        longInFront()
        // Held up for four times the limit with hardly any running: slow by the clock, as ever
        assertTrue(MainBudget.tooSlow(limit * 4, 1_000_000L))
        assertFalse("under the limit is never slow", MainBudget.tooSlow(limit - 1, limit - 1))
        assertFalse("kept waiting for a processor a little while", MainBudget.tooSlow(limit * 2, 1_000_000L))
        // The same call while the app is away: the system may have held it still
        WorkClock.inFront(false)
        assertFalse(MainBudget.tooSlow(limit * 4, 1_000_000L))
        assertFalse(MainBudget.tooSlow(limit * 4000, 1_000_000L))
        assertTrue("what the thread itself ran for counts wherever the app is", MainBudget.tooSlow(limit, limit / 2))
        // Back in front a moment ago: a call that began before that was partly away
        WorkClock.inFront(true)
        assertFalse(MainBudget.tooSlow(limit * 4, 1_000_000L))
        assertTrue(MainBudget.tooSlow(limit, limit / 2))
        // In front for as long as the call took: the clock counts again
        longInFront()
        assertTrue(MainBudget.tooSlow(limit * 4, 1_000_000L))
        // Telling it twice that the app is in front doesn't start the time again
        val since = WorkClock.frontSince
        WorkClock.inFront(true)
        assertEquals(since, WorkClock.frontSince)
    }

    @Test
    fun aCallHeldStillWhileTheAppIsAwayDoesNotTakeItsMessageDown() {
        reporting()
        WorkClock.inFront(false)
        val away = session("iam_away")
        // What an app frozen in the middle of a call looks like to the clock: a long call that hardly ran
        Guard.mainDo(GuardSite.VIEW_STATE, away) { Thread.sleep(MainBudget.HARD_MS * 4 + 60) }
        assertTrue("the message is still there", away.alive)
        assertTrue("nothing is reported", reports.isEmpty())
        assertFalse(Safety.tripped)
        // The same call with the app in front all the while is a frame held up, as before
        longInFront()
        val front = session("iam_front")
        Guard.mainDo(GuardSite.VIEW_STATE, front) { Thread.sleep(MainBudget.HARD_MS * 4 + 60) }
        assertFalse(front.alive)
        assertEquals(listOf("iam_front" to SkipReason.RENDER_TIMEOUT), reports.toList())
        // And a call that really ran long is slow wherever the app is
        WorkClock.inFront(false)
        val busy = session("iam_busy")
        Guard.mainDo(GuardSite.VIEW_STATE, busy) { spin(MainBudget.HARD_MS + 20) }
        assertFalse(busy.alive)
        assertEquals(SkipReason.RENDER_TIMEOUT, reports.last().second)
    }

    @Test
    fun workThatOnlyTookLongWhileTheAppWasAwayIsNotATimeoutAndItsResultIsUsed() {
        reporting()
        WorkClock.inFront(false)
        val s = session()
        val delivered = AtomicInteger()
        // Five times its time limit, all of it while the app is away
        MessageThreads.background(GuardSite.PLAN, s, 120, {
            Thread.sleep(600)
            "ready"
        }) { delivered.incrementAndGet() }
        await(what = "the result") { delivered.get() == 1 }
        assertTrue(s.alive)
        assertTrue("no timeout was reported: $reports", reports.isEmpty())
        // No wait is left behind for it
        settle(300)
        assertTrue(s.alive)
        assertTrue(reports.isEmpty())
    }

    @Test
    fun theWaitForWorkStartsAgainWhenTheAppIsBackAndThenItCounts() {
        reporting()
        WorkClock.inFront(false)
        val s = session()
        val delivered = AtomicInteger()
        val start = System.nanoTime()
        MessageThreads.background(GuardSite.PLAN, s, 200, {
            // Stuck for good, like code in a system call that never returns in time
            val end = System.nanoTime() + 3_000_000_000L
            while (System.nanoTime() < end) try { Thread.sleep(50) } catch (_: InterruptedException) { }
            "late"
        }) { delivered.incrementAndGet() }
        // Away for longer than the limit: no timeout
        settle(450)
        assertTrue("still waited for while the app is away", s.alive)
        assertTrue(reports.isEmpty())
        // The app comes back; from then on the work has its whole time again, and no more
        WorkClock.inFront(true)
        val back = System.nanoTime()
        await(what = "the timeout, once the app was in front for the whole wait") { !s.alive }
        assertTrue("not before a whole wait in front", System.nanoTime() - back >= 200_000_000L)
        assertEquals(listOf("iam_a" to SkipReason.PREPARE_TIMEOUT), reports.toList())
        assertEquals("its late result is dropped", 0, delivered.get())
        assertTrue(System.nanoTime() - start < 2_500_000_000L)
    }
}
