package com.clikgate.messages.gate

import com.clikgate.messages.internal.gate.ActivationGate
import com.clikgate.messages.internal.gate.ActiveMode
import com.clikgate.messages.internal.gate.GateListener
import com.clikgate.messages.internal.gate.OffReason
import com.clikgate.messages.internal.safety.CrashSentinel
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.SkipReporter
import com.clikgate.messages.internal.safety.StateStore
import com.clikgate.messages.testkit.FakeCore
import com.clikgate.messages.testkit.MessageTest
import java.io.File
import java.util.concurrent.CopyOnWriteArrayList
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
internal class ActivationGateTest : MessageTest() {
    private var now = 1_800_000_000_000L
    private val events = CopyOnWriteArrayList<String>()
    private val file: File get() = File(app.noBackupFilesDir, "gate-test/state.json")

    private fun gate(core: FakeCore, store: StateStore? = StateStore(file)): ActivationGate =
        ActivationGate(core, { store }, { now }).also { g ->
            g.addListener(object : GateListener {
                override fun onActive(mode: ActiveMode) { events.add("on:${mode.mode}:${mode.pairedOnly}") }
                override fun onDormant(reason: OffReason) { events.add("off:$reason") }
                override fun onModeChanged() { events.add("mode_changed") }
            })
        }

    @Test
    fun nothingPublishedMeansNoThreadNoFileNoCallForALiveKey() {
        val core = FakeCore(feature = false)
        val g = gate(core)
        repeat(5) { g.evaluate() }
        settle()
        assertFalse(g.isActive)
        assertEquals(OffReason.NOT_PUBLISHED, g.offReason)
        assertTrue(events.isEmpty())
        // A live key is asked once whether it is a test key (a memory read in the core), and that is all
        assertEquals(1, core.contextCalls.get())
        assertEquals("no thread was started", 0, MessageThreads.threadsStarted)
        assertFalse("no file was read or written", file.exists())
    }

    @Test
    fun beforeConfigureNothingHappensAtAll() {
        val core = FakeCore(configured = false, feature = true)
        val g = gate(core)
        g.evaluate()
        settle()
        assertEquals(OffReason.NOT_CONFIGURED, g.offReason)
        assertEquals(0, core.contextCalls.get())
        assertEquals(0, MessageThreads.threadsStarted)
    }

    @Test
    fun theFirstPublishedMessageWakesTheModuleInTheKeysMode() {
        val core = FakeCore(feature = true)
        val g = gate(core)
        g.evaluate()
        await(what = "the gate to open") { g.isActive }
        assertEquals(listOf("on:live:false"), events.toList())
        assertEquals("live", g.current!!.mode)
        // Looking again changes nothing
        g.evaluate()
        settle()
        assertEquals(1, events.size)
    }

    @Test
    fun aTestKeyWorksInTestModeAndTheKeyItselfIsNeverKept() {
        val core = FakeCore(feature = true, sdkKey = "cg_sdk_test_secretsecret")
        val g = gate(core)
        g.evaluate()
        await { g.isActive }
        assertEquals("test", g.current!!.mode)
        assertFalse(file.readText().contains("secretsecret"))
        assertEquals(16, g.current!!.keyFingerprint.length)
    }

    @Test
    fun theInCodeSwitchStopsEverythingAtOnceAndIsRemembered() {
        val core = FakeCore(feature = true)
        val g = gate(core)
        g.evaluate()
        await { g.isActive }
        val onScreen = MessageSession(MessageRef("iam_a", 1))
        g.setEnabled(false)
        idle()
        assertFalse(g.isActive)
        assertFalse("the message on screen came down", onScreen.alive)
        assertFalse(onScreen.failed)
        await { events.contains("off:DISABLED_IN_CODE") }
        g.evaluate()
        settle()
        assertFalse(g.isActive)

        // The next launch: the app hasn't called setEnabled yet, the remembered switch holds
        val next = gate(core)
        next.evaluate()
        settle()
        assertFalse(next.isActive)
        assertFalse(next.enabledInCode)
        assertEquals(OffReason.DISABLED_IN_CODE, next.offReason)

        // Switching it back on wakes the module again
        next.setEnabled(true)
        await { next.isActive }
    }

    @Test
    fun theRemoteSwitchGoingOffPutsTheModuleToSleep() {
        val core = FakeCore(feature = true)
        val g = gate(core)
        g.evaluate()
        await { g.isActive }
        val onScreen = MessageSession(MessageRef("iam_a", 1))
        // The organisation paused all messages (or Clikgate stopped them): the core's next config says so
        core.feature = false
        g.evaluate()
        idle()
        assertFalse(g.isActive)
        assertFalse(onScreen.alive)
        await { events.contains("off:NOT_PUBLISHED") }
    }

    @Test
    fun aManifestThatSaysOffClosesTheGateAndNoCallFollowsForAnHour() {
        val core = FakeCore(feature = true)
        val g = gate(core)
        g.evaluate()
        await { g.isActive }
        MessageThreads.onState { g.serverSaysOff() }
        await { !g.isActive }
        assertEquals(1, core.offReports.get())
        // Even if the core's config still (or again) says "on", the module stays asleep for now
        core.feature = true
        g.evaluate()
        settle()
        assertFalse(g.isActive)
        now += ActivationGate.SERVER_OFF_MS + 1
        g.evaluate()
        await { g.isActive }
    }

    @Test
    fun aPauseTakesEverythingDownButTheModuleKeepsListeningForItsEnd() {
        val core = FakeCore(feature = true)
        val g = ActivationGate(core, { StateStore(file) }, { now })
        g.addListener(object : GateListener {
            override fun onActive(mode: ActiveMode) { events.add("on") }
            override fun onDormant(reason: OffReason) { events.add("off:$reason") }
            override fun onPaused(paused: Boolean) { events.add(if (paused) "paused" else "resumed") }
        })
        // Before the module is awake a manifest can't have said anything
        g.manifestSays(false, "paused")
        assertFalse(g.isPaused)
        g.evaluate()
        await { g.isActive }
        assertTrue(g.mayShow)
        val onScreen = MessageSession(MessageRef("iam_a", 1))

        // "Pause all": what is on screen comes down at once, but the module stays awake
        MessageThreads.onState { g.manifestSays(false, "paused") }
        await { !onScreen.alive }
        assertTrue("still awake, to hear when the pause ends", g.isActive)
        assertTrue(g.isPaused)
        assertFalse(g.mayShow)
        assertEquals("the core isn't told the feature is off: it isn't", 0, core.offReports.get())
        // Hearing it again changes nothing
        MessageThreads.onState { g.manifestSays(false, "paused") }
        MessageThreads.onState { g.manifestSays(false, "stopped") }
        g.evaluate()
        settle()
        assertEquals(listOf("on", "paused"), events.toList())
        assertTrue(g.isActive)

        // The pause ends: within one manifest check messages may show again
        MessageThreads.onState { g.manifestSays(true, null) }
        await(what = "the end of the pause to be told") { events.contains("resumed") }
        assertTrue(g.mayShow)
        assertEquals(listOf("on", "paused", "resumed"), events.toList())

        // Clikgate's stop is the same to the phone
        MessageThreads.onState { g.manifestSays(false, "stopped") }
        await { g.isPaused }
        assertTrue(g.isActive)

        // "Not available to this organisation" (its plan, the rollout switch) is not a pause: the module sleeps
        MessageThreads.onState { g.manifestSays(false, "unavailable") }
        await { !g.isActive }
        assertFalse("asleep is not paused", g.isPaused)
        assertFalse(g.mayShow)
        assertEquals(1, core.offReports.get())
        await { events.contains("off:NOT_PUBLISHED") }
        // ...and so does a reason this SDK has never heard of
        now += ActivationGate.SERVER_OFF_MS + 1
        core.feature = true
        g.evaluate()
        await { g.isActive }
        assertTrue("a new start isn't paused", g.mayShow)
        MessageThreads.onState { g.manifestSays(false, "some_new_reason") }
        await { !g.isActive }
    }

    @Test
    fun whenTheCoreMakesNoCallsNeitherDoesTheModule() {
        // Opted out, consent not given, the key refused: the core hands out no request context
        val core = FakeCore(feature = true, sdkKey = null)
        val g = gate(core)
        g.evaluate()
        await { g.offReason == OffReason.CORE_SAYS_NO }
        assertFalse(g.isActive)
        val calls = core.contextCalls.get()
        repeat(5) { g.evaluate() }
        settle()
        assertEquals("no retry storm", calls, core.contextCalls.get())
        core.sdkKey = "cg_sdk_live_0123456789"
        now += ActivationGate.RETRY_MS + 1
        g.evaluate()
        await { g.isActive }
    }

    @Test
    fun liveAndTestNeverMixAStoredStateOfAnotherKeyStartsAgain() {
        val core = FakeCore(feature = true, sdkKey = "cg_sdk_test_aaaaaaaa")
        val first = gate(core)
        first.evaluate()
        await { first.isActive }
        assertFalse(events.contains("mode_changed"))
        StateStore(file).put("anything_else", "left over from test mode")

        // The same installation now runs with the live key
        core.sdkKey = "cg_sdk_live_bbbbbbbb"
        val second = gate(core)
        second.evaluate()
        await { second.isActive }
        assertEquals("live", second.current!!.mode)
        assertTrue(events.contains("mode_changed"))
        assertNull(StateStore(file).string("anything_else"))
    }

    @Test
    fun aPairedTestPhoneWakesWithNothingPublishedButALiveKeyNeverDoes() {
        val test = FakeCore(feature = false, sdkKey = "cg_sdk_test_aaaaaaaa")
        val g = gate(test)
        g.evaluate()
        settle()
        assertFalse(g.isActive)
        MessageThreads.onState { g.paired("cg_sdk_test_aaaaaaaa") }
        await { g.isActive }
        assertTrue(g.current!!.pairedOnly)
        // The manifest says "nothing published": a paired phone keeps checking for previews
        MessageThreads.onState { g.serverSaysOff() }
        settle()
        assertTrue(g.isActive)

        // The next launch of the paired phone wakes by itself
        val next = gate(test)
        next.evaluate()
        await { next.isActive }
        assertTrue(next.current!!.pairedOnly)

        // The pairing runs out
        now += ActivationGate.PAIRING_MS + 1
        next.evaluate()
        idle()
        assertFalse(next.isActive)
        await { events.contains("off:NOT_PUBLISHED") }

        // A live key is never woken by a pairing, whatever is stored
        events.clear()
        val live = FakeCore(feature = false, sdkKey = "cg_sdk_live_bbbbbbbb")
        val l = gate(live)
        MessageThreads.onState { l.paired("cg_sdk_live_bbbbbbbb") }
        l.evaluate()
        settle()
        assertFalse(l.isActive)
        assertTrue(events.isEmpty())
    }

    @Test
    fun aPairedPhoneBecomesFullyOnWhenAMessageIsPublished() {
        val core = FakeCore(feature = false, sdkKey = "cg_sdk_test_aaaaaaaa")
        val g = gate(core)
        MessageThreads.onState { g.paired("cg_sdk_test_aaaaaaaa") }
        await { g.isActive }
        core.feature = true
        g.evaluate()
        assertFalse(g.current!!.pairedOnly)
    }

    @Test
    fun theBreakerClosesTheGate() {
        val core = FakeCore(feature = true)
        val g = gate(core)
        g.evaluate()
        await { g.isActive }
        repeat(Safety.BREAKER_FAILURES) { Guard.run(GuardSite.MOUNT, MessageSession(MessageRef("iam_$it", 1)), Unit) { error("boom") } }
        g.evaluate()
        assertFalse(g.isActive)
        assertEquals(OffReason.BREAKER, g.offReason)
    }

    @Test
    fun aMessageDrawnWhenTheAppDiedIsNeverDrawnAgainAndTwoOfThemSwitchTheModuleOffForADay() {
        val reports = CopyOnWriteArrayList<Pair<String, SkipReason>>()
        Safety.setReporter(SkipReporter { ref, reason -> reports.add(ref.key to reason) })
        val core = FakeCore(feature = true)

        // Launch 1: the app dies while message A is being drawn (its note is never removed)
        val first = gate(core)
        first.evaluate()
        await { first.isActive }
        MessageThreads.onState { first.sentinel!!.arm(MessageRef("iam_a", 2)) }
        await { StateStore(file).json(CrashSentinel.K_ARMED) != null }

        // Launch 2: A is blocked on this phone and reported once; other messages still show
        Safety.resetForTests()
        Safety.setReporter(SkipReporter { ref, reason -> reports.add(ref.key to reason) })
        val second = gate(core)
        second.evaluate()
        await { second.isActive }
        assertEquals(listOf("iam_a:2" to SkipReason.PREVIOUS_CRASH), reports.toList())
        assertFalse(second.notBlocked(MessageRef("iam_a", 2)))
        assertTrue("a new version gets its chance", second.notBlocked(MessageRef("iam_a", 3)))
        assertTrue(second.notBlocked(MessageRef("iam_b", 1)))
        // ...and the app dies again, drawing B
        MessageThreads.onState { second.sentinel!!.arm(MessageRef("iam_b", 1)) }
        await { StateStore(file).json(CrashSentinel.K_ARMED) != null }

        // Launch 3: twice within a day: the module is off on this phone
        Safety.resetForTests()
        val third = gate(core)
        third.evaluate()
        await { third.offReason == OffReason.SAFE_MODE }
        assertFalse(third.isActive)
        third.evaluate()
        settle()
        assertFalse(third.isActive)

        // A day later it is back, and both messages stay blocked
        now += CrashSentinel.SAFE_MODE_MS + 1
        Safety.resetForTests()
        val later = gate(core)
        later.evaluate()
        await { later.isActive }
        assertFalse(later.notBlocked(MessageRef("iam_a", 2)))
        assertFalse(later.notBlocked(MessageRef("iam_b", 1)))
        // Not for ever: after a week a message gets another chance (it may have been the phone, not the message)
        now += CrashSentinel.LIVE_BLOCK_MS
        assertTrue(later.notBlocked(MessageRef("iam_a", 2)))
    }

    @Test
    fun withATestKeyASuspectedMessageIsBackAfterTenMinutes() {
        // Developers stop and restart the app all the time; that must not hide their message for a week
        val core = FakeCore(feature = true, sdkKey = "cg_sdk_test_aaaaaaaa")
        val first = gate(core)
        first.evaluate()
        await { first.isActive }
        MessageThreads.onState { first.sentinel!!.arm(MessageRef("iam_a", 1)) }
        await { StateStore(file).json(CrashSentinel.K_ARMED) != null }
        Safety.resetForTests()
        val second = gate(core)
        second.evaluate()
        await { second.isActive }
        assertFalse(second.notBlocked(MessageRef("iam_a", 1)))
        now += CrashSentinel.TEST_BLOCK_MS + 1
        assertTrue(second.notBlocked(MessageRef("iam_a", 1)))
        // "Clear cache" forgets it at once
        now -= CrashSentinel.TEST_BLOCK_MS
        assertFalse(second.notBlocked(MessageRef("iam_a", 1)))
        MessageThreads.onState { second.sentinel!!.forgive() }
        await { second.notBlocked(MessageRef("iam_a", 1)) }
    }

    @Test
    fun aMessageThatSettledOrLeftTheScreenLeavesNoNote() {
        val store = StateStore(file)
        val sentinel = CrashSentinel(store) { now }
        val ref = MessageRef("iam_a", 1)
        assertTrue(sentinel.arm(ref))
        assertNotNull(store.json(CrashSentinel.K_ARMED))
        sentinel.disarm(ref)
        assertNull(store.json(CrashSentinel.K_ARMED))
        assertTrue(CrashSentinel(StateStore(file)) { now }.recover().isEmpty())
        assertFalse(sentinel.safeMode())
    }

    @Test
    fun aClockSetBackCannotKeepSafeModeForEver() {
        val store = StateStore(file)
        store.put(CrashSentinel.K_SAFE_UNTIL, now + 400L * 24 * 60 * 60 * 1000)
        assertFalse(CrashSentinel(store) { now }.safeMode())
    }

    @Test
    fun aDamagedStateFileCountsAsEmpty() {
        file.parentFile!!.mkdirs()
        file.writeText("{ this is not json")
        val store = StateStore(file)
        assertNull(store.string("mode"))
        assertTrue(store.put("mode", "live"))
        assertEquals("live", StateStore(file).string("mode"))
    }

    @Test
    fun withoutAKnownAppNothingIsSavedOrWoken() {
        val core = FakeCore(feature = true)
        val g = gate(core, store = null)
        g.setEnabled(true)
        g.evaluate()
        settle()
        assertFalse(g.isActive)
    }
}
