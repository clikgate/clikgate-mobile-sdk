package com.clikgate.messages.internal.gate

import android.os.Build
import com.clikgate.messages.internal.assets.MessageHttp
import com.clikgate.messages.internal.safety.MessageThreads
import java.security.SecureRandom
import org.json.JSONObject

/**
 * Pairing a phone with the dashboard as a preview phone ("Preview on my phone", "Show now"). The dashboard's QR
 * code holds `clikgate-pair:<code>`; the app hands that text (or the bare code) over, and the phone sends the
 * code to `POST /v1/sdk/inapp/pair` with its model, which the dashboard shows to whoever confirms the phone.
 *
 * It works in a test build (a test SDK key) and in the app from the store (a live SDK key). A code works once and
 * for ten minutes. A phone is paired only by the person holding it, on a screen that names the app and says what
 * pairing does: the add-on's own question before a code the app hands over is sent or a link pairs
 * ([PairingConfirm]; the dashboard's pairing link: [PairByClick]), or the screen a code is typed on
 * ([PairingEntry]).
 *
 * With the code goes this phone's **preview ID**, which the phone makes itself for each pairing, from 160 random
 * bits: a preview of a draft is signed for one phone's preview ID, and only that phone shows it. Clikgate learns
 * the ID and never chooses it, so nobody can have one signed preview meant for two phones. A phone whose code
 * was taken is a preview phone from then on: it wakes the message module even before anything is published, so
 * that drafts can be previewed. Nothing reaches it until the phone has been confirmed in the dashboard, and
 * nothing but what the organisation signed for it.
 */
internal object Pairing {
    const val PREFIX = "clikgate-pair:"
    private const val PATH = MessageHttp.PREFIX + "pair"
    private const val UNPAIR_PATH = MessageHttp.PREFIX + "unpair"

    /** What the pairing call may say of the phone's model: at most this many characters. */
    const val MAX_MODEL = 80
    private const val ID_PREFIX = "pvw_"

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
     * The phone's model as the system names it ("Pixel 8", "SM-A515F"), for the dashboard's "Pair this phone?":
     * letters and digits of ASCII, spaces and `_ . , ( ) + / ' -` only, at most [MAX_MODEL] characters. Null when
     * nothing is left of it.
     */
    fun model(name: String? = Build.MODEL): String? {
        val out = StringBuilder()
        for (c in name ?: return null) {
            val kept = c in 'a'..'z' || c in 'A'..'Z' || c in '0'..'9' || c in "_.,()+/'-"
            // Anything else reads as a space, and spaces never come in a row
            if (kept) out.append(c) else if (out.isNotEmpty() && out[out.length - 1] != ' ') out.append(' ')
        }
        return out.toString().take(MAX_MODEL).trim().ifEmpty { null }
    }

    /** A new preview ID: `pvw_` and 160 bits from the system's secure random source, as 32 letters and digits. */
    fun newPreviewId(): String {
        val bits = ByteArray(20)
        SecureRandom().nextBytes(bits)
        return ID_PREFIX + SigningKeys.base32Encode(bits)
    }

    /**
     * True when the pairing call's answer [body] says the code was taken with the preview ID [id] the phone
     * sent. An answer that names another preview ID isn't one: the phone's ID is never chosen for it.
     */
    fun taken(body: ByteArray, id: String): Boolean = try {
        val answer = JSONObject(String(body, Charsets.UTF_8))
        !answer.has("preview_id") || answer.opt("preview_id") == id
    } catch (_: Throwable) {
        false
    }

    /**
     * Sends [code] with a preview ID made for this pairing and, when the server takes them, keeps the ID and keeps
     * the phone awake for previews. [done] runs on the main thread with true when the phone is a preview phone
     * now (whoever made the code still confirms the phone in the dashboard before a preview is sent to it). Any
     * thread.
     */
    fun pair(code: String, http: MessageHttp, gate: ActivationGate, done: (Boolean) -> Unit) {
        val finish = { ok: Boolean -> MessageThreads.onMain { done(ok) } }
        val valid = codeFrom(code) ?: return finish(false)
        MessageThreads.onNetwork({ finish(false) }) {
            // A code works once: it isn't spent on a phone that couldn't keep the pairing or show a preview
            if (!gate.canPair()) return@onNetwork finish(false)
            // When the core makes no calls (opted out, no consent), neither does pairing
            val key = http.context()?.sdkKey ?: return@onNetwork finish(false)
            val id = newPreviewId()
            val ask = JSONObject().put("code", valid).put("preview_id", id)
            model()?.let { ask.put("device_model", it) }
            val answer = http.call("POST", PATH, ask.toString().toByteArray(Charsets.UTF_8), emptyMap(), 4 * 1024)
            if (answer == null || answer.status != 200 || !taken(answer.body, id)) return@onNetwork finish(false)
            // Paired once the preview ID is kept: a phone that can't keep it couldn't take a preview
            MessageThreads.onState({ finish(false) }) { finish(gate.paired(key, id)) }
        }
    }

    /**
     * The person unpairs this phone: it forgets its preview ID and its pairing at once, and Clikgate is told
     * (`POST /v1/sdk/inapp/unpair`), so the dashboard lists the phone no more. The phone is unpaired whether or
     * not that call gets through. Nothing is sent from a phone that wasn't paired. Any thread.
     */
    fun unpair(http: MessageHttp, gate: ActivationGate) {
        MessageThreads.onState {
            val id = gate.unpair() ?: return@onState
            MessageThreads.onNetwork {
                val ask = JSONObject().put("preview_id", id)
                http.call("POST", UNPAIR_PATH, ask.toString().toByteArray(Charsets.UTF_8), emptyMap(), 4 * 1024)
            }
        }
    }
}
