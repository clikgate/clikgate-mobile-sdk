package com.clikgate.messages.features

import android.view.View
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MainBudget
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FakeCore
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.runningNanos
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * The startup budget with the whole module wired in (real components, styles, manifest handling, rules, events):
 * at most 20 ms of main-thread time. Nothing published still means nothing started, read, written or called.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class FullStartupTest : FeatureTest() {
    private fun report(line: String) {
        val dir = File(System.getProperty("user.dir"), "build/reports")
        dir.mkdirs()
        val file = File(dir, "clikgate-messages-startup.txt")
        val key = line.substringBefore(' ')
        val kept = if (file.exists()) file.readLines().filter { it.isNotBlank() && it.substringBefore(' ') != key } else emptyList()
        file.writeText((kept + line).joinToString("\n") + "\n")
    }

    /** Attach and a first screen with a place; returns the main-thread time of the app's own startup calls. */
    private fun launch(feature: Boolean): Long {
        core = FakeCore(feature = feature, apiBaseUrl = backend.url)
        MessagesRuntime.core = core
        animations(false)
        MainBudget.reset()
        val start = runningNanos()
        ClikgateMessages.setSigningKeys(com.clikgate.messages.testkit.TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
        val attach = runningNanos() - start
        screen()
        return attach
    }

    private fun again() {
        closeScreen()
        resetModule()
        Messages.resetForTests()
        Messages.wireForTests = true
        org.robolectric.shadows.ShadowStatFs.registerStats(app.cacheDir, 100_000, 100_000, 100_000)
    }

    @Test
    fun withNothingPublishedTheWholeModuleStillDoesNothing() {
        launchCheck()
        launch(feature = false)
        settle(300)
        // Nothing but the one look, off the main thread, for a pairing saved by an earlier launch, and the launch's
        // one small check (on the network thread) of whether anything is published
        assertTrue("threads: ${MessageThreads.threadsStarted}", MessageThreads.threadsStarted <= 2)
        assertFalse(File(app.noBackupFilesDir, "clikgate_messages").exists())
        assertEquals(0, backend.manifestCalls.get())
        assertEquals("the one check of the launch, nothing else", listOf("/v1/sdk/inapp/version"), backend.calls.map { it.first })
        assertEquals(View.GONE, place.visibility)
        // Screens reported while dormant are only remembered
        ClikgateMessages.setScreen("home")
        settle(100)
        assertTrue("threads: ${MessageThreads.threadsStarted}", MessageThreads.threadsStarted <= 2)
        assertEquals(1, backend.calls.size)
    }

    @Test
    fun aMessageOnTheFirstScreenCostsTheMainThreadLittle() {
        backend.publish(entry(id(1), "inline_card", Layouts.card("match_app"), "home_top"))
        // The first launch in the process loads every class; then the least of a few launches is what the module costs
        launch(feature = true)
        awaitMessage()
        var direct = Double.MAX_VALUE
        var total = Double.MAX_VALUE
        var worst = 0.0
        repeat(4) {
            again()
            backend.publish(entry(id(1), "inline_card", Layouts.card("match_app"), "home_top"))
            val attach = launch(feature = true)
            awaitMessage()
            idle()
            val all = (attach + MainBudget.totalNanos) / 1_000_000.0
            if (all < total) {
                total = all
                direct = attach / 1_000_000.0
                worst = MainBudget.worstNanos / 1_000_000.0
            }
        }
        report(
            "full (the whole module: manifest, rules, real components): attach ${"%.2f".format(direct)} ms; with the message built " +
                "between frames ${"%.2f".format(total)} ms in all on the main thread, longest single call ${"%.2f".format(worst)} ms",
        )
        assertTrue("attach took $direct ms", direct < 5.0)
        assertTrue("showing the first message took $total ms of main-thread time", total < 20.0)
        assertTrue(Safety.liveSessions().isNotEmpty())
    }
}
