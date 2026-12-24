package com.clikgate.messages.testkit

import android.graphics.Bitmap
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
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
 * Clikgate's SDK API for the message module, under the test's control: manifests with ETags in which every message
 * carries the signature of the organisation's own signing service (the keys of [TestKeys]), images by checksum,
 * and what the phone sends (events, reports, arrivals, pairing). Clikgate itself has no key: the manifest carries
 * no signature of its own, and there is no key list to ask for.
 */
internal class Backend : AutoCloseable {
    private val server = MockWebServer()

    /**
     * What is published, as the tests write it: the manifest's own fields and, under `messages`, each message with
     * all its fields side by side. What goes out to the phone is made from it for each call ([wire]).
     */
    @Volatile var manifest: JSONObject = JSONObject().put("schema_version", 1).put("active", false).put("reason", "nothing_published")
    /** The keys the organisation's signing service signs with; null: its live and backup keys (Live), its test key (Test). */
    @Volatile var signers: List<Signer>? = null
    /** Which apps the messages are signed for: `"all"`, or a list of `{id, platform, identifier}`. */
    @Volatile var apps: Any = "all"
    /** While set, a call for the manifest is answered only once this is counted down: the answer is on its way. */
    @Volatile var manifestGate: java.util.concurrent.CountDownLatch? = null
    /** Changes a message's document before it is signed (the organisation signs something else). */
    @Volatile var document: ((JSONObject) -> Unit)? = null
    /** Changes a message's entry after it was signed: what a hacked server or network could do. */
    @Volatile var tamper: ((JSONObject) -> Unit)? = null
    /** Revocation notices, as the manifest carries them. */
    @Volatile var revocations: JSONArray = JSONArray()
    @Volatile var arrival: JSONObject? = null
    @Volatile var eventsStatus = 200
    @Volatile var online = true
    /** How many calls came while the server was down ([online] false). */
    val refused = AtomicInteger()
    val manifestCalls = AtomicInteger()
    val keyCalls = AtomicInteger()
    val notModified = AtomicInteger()
    val events = CopyOnWriteArrayList<JSONObject>()
    val reports = CopyOnWriteArrayList<JSONObject>()
    /** The app variables the phone reported: names and descriptions only. */
    val variableReports = CopyOnWriteArrayList<JSONObject>()
    val arrivals = CopyOnWriteArrayList<String>()
    val headers = CopyOnWriteArrayList<Map<String, String>>()
    /** Every call the phone made: its path and its headers. */
    val calls = CopyOnWriteArrayList<Pair<String, Map<String, String>>>()
    val arrivalBodies = CopyOnWriteArrayList<JSONObject>()
    val assets = ConcurrentHashMap<String, ByteArray>()
    val assetCalls = AtomicInteger()

    // ------------------------------------------------------------------ "has anything changed?" and preview waits
    /** Clikgate's remote switch, in seconds (null: none), and the time the server says it is. */
    @Volatile var minInterval: Int? = null
    @Volatile var serverTime = "2026-05-28T20:26:40Z"
    /** What a version check is answered with when it isn't 200 (a fault of the server). */
    /** The status the version check is answered with; 0: no answer comes, the connection is closed. */
    @Volatile var versionStatus = 200
    /** The body sent with an error status of the version check (an error page of something on the way, say). */
    @Volatile var versionErrorBody: String? = null
    /** That body is sent in chunks, with no length said ahead. */
    @Volatile var versionChunked = false
    /** What a version check is answered with in place of the usual answer, with status 200. */
    @Volatile var versionBody: String? = null
    /** While set, a version check is held (after it was counted) until this opens. */
    @Volatile var versionGate: java.util.concurrent.CountDownLatch? = null
    val versionCalls = AtomicInteger()
    /** Each version check as it came (its request line and headers), and the answer it was given. */
    val versionRequests = CopyOnWriteArrayList<RecordedRequest>()
    @Volatile var lastVersionAnswer: MockResponse? = null
    /** The dashboard's preview panel is open for the paired phone (its heartbeat is recent). */
    @Volatile var previewSession = false
    /** How long a preview wait is held while nothing comes (the server holds it up to 25 seconds; tests less). */
    @Volatile var holdMs = 1_500L
    @Volatile var retryAfter = 180
    val waitCalls = AtomicInteger()
    val waitBodies = CopyOnWriteArrayList<JSONObject>()
    /** What each mode's manifest held when it was last given to the phone: a wait is pending when that changed. */
    private val served = ConcurrentHashMap<String, String>()

    /**
     * The version of [mode] now, as the API keeps it: it changes with a publish, an edit, a pause, Pause all, the
     * staff switch and a revocation, and never with a preview, "Show now", a reset of a phone's limits, the
     * settings or the values for a person (those reach a phone at its next open, or a paired phone at once).
     */
    fun version(mode: String): String {
        val w = wire(mode)
        for (k in listOf("show_now", "limits_reset_at", "settings", "generated_at", "values", "goals_done")) w.remove(k)
        val all = w.optJSONArray("messages") ?: JSONArray()
        val kept = JSONArray()
        for (i in 0 until all.length()) all.getJSONObject(i).takeIf { !it.optBoolean("preview") }?.let { kept.put(it) }
        w.put("messages", kept)
        return sha(w.toString().toByteArray()).take(16)
    }

    /** Everything a paired phone in [mode] would get now: a preview wait answers `pending` when it changed. */
    private fun forPhone(mode: String): String = sha(wire(mode).toString().toByteArray()).take(16)

    private fun modeOf(r: RecordedRequest): String = if (r.getHeader("Clikgate-SDK-Key").orEmpty().startsWith("cg_sdk_test_")) "test" else "live"

    init {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse = answer(request)
        }
        server.start()
    }

    val url: String get() = server.url("/").toString().trimEnd('/')

    private fun answer(r: RecordedRequest): MockResponse {
        if (!online) {
            refused.incrementAndGet()
            return MockResponse().setResponseCode(503)
        }
        val path = r.path ?: ""
        val raw = r.body.readByteArray()
        val body = String(raw, Charsets.UTF_8)
        calls.add(path to r.headers.toMultimap().mapValues { it.value.joinToString(",") })
        return when {
            path.startsWith("/v1/sdk/inapp/version") -> {
                versionCalls.incrementAndGet()
                versionRequests.add(r)
                versionGate?.await(20, java.util.concurrent.TimeUnit.SECONDS)
                val answer = if (versionStatus == 0) {
                    // No answer at all: the connection is closed on the call
                    MockResponse().setSocketPolicy(okhttp3.mockwebserver.SocketPolicy.DISCONNECT_AFTER_REQUEST)
                } else if (versionStatus != 200) {
                    // An error page comes with its length, or (chunked) without saying how long it is
                    MockResponse().setResponseCode(versionStatus).also { m -> versionErrorBody?.let { if (versionChunked) m.setChunkedBody(it, 512) else m.setBody(it) } }
                } else if (versionBody != null) {
                    MockResponse().setHeader("Content-Type", "application/json").setBody(versionBody!!)
                } else {
                    // As the API answers: the version, the remote switch and its time, with as few headers as it can
                    val v = version(modeOf(r))
                    val text = JSONObject().put("version", v).put("min_interval_seconds", minInterval ?: JSONObject.NULL).put("server_time", serverTime)
                        .put("active", manifest.optBoolean("active")).toString()
                    MockResponse().setHeader("Content-Type", "application/json").setHeader("Cache-Control", "max-age=30")
                        .setHeader("ETag", "\"$v\"").setHeader("Date", "Wed, 02 Dec 2026 20:30:00 GMT").setBody(text)
                }
                lastVersionAnswer = answer
                answer
            }
            path.startsWith("/v1/sdk/inapp/preview/wait") -> {
                waitCalls.incrementAndGet()
                waitBodies.add(JSONObject(body))
                if (!previewSession) {
                    MockResponse().setBody("{\"session_open\":false,\"retry_after_seconds\":$retryAfter}")
                } else {
                    // Held until something for this phone changes, or for [holdMs]
                    val mode = modeOf(r)
                    val until = System.nanoTime() + holdMs * 1_000_000L
                    // Held until something for this phone (a preview, "Show now", a reset) is waiting, or for [holdMs]
                    while (forPhone(mode) == served[mode] && previewSession && System.nanoTime() < until) Thread.sleep(50)
                    val pending = served[mode] != null && forPhone(mode) != served[mode]
                    MockResponse().setBody("{\"session_open\":true,\"pending\":$pending}")
                }
            }
            path.startsWith("/v1/sdk/inapp/manifest") -> {
                manifestCalls.incrementAndGet()
                headers.add(r.headers.toMultimap().mapValues { it.value.joinToString(",") })
                manifestGate?.await(20, java.util.concurrent.TimeUnit.SECONDS)
                // Live or Test is the SDK key's, as on the real API
                val mode = if (r.getHeader("Clikgate-SDK-Key").orEmpty().startsWith("cg_sdk_test_")) "test" else "live"
                val bytes = wire(mode).toString().toByteArray()
                served[mode] = sha(bytes).take(16)
                val tag = "W/\"" + sha(bytes).take(16) + "\""
                if (r.getHeader("If-None-Match") == tag) {
                    notModified.incrementAndGet()
                    MockResponse().setResponseCode(304).setHeader("ETag", tag)
                } else {
                    MockResponse().setBody(Buffer().write(bytes)).setHeader("ETag", tag)
                }
            }
            path.startsWith("/v1/sdk/inapp/keys") -> {
                // There is no such call any more: a phone that makes it is counted
                keyCalls.incrementAndGet()
                MockResponse().setResponseCode(404)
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
            path.startsWith("/v1/sdk/inapp/variables") -> {
                variableReports.add(JSONObject(body))
                MockResponse().setResponseCode(204)
            }
            path.startsWith("/v1/sdk/inapp/arrival") -> {
                arrivals.add(JSONObject(body).getString("click_id"))
                arrivalBodies.add(JSONObject(body))
                MockResponse().setBody((arrival ?: JSONObject().put("message_ids", JSONArray()).put("values", JSONObject())).toString())
            }
            path.startsWith("/v1/sdk/inapp/previews") -> {
                // The form is read as the API reads it: by the boundary the call's own content type names. A call
                // that says it is anything else has no form in it, whatever its body holds
                val type = r.getHeader("Content-Type").orEmpty()
                val parts = parts(raw, type)
                val details = parts?.get("details")
                val picture = parts?.get("picture")
                if (details == null || picture == null) {
                    unreadablePreviews.incrementAndGet()
                    MockResponse().setResponseCode(422).setBody("{\"error\":{\"code\":\"validation_error\"}}")
                } else {
                    previews.add(Preview(JSONObject(String(details, Charsets.UTF_8)), picture, type))
                    if (previewStatus == 201) {
                        MockResponse().setResponseCode(201).setBody("{\"object\":\"inapp_phone_preview\",\"id\":\"ipp_1\",\"passed\":true}")
                    } else {
                        MockResponse().setResponseCode(previewStatus).setBody("{\"error\":{\"code\":\"preview_out_of_date\"}}")
                    }
                }
            }
            path.startsWith("/v1/sdk/inapp/pair-by-click") -> {
                // The click of the dashboard's pairing link, taken once like a code, with the phone's own preview ID
                val sent = JSONObject(body)
                clickPairings.add(sent)
                val id = sent.opt("preview_id") as? String
                val click = sent.opt("click_id") as? String
                val shaped = id != null && Regex("^[A-Za-z0-9_-]{16,64}$").matches(id) &&
                    click != null && Regex("^clk_[0-9A-HJKMNP-TV-Z]{26}$").matches(click) &&
                    Regex("^lnk_PAIR[0-9A-HJKMNP-TV-Z]{22}$").matches(sent.optString("link_id")) &&
                    sent.keys().asSequence().all { it in setOf("click_id", "link_id", "preview_id", "device_model") }
                if (!shaped) {
                    MockResponse().setResponseCode(422).setBody("{\"error\":{\"code\":\"validation_error\"}}")
                } else if (clickPairingStatus != 200 || !spentClicks.add(click!!)) {
                    // A click that was used, is too old or was never a pairing click: one answer for all of them
                    MockResponse().setResponseCode(if (clickPairingStatus != 200) clickPairingStatus else 404).setBody("{\"error\":{\"code\":\"not_found\"}}")
                } else {
                    previewId = id!!
                    MockResponse().setBody(
                        JSONObject().put("object", "inapp_test_device").put("paired", false).put("status", "waiting_for_confirmation")
                            .put("device_id", "itd_1").put("preview_id", id).toString(),
                    )
                }
            }
            path.startsWith("/v1/sdk/inapp/unpair") -> {
                unpairings.add(JSONObject(body))
                MockResponse().setBody("{\"ok\":true}")
            }
            path.startsWith("/v1/sdk/inapp/pair") -> {
                // The code is taken with the preview ID the phone made for itself; the phone waits to be confirmed
                // in the dashboard. Clikgate learns the ID and never chooses it
                val sent = JSONObject(body)
                pairings.add(sent)
                val id = sent.opt("preview_id") as? String
                if (id == null || !Regex("^[A-Za-z0-9_-]{16,64}$").matches(id)) {
                    MockResponse().setResponseCode(422).setBody("{\"error\":{\"code\":\"validation_error\"}}")
                } else {
                    previewId = id
                    MockResponse().setBody(
                        JSONObject().put("object", "inapp_test_device").put("paired", false).put("status", "waiting_for_confirmation")
                            .put("device_id", "itd_1").put("preview_id", id).toString(),
                    )
                }
            }
            else -> MockResponse().setResponseCode(404)
        }
    }

    private val signatures = ConcurrentHashMap<String, JSONObject>()

    /** The preview ID of the phone that paired (the phone's own; none before a pairing), and what each pairing call carried. */
    @Volatile var previewId = "pvw_no_phone_has_paired_yet"
    val pairings = CopyOnWriteArrayList<JSONObject>()
    /** What each pairing by the click of a pairing link carried, the clicks that were taken, and what the call answers. */
    val clickPairings = CopyOnWriteArrayList<JSONObject>()
    private val spentClicks = ConcurrentHashMap.newKeySet<String>()
    @Volatile var clickPairingStatus = 200
    /** What each "this phone was unpaired" call carried. */
    val unpairings = CopyOnWriteArrayList<JSONObject>()
    /** Which phone a preview is signed for: the one that paired, unless a test says another. */
    @Volatile var previewFor: String? = null
    /** When a preview ends (Unix seconds) when the message itself has no end: half an hour into the tests' clock. */
    @Volatile var previewEnds = 1_780_001_800L

    /** A phone preview as the phone sent it: its details, its picture, and the call's content type. */
    class Preview(val details: JSONObject, val picture: ByteArray, val contentType: String)

    val previews = CopyOnWriteArrayList<Preview>()
    @Volatile var previewStatus = 201
    /** Preview calls whose form the API couldn't read (answered 422). */
    val unreadablePreviews = AtomicInteger()

    /** The parts of a multipart form, by name; null when the call's content type names no form that is in the body. */
    private fun parts(bytes: ByteArray, contentType: String): Map<String, ByteArray>? {
        if (!contentType.startsWith("multipart/form-data")) return null
        val named = Regex("boundary=\"?([^\";]+)\"?").find(contentType)?.groupValues?.get(1) ?: return null
        val text = String(bytes, Charsets.ISO_8859_1)
        val boundary = "--$named"
        if (!text.startsWith(boundary)) return null
        val out = HashMap<String, ByteArray>()
        for (chunk in text.split(boundary)) {
            if (chunk.isBlank() || chunk.startsWith("--")) continue
            val head = chunk.substringBefore("\r\n\r\n")
            val name = Regex("name=\"([^\"]+)\"").find(head)?.groupValues?.get(1) ?: continue
            out[name] = chunk.substringAfter("\r\n\r\n").removeSuffix("\r\n").toByteArray(Charsets.ISO_8859_1)
        }
        return out
    }

    /** The manifest as it goes to a phone in [mode]: each message as its signed text and signatures. */
    fun wire(mode: String): JSONObject {
        val flat = manifest
        val out = JSONObject()
        for (key in flat.keys()) if (key != "messages" && key != "links") out.put(key, flat.get(key))
        // A message's own limit only narrows the organisation's. A test that sets no day or week limit for the
        // organisation means that none stands in the way, so the most there is goes out
        flat.optJSONObject("settings")?.let {
            val settings = JSONObject(it.toString())
            val limits = settings.optJSONObject("limits") ?: JSONObject().also { made -> settings.put("limits", made) }
            if (!limits.has("per_day")) limits.put("per_day", 50)
            if (!limits.has("per_week")) limits.put("per_week", 200)
            out.put("settings", settings)
        }
        val messages = flat.optJSONArray("messages") ?: return out
        val list = JSONArray()
        for (i in 0 until messages.length()) list.put(sealed(messages.getJSONObject(i), mode, flat.optJSONObject("links")))
        out.put("messages", list)
        if (revocations.length() > 0) out.put("revocations", revocations)
        return out
    }

    /** The document the organisation's signing service is asked to sign for [flat], a message as the tests write it. */
    fun documentOf(flat: JSONObject, mode: String, links: JSONObject? = null): JSONObject {
        val message = JSONObject()
        for (key in CONTENT) if (flat.has(key)) message.put(key, flat.get(key))
        val assets = JSONObject()
        val listed = flat.optJSONArray("assets")
        for (i in 0 until (listed?.length() ?: 0)) {
            val a = JSONObject(listed!!.getJSONObject(i).toString())
            assets.put(a.remove("asset_id") as String, a)
        }
        message.put("assets", assets).put("links", links ?: JSONObject())
        val schedule = flat.optJSONObject("schedule")
        fun seconds(key: String): Any = schedule?.optString(key)?.takeIf { it.isNotEmpty() && !schedule.isNull(key) }
            ?.let { java.time.Instant.parse(it).epochSecond } ?: JSONObject.NULL
        // A preview of a draft is signed for the one phone it is sent to: it has no start, and it always ends
        val preview = flat.optBoolean("preview")
        val ends = seconds("ends_at")
        val doc = JSONObject().put("v", 1).put("type", "inapp_message").put("org", TestKeys.ORG).put("mode", mode).put("apps", apps)
            .put("message_id", flat.getString("id")).put("version", flat.optInt("version", 1))
            .put("variant", if (flat.isNull("variant")) JSONObject.NULL else flat.get("variant"))
            .put("preview", if (preview) JSONObject().put("device", previewFor ?: previewId) else false)
            .put("not_before", if (preview) JSONObject.NULL else seconds("starts_at"))
            .put("not_after", if (preview && ends == JSONObject.NULL) previewEnds else ends)
            .put("message", message)
        document?.invoke(doc)
        return doc
    }

    /** One entry of the manifest: the message's signed text, its signatures, and what only delivery decides. */
    fun sealed(flat: JSONObject, mode: String, links: JSONObject? = null): JSONObject {
        val signed = Canonical.write(documentOf(flat, mode, links))
        val keys = signers ?: if (mode == "test") listOf(TestKeys.TEST) else listOf(TestKeys.LIVE, TestKeys.BACKUP)
        val made = JSONArray()
        // The same document signed by the same key is the same entry again (so an unchanged manifest stays unchanged)
        for (key in keys) made.put(signatures.getOrPut(key.keyId + ":" + sha(signed.toByteArray())) { key.sign("inapp-message", signed) })
        val entry = JSONObject().put("id", flat.getString("id")).put("version", flat.optInt("version", 1))
            .put("variant", if (flat.isNull("variant")) JSONObject.NULL else flat.get("variant"))
            .put("signed", signed).put("signatures", made)
        for (key in DELIVERY) if (flat.has(key)) entry.put(key, flat.get(key))
        tamper?.invoke(entry)
        return entry
    }

    /** A notice that revokes [revoked], signed by [by] (an organisation's backup key, when it is a real one). */
    fun revoke(revoked: Signer, by: Signer = TestKeys.BACKUP): JSONObject {
        val notice = Canonical.write(
            JSONObject().put("issued_at", 1796083200).put("org", TestKeys.ORG).put("revoked_kid", revoked.keyId).put("type", "revocation").put("v", 1),
        )
        val entry = JSONObject().put("signed", notice).put("signatures", JSONArray().put(by.sign("revocation", notice)))
        revocations = JSONArray(revocations.toString()).put(entry)
        return entry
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
        /** What a message is and does: inside the signed text. */
        private val CONTENT = listOf(
            "schema_version", "format", "place_key", "screen", "trigger", "schedule", "content", "translations", "image_overrides",
            "default_language", "language_fallback", "pcm_falls_back_to_english", "placeholder_fallbacks", "variables",
        )

        /** Who gets it and how often: beside the signed text, decided at delivery. */
        private val DELIVERY = listOf(
            "priority", "limits", "device_conditions", "follow_on_only", "starts_later", "goal_reached_at", "arrival_trigger", "preview", "fingerprint",
        )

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
