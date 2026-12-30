package com.clikgate.messages.richpush.internal

import com.clikgate.messages.internal.gate.ActivationGate
import com.clikgate.messages.internal.gate.MessageSeal
import com.clikgate.messages.internal.gate.SealFailure
import com.clikgate.messages.internal.gate.SealedMessage
import com.clikgate.messages.internal.gate.SigningKeys
import com.clikgate.messages.internal.gate.SigningState
import java.io.File
import org.json.JSONObject

/**
 * The signature check of a rich push design: Clikgate Engage's own check of an in-app message, run unchanged on the
 * design (which is signed as an in-app message document), with three differences. The design must say it is a
 * rich push (`format: rich_push`, checked when it is read); its id, version and variant must be the ones the push
 * named; and an older version than one drawn before is still drawn (a push can arrive after a newer version was
 * published), so the version memory isn't kept.
 *
 * The keys are the organisation's own public keys built into the app (the ones given to Clikgate Engage), minus
 * those revoked, whether the notice came with an in-app manifest or with a design. There is no key of Clikgate's.
 */
internal class DesignSeal(
    private val keys: List<String>,
    private val mode: String,
    private val identifier: String,
    /** Clikgate Engage's folder (its revocations are read, never written). */
    private val engageRoot: File,
    /** The add-on's own folder (revocations that came with designs). */
    private val root: File,
) {
    /** The signed `message`, or the reason (one of [Fallback]) it can't be drawn. Never throws. */
    fun open(envelope: JSONObject, push: Push, nowMs: Long): Any = try {
        val engage = SigningState(SigningState.fileFor(engageRoot, mode))
        val trusted = SigningKeys.read(keys).filter { !engage.isRevoked(it.keyId) }
        if (trusted.none { it.fits(mode) }) {
            Fallback.SIGNATURE
        } else {
            root.mkdirs()
            val own = SigningState(SigningState.fileFor(root, mode))
            val seal = MessageSeal(trusted, mode, identifier, own)
            seal.revocations(envelope.optJSONArray("revocations"))
            // Only the revocations are written down: the versions the check notes below never are
            own.save()
            val entry = JSONObject().put("id", push.designId).put("version", push.version).put("variant", push.variant ?: JSONObject.NULL)
                .put("signed", envelope.opt("signed")).put("signatures", envelope.opt("signatures"))
            when (val out = seal.open(entry, nowMs, null, false, null)) {
                is SealedMessage -> if (out.notBeforeMs > nowMs) Fallback.OTHER else out.message
                SealFailure.WRONG_APP -> Fallback.WRONG_APP
                SealFailure.EXPIRED -> Fallback.EXPIRED
                SealFailure.MALFORMED -> Fallback.OTHER
                else -> Fallback.SIGNATURE
            }
        }
    } catch (_: Throwable) {
        Fallback.OTHER
    }

    companion object {
        const val MAX_BYTES = 64 * 1024

        fun modeOf(sdkKey: String): String = if (ActivationGate.isTestKey(sdkKey)) ActivationGate.MODE_TEST else ActivationGate.MODE_LIVE
    }
}

/** Why the plain version was shown (sent as a code, never with any text of the push). */
internal object Fallback {
    const val UNAVAILABLE = "design_unavailable"
    const val SIGNATURE = "signature_invalid"
    const val WRONG_APP = "wrong_app"
    const val EXPIRED = "expired"
    const val ASSET = "asset_failed"
    const val VALUE = "value_invalid"
    const val RENDER = "render_failed"
    const val TIMEOUT = "timeout"
    const val OTHER = "other"
}
