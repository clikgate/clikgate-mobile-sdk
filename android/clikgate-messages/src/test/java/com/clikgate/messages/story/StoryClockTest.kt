package com.clikgate.messages.story

import com.clikgate.messages.internal.story.Pause
import com.clikgate.messages.internal.story.StoryClock
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The time of a story's part, on a clock and a timer the test moves by hand. */
internal class StoryClockTest {
    private var now = 1_000L
    private val timers = ArrayList<Pair<Runnable, Long>>()
    private var ends = 0
    private var changes = 0
    private val clock = StoryClock(
        { now },
        { task, delay -> timers.add(task to now + delay) },
        { task -> timers.removeAll { it.first === task } },
        { ends++ },
        { changes++ },
    )

    /** Lets [ms] pass, running the timers that fall due on the way. */
    private fun pass(ms: Long) {
        val until = now + ms
        while (true) {
            val due = timers.filter { it.second <= until }.minByOrNull { it.second } ?: break
            timers.remove(due)
            now = maxOf(now, due.second)
            due.first.run()
        }
        now = until
    }

    @Test
    fun aPartEndsWhenItsTimeIsUpAndNotBefore() {
        clock.start(5_000)
        assertTrue(clock.running)
        pass(4_999)
        assertEquals(0, ends)
        assertEquals(4_999, clock.elapsedMs)
        pass(1)
        assertEquals(1, ends)
        assertFalse(clock.running)
        assertTrue("no timer is left", timers.isEmpty())
    }

    @Test
    fun aPartStaysFiveSecondsUnlessSetAndNeverUnderThreeOrOverFifteen() {
        assertEquals(5_000, StoryClock.duration(0))
        assertEquals(3_000, StoryClock.duration(1_000))
        assertEquals(3_000, StoryClock.duration(3_000))
        assertEquals(7_000, StoryClock.duration(7_000))
        assertEquals(15_000, StoryClock.duration(15_000))
        assertEquals(15_000, StoryClock.duration(60_000))
        assertEquals(5_000, StoryClock.duration(-4))
    }

    @Test
    fun timeStandsStillWhilePausedAndGoesOnFromWhereItWas() {
        clock.start(5_000)
        pass(2_000)
        clock.pause(Pause.HOLD)
        assertFalse(clock.running)
        assertTrue("a part that stands still has no timer", timers.isEmpty())
        pass(60_000)
        assertEquals(0, ends)
        assertEquals(2_000, clock.elapsedMs)
        clock.resume(Pause.HOLD)
        pass(2_999)
        assertEquals(0, ends)
        pass(1)
        assertEquals(1, ends)
    }

    @Test
    fun everyReasonMustBeGoneBeforeTimeRunsAgain() {
        clock.start(3_000)
        clock.pause(Pause.HOLD)
        clock.pause(Pause.AWAY)
        clock.pause(Pause.FOCUS or Pause.LOADING)
        clock.resume(Pause.HOLD)
        assertFalse(clock.running)
        clock.resume(Pause.AWAY)
        clock.resume(Pause.FOCUS)
        assertFalse(clock.running)
        assertEquals(Pause.LOADING, clock.pausedFor)
        clock.resume(Pause.LOADING)
        assertTrue(clock.running)
        // Pausing twice for one reason is one pause
        clock.pause(Pause.DRAG)
        clock.pause(Pause.DRAG)
        clock.resume(Pause.DRAG)
        assertTrue(clock.running)
    }

    @Test
    fun aPauseSetBeforeThePartStartsHoldsItFromTheStart() {
        clock.pause(Pause.AWAY)
        clock.start(5_000)
        assertFalse(clock.running)
        pass(10_000)
        assertEquals(0, ends)
        clock.resume(Pause.AWAY)
        pass(5_000)
        assertEquals(1, ends)
    }

    @Test
    fun withoutMovingOnByItselfAPartNeverEnds() {
        clock.auto = false
        clock.start(5_000)
        assertFalse(clock.running)
        pass(120_000)
        assertEquals(0, ends)
        assertTrue(timers.isEmpty())
        // The setting is switched back while the part is up
        clock.auto = true
        pass(5_000)
        assertEquals(1, ends)
    }

    @Test
    fun aPartDrawnAgainKeepsItsTimeAndANewPartStartsFromNothing() {
        clock.start(5_000)
        pass(3_000)
        clock.start(5_000, clock.elapsedMs)
        pass(1_999)
        assertEquals(0, ends)
        pass(1)
        assertEquals(1, ends)
        clock.start(4_000)
        assertEquals(0, clock.elapsedMs)
        pass(4_000)
        assertEquals(2, ends)
    }

    @Test
    fun aTimerThatWakesEarlyWaitsForTheRest() {
        clock.start(5_000)
        val early = timers.single().first
        timers.clear()
        now += 4_000
        early.run()
        assertEquals(0, ends)
        pass(1_000)
        assertEquals(1, ends)
    }

    @Test
    fun stoppingLeavesNoTimerAndNoPause() {
        clock.start(5_000)
        clock.pause(Pause.ACTION)
        clock.stop()
        assertTrue(timers.isEmpty())
        assertEquals(0, clock.pausedFor)
        pass(10_000)
        assertEquals(0, ends)
        assertTrue(changes > 0)
    }
}
