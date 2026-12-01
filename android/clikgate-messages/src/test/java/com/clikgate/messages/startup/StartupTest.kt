package com.clikgate.messages.startup

import android.app.Activity
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.ClikgatePlaceView
import com.clikgate.messages.internal.assets.AssetStore
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MainBudget
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.StateStore
import com.clikgate.messages.testkit.FakeCore
import com.clikgate.messages.testkit.FakeSource
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.MessageTest
import com.clikgate.messages.testkit.TestComponents
import com.clikgate.messages.testkit.TestStyles
import com.clikgate.messages.testkit.runningNanos
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File

/**
 * The startup budget: the message module may add at most 20 ms to an app's start. While the organisation has
 * published nothing, starting the module does nothing but register a callback and read a few values in memory:
 * no file is made and no network call, and one thread looks once for a pairing an earlier launch may have saved.
 * The numbers measured here are written to
 * `build/reports/clikgate-messages-startup.txt`. They are the time the main thread itself ran for the module (what
 * the module costs), not the time that passed on a machine that is busy with other things.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class StartupTest : MessageTest() {
    private val source = FakeSource()

    /** What an app does at startup: attach the module, then show a first screen that has a place in it. */
    private fun startApp(core: FakeCore): Pair<Long, ClikgatePlaceView> {
        MessagesRuntime.core = core
        TestComponents.registerAll(MessagesRuntime.components)
        MessagesRuntime.styles = TestStyles
        MessagesRuntime.source = source
        MainBudget.reset()
        val start = runningNanos()
        ClikgateMessages.setSigningKeys(com.clikgate.messages.testkit.TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
        val attachNanos = runningNanos() - start
        val controller = Robolectric.buildActivity(Activity::class.java)
        val activity = controller.get()
        val column = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        val placeStart = runningNanos()
        val place = ClikgatePlaceView(activity)
        place.placeKey = "home_top"
        val placeNanos = runningNanos() - placeStart
        column.addView(place, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        activity.setContentView(column)
        controller.setup()
        idle()
        return (attachNanos + placeNanos) to place
    }

    /** Writes the measured lines to the report, in place of the same lines of an earlier run. */
    private fun report(lines: List<String>) {
        val dir = File(System.getProperty("user.dir"), "build/reports")
        dir.mkdirs()
        val file = File(dir, "clikgate-messages-startup.txt")
        val kinds = lines.map { it.substringBefore(' ') }
        val kept = if (file.exists()) file.readLines().filter { it.isNotBlank() && it.substringBefore(' ') !in kinds } else emptyList()
        file.writeText((kept + lines).joinToString("\n") + "\n")
    }

    /**
     * Nothing was written, called or drawn, and nothing was read but one look, off the main thread, for a pairing
     * an earlier launch may have saved (a phone that never had one has no file to read).
     */
    private fun assertNothingStirred(core: FakeCore, place: ClikgatePlaceView) {
        assertTrue("at most the one thread of that look: ${MessageThreads.threadsStarted}", MessageThreads.threadsStarted <= 1)
        assertTrue("no thread for work or for the network", Thread.getAllStackTraces().keys.none { it.name.startsWith("clikgate-msg-") && !it.name.matches(Regex("clikgate-msg-\\d+")) })
        assertFalse("no state file", File(app.noBackupFilesDir, StateStore.FILE_NAME).exists())
        assertFalse("no image folder", File(app.cacheDir, AssetStore.DIR_NAME).exists())
        assertFalse(File(app.noBackupFilesDir, "clikgate_messages").exists())
        assertEquals("the message source was never asked", 0, source.calls.get())
        assertTrue("the core was asked for its context at most once (a memory read)", core.contextCalls.get() <= 1)
        assertEquals(View.GONE, place.visibility)
        assertFalse(MessagesRuntime.active)
    }

    @Test
    fun withNothingPublishedStartupIsACallbackRegistrationAndNothingElse() {
        // The first start in a process also loads the module's classes (here the test runner rewrites them too)
        val first = FakeCore(feature = false)
        val (cold, firstPlace) = startApp(first)
        settle(200)
        assertNothingStirred(first, firstPlace)
        val coldMs = (cold + MainBudget.totalNanos) / 1_000_000.0
        assertTrue("the first start took $coldMs ms", coldMs < FIRST_IN_PROCESS_MS)

        // The same start with the classes loaded: what the module's own work costs
        resetModule()
        val core = FakeCore(feature = false)
        val (direct, place) = startApp(core)
        settle(200)
        assertNothingStirred(core, place)
        val warmMs = (direct + MainBudget.totalNanos) / 1_000_000.0
        report(listOf(
            "dormant (nothing published): ${"%.2f".format(warmMs)} ms on the main thread, one look for a saved pairing off it, 0 files, 0 network calls" +
                " (first start in the process, classes not yet loaded: ${"%.2f".format(coldMs)} ms)",
        ))
        assertTrue("startup took $warmMs ms on the main thread", warmMs < STARTUP_BUDGET_MS / 4)
    }

    @Test
    fun withAMessageWaitingStartupItselfStaysCheapAndTheMessageIsBuiltInShortSlices() {
        val card = message(container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")))
        source.show(card)
        animations(false)
        val (cold, first) = startApp(FakeCore(feature = true))
        await(what = "the message") { first.childCount == 1 }
        idle()
        val coldMs = (cold + MainBudget.totalNanos) / 1_000_000.0
        val coldWorstMs = MainBudget.worstNanos / 1_000_000.0
        assertTrue("its threads: ${MessageThreads.threadsStarted}", MessageThreads.threadsStarted in 1..4)
        assertTrue("no single call held the main thread long: $coldWorstMs ms", coldWorstMs < MainBudget.HARD_MS / 2)

        // The same start again with the classes loaded. Whatever else the machine is doing can only add to a
        // measurement, never take from it, so the module's own cost is the least of a few starts.
        var directMs = Double.MAX_VALUE
        var warmMs = Double.MAX_VALUE
        var warmWorstMs = Double.MAX_VALUE
        repeat(WARM_STARTS) {
            resetModule()
            source.show(card)
            animations(false)
            val (direct, place) = startApp(FakeCore(feature = true))
            await(what = "the message again") { place.childCount == 1 }
            idle()
            // What the app's own startup waits for: attaching the module and creating the place
            directMs = minOf(directMs, direct / 1_000_000.0)
            // Everything else happened off the main thread, except building the views, which is done between frames
            val total = (direct + MainBudget.totalNanos) / 1_000_000.0
            if (total < warmMs) {
                warmMs = total
                warmWorstMs = MainBudget.worstNanos / 1_000_000.0
            }
        }
        report(listOf(
            "active (a message shown on the first screen): attach + first place ${"%.2f".format(directMs)} ms; with building the message's views " +
                "between frames ${"%.2f".format(warmMs)} ms in all on the main thread, longest single call ${"%.2f".format(warmWorstMs)} ms" +
                " (first time in the process: ${"%.2f".format(coldMs)} ms in all, longest single call ${"%.2f".format(coldWorstMs)} ms)",
        ))
        assertTrue("attach and the first place took $directMs ms", directMs < STARTUP_BUDGET_MS / 4)
        assertTrue("showing a message took $warmMs ms of main-thread time", warmMs < STARTUP_BUDGET_MS)
    }

    private companion object {
        const val STARTUP_BUDGET_MS = 20.0
        const val WARM_STARTS = 5
        /** The first start in the test process: the runner loads and rewrites every class on the way. */
        const val FIRST_IN_PROCESS_MS = 150.0
    }
}
