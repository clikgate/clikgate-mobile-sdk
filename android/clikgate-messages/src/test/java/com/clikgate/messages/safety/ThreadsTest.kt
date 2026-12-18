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
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.spin
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
internal class ThreadsTest : MessageTest() {
    private fun session(id: String = "iam_a") = MessageSession(MessageRef(id, 1))

    @Test
    fun noThreadExistsUntilThereIsWork() {
        assertEquals(0, MessageThreads.threadsStarted)
        assertTrue(Thread.getAllStackTraces().keys.none { it.name.startsWith("clikgate-msg") })
    }

    @Test
    fun workRunsOffTheMainThreadAndItsResultComesBackOnIt() {
        val s = session()
        val workThread = AtomicReference<String>()
        val result = AtomicReference<String>()
        var thenOnMain = false
        MessageThreads.background(GuardSite.PLAN, s, 5_000, {
            workThread.set(Thread.currentThread().name)
            "planned"
        }) {
            thenOnMain = MessageThreads.isMain()
            result.set(it)
        }
        await(what = "the result") { result.get() != null }
        assertEquals("planned", result.get())
        assertTrue(workThread.get().startsWith("clikgate-msg-work"))
        assertTrue(thenOnMain)
        assertTrue(s.alive)
    }

    @Test
    fun whateverATaskOnTheMainThreadThrowsEndsInTheModuleNotInTheApp() {
        expectEscapes = true
        var ran = 0
        // Put there for later, put there with a delay, run at once: nothing any of them throws gets out
        MessageThreads.postMain({
            ran++
            throw IllegalStateException("posted")
        })
        MessageThreads.postMain({
            ran++
            throw StackOverflowError()
        }, 50)
        MessageThreads.onMain {
            ran++
            throw IllegalArgumentException("at once")
        }
        idle()
        advance(60)
        assertEquals(3, ran)
        // Each counts as a failure of the module: after three, nothing more is drawn in this launch
        assertTrue(Safety.tripped)
        assertFalse(Safety.mayShow(MessageRef("iam_any", 1)))
        // The thread itself is fine: later tasks run, and a task can still be taken back
        var after = false
        MessageThreads.postMain({ after = true })
        var late = false
        val task = Runnable { late = true }
        MessageThreads.postMain(task, 100)
        MessageThreads.cancelMain(task)
        advance(200)
        assertTrue(after)
        assertFalse(late)
    }

    @Test
    fun aTaskOnTheMainThreadIsTimedEvenWhenItGuardsNothingItself() {
        MainBudget.reset()
        // A task that does its work bare: its time is the module's time all the same
        MessageThreads.postMain({ spin(12) })
        idle()
        assertTrue("counted: ${MainBudget.totalNanos}", MainBudget.totalNanos >= 12_000_000)
        assertEquals(GuardSite.CALLBACK, MainBudget.worstSite)
        // A task that guards its own work isn't counted twice
        MainBudget.reset()
        MessageThreads.postMain({ Guard.mainDo(GuardSite.MOUNT, null) { spin(10) } })
        idle()
        assertTrue("once: ${MainBudget.totalNanos}", MainBudget.totalNanos in 10_000_000..19_000_000)
        assertEquals(GuardSite.MOUNT, MainBudget.worstSite)
        // Bare work that holds the main thread as long as no guarded call may is a failure of the module, like one
        assertFalse(Safety.tripped)
        repeat(Safety.BREAKER_FAILURES) {
            MessageThreads.postMain({ spin(MainBudget.HARD_MS + 10) })
            idle()
        }
        assertTrue("three of them and nothing more is drawn in this launch", Safety.tripped)
    }

    @Test
    fun workThatTakesTooLongEndsItsMessageAndItsLateResultIsDropped() {
        val reasons = CopyOnWriteArrayList<SkipReason>()
        Safety.setReporter(SkipReporter { _, reason -> reasons.add(reason) })
        val s = session()
        val release = CountDownLatch(1)
        val delivered = AtomicInteger()
        try {
            MessageThreads.background(GuardSite.PLAN, s, 60, {
                // Ignores the interrupt, like code stuck in a system call
                while (release.count > 0) try { release.await() } catch (_: InterruptedException) { }
                "late"
            }) { delivered.incrementAndGet() }
            // The session is dead the moment it fails; the report is made just after that, on the thread that
            // found the timeout. So the wait is for the report, and the session must be dead by then.
            await(what = "the timeout to be reported") { reasons.isNotEmpty() }
            assertFalse(s.alive)
            assertEquals(listOf(SkipReason.PREPARE_TIMEOUT), reasons.toList())
            // The phone was too busy, not the message broken: it may be tried again later
            var now = System.currentTimeMillis()
            Safety.clock = { now }
            assertFalse(Safety.mayShow(s.ref))
            now += Safety.MEMORY_PAUSE_MS + 1
            assertTrue(Safety.mayShow(s.ref))
            release.countDown()
            // The late work has returned and whatever it could have put on the main thread has run
            quiesce()
            assertEquals(0, delivered.get())
        } finally {
            // Never leave a work thread stuck behind for the tests that come after this one
            release.countDown()
        }
    }

    @Test
    fun workThatFailsEndsItsMessageAndNothingReachesTheMainThread() {
        val s = session()
        val delivered = AtomicInteger()
        MessageThreads.background<String>(GuardSite.DECODE, s, 5_000, { throw OutOfMemoryError() }) { delivered.incrementAndGet() }
        await(what = "the failure") { !s.alive }
        settle()
        assertEquals(0, delivered.get())
    }

    @Test
    fun aResultForAScreenThatIsGoneIsDropped() {
        val s = session()
        val started = CountDownLatch(1)
        val go = CountDownLatch(1)
        val delivered = AtomicInteger()
        MessageThreads.background(GuardSite.PLAN, s, 5_000, {
            started.countDown()
            go.await()
            "ready"
        }) { delivered.incrementAndGet() }
        started.await()
        // Its screen closes while the work is still running
        s.close()
        go.countDown()
        settle()
        assertEquals(0, delivered.get())
        assertFalse(s.failed)
    }

    @Test
    fun anErrorInTheMainThreadPartIsGuardedToo() {
        val s = session()
        MessageThreads.background(GuardSite.PLAN, s, 5_000, { "ok" }) { error("boom while building views") }
        await(what = "the failure") { !s.alive }
        assertTrue(s.failed)
    }

    @Test
    fun stateTasksRunInOrderOnOneThreadAndSurviveAnError() {
        val order = CopyOnWriteArrayList<Int>()
        val names = CopyOnWriteArrayList<String>()
        MessageThreads.onState { error("first task breaks") }
        for (i in 1..20) MessageThreads.onState { order.add(i); names.add(Thread.currentThread().name) }
        await(what = "the tasks") { order.size == 20 }
        assertEquals((1..20).toList(), order.toList())
        assertEquals(1, names.toSet().size)
    }
}
