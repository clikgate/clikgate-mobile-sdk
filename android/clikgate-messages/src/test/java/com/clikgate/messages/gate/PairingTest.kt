package com.clikgate.messages.gate

import android.app.Activity
import android.content.DialogInterface
import android.content.pm.ApplicationInfo
import android.view.ViewGroup
import android.widget.EditText
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.ClikgatePairingListener
import com.clikgate.messages.internal.assets.AssetStore
import com.clikgate.messages.internal.assets.HttpAssetFetcher
import com.clikgate.messages.internal.assets.MessageHttp
import com.clikgate.messages.internal.gate.ActivationGate
import com.clikgate.messages.internal.gate.Pairing
import com.clikgate.messages.internal.gate.PairingEntry
import com.clikgate.messages.internal.safety.StateStore
import com.clikgate.messages.testkit.FakeCore
import com.clikgate.messages.testkit.MessageTest
import java.io.ByteArrayInputStream
import java.io.File
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.shadows.ShadowAlertDialog

@RunWith(RobolectricTestRunner::class)
internal class PairingTest : MessageTest() {
    private val server = MockWebServer()

    @Before
    fun startServer() = server.start()

    @After
    fun stopServer() = server.shutdown()

    private fun core(key: String?) = FakeCore(feature = false, sdkKey = key, apiBaseUrl = server.url("/").toString().trimEnd('/'))

    private fun gate(core: FakeCore) = ActivationGate(core, { StateStore(File(app.noBackupFilesDir, "pairing/state.json")) })

    @Test
    fun theCodeIsWhatFollowsThePrefix() {
        assertEquals("AB12CD", Pairing.codeFrom("clikgate-pair:AB12CD"))
        assertEquals("AB12CD", Pairing.codeFrom("  clikgate-pair:ab12cd\n"))
        assertEquals("AB12CD34", Pairing.codeFrom("ab12cd34"))
        for (bad in listOf(null, "", "clikgate-pair:", "clikgate-pair:abc", "clikgate-pair:AB12CD/../x", "https://evil.example/?clikgate-pair:AB12CD",
            "clikgate-pair:AB 12CD", "A".repeat(13), "clikgate-pair:AB12CD&x=1")) {
            assertNull("$bad", Pairing.codeFrom(bad))
        }
    }

    @Test
    fun aTestKeyPairsAndThePhoneWakesForPreviews() {
        server.enqueue(MockResponse().setBody("""{"object":"inapp_test_device","paired":true,"device_id":"idv_1"}"""))
        val core = core("cg_sdk_test_0123456789")
        val gate = gate(core)
        val result = AtomicReference<Boolean>()
        Pairing.pair("clikgate-pair:ab12cd", MessageHttp(core), gate) { result.set(it) }
        await(what = "the pairing answer") { result.get() != null }
        assertTrue(result.get())
        val request = server.takeRequest(5, TimeUnit.SECONDS)!!
        assertEquals("POST", request.method)
        assertEquals("/v1/sdk/inapp/pair", request.path)
        assertEquals("""{"code":"AB12CD"}""", request.body.readUtf8())
        assertEquals("cg_sdk_test_0123456789", request.getHeader("Clikgate-SDK-Key"))
        await(what = "the module to wake") { gate.isActive }
        assertTrue(gate.current!!.pairedOnly)
    }

    /** A debuggable build of the app, with a screen in front. */
    private fun screen(debuggable: Boolean): Activity {
        val flags = app.applicationInfo.flags
        app.applicationInfo.flags = if (debuggable) flags or ApplicationInfo.FLAG_DEBUGGABLE else flags and ApplicationInfo.FLAG_DEBUGGABLE.inv()
        return Robolectric.buildActivity(Activity::class.java).setup().get()
    }

    @Test
    fun thePairingScreenTakesACodeAndPairsInADebuggableBuild() {
        server.enqueue(MockResponse().setBody("""{"object":"inapp_test_device","paired":true,"device_id":"idv_1"}"""))
        val core = core("cg_sdk_test_0123456789")
        val gate = gate(core)
        val activity = screen(debuggable = true)
        val result = AtomicReference<Boolean>()
        assertTrue(PairingEntry.show(activity, MessageHttp(core), gate) { result.set(it) })
        idle()
        val dialog = ShadowAlertDialog.getLatestAlertDialog()
        assertTrue(dialog.isShowing)
        // One text field: the code as typed, or the whole text of the QR code
        val field = dialog.findViewById<ViewGroup>(android.R.id.content).let { root -> find(root) }!!
        field.setText("clikgate-pair:ab12cd")
        dialog.getButton(DialogInterface.BUTTON_POSITIVE).performClick()
        await(what = "the pairing answer") { result.get() != null }
        assertTrue(result.get())
        assertEquals("""{"code":"AB12CD"}""", server.takeRequest(5, TimeUnit.SECONDS)!!.body.readUtf8())
        await(what = "the module to wake") { gate.isActive }
        assertEquals("what can be typed is short", PairingEntry.MAX_LENGTH, 64)
    }

    private fun find(group: ViewGroup): EditText? {
        for (i in 0 until group.childCount) {
            val child = group.getChildAt(i)
            if (child is EditText) return child
            if (child is ViewGroup) find(child)?.let { return it }
        }
        return null
    }

    @Test
    fun thePairingScreenNeverAppearsInABuildThatIsNotDebuggable() {
        val core = core("cg_sdk_test_0123456789")
        val activity = screen(debuggable = false)
        val before = ShadowAlertDialog.getLatestAlertDialog()
        var answered = false
        assertFalse(PairingEntry.show(activity, MessageHttp(core), gate(core)) { answered = true })
        idle()
        assertTrue("no dialog", ShadowAlertDialog.getLatestAlertDialog() === before)
        assertFalse(answered)
        assertEquals("nothing was sent", 0, server.requestCount)
        // Nor through the public call, nor before the module is attached
        assertFalse(ClikgateMessages.showPairingScreen(activity, ClikgatePairingListener { answered = true }))
        assertFalse(answered)
    }

    @Test
    fun aPairingScreenThatIsClosedOrGivenNoCodeAnswersNoAndSendsNothing() {
        val core = core("cg_sdk_test_0123456789")
        val activity = screen(debuggable = true)
        val answers = ArrayList<Boolean>()
        assertTrue(PairingEntry.show(activity, MessageHttp(core), gate(core)) { answers.add(it) })
        idle()
        val cancelled = ShadowAlertDialog.getLatestAlertDialog()
        cancelled.getButton(DialogInterface.BUTTON_NEGATIVE).performClick()
        idle()
        assertEquals(listOf(false), answers)
        // Something that isn't a code
        assertTrue(PairingEntry.show(activity, MessageHttp(core), gate(core)) { answers.add(it) })
        idle()
        val wrong = ShadowAlertDialog.getLatestAlertDialog()
        find(wrong.findViewById(android.R.id.content))!!.setText("not a code!")
        wrong.getButton(DialogInterface.BUTTON_POSITIVE).performClick()
        idle()
        assertEquals(listOf(false, false), answers)
        settle()
        assertEquals("nothing was sent", 0, server.requestCount)
        // A screen that is closing gets no dialog
        activity.finish()
        assertFalse(PairingEntry.show(activity, MessageHttp(core), gate(core)) { answers.add(it) })
        assertEquals(2, answers.size)
    }

    @Test
    fun aLiveKeySendsNothingAndNeverPairs() {
        val core = core("cg_sdk_live_0123456789")
        val gate = gate(core)
        val result = AtomicReference<Boolean>()
        Pairing.pair("AB12CD", MessageHttp(core), gate) { result.set(it) }
        await { result.get() != null }
        assertFalse(result.get())
        settle()
        assertEquals("no request left the phone", 0, server.requestCount)
        assertFalse(gate.isActive)
    }

    @Test
    fun aRefusedCodeOrNoAnswerDoesNotPair() {
        val core = core("cg_sdk_test_0123456789")
        val gate = gate(core)
        for (response in listOf(
            MockResponse().setResponseCode(404).setBody("""{"error":{"code":"not_found"}}"""),
            MockResponse().setBody("""{"paired":false}"""),
            MockResponse().setBody("not json"),
            MockResponse().setResponseCode(302).setHeader("Location", "https://evil.example/pair"),
        )) {
            server.enqueue(response)
            val result = AtomicReference<Boolean>()
            Pairing.pair("AB12CD", MessageHttp(core), gate) { result.set(it) }
            await { result.get() != null }
            assertFalse(result.get())
        }
        // Not a code at all: nothing is sent
        val before = server.requestCount
        val result = AtomicReference<Boolean>()
        Pairing.pair("clikgate-pair:!!", MessageHttp(core), gate) { result.set(it) }
        await { result.get() != null }
        assertEquals(before, server.requestCount)
        // When the core makes no calls (opted out), neither does pairing
        val silent = core(null)
        Pairing.pair("AB12CD", MessageHttp(silent), gate(silent)) { result.set(it) }
        settle()
        assertEquals(before, server.requestCount)
        assertFalse(gate.isActive)
    }

    @Test
    fun theModulesCallsCarryTheCoresHeadersFollowNoRedirectAndStayOnTheSdkApi() {
        val core = core("cg_sdk_test_0123456789")
        val http = MessageHttp(core)
        server.enqueue(MockResponse().setBody("{}").setHeader("ETag", "\"abc\"").setHeader("Clikgate-Signature", "keyid=\"im1\", sig=\"x\""))
        val result = AtomicReference<MessageHttp.Answer?>()
        val t = Thread { result.set(http.call("GET", "/v1/sdk/inapp/manifest?app_version=1.2", null, mapOf("Clikgate-App-Language" to "yo"), 1024)) }
        t.start()
        await { !t.isAlive }
        assertEquals(200, result.get()!!.status)
        assertEquals("\"abc\"", result.get()!!.etag)
        assertEquals("keyid=\"im1\", sig=\"x\"", result.get()!!.signature)
        val request = server.takeRequest(5, TimeUnit.SECONDS)!!
        assertEquals("11111111-2222-3333-4444-555555555555", request.getHeader("Clikgate-Installation-Id"))
        assertEquals("yo", request.getHeader("Clikgate-App-Language"))
        assertFalse("the language isn't in the address", request.path!!.contains("yo"))

        // Any other path is refused before a connection is opened; too large an answer is dropped
        val refused = Thread { result.set(http.call("GET", "/v1/sdk/install", null, emptyMap(), 1024)) }
        refused.start()
        await { !refused.isAlive }
        assertNull(result.get())
        server.enqueue(MockResponse().setBody("x".repeat(5000)))
        val large = Thread { result.set(http.call("GET", "/v1/sdk/inapp/manifest", null, emptyMap(), 1024)) }
        large.start()
        await { !large.isAlive }
        assertNull(result.get())

        // An image comes from the SDK API by its checksum, whole or not at all
        val bytes = ByteArray(2000) { it.toByte() }
        val sha = AssetStore.hash(ByteArrayInputStream(bytes), null)!!
        val store = AssetStore(File(app.cacheDir, "pairing-assets"), { 1L shl 40 })
        server.enqueue(MockResponse().setBody(okio.Buffer().write(bytes)))
        val stored = AtomicReference<AssetStore.Ingest?>()
        val fetch = Thread { stored.set(HttpAssetFetcher(http).fetch(sha) { input -> store.ingest(sha, bytes.size.toLong(), input) }) }
        fetch.start()
        await { !fetch.isAlive }
        assertEquals(AssetStore.Ingest.STORED, stored.get())
        assertEquals("/v1/sdk/inapp/assets/$sha", server.takeRequest(5, TimeUnit.SECONDS)!!.let { server.takeRequest(5, TimeUnit.SECONDS)!!.path })
        server.enqueue(MockResponse().setResponseCode(404))
        val missing = Thread { stored.set(HttpAssetFetcher(http).fetch(sha) { input -> store.ingest(sha, bytes.size.toLong(), input) }) }
        missing.start()
        await { !missing.isAlive }
        assertNull(stored.get())
    }
}
