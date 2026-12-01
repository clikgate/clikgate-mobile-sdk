package com.clikgate.messages.gate

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.ApplicationInfo
import android.os.Looper
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.testkit.FakeCore
import com.clikgate.messages.testkit.MessageTest
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * The pairing calls an app makes: a test SDK key pairs in any kind of build, the clipboard helper exists in
 * debuggable builds only and never reads the clipboard anywhere else, and every answer comes on the main thread.
 */
@RunWith(RobolectricTestRunner::class)
internal class PairingHelpersTest : MessageTest() {
    private val server = MockWebServer()
    private var flags = 0

    @Before
    fun startServer() {
        server.start()
        flags = app.applicationInfo.flags
        MessagesRuntime.core = FakeCore(feature = false, sdkKey = "cg_sdk_test_0123456789", apiBaseUrl = server.url("/").toString().trimEnd('/'))
        // The app as it is set up for messages: its organisation's keys, and the module attached
        ClikgateMessages.setSigningKeys(com.clikgate.messages.testkit.TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
    }

    /** What the API answers a phone whose code it took. */
    private val taken = """{"object":"inapp_test_device","paired":false,"status":"waiting_for_confirmation","device_id":"itd_1"}"""

    @After
    fun stopServer() {
        app.applicationInfo.flags = flags
        server.shutdown()
    }

    private fun debuggable(yes: Boolean) {
        app.applicationInfo.flags = if (yes) flags or ApplicationInfo.FLAG_DEBUGGABLE else flags and ApplicationInfo.FLAG_DEBUGGABLE.inv()
    }

    /** The app's context, counting how often the clipboard is asked for. */
    private fun watched(asked: AtomicInteger): Context = object : ContextWrapper(app) {
        override fun getSystemService(name: String): Any? {
            if (name == Context.CLIPBOARD_SERVICE) asked.incrementAndGet()
            return super.getSystemService(name)
        }
    }

    private fun copy(text: String) {
        (app.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager).setPrimaryClip(ClipData.newPlainText("code", text))
    }

    @Test
    fun aTestKeyPairsInABuildThatIsNotDebuggable() {
        debuggable(false)
        server.enqueue(MockResponse().setBody(taken))
        val answer = AtomicReference<Boolean>()
        ClikgateMessages.pair("clikgate-pair:ab12cd") { answer.set(it) }
        await(what = "the pairing answer") { answer.get() != null }
        assertTrue("a QA build with a test key can be paired", answer.get())
        val sent = org.json.JSONObject(server.takeRequest().body.readUtf8())
        assertEquals("AB12CD", sent.getString("code"))
        assertEquals("the phone keeps the preview ID it sent", sent.getString("preview_id"), MessagesRuntime.gate.previewId)
    }

    @Test
    fun theAppFromTheStorePairsWithItsLiveKeyThroughThePublicCall() {
        debuggable(false)
        MessagesRuntime.core = FakeCore(feature = false, sdkKey = "cg_sdk_live_0123456789", apiBaseUrl = server.url("/").toString().trimEnd('/'))
        server.enqueue(MockResponse().setBody(taken))
        val answer = AtomicReference<Boolean>()
        ClikgateMessages.pair("clikgate-pair:ab12cd") { answer.set(it) }
        await(what = "the pairing answer") { answer.get() != null }
        assertTrue(answer.get())
        assertEquals("cg_sdk_live_0123456789", server.takeRequest().getHeader("Clikgate-SDK-Key"))
        assertTrue(MessagesRuntime.gate.isPaired)
        await(what = "the module to wake for previews") { MessagesRuntime.active }
        assertEquals("live", MessagesRuntime.gate.current!!.mode)
    }

    @Test
    fun beforeTheModuleIsAttachedNoCodeIsSent() {
        MessagesRuntime.resetForTests()
        MessagesRuntime.core = FakeCore(feature = false, sdkKey = "cg_sdk_test_0123456789", apiBaseUrl = server.url("/").toString().trimEnd('/'))
        val answer = AtomicReference<Boolean>()
        ClikgateMessages.pair("clikgate-pair:ab12cd") { answer.set(it) }
        await(what = "the answer") { answer.get() != null }
        assertFalse(answer.get())
        settle()
        assertEquals("the code wasn't spent", 0, server.requestCount)
    }

    @Test
    fun everyAnswerComesOnTheMainThreadARefusedCodesToo() {
        val onMain = AtomicReference<Boolean>()
        val result = AtomicReference<Boolean>()
        val caller = Thread {
            ClikgateMessages.pair("not a code!") { ok ->
                onMain.set(Looper.myLooper() == Looper.getMainLooper())
                result.set(ok)
            }
        }
        caller.start()
        await(what = "the answer") { result.get() != null }
        assertFalse(result.get())
        assertTrue("answered on the main thread, not on the thread that called", onMain.get())
        assertEquals("nothing was sent", 0, server.requestCount)
    }

    @Test
    fun theClipboardIsNeverReadInABuildThatIsNotDebuggable() {
        debuggable(false)
        copy("clikgate-pair:AB12CD")
        val asked = AtomicInteger()
        val answer = AtomicReference<Boolean>()
        ClikgateMessages.pairFromClipboard(watched(asked)) { answer.set(it) }
        await(what = "the answer") { answer.get() != null }
        assertFalse(answer.get())
        assertEquals("the clipboard wasn't touched", 0, asked.get())
        settle()
        assertEquals("and nothing was sent", 0, server.requestCount)
    }

    @Test
    fun inADebuggableBuildTheCodeOnTheClipboardPairs() {
        debuggable(true)
        copy("clikgate-pair:AB12CD")
        server.enqueue(MockResponse().setBody(taken))
        val asked = AtomicInteger()
        val answer = AtomicReference<Boolean>()
        ClikgateMessages.pairFromClipboard(watched(asked)) { answer.set(it) }
        await(what = "the answer") { answer.get() != null }
        assertTrue(answer.get())
        assertEquals(1, asked.get())
        // Nothing on the clipboard that is a code: answered false, nothing sent
        copy("hello")
        val none = AtomicReference<Boolean>()
        ClikgateMessages.pairFromClipboard(app) { none.set(it) }
        await(what = "the answer") { none.get() != null }
        assertFalse(none.get())
        assertEquals(1, server.requestCount)
    }
}
