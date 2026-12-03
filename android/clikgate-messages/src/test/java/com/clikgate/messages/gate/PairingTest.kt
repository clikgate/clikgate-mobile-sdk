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
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.StateStore
import com.clikgate.messages.testkit.FakeCore
import com.clikgate.messages.testkit.MessageTest
import java.io.ByteArrayInputStream
import java.io.File
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.json.JSONObject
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

    private val stateFile: File get() = File(app.noBackupFilesDir, "pairing/state.json")

    private fun gate(core: FakeCore) = ActivationGate(core, { StateStore(stateFile) })

    /** What the API answers a phone whose code it took: the phone waits to be confirmed in the dashboard. */
    private fun taken() = MockResponse().setBody(
        """{"object":"inapp_test_device","paired":false,"status":"waiting_for_confirmation","device_id":"itd_1"}""",
    )

    private val madeByThePhone = Regex("^pvw_[a-z2-7]{32}$")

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
        server.enqueue(taken())
        val core = core("cg_sdk_test_0123456789")
        val gate = gate(core)
        val result = AtomicReference<Boolean>()
        Pairing.pair("clikgate-pair:ab12cd", MessageHttp(core), gate) { result.set(it) }
        await(what = "the pairing answer") { result.get() != null }
        assertTrue(result.get())
        val request = server.takeRequest(5, TimeUnit.SECONDS)!!
        assertEquals("POST", request.method)
        assertEquals("/v1/sdk/inapp/pair", request.path)
        // The code, the preview ID the phone made for itself, and the phone's model for the dashboard's "Pair this
        // phone?": nothing else
        val sent = JSONObject(request.body.readUtf8())
        assertEquals("AB12CD", sent.getString("code"))
        assertEquals(Pairing.model(), sent.getString("device_model"))
        val phone = sent.getString("preview_id")
        assertTrue(phone, madeByThePhone.matches(phone))
        assertEquals(3, sent.length())
        // By the time the app hears of it, the phone is a preview phone with the ID it sent
        assertTrue(gate.isPaired)
        assertEquals(phone, gate.previewId)
        assertEquals("cg_sdk_test_0123456789", request.getHeader("Clikgate-SDK-Key"))
        assertEquals("application/json; charset=utf-8", request.getHeader("Content-Type"))
        await(what = "the module to wake") { gate.isActive }
        assertTrue(gate.current!!.pairedOnly)
        assertEquals("test", gate.current!!.mode)
    }

    @Test
    fun withTheBreakerOpenForThisLaunchACodeIsNotSentAndNotSpent() {
        // The breaker keeps the module asleep until the next launch: a pairing could show no preview and wait for
        // none, so the code (which works once) isn't sent, and no preview ID is made or kept
        server.enqueue(taken())
        val core = core("cg_sdk_test_0123456789")
        val gate = gate(core)
        repeat(Safety.BREAKER_FAILURES) { Guard.run(GuardSite.MOUNT, MessageSession(MessageRef("iam_$it", 1)), Unit) { error("boom") } }
        assertTrue(Safety.tripped)
        val result = AtomicReference<Boolean>()
        Pairing.pair("clikgate-pair:ab12cd", MessageHttp(core), gate) { result.set(it) }
        await(what = "the pairing answer") { result.get() != null }
        assertFalse(result.get())
        assertEquals(0, server.requestCount)
        assertFalse(gate.isPaired)
        assertNull(gate.previewId)
        assertFalse(gate.isActive)
    }

    @Test
    fun theAppFromTheStorePairsTooWithItsLiveKeyAndKeepsItsPreviewId() {
        server.enqueue(taken())
        val core = core("cg_sdk_live_0123456789")
        val gate = gate(core)
        val result = AtomicReference<Boolean>()
        Pairing.pair("AB12CD", MessageHttp(core), gate) { result.set(it) }
        await(what = "the pairing answer") { result.get() != null }
        assertTrue(result.get())
        val request = server.takeRequest(5, TimeUnit.SECONDS)!!
        assertEquals("/v1/sdk/inapp/pair", request.path)
        assertEquals("cg_sdk_live_0123456789", request.getHeader("Clikgate-SDK-Key"))
        val sent = JSONObject(request.body.readUtf8())
        assertEquals("AB12CD", sent.getString("code"))
        val phone = sent.getString("preview_id")
        await(what = "the module to wake") { gate.isActive }
        assertEquals("live", gate.current!!.mode)
        assertTrue(gate.current!!.pairedOnly)
        assertEquals(phone, gate.previewId)
        // Kept for the next launch: the ID, and which SDK key it was paired with (never the key itself)
        val saved = stateFile.readText()
        assertTrue(saved, saved.contains(phone))
        assertFalse(saved, saved.contains("cg_sdk_live"))
        assertEquals(1, server.requestCount)
    }

    @Test
    fun thePhonesModelIsSentInTheFormTheApiTakes() {
        assertEquals("Pixel 8", Pairing.model("Pixel 8"))
        assertEquals("SM-A515F", Pairing.model("SM-A515F"))
        assertEquals("TECNO KI5q", Pairing.model("TECNO KI5q"))
        assertEquals("Redmi Note 12 (4G)", Pairing.model("Redmi Note 12 (4G)"))
        // Nothing the API's form doesn't take: no quote, no line break, no other script; never two spaces
        assertEquals("phone x y", Pairing.model("phone\"x\"\n\ty"))
        assertEquals("M 1", Pairing.model("  M\u00e9\u4e2d  1  "))
        assertEquals("a".repeat(80), Pairing.model("a".repeat(200)))
        assertEquals(80, Pairing.MAX_MODEL)
        for (none in listOf(null, "", "   ", "\u4e2d\u6587")) assertNull("$none", Pairing.model(none))
        val form = Regex("^[A-Za-z0-9_ .,()+/'-]+$")
        for (name in listOf("Pixel 8", "a/b+c,d.e'f-g_h (i)", "x".repeat(300), "!!a!!")) assertTrue(name, form.matches(Pairing.model(name)!!))
    }

    /** A debuggable build of the app, with a screen in front. */
    private fun screen(debuggable: Boolean): Activity {
        val flags = app.applicationInfo.flags
        app.applicationInfo.flags = if (debuggable) flags or ApplicationInfo.FLAG_DEBUGGABLE else flags and ApplicationInfo.FLAG_DEBUGGABLE.inv()
        return Robolectric.buildActivity(Activity::class.java).setup().get()
    }

    @Test
    fun thePairingScreenTakesACodeAndPairsInADebuggableBuild() {
        server.enqueue(taken())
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
        assertEquals("AB12CD", JSONObject(server.takeRequest(5, TimeUnit.SECONDS)!!.body.readUtf8()).getString("code"))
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
    fun aPhoneMakesANewPreviewIdForEveryPairingFromItsOwnRandomBits() {
        val made = (1..200).map { Pairing.newPreviewId() }
        assertEquals("never the same twice", made.size, made.toSet().size)
        for (id in made) {
            assertTrue(id, madeByThePhone.matches(id))
            assertTrue(id, com.clikgate.messages.internal.gate.MessageSeal.isPreviewId(id))
        }
        // 32 characters of 5 bits each: 160 random bits, every character in use
        val used = made.flatMap { it.removePrefix("pvw_").toList() }.toSet()
        assertEquals("abcdefghijklmnopqrstuvwxyz234567".toSet(), used)
        // Two pairings of the same phone: two IDs, the later one kept
        val core = core("cg_sdk_test_0123456789")
        val gate = gate(core)
        val ids = ArrayList<String>()
        repeat(2) {
            server.enqueue(taken())
            val result = AtomicReference<Boolean>()
            Pairing.pair("AB12CD", MessageHttp(core), gate) { result.set(it) }
            await(what = "the pairing answer") { result.get() != null }
            assertTrue(result.get())
            ids.add(JSONObject(server.takeRequest(5, TimeUnit.SECONDS)!!.body.readUtf8()).getString("preview_id"))
        }
        assertTrue(ids[0] != ids[1])
        assertEquals(ids[1], gate.previewId)
    }

    @Test
    fun anAnswerThatEchoesThePhonesOwnPreviewIdPairsAndOneThatNamesAnotherDoesNot() {
        val core = core("cg_sdk_live_0123456789")
        val gate = gate(core)
        // The server says back the ID the phone sent: paired
        server.dispatcher = object : okhttp3.mockwebserver.Dispatcher() {
            override fun dispatch(request: okhttp3.mockwebserver.RecordedRequest): MockResponse {
                val id = JSONObject(request.body.readUtf8()).getString("preview_id")
                return MockResponse().setBody("""{"paired":false,"status":"waiting_for_confirmation","device_id":"itd_1","preview_id":"$id"}""")
            }
        }
        val echoed = AtomicReference<Boolean>()
        Pairing.pair("AB12CD", MessageHttp(core), gate) { echoed.set(it) }
        await(what = "the pairing answer") { echoed.get() != null }
        assertTrue(echoed.get())
        val own = gate.previewId
        assertTrue(own!!, madeByThePhone.matches(own))
        // The server names an ID of its own choosing: the phone's ID is never chosen for it, so that is no pairing,
        // and the phone goes on with the ID it had
        server.dispatcher = object : okhttp3.mockwebserver.Dispatcher() {
            override fun dispatch(request: okhttp3.mockwebserver.RecordedRequest): MockResponse =
                MockResponse().setBody("""{"paired":true,"device_id":"itd_2","preview_id":"pvw_chosen_by_the_server_0123456789"}""")
        }
        val chosen = AtomicReference<Boolean>()
        Pairing.pair("ZZ99ZZ", MessageHttp(core), gate) { chosen.set(it) }
        await(what = "the second answer") { chosen.get() != null }
        assertFalse(chosen.get())
        assertEquals(own, gate.previewId)
        assertFalse(stateFile.readText().contains("chosen_by_the_server"))
    }

    @Test
    fun aRefusedCodeOrNoAnswerDoesNotPair() {
        for (key in listOf("cg_sdk_test_0123456789", "cg_sdk_live_0123456789")) {
            val core = core(key)
            val gate = gate(core)
            for (response in listOf(
                MockResponse().setResponseCode(404).setBody("""{"error":{"code":"not_found"}}"""),
                MockResponse().setResponseCode(422).setBody("""{"error":{"code":"validation_error"}}"""),
                // An answer that isn't the API's, or that names a preview ID the phone didn't make
                MockResponse().setBody("""{"paired":true,"preview_id":"pvw_AbCdEfGhIjKlMnOpQrStUvWx"}"""),
                MockResponse().setBody("""{"paired":true,"preview_id":7}"""),
                MockResponse().setBody("""{"paired":true,"preview_id":null}"""),
                MockResponse().setBody("""["paired"]"""),
                MockResponse().setBody("not json"),
                MockResponse().setBody(""),
                MockResponse().setResponseCode(500).setBody("""{"paired":true}"""),
                MockResponse().setResponseCode(201).setBody("""{"paired":true}"""),
                MockResponse().setResponseCode(302).setHeader("Location", "https://evil.example/pair"),
            )) {
                server.enqueue(response)
                val result = AtomicReference<Boolean>()
                Pairing.pair("AB12CD", MessageHttp(core), gate) { result.set(it) }
                await { result.get() != null }
                assertFalse(result.get())
                assertFalse(gate.isPaired)
                assertNull(gate.previewId)
            }
            settle()
            assertFalse(gate.isActive)
            assertFalse("nothing was kept", stateFile.exists())
        }
        val core = core("cg_sdk_test_0123456789")
        val gate = gate(core)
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
    fun aCodeIsNotSpentOnAPhoneThatCouldNotKeepThePairingOrShowAPreview() {
        // A code works once. The module was never attached (it has nowhere to keep the pairing)...
        val core = core("cg_sdk_test_0123456789")
        val nowhere = ActivationGate(core, { null })
        val result = AtomicReference<Boolean>()
        Pairing.pair("AB12CD", MessageHttp(core), nowhere) { result.set(it) }
        await { result.get() != null }
        assertFalse(result.get())
        // ...or the app was given no signing keys (no preview could ever pass its check)
        val keyless = ActivationGate(core, { StateStore(stateFile) }, hasKeys = { false })
        result.set(null)
        Pairing.pair("AB12CD", MessageHttp(core), keyless) { result.set(it) }
        await { result.get() != null }
        assertFalse(result.get())
        // ...or the app has switched in-app messages off, in this launch or in an earlier one
        val off = gate(core)
        off.setEnabled(false)
        result.set(null)
        Pairing.pair("AB12CD", MessageHttp(core), off) { result.set(it) }
        await { result.get() != null }
        assertFalse(result.get())
        settle()
        val remembered = gate(core)
        result.set(null)
        Pairing.pair("AB12CD", MessageHttp(core), remembered) { result.set(it) }
        await { result.get() != null }
        assertFalse("switched off in an earlier launch", result.get())
        settle()
        assertEquals("no request left the phone", 0, server.requestCount)
    }

    @Test
    fun theModulesCallsCarryTheCoresHeadersFollowNoRedirectAndStayOnTheSdkApi() {
        val core = core("cg_sdk_test_0123456789")
        val http = MessageHttp(core)
        server.enqueue(MockResponse().setBody("{}").setHeader("ETag", "\"abc\""))
        val result = AtomicReference<MessageHttp.Answer?>()
        val t = Thread { result.set(http.call("GET", "/v1/sdk/inapp/manifest?app_version=1.2", null, mapOf("Clikgate-App-Language" to "yo"), 1024)) }
        t.start()
        await { !t.isAlive }
        assertEquals(200, result.get()!!.status)
        assertEquals("\"abc\"", result.get()!!.etag)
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
