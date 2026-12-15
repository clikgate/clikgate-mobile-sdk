package com.clikgate.messages.internal.events

import com.clikgate.messages.internal.assets.MessageHttp
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.MsgLog
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SmallFiles
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject

/**
 * Views, taps, dismissals, slide views and skipped messages, on their way to Clikgate.
 *
 * - **Offline first.** Every event is kept in a small file (per SDK key and mode) and sent in batches of up to 100
 *   when the phone can reach Clikgate; it stays until the server took it. Events older than 7 days are dropped.
 * - **Sent once.** Each event has an id made on the phone; the server stores each id once, so a batch sent again
 *   after a lost answer counts nothing twice.
 * - **Nothing personal.** Message, slide, button and link ids, the action type, the reason, the language code,
 *   times and visibility: never text, values, screen content, or device or person ids.
 *
 * State thread only (sending happens on the network thread).
 */
internal class EventQueue(private val http: () -> MessageHttp, private val online: () -> Boolean, private val clock: () -> Long) {
    private val pending = ArrayList<JSONObject>()
    private var file: File? = null
    private var sending = false
    private var failures = 0
    private var flushAt = 0L
    private val iso = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.ROOT).also { it.timeZone = TimeZone.getTimeZone("UTC") }

    val size: Int get() = pending.size

    /** Where events are kept; what the file holds is added to what is waiting. */
    fun use(at: File?) {
        file = at
        val saved = try {
            at?.let { SmallFiles.text(it, MAX_FILE - 1L) }?.let { JSONArray(it) }
        } catch (_: Throwable) {
            null
        }
        if (saved != null) {
            val known = pending.mapTo(HashSet()) { it.optString("event_id") }
            for (i in 0 until saved.length()) saved.optJSONObject(i)?.takeIf { it.optString("event_id") !in known }?.let { pending.add(it) }
        }
        dropOld()
    }

    /** Forgets everything waiting (the SDK key or its mode changed). */
    /** Tests only: the events still waiting to be sent. State thread. */
    fun waitingForTests(): List<JSONObject> = ArrayList(pending)

    fun clear() {
        pending.clear()
        sending = false
        failures = 0
        flushAt = 0
        file?.delete()
        file = null
    }

    /** One event; [fields] are its own fields (`slide_id`, `button_id`, `reason`…). */
    fun add(type: String, ref: MessageRef, fields: JSONObject?) {
        if (!ID.matches(ref.messageId)) return
        val e = fields ?: JSONObject()
        e.put("event_id", UUID.randomUUID().toString()).put("type", type).put("message_id", ref.messageId)
            .put("occurred_at", iso.format(Date(clock()))).put("preview", ref.preview)
        if (ref.version >= 1) e.put("version", ref.version)
        ref.variant?.let { e.put("variant", it) }
        ref.placeKey?.let { if (!e.has("place_key")) e.put("place_key", it) }
        // Which grant of a flow the message came with (not on a slide's or a story's own events)
        ref.grant?.let { if (!type.startsWith("inapp_s")) e.put("grant_id", it) }
        pending.add(e)
        while (pending.size > MAX_KEPT) pending.removeAt(0)
        MsgLog.d("${ref.messageId}: $type")
        save()
        schedule(FLUSH_DELAY_MS)
    }

    private fun schedule(delayMs: Long) {
        val now = clock()
        val at = now + delayMs
        // A flush is already due by then
        if (flushAt in now..at) return
        flushAt = at
        val task = MessageThreads.onStateLater(delayMs) {
            flushAt = 0
            flush()
        }
        if (task == null) flushAt = 0
    }

    /** Sends what is waiting, a batch at a time, while the module may use the network. */
    fun flush() {
        dropOld()
        // Once repeated errors have stopped the module, what waits is kept for the next launch
        if (sending || pending.isEmpty() || !online() || Safety.tripped) return
        sending = true
        val batch = ArrayList(pending.subList(0, minOf(BATCH, pending.size)))
        val ids = batch.mapTo(HashSet()) { it.optString("event_id") }
        val body = JSONObject().put("events", JSONArray(batch)).toString().toByteArray(Charsets.UTF_8)
        val back = { status: Int -> MessageThreads.onState { sent(ids, status) } }
        MessageThreads.onNetwork({ back(0) }) {
            back(http().call("POST", MessageHttp.PREFIX + "events", body, emptyMap(), 16 * 1024)?.status ?: 0)
        }
    }

    private fun sent(ids: Set<String>, status: Int) {
        sending = false
        MsgLog.d("events: ${ids.size} sent ($status)")
        // Taken, or refused for good (a 4xx other than "too many" and "timeout"): either way, never again
        val done = status in 200..299 || (status in 400..499 && status != 408 && status != 429)
        if (status in 200..299) com.clikgate.messages.internal.manifest.Updates.ok()
        if (done) {
            pending.removeAll { it.optString("event_id") in ids }
            failures = 0
            save()
        } else {
            failures++
        }
        if (pending.isNotEmpty()) schedule(if (done) 200L else minOf(300_000L, 5_000L shl minOf(failures, 6)))
    }

    private fun dropOld() {
        val oldest = clock() - MAX_AGE_MS
        pending.removeAll { e -> (com.clikgate.messages.internal.layout.IsoTime.parse(e.optString("occurred_at")) ?: 0L) < oldest }
    }

    private fun save() {
        val f = file ?: return
        try {
            SmallFiles.write(f, JSONArray(pending).toString().toByteArray(Charsets.UTF_8), sync = false)
        } catch (_: Throwable) {
        }
    }

    companion object {
        const val MAX_AGE_MS = 7 * 24 * 60 * 60 * 1000L
        private const val BATCH = 100
        private const val MAX_KEPT = 2_000
        private const val MAX_FILE = 4L * 1024 * 1024
        private const val FLUSH_DELAY_MS = 2_000L
        private val ID = Regex("^iam_[0-9A-Za-z]{26}$")
    }
}
