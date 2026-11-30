package com.clikgate.messages.gate

import com.clikgate.messages.internal.assets.AssetStore
import com.clikgate.messages.internal.assets.HttpAssetFetcher
import com.clikgate.messages.internal.assets.MessageHttp
import com.clikgate.messages.internal.gate.ActivationGate
import com.clikgate.messages.internal.gate.Pairing
import com.clikgate.messages.internal.safety.StateStore
import com.clikgate.messages.testkit.FakeCore
import com.clikgate.messages.testkit.MessageTest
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
import org.robolectric.RobolectricTestRunner
import java.io.ByteArrayInputStream
import java.io.File
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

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
