package com.clikgate.messages.internal.gate

import android.app.Activity
import android.widget.Toast
import com.clikgate.messages.R
import com.clikgate.messages.internal.assets.MessageHttp
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageThreads
import org.json.JSONObject

/** The Clikgate link that brought the person to the app last, as the Clikgate SDK names it. */
internal class OpenedLink(@JvmField val clickId: String, @JvmField val linkId: String)

/**
 * Pairing a phone with the dashboard by the dashboard's pairing link. The QR code of "Preview on my phone" is a
 * Clikgate link on the organisation's own link domain, so it opens the app like any of its links, and the
 * Clikgate SDK takes it like any link the app hands it: the app needs no code for pairing.
 *
 * This add-on sees no link. After the app came to the front it asks the SDK, a few times, which link brought the
 * person last (what `Clikgate.attributionMetadata()` says: a read from memory, no call and no file), and looks
 * whether that is a pairing link: its link ID has a form no other link's ID has. Any other link, and no link,
 * cause nothing at all: no call, no file, no thread, nothing on screen.
 *
 * A link alone pairs nothing. The person is asked first, on a small screen that names the app and says what
 * pairing does, and only "Pair" sends the click to Clikgate, with a preview ID the phone makes at that moment
 * (`POST /v1/sdk/inapp/pair-by-click`). Whoever made the code still confirms the phone in the dashboard.
 *
 * One click is asked about once. The answer is remembered, across launches too (the SDK goes on naming the
 * same click until another link is opened), unless no answer came from Clikgate: then the click is asked about
 * again the next time the app is started.
 *
 * Main thread, but for the call itself.
 */
internal class PairByClick(
    private val core: () -> CoreAccess,
    private val gate: ActivationGate,
    private val http: () -> MessageHttp,
    /** The app's screen in front, when one is. */
    private val screen: () -> Activity?,
) {
    private var round = 0
    private var busy = false

    /** The pairing click that has had its turn in this launch. */
    private var dealt: String? = null

    /** The app is in front (or was just started): look which link brought the person, a few times. */
    fun appInFront() {
        val turn = ++round
        for (delay in LOOK_MS) {
            MessageThreads.postMain({ Guard.mainDo(GuardSite.LIFECYCLE, null) { if (turn == round) look() } }, delay)
        }
    }

    /** The app left the front: nothing is looked for until it is back. */
    fun appAway() {
        round++
    }

    private fun look() {
        // Not in an app that switched messages off, nor with a Clikgate SDK the add-on doesn't run with
        if (busy || PairingConfirm.showing || !gate.enabledInCode || gate.refusal != null) return
        // What the SDK remembers of the last link. An SDK too old to say it knows no pairing links either
        val link = try {
            core().lastLink()
        } catch (_: LinkageError) {
            null
        } ?: return
        if (link.clickId == dealt || !isPairingLink(link.linkId) || !isPairingClick(link.clickId)) return
        busy = true
        // Was this click asked about in an earlier launch, and could this phone be a preview phone at all? One
        // look at the add-on's own small file, off the main thread
        MessageThreads.onState({ MessageThreads.onMain { busy = false } }) {
            val known = gate.pairingClickKnown(link.clickId)
            val can = !known && gate.canPair()
            MessageThreads.onMain {
                Guard.mainDo(GuardSite.LIFECYCLE, null) {
                    busy = false
                    if (known) dealt = link.clickId else if (can) ask(link)
                }
            }
        }
    }

    private fun ask(link: OpenedLink) {
        if (link.clickId == dealt) return
        // Nobody to ask while no screen of the app is in front: the click is looked at again
        val activity = screen() ?: return
        if (PairingConfirm.show(activity) { yes -> answered(link, yes) }) dealt = link.clickId
    }

    /** [yes]: true for "Pair", false for "Not now", null when the question went with its screen. */
    private fun answered(link: OpenedLink, yes: Boolean?) {
        if (yes == null) {
            // Asked again on the next screen
            dealt = null
            appInFront()
            return
        }
        if (!yes) {
            MessageThreads.onState { gate.pairingClickAnswered(link.clickId) }
            return
        }
        MessageThreads.onNetwork({ told(link, null) }) { send(link) }
    }

    /** Network thread. */
    private fun send(link: OpenedLink) {
        // When the core makes no calls (opted out, no consent), neither does pairing
        val key = http().context()?.sdkKey ?: return told(link, null)
        val id = Pairing.newPreviewId()
        val ask = JSONObject().put("click_id", link.clickId).put("link_id", link.linkId).put("preview_id", id)
        Pairing.model()?.let { ask.put("device_model", it) }
        val answer = http().call("POST", PATH, ask.toString().toByteArray(Charsets.UTF_8), emptyMap(), 4 * 1024)
        // No answer, or one that says "later": nothing is known about the click
        if (answer == null || answer.status >= 500 || answer.status == 429 || answer.status == 408) return told(link, null)
        if (answer.status != 200 || !Pairing.taken(answer.body, id)) return told(link, false)
        // Paired once the preview ID is kept: a phone that can't keep it couldn't take a preview
        MessageThreads.onState({ told(link, null) }) { told(link, if (gate.paired(key, id)) true else null) }
    }

    /**
     * [paired]: true when the phone is a preview phone now, false when Clikgate refused the click (it was used, or
     * its ten minutes are over), null when no answer came. Any thread.
     */
    private fun told(link: OpenedLink, paired: Boolean?) {
        // A click with an answer is never asked about again; one without is, the next time the app is started
        if (paired != null) MessageThreads.onState { gate.pairingClickAnswered(link.clickId) }
        MessageThreads.onMain {
            Guard.mainDo(GuardSite.CALLBACK, null) {
                val on = screen() ?: return@mainDo
                val words = if (paired == true) R.string.clikgate_msg_pair_done else R.string.clikgate_msg_pair_failed
                Toast.makeText(on.applicationContext, words, Toast.LENGTH_LONG).show()
            }
        }
    }

    /** Tests only: as at launch. Main thread. */
    fun resetForTests() {
        busy = false
        dealt = null
        round++
    }

    companion object {
        const val PATH = MessageHttp.PREFIX + "pair-by-click"

        /** When the add-on looks, after the app came to the front: the SDK asks Clikgate about a link first. */
        private val LOOK_MS = longArrayOf(600L, 2_000L, 5_000L, 12_000L, 25_000L)
        private const val LINK = "lnk_PAIR"
        private const val CLICK = "clk_0000000000"
        private const val ID_LENGTH = 30

        /**
         * True for the ID of a pairing link: `lnk_PAIR` and 22 characters of `0-9 A-H J K M N P-T V-Z`. No other
         * link's ID has this form (a link's ID never holds an `I`).
         */
        fun isPairingLink(linkId: String): Boolean = linkId.length == ID_LENGTH && linkId.startsWith(LINK) && plain(linkId, LINK.length)

        /** True for the click of a pairing link: `clk_0000000000` and 16 of the same characters. No other click is. */
        fun isPairingClick(clickId: String): Boolean = clickId.length == ID_LENGTH && clickId.startsWith(CLICK) && plain(clickId, CLICK.length)

        private fun plain(text: String, from: Int): Boolean {
            for (i in from until text.length) {
                val c = text[i]
                if (!(c in '0'..'9' || (c in 'A'..'Z' && c != 'I' && c != 'L' && c != 'O' && c != 'U'))) return false
            }
            return true
        }
    }
}
