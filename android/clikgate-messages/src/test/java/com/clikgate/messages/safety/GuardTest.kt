package com.clikgate.messages.safety

import com.clikgate.messages.internal.safety.BudgetExceeded
import com.clikgate.messages.internal.safety.FaultHook
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MainBudget
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.Releasable
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.SkipReporter
import com.clikgate.messages.internal.safety.SlowCall
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.spin
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
internal class GuardTest : MessageTest() {
    private val reports = CopyOnWriteArrayList<Pair<String, SkipReason>>()

    private fun reporting() = Safety.setReporter(SkipReporter { ref, reason -> reports.add(ref.key to reason) })

    private fun session(id: String = "iam_a", version: Int = 1) = MessageSession(MessageRef(id, version))

    /** Everything message code can throw, including what no ordinary catch block expects. */
    private val everything: List<() -> Throwable> = listOf(
        { IllegalStateException("x") },
        { NullPointerException() },
        { IndexOutOfBoundsException() },
        { ClassCastException() },
        { OutOfMemoryError() },
        { StackOverflowError() },
        { NoClassDefFoundError("gone") },
        { LinkageError() },
        { AssertionError() },
        { InterruptedException() },
        { Exception("checked") },
        { object : Throwable("bare") {} },
    )

    @Test
    fun anyErrorBecomesTheFallbackHidesTheMessageAndIsReported() {
        reporting()
        for ((i, make) in everything.withIndex()) {
            val s = session("iam_$i")
            var hidden = 0
            s.onHide = Runnable { hidden++ }
            val error = make()
            val result = Guard.run(GuardSite.PLAN, s, "fallback") { throw error }
            // The interrupt isn't swallowed
            if (error is InterruptedException) assertTrue(Thread.interrupted())
            idle()
            assertEquals("fallback", result)
            assertFalse(s.alive)
            assertTrue(s.failed)
            assertEquals(1, hidden)
        }
        assertEquals(everything.size, reports.size)
    }

    @Test
    fun theSameOnTheMainThreadAndInViewCallbacks() {
        for (make in everything) {
            val s = session("iam_${make().javaClass.simpleName}")
            assertEquals(7, Guard.main(GuardSite.VIEW_DRAW, s, 7) { throw make() })
            assertFalse(Guard.mainDo(GuardSite.VIEW_MEASURE, s) { throw make() })
            assertFalse(s.alive)
        }
        Thread.interrupted()
        assertEquals("the nesting count is back at zero", 0, Guard.depth)
    }

    @Test
    fun aGuardedCallThatWorksReturnsItsValueAndLeavesTheSessionAlone() {
        val s = session()
        assertEquals(42, Guard.run(GuardSite.PLAN, s, 0) { 42 })
        assertEquals(42, Guard.main(GuardSite.MOUNT, s, 0) { 42 })
        assertTrue(Guard.mainDo(GuardSite.MOUNT, s) { })
        assertTrue(s.alive)
    }

    @Test
    fun theReasonSaysWhatWentWrong() {
        reporting()
        fun reasonOf(site: GuardSite, error: Throwable): SkipReason {
            reports.clear()
            val s = session("iam_" + System.nanoTime())
            Guard.run(site, s, Unit) { throw error }
            return reports.single().second
        }
        assertEquals(SkipReason.UNKNOWN_BLOCK, reasonOf(GuardSite.PLAN, Refused(SkipReason.UNKNOWN_BLOCK)))
        assertEquals(SkipReason.LAYOUT_TIMEOUT, reasonOf(GuardSite.PLAN, BudgetExceeded()))
        assertEquals(SkipReason.OUT_OF_MEMORY, reasonOf(GuardSite.DECODE, OutOfMemoryError()))
        assertEquals(SkipReason.IMAGE_DECODE_FAILED, reasonOf(GuardSite.DECODE, IllegalArgumentException()))
        assertEquals(SkipReason.RENDER_FAILED, reasonOf(GuardSite.CREATE_VIEW, IllegalArgumentException()))
        assertEquals(SkipReason.ACTION_FAILED, reasonOf(GuardSite.ACTION, IllegalArgumentException()))
        assertEquals(SkipReason.INVALID_LAYOUT, reasonOf(GuardSite.PARSE, IllegalArgumentException()))
        for (reason in SkipReason.values()) {
            assertTrue(reason.code, Regex("^[a-z0-9_]{1,40}$").matches(reason.code))
        }
    }

    @Test
    fun theModulesOwnSignalsCarryNoStackTrace() {
        // They are thrown and caught inside the module all the time: making one must cost next to nothing
        for (signal in listOf(Refused(SkipReason.INVALID_LAYOUT), BudgetExceeded(), SlowCall())) {
            assertEquals(signal.javaClass.simpleName, 0, signal.stackTrace.size)
        }
        assertEquals("invalid_layout", Refused(SkipReason.INVALID_LAYOUT).message)
        assertEquals(SkipReason.ACTION_UNSAFE, Refused(SkipReason.ACTION_UNSAFE).reason)
    }

    @Test
    fun aMainThreadCallThatBlocksAFrameTakesItsMessageDown() {
        reporting()
        val s = session()
        val result = Guard.main(GuardSite.CREATE_VIEW, s, "x") {
            spin(MainBudget.HARD_MS + 20)
            "done"
        }
        // The call itself finished (it can't be stopped), but it can't happen again
        assertEquals("done", result)
        assertFalse(s.alive)
        assertEquals(SkipReason.RENDER_TIMEOUT, reports.single().second)
        assertTrue(MainBudget.worstNanos >= MainBudget.HARD_MS * 1_000_000)
        assertEquals(GuardSite.CREATE_VIEW, MainBudget.worstSite)
    }

    @Test
    fun nestedCallsAreTimedOnce() {
        MainBudget.reset()
        Guard.main(GuardSite.MOUNT, null, Unit) {
            Guard.main(GuardSite.CREATE_VIEW, null, Unit) {
                spin(5)
            }
        }
        assertTrue(MainBudget.totalNanos in 5_000_000..60_000_000)
        assertEquals(GuardSite.MOUNT, MainBudget.worstSite)
    }

    @Test
    fun eachMessageVersionAndReasonIsReportedOnceAndStaysOffTheScreen() {
        reporting()
        val ref = MessageRef("iam_a", 3)
        repeat(4) { Guard.run(GuardSite.PLAN, MessageSession(ref), Unit) { throw Refused(SkipReason.INVALID_LAYOUT) } }
        assertEquals(listOf("iam_a:3" to SkipReason.INVALID_LAYOUT), reports.toList())
        assertFalse(Safety.mayShow(ref))
        // A new version of the message gets its chance
        assertTrue(Safety.mayShow(MessageRef("iam_a", 4)))
        assertFalse("refusals don't open the breaker", Safety.tripped)
    }

    @Test
    fun reportsWaitUntilTheEventQueueIsThere() {
        Guard.run(GuardSite.PLAN, session("iam_early"), Unit) { throw Refused(SkipReason.UNKNOWN_BLOCK) }
        assertTrue(reports.isEmpty())
        reporting()
        assertEquals(listOf("iam_early:1" to SkipReason.UNKNOWN_BLOCK), reports.toList())
    }

    @Test
    fun repeatedUnexpectedErrorsStopTheModuleForThisLaunch() {
        val others = List(3) { session("iam_other_$it") }
        var hidden = 0
        for (s in others) s.onHide = Runnable { hidden++ }
        repeat(Safety.BREAKER_FAILURES - 1) { Guard.run(GuardSite.MOUNT, session("iam_bad_$it"), Unit) { error("boom") } }
        assertFalse(Safety.tripped)
        assertTrue(others.all { it.alive })
        Guard.run(GuardSite.MOUNT, session("iam_bad_last"), Unit) { error("boom") }
        idle()
        assertTrue(Safety.tripped)
        assertEquals("everything on screen comes down", 3, hidden)
        assertFalse(Safety.mayShow(MessageRef("iam_fresh", 1)))
    }

    @Test
    fun oldFailuresDoNotOpenTheBreaker() {
        var now = 1_000_000L
        Safety.clock = { now }
        repeat(Safety.BREAKER_FAILURES - 1) { Guard.run(GuardSite.MOUNT, session("iam_bad_$it"), Unit) { error("boom") } }
        now += Safety.BREAKER_WINDOW_MS + 1
        Guard.run(GuardSite.MOUNT, session("iam_bad_late"), Unit) { error("boom") }
        assertFalse(Safety.tripped)
    }

    @Test
    fun aMessageThatRanShortOfMemoryMayBeTriedAgainLater() {
        var now = 1_000_000L
        Safety.clock = { now }
        val ref = MessageRef("iam_mem", 1)
        MessageSession(ref).fail(SkipReason.MEMORY_LOW, expected = true)
        assertFalse(Safety.mayShow(ref))
        now += Safety.MEMORY_PAUSE_MS + 1
        assertTrue(Safety.mayShow(ref))
    }

    @Test
    fun outOfMemoryTakesEverythingDownAndGivesImageMemoryBack() {
        val freed = AtomicInteger()
        Safety.onMemoryPressure = Runnable { freed.incrementAndGet() }
        val other = session("iam_other")
        Guard.run(GuardSite.DECODE, session("iam_big"), Unit) { throw OutOfMemoryError() }
        idle()
        assertFalse(other.alive)
        assertEquals(1, freed.get())
        Safety.onMemoryPressure = null
    }

    @Test
    fun aSessionGivesBackWhatItHoldsExactlyOnceOnTheMainThread() {
        val s = session()
        val released = AtomicInteger()
        var onMain = true
        assertTrue(s.hold(Releasable { released.incrementAndGet(); onMain = onMain && MessageThreads.isMain() }))
        val worker = Thread { s.close(); s.close(); s.fail(SkipReason.INTERNAL_ERROR) }
        worker.start()
        worker.join()
        assertEquals("not before the main thread took the views down", 0, released.get())
        idle()
        assertEquals(1, released.get())
        assertTrue(onMain)
        // Too late: released at once
        assertFalse(s.hold(Releasable { released.incrementAndGet() }))
        assertEquals(2, released.get())
        assertTrue(Safety.liveSessions().isEmpty())
    }

    @Test
    fun aFailingHideOrReleaseCannotEscape() {
        val s = session()
        s.onHide = Runnable { error("hide failed") }
        s.hold(Releasable { throw OutOfMemoryError() })
        s.fail(SkipReason.RENDER_FAILED)
        idle()
        assertFalse(s.alive)
    }

    @Test
    fun theFaultHookSeesEverySite() {
        val seen = ArrayList<GuardSite>()
        Guard.faults = FaultHook { seen.add(it) }
        Guard.run(GuardSite.PLAN, null, Unit) { Guard.at(GuardSite.MEASURE) }
        Guard.main(GuardSite.MOUNT, null, Unit) { }
        assertEquals(listOf(GuardSite.PLAN, GuardSite.MEASURE, GuardSite.MOUNT), seen)
        Guard.faults = FaultHook { throw IllegalStateException("injected") }
        assertNull(Guard.run<String?>(GuardSite.PLAN, null, null) { "never" })
    }
}
