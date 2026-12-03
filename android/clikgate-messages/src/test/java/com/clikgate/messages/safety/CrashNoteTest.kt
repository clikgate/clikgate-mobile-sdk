package com.clikgate.messages.safety

import com.clikgate.messages.internal.safety.CrashSentinel
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.StateStore
import com.clikgate.messages.testkit.MessageTest
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** The note of "a message is being drawn": written by several threads at once, and what a note left behind costs. */
@RunWith(RobolectricTestRunner::class)
internal class CrashNoteTest : MessageTest() {
    private val file: File get() = File(app.noBackupFilesDir, "clikgate_messages/state.json")
    private var now = 1_780_000_000_000L

    @Test
    fun notesWrittenByTwoThreadsAtOnceAreAllKeptAndAllRemoved() {
        resetModule()
        val store = StateStore(file)
        val sentinel = CrashSentinel(store) { now }
        val refused = AtomicInteger()
        val lost = AtomicInteger()
        val errors = AtomicInteger()
        val notes = AtomicInteger()
        val go = CountDownLatch(1)
        val stop = AtomicBoolean(false)
        // Two places preparing at once (the ordinary home screen), while the switches are saved too
        val writers = (0 until 2).map { t ->
            Thread {
                go.await()
                try {
                    for (i in 0 until 400) {
                        val ref = MessageRef("iam_${t}_$i", 1)
                        if (!sentinel.arm(ref)) refused.incrementAndGet()
                        if (store.json(CrashSentinel.K_ARMED)?.has(ref.key) != true) lost.incrementAndGet()
                        sentinel.disarm(ref)
                        notes.incrementAndGet()
                    }
                } catch (_: Throwable) {
                    errors.incrementAndGet()
                }
            }
        }
        val other = Thread {
            go.await()
            var i = 0L
            try {
                while (!stop.get()) {
                    store.put("enabled_at", i++)
                    // Then it waits for the writers' next note. The store's lock isn't fair: a thread that takes it
                    // again the moment it lets go of it can keep a writer waiting for more than a minute
                    val seen = notes.get()
                    while (notes.get() == seen && !stop.get()) Thread.yield()
                }
            } catch (_: Throwable) {
                errors.incrementAndGet()
            }
        }
        writers.forEach { it.start() }
        other.start()
        go.countDown()
        writers.forEach { it.join(60_000) }
        stop.set(true)
        other.join(10_000)
        assertTrue("both writers wrote and removed their 400 notes within the minute", writers.none { it.isAlive })
        assertEquals("no thread broke", 0, errors.get())
        assertEquals("every note could be written (a refused note keeps a healthy message off the screen)", 0, refused.get())
        assertEquals("no note was lost to the other thread", 0, lost.get())
        assertNull("every note was removed again", store.json(CrashSentinel.K_ARMED))
        assertNull("also in the file", StateStore(file).json(CrashSentinel.K_ARMED))
        assertTrue(CrashSentinel(StateStore(file)) { now }.recover().isEmpty())
    }

    @Test
    fun whatTheStoreHandsOutIsACopy() {
        resetModule()
        val store = StateStore(file)
        store.put("box", JSONObject().put("a", 1))
        store.json("box")!!.put("b", 2)
        assertFalse("changing what was read doesn't change what is stored", store.json("box")!!.has("b"))
    }

    @Test
    fun oneEndedLaunchIsOneStrikeHoweverManyMessagesWereBeingDrawn() {
        resetModule()
        // A rotating place: three messages noted at once when the process ended (swiped away, killed by the system)
        val first = CrashSentinel(StateStore(file)) { now }
        for (id in listOf("iam_a", "iam_b", "iam_c")) assertTrue(first.arm(MessageRef(id, 1)))
        val second = CrashSentinel(StateStore(file)) { now }
        assertEquals(3, second.recover().size)
        assertFalse("one ended launch doesn't switch the module off", second.safeMode())
        assertTrue(second.isBlocked(MessageRef("iam_a", 1)))
        // It happens again within a day: now the module rests for a day
        now += 60 * 60 * 1000L
        assertTrue(second.arm(MessageRef("iam_d", 1)))
        val third = CrashSentinel(StateStore(file)) { now }
        assertEquals(1, third.recover().size)
        assertTrue(third.safeMode())
        // More than a day apart, two ended launches are two separate strikes
        now += CrashSentinel.SAFE_MODE_MS + CrashSentinel.STRIKE_WINDOW_MS + 1
        assertFalse(third.safeMode())
        assertTrue(third.arm(MessageRef("iam_e", 1)))
        val fourth = CrashSentinel(StateStore(file)) { now }
        fourth.recover()
        assertFalse(fourth.safeMode())
    }
}
