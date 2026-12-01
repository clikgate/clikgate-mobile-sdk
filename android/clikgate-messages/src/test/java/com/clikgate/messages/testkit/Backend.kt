package com.clikgate.messages.testkit

import android.graphics.Bitmap
import java.io.ByteArrayOutputStream
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.Signature
import java.util.Base64
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicInteger
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okio.Buffer
import org.json.JSONArray
import org.json.JSONObject

/**
 * Clikgate's SDK API for the message module, under the test's control: signed manifests with ETags, the signing
 * keys, images by checksum, and what the phone sends (events, reports, arrivals, pairing).
 */
internal class Backend : AutoCloseable {
    private val server = MockWebServer()
    private val pair: KeyPair = KeyPairGenerator.getInstance("Ed25519").generateKeyPair()
    private val publicKey: String = pair.public.encoded.let { Base64.getUrlEncoder().withoutPadding().encodeToString(it.copyOfRange(it.size - 32, it.size)) }

    @Volatile var manifest: JSONObject = JSONObject().put("schema_version", 1).put("active", false).put("reason", "nothing_published")
    @Volatile var signatureBroken = false
    @Volatile var arrival: JSONObject? = null
    @Volatile var eventsStatus = 200
    @Volatile var keysStatus = 200
    @Volatile var online = true
    val manifestCalls = AtomicInteger()
    val keyCalls = AtomicInteger()
    val notModified = AtomicInteger()
    val events = CopyOnWriteArrayList<JSONObject>()
    val reports = CopyOnWriteArrayList<JSONObject>()
    val arrivals = CopyOnWriteArrayList<String>()
    val headers = CopyOnWriteArrayList<Map<String, String>>()
    /** Every call the phone made: its path and its headers. */
    val calls = CopyOnWriteArrayList<Pair<String, Map<String, String>>>()
    val arrivalBodies = CopyOnWriteArrayList<JSONObject>()
    val assets = ConcurrentHashMap<String, ByteArray>()
    val assetCalls = AtomicInteger()

    init {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = answer(request)
        }
        server.start()
    }

    val url: String get() = server.url("/").toString().trimEnd('/')

    private fun answer(r: RecordedRequest): MockResponse {
        if (!online) return MockResponse().setResponseCode(503)
        val path = r.path ?: ""
        val body = r.body.readUtf8()
        calls.add(path to r.headers.toMultimap().mapValues { it.value.joinToString(",") })
        return when {
            path.startsWith("/v1/sdk/inapp/manifest") -> {
                manifestCalls.incrementAndGet()
                headers.add(r.headers.toMultimap().mapValues { it.value.joinToString(",") })
                val bytes = manifest.toString().toByteArray()
                val tag = "W/\"" + sha(bytes).take(16) + "\""
                if (r.getHeader("If-None-Match") == tag) {
                    notModified.incrementAndGet()
                    MockResponse().setResponseCode(304).setHeader("ETag", tag)
                } else {
                    val signed = if (signatureBroken) bytes + ' '.code.toByte() else bytes
                    MockResponse().setBody(Buffer().write(bytes)).setHeader("ETag", tag).setHeader("Clikgate-Signature", header(signed))
                }
            }
            path.startsWith("/v1/sdk/inapp/keys") -> {
                keyCalls.incrementAndGet()
                if (keysStatus != 200) return MockResponse().setResponseCode(keysStatus)
                MockResponse().setBody(JSONObject().put("keys", JSONObject().put(KID, publicKey)).put("current", KID).toString())
            }
            path.startsWith("/v1/sdk/inapp/assets/") -> {
                assetCalls.incrementAndGet()
                assets[path.substringAfterLast('/')]?.let { MockResponse().setBody(Buffer().write(it)) } ?: MockResponse().setResponseCode(404)
            }
            path.startsWith("/v1/sdk/inapp/events") -> {
                if (eventsStatus == 200) {
                    val list = JSONObject(body).getJSONArray("events")
                    for (i in 0 until list.length()) events.add(list.getJSONObject(i))
                }
                MockResponse().setResponseCode(eventsStatus).setBody("{\"accepted\":1,\"duplicates\":0,\"dropped\":0}")
            }
            path.startsWith("/v1/sdk/inapp/report") -> {
                reports.add(JSONObject(body))
                MockResponse().setBody("{\"ok\":true}")
            }
            path.startsWith("/v1/sdk/inapp/arrival") -> {
                arrivals.add(JSONObject(body).getString("click_id"))
                arrivalBodies.add(JSONObject(body))
                MockResponse().setBody((arrival ?: JSONObject().put("message_ids", JSONArray()).put("values", JSONObject())).toString())
            }
            path.startsWith("/v1/sdk/inapp/pair") -> MockResponse().setBody("{\"paired\":true,\"device_id\":\"itd_1\"}")
            else -> MockResponse().setResponseCode(404)
        }
    }

    private fun header(bytes: ByteArray): String {
        val s = Signature.getInstance("Ed25519")
        s.initSign(pair.private)
        s.update(bytes)
        return "keyid=\"$KID\", sig=\"" + Base64.getUrlEncoder().withoutPadding().encodeToString(s.sign()) + "\""
    }

    /** Publishes [messages] (with the organisation's [settings]). */
    fun publish(vararg messages: JSONObject, settings: JSONObject = JSONObject(), extra: JSONObject? = null) {
        val m = JSONObject().put("schema_version", 1).put("active", true).put("mode", "live").put("refresh_seconds", 300)
            .put("settings", settings).put("messages", JSONArray(messages.toList())).put("links", JSONObject()).put("values", JSONObject())
            .put("generated_at", "2026-11-30T10:00:00Z")
        if (extra != null) for (k in extra.keys()) m.put(k, extra.get(k))
        manifest = m
    }

    /** An image file (PNG) served by checksum, as a message's `assets` entry for [assetId]. */
    fun image(assetId: String, w: Int, h: Int, color: Int = 0xFF336699.toInt()): JSONObject {
        val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        bitmap.eraseColor(color)
        val out = ByteArrayOutputStream()
        bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
        bitmap.recycle()
        val bytes = out.toByteArray()
        val sha = sha(bytes)
        assets[sha] = bytes
        val variant = JSONObject().put("sha256", sha).put("bytes", bytes.size).put("width", w).put("height", h).put("content_type", "image/png")
        return JSONObject().put("asset_id", assetId).put("width", w / 2).put("height", h / 2).put("variants", JSONObject().put("2x", variant))
    }

    override fun close() {
        try {
            server.shutdown()
        } catch (_: Throwable) {
        }
    }

    companion object {
        const val KID = "test1"

        fun sha(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

        fun id(n: Int): String = "iam_" + n.toString().padStart(26, '0')

        /** One message of the manifest. */
        fun entry(id: String, format: String, content: JSONObject, place: String? = null, vararg extra: Pair<String, Any?>): JSONObject {
            val o = JSONObject().put("id", id).put("version", 1).put("format", format).put("schema_version", 1).put("content", content)
                .put("translations", JSONObject().put("en", JSONObject(Layouts.TEXTS))).put("default_language", "en")
                .put("priority", "normal").put("schedule", JSONObject()).put("limits", JSONObject().put("per_day", 50).put("per_week", 200))
                .put("assets", JSONArray())
            if (place != null) o.put("place_key", place)
            for ((k, v) in extra) o.put(k, v ?: JSONObject.NULL)
            return o
        }
    }
}
