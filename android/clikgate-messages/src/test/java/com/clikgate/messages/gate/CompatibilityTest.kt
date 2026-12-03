package com.clikgate.messages.gate

import com.clikgate.ClikgateRequestContext
import com.clikgate.messages.internal.gate.ActivationGate
import com.clikgate.messages.internal.gate.ActiveMode
import com.clikgate.messages.internal.gate.Compatibility
import com.clikgate.messages.internal.gate.GateListener
import com.clikgate.messages.internal.gate.OffReason
import com.clikgate.messages.internal.safety.MessageThreads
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
import org.robolectric.shadows.ShadowLog

/**
 * Clikgate Engage and the Clikgate SDK have their own versions. With a Clikgate SDK outside the range an Engage
 * release works with, Engage doesn't start: one line in the log, nothing else, and never a crash.
 */
@RunWith(RobolectricTestRunner::class)
internal class CompatibilityTest : MessageTest() {
    private val events = CopyOnWriteArrayList<String>()
    private val told = CopyOnWriteArrayList<String?>()
    private val file: File get() = File(app.noBackupFilesDir, "compat-test/state.json")

    private fun gate(core: FakeCore): ActivationGate =
        ActivationGate(core, { StateStore(file) }).also { g ->
            g.addListener(object : GateListener {
                override fun onActive(mode: ActiveMode) { events.add("on") }
                override fun onDormant(reason: OffReason) { events.add("off:$reason") }
            })
            g.onSdkTooOld = { told.add(it) }
        }

    /** What the add-on wrote to the log (warnings and worse), whoever looks. */
    private fun lines(): List<String> = ShadowLog.getLogsForTag("ClikgateMessages").filter { it.type >= android.util.Log.WARN }.map { it.msg }

    private fun ctx(version: String, native: String? = null) =
        ClikgateRequestContext("11111111-2222-3333-4444-555555555555", "cg_sdk_live_0123456789", "production", "https://sdk.clikgate.com", null, null, version, native)

    @Test
    fun theAddOnSaysWhichClikgateSdkVersionsItWorksWith() {
        // From the one it is built against, up to and not including the next line of versions
        assertTrue(Regex("""\d+\.\d+\.\d+""").matches(Compatibility.ENGAGE))
        assertTrue(Regex("""\d+\.\d+\.\d+""").matches(Compatibility.SDK_MIN))
        assertTrue(Compatibility.before(Compatibility.SDK_MIN, Compatibility.SDK_BELOW))
        assertNull(Compatibility.problem(Compatibility.SDK_MIN))
        assertNotNull(Compatibility.problem(Compatibility.SDK_BELOW))
        // A version that can't be told is no reason to refuse
        assertNull(Compatibility.problem(null))
    }

    @Test
    fun versionsAreComparedNumberByNumber() {
        assertTrue(Compatibility.before("2.1.8", "2.1.9"))
        assertTrue(Compatibility.before("2.1.8", "2.2"))
        assertTrue(Compatibility.before("2.9.0", "2.10.0"))
        assertTrue(Compatibility.before("2.1.8", "3.0.0"))
        assertTrue(Compatibility.before("2.1", "2.1.1"))
        assertFalse(Compatibility.before("2.1.8", "2.1.8"))
        assertFalse("3.2 and 3.2.0 are the same", Compatibility.before("3.2", "3.2.0") || Compatibility.before("3.2.0", "3.2"))
        assertFalse("a pre-release reads as its release", Compatibility.before("3.0.0-beta.1", "3.0.0"))
        assertFalse(Compatibility.before("10.0.0", "9.9.9"))
        // What isn't a version comes before nothing and after nothing
        for (odd in listOf("", "test", "2..1", ".2", "2.", "v2.1", "2.1.8.1.1", "1234567.0")) {
            assertFalse(odd, Compatibility.before(odd, "9.0.0"))
            assertFalse(odd, Compatibility.before("0.0.1", odd))
        }
    }

    @Test
    fun theClikgateSdksVersionIsReadFromWhatItsCallsCarry() {
        assertEquals("2.1.8", Compatibility.sdkOf(ctx("android/2.1.8")))
        // Under a Flutter or React Native package the first is the package's version: the native SDK's is the other
        assertEquals("2.1.8", Compatibility.sdkOf(ctx("flutter/9.9.9", native = "android/2.1.8")))
        assertEquals("3.0.0-beta.1", Compatibility.sdkOf(ctx("android/3.0.0-beta.1")))
        assertNull(Compatibility.sdkOf(ctx("android/test")))
        assertNull(Compatibility.sdkOf(ctx("android/")))
        assertNull(Compatibility.sdkOf(ctx("android/2.1.8\"x")))
        assertNull(Compatibility.sdkOf(ctx("android/2.1.8-" + "a".repeat(40))))
    }

    @Test
    fun withAClikgateSdkItWorksWithTheAddOnStartsAndRemembersTheVersion() {
        val core = FakeCore(feature = true, sdkVersion = "android/" + Compatibility.SDK_MIN)
        val g = gate(core)
        g.evaluate()
        await(what = "the gate to open") { g.isActive }
        assertEquals(Compatibility.SDK_MIN, g.sdkVersion)
        assertTrue(lines().isEmpty())
        assertTrue(told.isEmpty())
    }

    @Test
    fun withAnOlderClikgateSdkItDoesNotStartAndSaysSoOnce() {
        val core = FakeCore(feature = true, sdkVersion = "android/1.9.0")
        val g = gate(core)
        g.evaluate()
        await(what = "the refusal") { g.offReason == OffReason.SDK_VERSION }
        settle()
        assertFalse(g.isActive)
        assertEquals(
            listOf("Clikgate Engage ${Compatibility.ENGAGE} needs Clikgate SDK ${Compatibility.SDK_MIN} or later; this app has 1.9.0. In-app messages are off."),
            lines(),
        )
        assertEquals("whoever listens is told the version, once", listOf<String?>("1.9.0"), told.toList())
        // However often the app touches the module after that: nothing more is asked, said or started
        val calls = core.contextCalls.get()
        repeat(5) { g.evaluate() }
        settle()
        assertFalse(g.isActive)
        assertEquals(1, lines().size)
        assertEquals(1, told.size)
        assertEquals(calls, core.contextCalls.get())
        assertTrue("nobody was told the module is on, so nobody is told it is off", events.isEmpty())
    }

    @Test
    fun underAWrapperTheNativeSdksVersionIsTheOneThatCounts() {
        val old = FakeCore(feature = true, sdkVersion = "flutter/9.9.9", nativeSdkVersion = "android/1.9.0")
        val g = gate(old)
        g.evaluate()
        await(what = "the refusal") { g.offReason == OffReason.SDK_VERSION }
        assertFalse(g.isActive)
        resetModule()
        val fine = FakeCore(feature = true, sdkVersion = "flutter/0.0.1", nativeSdkVersion = "android/" + Compatibility.SDK_MIN)
        val g2 = gate(fine)
        g2.evaluate()
        await(what = "the gate to open") { g2.isActive }
    }

    @Test
    fun withAClikgateSdkOfALaterLineItDoesNotStartEither() {
        val core = FakeCore(feature = true, sdkVersion = "android/" + Compatibility.SDK_BELOW)
        val g = gate(core)
        g.evaluate()
        await(what = "the refusal") { g.offReason == OffReason.SDK_VERSION }
        settle()
        assertFalse(g.isActive)
        assertEquals(
            listOf(
                "Clikgate Engage ${Compatibility.ENGAGE} works with Clikgate SDK versions before ${Compatibility.SDK_BELOW}; " +
                    "this app has ${Compatibility.SDK_BELOW}. Update Clikgate Engage. In-app messages are off.",
            ),
            lines(),
        )
        assertTrue("that isn't an SDK that is too old", told.isEmpty())
    }

    @Test
    fun aClikgateSdkTooOldToBeAskedAnythingIsRefusedTheSameWayAndNothingEscapes() {
        val core = FakeCore(feature = true)
        core.tooOldToAsk = true
        val g = gate(core)
        // The app's own call into the module: nothing is thrown at it
        repeat(3) { g.evaluate() }
        settle()
        assertFalse(g.isActive)
        assertEquals(OffReason.SDK_VERSION, g.offReason)
        assertEquals(listOf("Clikgate Engage ${Compatibility.ENGAGE} needs Clikgate SDK ${Compatibility.SDK_MIN} or later. In-app messages are off."), lines())
        assertEquals("no version to tell", listOf<String?>(null), told.toList())
        assertEquals("no thread was started for it", 0, MessageThreads.threadsStarted)
    }

    @Test
    fun whileNothingIsPublishedNothingIsCheckedSaidOrSent() {
        val core = FakeCore(feature = false, sdkVersion = "android/1.9.0")
        val g = gate(core)
        repeat(3) { g.evaluate() }
        settle()
        assertEquals(OffReason.NOT_PUBLISHED, g.offReason)
        assertTrue(lines().isEmpty())
        assertTrue(told.isEmpty())
        // The one look for a saved pairing is all that happens, and it checks no version
        assertTrue("threads: ${MessageThreads.threadsStarted}", MessageThreads.threadsStarted <= 1)
        assertFalse(file.exists())
    }
}
