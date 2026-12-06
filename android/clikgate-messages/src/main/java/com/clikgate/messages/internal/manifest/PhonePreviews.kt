package com.clikgate.messages.internal.manifest

import android.graphics.Bitmap
import android.os.Build
import android.view.View
import com.clikgate.messages.internal.gate.Compatibility
import com.clikgate.messages.internal.runtime.MessagePicture
import com.clikgate.messages.internal.runtime.MessagePictures
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.MsgLog
import java.io.ByteArrayOutputStream
import java.lang.ref.WeakReference
import org.json.JSONArray
import org.json.JSONObject

/**
 * "Preview on my phone": a paired phone sends the dashboard a picture of the previewed message alone, with how it
 * came out here (it fits, no text is cut off, every image is drawn) and what the phone is. Only from a phone that
 * is paired with the dashboard, in a test build or in the app from the store; never from a phone that isn't. Each
 * look of a message (light or dark, text size, language, width) is sent once.
 *
 * The picture is taken on the main thread (the message alone, see [MessagePictures]), turned into a PNG on a work
 * thread and recycled there, and sent on the network thread.
 */
internal object PhonePreviews {
    /** The looks sent, or on their way. Main thread. */
    private val sent = HashSet<String>()
    /** Fingerprints the server said are out of date: the message was changed in the dashboard since. Main thread. */
    private val stale = HashSet<String>()
    /** The server said this phone may not send previews (it isn't paired): none for the rest of the launch. */
    private var refused = false

    /** [view] (main thread) shows the preview [ref], whose manifest entry carries [fingerprint], in [language]. */
    fun ask(ref: MessageRef, view: View, fingerprint: String, language: String?) {
        if (refused || fingerprint in stale) return
        MessageThreads.postMain(Ask(ref, WeakReference(view), fingerprint, language), FIRST_MS)
    }

    /**
     * A story's part [partId] ([index] of [count]) came up in the preview [ref], shown in [view]: its picture and
     * checks are taken, and once every part has been (or the story leaves early, [left]), the first part's picture
     * goes with the checks of each part. Main thread.
     */
    fun askPart(ref: MessageRef, showId: Long, view: View?, fingerprint: String, language: String?, partId: String?, index: Int, count: Int, left: Boolean) {
        if (refused || fingerprint in stale) return
        val story = stories.getOrPut(showId) { StoryChecks(ref, fingerprint, language, count) }
        if (left) return story.finish(view)
        if (view == null || partId == null) return
        MessageThreads.postMain(Ask(ref, WeakReference(view), fingerprint, language, story, partId), FIRST_MS)
    }

    /** What a story's preview gathers part by part. Main thread. */
    private class StoryChecks(val ref: MessageRef, val fingerprint: String, val language: String?, val count: Int) {
        val parts = LinkedHashMap<String, JSONObject>()
        var first: MessagePicture? = null
        var widthDp = 0
        var done = false

        fun add(partId: String, picture: MessagePicture, widthDp: Int) {
            if (done) return picture.bitmap.recycle()
            parts[partId] = checks(picture)
            if (first == null) {
                first = picture
                this.widthDp = widthDp
            } else {
                picture.bitmap.recycle()
            }
            if (parts.size >= count) finish(null)
        }

        fun finish(view: View?) {
            if (done) return
            val picture = first ?: return
            done = true
            stories.values.remove(this)
            val details = details(ref.messageId, fingerprint, language, picture, widthDp)
            val all = JSONArray()
            var passed = true
            for ((id, c) in parts) {
                all.put(JSONObject().put("part_id", id).put("checks", c))
                for (k in c.keys()) if (!c.optBoolean(k)) passed = false
            }
            details.put("parts", all)
            // The whole story passes only when every part was seen and passed
            if (!passed || parts.size < count) details.put("checks", JSONObject().put("fits", false).put("text_not_cut_off", false).put("images_loaded", false))
            val key = ref.messageId + fingerprint + details.optJSONObject("device") + parts.keys
            if (refused || fingerprint in stale || !sent.add(key)) picture.bitmap.recycle() else send(details, picture.bitmap, key, fingerprint)
        }
    }

    /** Stories being previewed, by showing. Main thread. */
    private val stories = HashMap<Long, StoryChecks>()

    /** Takes the picture once the message has settled where it is (a place opening, a pop-up coming in). */
    private class Ask(
        val ref: MessageRef, val view: WeakReference<View>, val fingerprint: String, val language: String?,
        val story: StoryChecks? = null, val partId: String? = null,
    ) : Runnable {
        private var tries = 0

        override fun run() {
            Guard.mainDo(GuardSite.TIMER, null) {
                val v = view.get() ?: return@mainDo
                val picture = MessagePictures.take(v)
                if (picture == null) {
                    if (++tries < TRIES) MessageThreads.postMain(this, RETRY_MS)
                    return@mainDo
                }
                if (story != null && partId != null) return@mainDo story.add(partId, picture, v.resources.configuration.screenWidthDp)
                val details = details(ref.messageId, fingerprint, language, picture, v.resources.configuration.screenWidthDp)
                val look = details.optJSONObject("device").toString()
                val key = ref.messageId + fingerprint + look
                if (refused || fingerprint in stale || !sent.add(key)) picture.bitmap.recycle() else send(details, picture.bitmap, key, fingerprint)
            }
        }
    }

    private fun checks(p: MessagePicture): JSONObject =
        JSONObject().put("fits", p.fits).put("text_not_cut_off", p.textNotCutOff).put("images_loaded", p.imagesLoaded)

    private fun details(id: String, fingerprint: String, language: String?, p: MessagePicture, widthDp: Int): JSONObject {
        val config = MessagesRuntime.tracker.current?.resources?.configuration
        val device = JSONObject().put("model", clean(Build.MODEL, ".,", 80) ?: "Android")
            .put("screen_width", widthDp.coerceIn(200, 3000)).put("appearance", if (p.dark) "dark" else "light")
            .put("text_scale", p.textScale.coerceIn(0.5f, 4f).toDouble())
            // A phone or a tablet, and how it was held
            .put("device_type", Rules.deviceType())
            .put("orientation", if (config?.orientation == android.content.res.Configuration.ORIENTATION_LANDSCAPE) "landscape" else "portrait")
        clean(Build.VERSION.RELEASE, "", 40)?.let { device.put("os_version", it) }
        if (language != null && LANGUAGE.matches(language)) device.put("language", language)
        val checks = checks(p)
        // The app's own framework: views and Compose are both drawn by the native Android SDK; an app made with
        // React Native or Flutter says so through the package that wraps this add-on
        return JSONObject().put("message_id", id).put("fingerprint", fingerprint).put("framework", Compatibility.framework)
            .put("device", device).put("checks", checks)
    }

    /** [text] with only letters, digits, `_`, spaces, `( ) + / -` and [more] kept, at most [most] long; null when empty. */
    private fun clean(text: String?, more: String, most: Int): String? {
        val out = StringBuilder()
        for (c in text ?: return null) out.append(if (c.isLetterOrDigit() || c == '_' || c in " ()+/-" || c in more) c else ' ')
        return out.toString().trim().take(most).trim().ifEmpty { null }
    }

    private fun send(details: JSONObject, bitmap: Bitmap, key: String, fingerprint: String) {
        val lost = { MessageThreads.onMain { sent.remove(key) } }
        MessageThreads.onWork({ bitmap.recycle(); lost() }) {
            val png = try {
                png(bitmap)
            } finally {
                bitmap.recycle()
            }
            if (png == null) {
                lost()
                return@onWork
            }
            val boundary = "clikgate" + java.util.UUID.randomUUID().toString().replace("-", "")
            val body = ByteArrayOutputStream()
            fun part(name: String, extra: String) {
                body.write("--$boundary\r\nContent-Disposition: form-data; name=\"$name\"$extra\r\n\r\n".toByteArray())
            }
            part("details", "")
            body.write(details.toString().toByteArray(Charsets.UTF_8))
            body.write("\r\n".toByteArray())
            part("picture", "; filename=\"message.png\"\r\nContent-Type: image/png")
            body.write(png)
            body.write("\r\n--$boundary--\r\n".toByteArray())
            val headers = mapOf("Content-Type" to "multipart/form-data; boundary=$boundary")
            MessageThreads.onNetwork(lost) {
                // Never from a phone that isn't paired, whatever happened since the picture was taken
                val paired = MessagesRuntime.gate.let { it.isActive && it.isPaired }
                val status = if (paired) MessagesRuntime.http.call("POST", PATH, body.toByteArray(), headers, 16 * 1024)?.status ?: 0 else 403
                MessageThreads.onMain { answered(status, key, fingerprint) }
            }
        }
    }

    /** A PNG of at most [MAX_BYTES] (halved in size until it fits, at most twice), or null. Work thread. */
    private fun png(bitmap: Bitmap): ByteArray? {
        var b = bitmap
        try {
            for (round in 0..2) {
                val out = ByteArrayOutputStream()
                if (!b.compress(Bitmap.CompressFormat.PNG, 100, out)) return null
                if (out.size() <= MAX_BYTES) return out.toByteArray()
                if (round == 2) break
                val smaller = Bitmap.createScaledBitmap(b, maxOf(1, b.width / 2), maxOf(1, b.height / 2), true)
                if (b !== bitmap) b.recycle()
                b = smaller
            }
            return null
        } finally {
            if (b !== bitmap) b.recycle()
        }
    }

    private fun answered(status: Int, key: String, fingerprint: String) {
        when {
            status in 200..299 -> MsgLog.d("phone preview sent")
            // The message was changed in the dashboard after this phone got it: the new version comes with a fresh
            // manifest, and is sent when it is drawn
            status == 409 -> {
                stale.add(fingerprint)
                MsgLog.d("phone preview out of date: asking for the manifest again")
                MessageThreads.onState { Messages.fetch() }
            }
            status == 403 -> {
                refused = true
                MsgLog.d("phone preview refused: this phone isn't paired with the dashboard")
            }
            else -> {
                // Not sent: a later drawing of the message may try again
                sent.remove(key)
                MsgLog.d("phone preview not sent ($status)")
            }
        }
    }

    /** Tests only. */
    fun resetForTests() {
        sent.clear()
        stale.clear()
        stories.clear()
        refused = false
    }

    private const val PATH = "/v1/sdk/inapp/previews"
    private const val FIRST_MS = 600L
    private const val RETRY_MS = 400L
    private const val TRIES = 8
    private const val MAX_BYTES = 3 * 1024 * 1024
    private val LANGUAGE = Regex("^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8}){0,2}$")
}
