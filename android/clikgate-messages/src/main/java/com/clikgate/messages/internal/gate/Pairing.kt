package com.clikgate.messages.internal.gate

import com.clikgate.messages.internal.assets.MessageHttp
import com.clikgate.messages.internal.safety.MessageThreads
import org.json.JSONObject

/**
 * Pairing a test phone with the dashboard ("Preview on my phone", "Show now"). The dashboard's QR code holds
 * `clikgate-pair:<code>`; a debug build scans it (or the code is typed in) and the phone sends the code to
 * `POST /v1/sdk/inapp/pair`.
 *
 * Only an app built with a test SDK key can pair. With a live key nothing is sent at all. A paired phone wakes
 * the message module even before anything is published, so drafts can be previewed.
 */
internal object Pairing {
    const val PREFIX = "clikgate-pair:"
    private const val PATH = MessageHttp.PREFIX + "pair"

    /**
     * The pairing code in a scanned or typed text: what follows `clikgate-pair:` (or the bare code), 6 to 12
     * letters and digits, in capitals. Null when the text isn't a pairing code.
     */
    fun codeFrom(text: String?): String? {
        val raw = (text ?: return null).trim()
        val code = if (raw.startsWith(PREFIX, ignoreCase = true)) raw.substring(PREFIX.length) else raw
        if (code.length !in 6..12 || !code.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' }) return null
        return code.uppercase()
    }

    /**
     * Sends [code] and, when the server accepts it, keeps this phone awake for previews. [done] runs on the main
     * thread with true when the phone is paired. Any thread.
     */
    fun pair(code: String, http: MessageHttp, gate: ActivationGate, done: (Boolean) -> Unit) {
        val finish = { ok: Boolean -> MessageThreads.onMain { done(ok) } }
        val valid = codeFrom(code) ?: return finish(false)
        MessageThreads.onNetwork({ finish(false) }) {
            // A live key never pairs, and never even asks
            val key = http.context()?.sdkKey
            if (key == null || !ActivationGate.isTestKey(key)) return@onNetwork finish(false)
            val body = JSONObject().put("code", valid).toString().toByteArray(Charsets.UTF_8)
            val answer = http.call("POST", PATH, body, emptyMap(), 4 * 1024)
            val paired = answer != null && answer.status == 200 && try {
                JSONObject(String(answer.body, Charsets.UTF_8)).optBoolean("paired", false)
            } catch (_: Throwable) {
                false
            }
            if (paired) MessageThreads.onState { gate.paired(key) }
            finish(paired)
        }
    }
}
