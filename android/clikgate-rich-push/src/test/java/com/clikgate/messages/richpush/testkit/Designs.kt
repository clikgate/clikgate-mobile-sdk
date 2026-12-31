package com.clikgate.messages.richpush.testkit

import android.graphics.Bitmap
import com.clikgate.ClikgateRequestContext
import com.clikgate.messages.richpush.internal.Net
import java.io.ByteArrayOutputStream
import java.security.MessageDigest
import org.json.JSONArray
import org.json.JSONObject

/** Rich push designs and pushes as Clikgate and an organisation's signer make them. Tests only. */
internal object Designs {
    const val ID = "iam_01JE0000000000000000000007"
    const val GROUP = "pug_01JE0000000000000000000009"
    const val DELIVERY = "pdl_01JE0000000000000000000001"
    const val APP = "com.payease.app"

    /** "Now" in the tests: inside every document's signed time. */
    const val NOW = 1_797_000_000_000L

    val LIVE = ClikgateRequestContext("11111111-2222-3333-4444-555555555555", "cg_sdk_live_0123456789", "production", "https://sdk.clikgate.com", "token-never-sent", "user-never-sent", "android/test", null)

    /** A small real PNG, and its SHA-256. */
    val PNG: ByteArray by lazy {
        val b = Bitmap.createBitmap(40, 20, Bitmap.Config.ARGB_8888)
        b.eraseColor(0xFF3366CC.toInt())
        ByteArrayOutputStream().also { b.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
    }
    val PNG_SHA: String get() = sha(PNG)

    fun sha(bytes: ByteArray): String = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }

    /** A big-image design with one "open" button, in English and French. */
    fun bigImage(): JSONObject = JSONObject()
        .put("schema_version", 2).put("format", "rich_push").put("default_language", "en")
        .put(
            "content", JSONObject().put("template", "big_image").put("title", "t_title").put("body", "t_body").put("image", "img_1")
                .put("buttons", JSONArray().put(JSONObject().put("id", "pay").put("kind", "open").put("text", "t_pay").put("action", JSONObject().put("type", "deep_link").put("path", "/pay"))))
                .put("states", JSONObject().put("done", JSONObject().put("title", "t_done").put("body", "t_done_body"))),
        )
        .put(
            "translations", JSONObject()
                .put("en", JSONObject().put("t_title", "Your reward of {reward_amount} is ready").put("t_body", "Tap to claim it").put("t_pay", "Claim").put("t_done", "All done").put("t_done_body", "Thanks"))
                .put("fr", JSONObject().put("t_title", "Votre prime de {reward_amount} est prête").put("t_body", "Touchez pour la prendre").put("t_pay", "Prendre").put("t_done", "Terminé").put("t_done_body", "Merci")),
        )
        .put("placeholder_fallbacks", JSONObject().put("reward_amount", JSONObject().put("en", "your reward").put("fr", "votre prime")))
        .put("assets", JSONObject().put("img_1", JSONObject().put("variants", JSONObject().put("1x", JSONObject().put("sha256", PNG_SHA).put("bytes", PNG.size)))))

    /** The signed document around [message], as a signer is asked to sign it. */
    fun document(
        message: JSONObject, id: String = ID, version: Int = 3, variant: String? = null, apps: Any = "all",
        notAfter: Long = 1_798_761_600L, notBefore: Long = 1_796_083_200L, mode: String = "live",
    ): JSONObject = JSONObject().put("v", 1).put("type", "inapp_message").put("org", TestKeys.ORG).put("mode", mode).put("apps", apps)
        .put("message_id", id).put("version", version).put("variant", variant ?: JSONObject.NULL).put("preview", false)
        .put("not_before", notBefore).put("not_after", notAfter).put("message", message)

    /** What `GET /v1/sdk/rich-push/designs/{id}` answers. */
    fun envelope(document: JSONObject, signer: Signer = TestKeys.LIVE, revocations: JSONArray? = null): JSONObject {
        val signed = Canonical.write(document)
        val e = JSONObject().put("id", document.get("message_id")).put("version", document.get("version")).put("variant", document.get("variant"))
            .put("signed", signed).put("signatures", JSONArray().put(signer.sign("inapp-message", signed)))
        revocations?.let { e.put("revocations", it) }
        return e
    }

    /** A design push's data, as FCM hands it over. */
    fun push(vararg extra: Pair<String, String>, version: Int = 3): Map<String, String> = mapOf(
        "cg_t" to "rp", "cg_d" to DELIVERY, "cg_m" to ID, "cg_v" to version.toString(), "cg_g" to GROUP,
        "cg_ft" to "Your reward is ready", "cg_fb" to "Open the app to claim it",
    ) + extra
}

/** Clikgate, as the add-on's network sees it: answers by path, and every call written down. */
/** A phone on Wi-Fi: the test system's default network is a 2G one, on which no picture is downloaded. */
internal fun roomyNetwork(context: android.content.Context) {
    val cm = context.getSystemService(android.content.Context.CONNECTIVITY_SERVICE) as android.net.ConnectivityManager
    org.robolectric.Shadows.shadowOf(cm).setActiveNetworkInfo(
        org.robolectric.shadows.ShadowNetworkInfo.newInstance(
            android.net.NetworkInfo.DetailedState.CONNECTED, android.net.ConnectivityManager.TYPE_WIFI, 0, true, android.net.NetworkInfo.State.CONNECTED,
        ),
    )
}

internal open class FakeNet(var ctx: ClikgateRequestContext? = Designs.LIVE) : Net() {
    val answers = HashMap<String, Answer>()
    val calls = ArrayList<Triple<String, String, String?>>()
    /** The tag sent with each call (If-None-Match), in order. */
    val tags = ArrayList<String?>()

    override fun context(waitMs: Long): ClikgateRequestContext? = ctx

    override fun call(ctx: ClikgateRequestContext, method: String, path: String, body: ByteArray?, maxBytes: Int, timeMs: Long, etag: String?): Answer? {
        calls += Triple(method, path, body?.let { String(it, Charsets.UTF_8) })
        tags += etag
        return answers[path] ?: answers[path.substringBefore('?')]
    }

    fun answer(path: String, status: Int, body: String) {
        answers[path] = Answer(status, body.toByteArray(Charsets.UTF_8))
    }

    fun answer(path: String, status: Int, body: ByteArray) {
        answers[path] = Answer(status, body)
    }
}
