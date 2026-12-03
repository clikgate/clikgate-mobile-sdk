package com.clikgate.messages.internal.gate

import com.clikgate.messages.internal.safety.SmallFiles
import java.io.File
import java.security.MessageDigest
import org.json.JSONArray
import org.json.JSONObject

/**
 * What the phone remembers about signatures for good, for one mode (Live and Test are kept apart): which of the
 * organisation's main keys were revoked, and the newest version it has seen of each message.
 *
 * - **Revoked keys are never forgotten.** Nothing the module does clears them: not "Clear cache", not a change of
 *   SDK key, not an off switch.
 * - **Versions only go up.** Once a version of a message has been seen, an older signed version of it is refused,
 *   so nobody can bring back what the organisation replaced. The newest [MAX_VERSIONS] messages are remembered.
 *
 * It lives in the app's no-backup folder (not in the cache, which the system may empty), in one small file that
 * is written whole, forced to the disk, and only then put in place of the old one. State thread only.
 */
internal class SigningState(private val file: File) {
    private val revoked = LinkedHashSet<String>()
    private val versions = LinkedHashMap<String, Int>()
    private var loaded = false
    private var dirty = false
    private var lost = false

    /**
     * False when what an earlier launch saved can't be read back: a damaged file, or one that was cut short. The
     * revoked keys and the newest versions it held are gone then. That is never taken for an empty memory: nothing
     * the phone has stored may be shown, and only a manifest that comes fresh starts the memory again. It is whole
     * once that is saved ([save]).
     */
    val whole: Boolean
        get() {
            load()
            return !lost
        }

    private fun load() {
        if (loaded) return
        loaded = true
        // Never written: a phone that has seen no message yet
        if (!file.exists()) return
        val saved = try {
            SmallFiles.text(file, MAX_BYTES)?.let { JSONObject(it) }
        } catch (_: Throwable) {
            null
        }
        val keys = saved?.optJSONArray(K_REVOKED)
        val seen = saved?.optJSONObject(K_VERSIONS)
        // A file that is there holds both, however little: [save] always writes both
        if (keys == null || seen == null) {
            lost = true
            return
        }
        for (i in 0 until keys.length()) (keys.opt(i) as? String)?.let { revoked.add(it) }
        val names = seen.keys()
        while (names.hasNext()) {
            val id = names.next()
            val version = seen.optInt(id, 0)
            if (version > 0) versions[id] = version
        }
    }

    fun isRevoked(keyId: String): Boolean {
        load()
        return keyId in revoked
    }

    /** Remembers that the key [keyId] is revoked. Written by [save]. */
    fun revoke(keyId: String) {
        load()
        if (revoked.size < MAX_REVOKED && revoked.add(keyId)) dirty = true
    }

    /** The newest version seen of the message [id]; 0 when it was never seen. */
    fun newest(id: String): Int {
        load()
        return versions[id] ?: 0
    }

    /** Notes [version] of the message [id] as seen (never lowering what is remembered). Written by [save]. */
    fun saw(id: String, version: Int) {
        load()
        val before = versions.remove(id) ?: 0
        // Put back at the end: the messages seen longest ago are the first to go when the memory is full
        versions[id] = maxOf(before, version)
        if (version > before) dirty = true
        if (versions.size > MAX_VERSIONS) {
            val oldest = versions.keys.iterator()
            oldest.next()
            oldest.remove()
            dirty = true
        }
    }

    /**
     * Writes what changed, durably: true when everything noted so far is on the disk. A message may only become
     * eligible after this answered true, so a version that was shown is always a version that is remembered.
     */
    fun save(): Boolean {
        if (!dirty && !lost) return true
        val ok = try {
            val out = JSONObject().put(K_REVOKED, JSONArray(revoked.toList())).put(K_VERSIONS, JSONObject(versions as Map<*, *>))
            SmallFiles.write(file, out.toString().toByteArray(Charsets.UTF_8), sync = true)
        } catch (_: Throwable) {
            false
        }
        if (ok) {
            dirty = false
            lost = false
        }
        return ok
    }

    companion object {
        /** At least this many messages' versions are kept before the oldest is let go. */
        const val MAX_VERSIONS = 10_000
        private const val MAX_REVOKED = 64
        private const val MAX_BYTES = 2L * 1024 * 1024
        private const val K_REVOKED = "revoked"
        private const val K_VERSIONS = "versions"

        /** The file for [mode] (`live` or `test`) under the module's folder [root]. */
        fun fileFor(root: File, mode: String): File = File(root, "signing-$mode.json")
    }
}

/** Why a message's signature check failed. The report says `signature_invalid` for all; this goes to the debug log. */
internal enum class SealFailure(@JvmField val code: String) {
    MALFORMED("malformed"),
    UNKNOWN_KEY("unknown_key"),
    KEY_REVOKED("key_revoked"),
    WRONG_MODE("wrong_mode"),
    BAD_SIGNATURE("bad_signature"),
    WRONG_APP("wrong_app"),
    WRONG_DEVICE("wrong_device"),
    EXPIRED("expired"),
    OLDER_VERSION("older_version"),
}

/** A message whose signature check passed: everything the phone draws and does comes from [message]. */
internal class SealedMessage(
    @JvmField val id: String,
    @JvmField val version: Int,
    @JvmField val variant: String?,
    /** A preview of a draft, signed for this very phone: shown from the dashboard only, and never counted. */
    @JvmField val preview: Boolean,
    /** The signed start in milliseconds; 0 for none. Before it the message isn't shown ([MessageSeal.mayShow]). */
    @JvmField val notBeforeMs: Long,
    /** The signed end in milliseconds; 0 for "No end date". After it the message is never shown. */
    @JvmField val notAfterMs: Long,
    @JvmField val message: JSONObject,
    /** SHA-256 of the signed bytes (64 hex) and the key that signed them, to recognise bytes checked before. */
    @JvmField val digest: String,
    @JvmField val keyId: String,
)

/**
 * The signature check. Every message in a manifest carries the signature of the organisation's own signing
 * service, and a message is used only when that signature verifies with one of the public keys built into the
 * app. The manifest itself is trusted for nothing: it can list, order or withhold signed messages, never change
 * one.
 *
 * For each message, in this order ([open]):
 * 1. the signed text is at most 1 MB;
 * 2. one of its signatures (at most 8 are looked at) was made by a built-in key that isn't revoked and fits the
 *    app's mode, over the signing input for this exact text;
 * 3. the text is a message document: exactly its twelve keys, version 1;
 * 4. it is for this mode, and for this app (or for every app of the organisation);
 * 5. its ID, version and variant are the ones the manifest lists it under;
 * 6. a preview of a draft names the one phone it was signed for: it is taken only by the phone with that preview
 *    ID, in a test build and in the app from the store alike;
 * 7. its signed end hasn't passed (a published Test message that the dashboard asked a paired test phone to show
 *    may be shown outside its window; a preview never, and nothing with a live key);
 * 8. it isn't older than a version of the same message this phone has already seen (a preview is neither
 *    compared nor remembered).
 *
 * State thread. Never throws.
 */
internal class MessageSeal(
    private val keys: List<TrustedKey>,
    /** `live` or `test`, from the SDK key. */
    private val mode: String,
    /** The app's own package name, from the system. */
    private val identifier: String,
    private val state: SigningState,
    /** What a message's list of apps calls this system. Only the shared test cases ever say anything else. */
    private val platform: String = PLATFORM,
) {
    /** Signatures of the manifest being read that named a built-in key and didn't hold. */
    private var failures = 0

    /** True when the app has a key that can sign for its mode: without one, no message can ever be shown. */
    val usable: Boolean get() = keys.any { it.fits(mode) }

    /** The IDs of the app's keys, for the setup report. */
    val keyIds: List<String> get() = keys.map { it.keyId }.distinct().sorted()

    /** The IDs of the keys that can sign a message now: the app's own, for its mode, and not revoked. State thread. */
    fun signers(): Set<String> = keys.filter { it.fits(mode) && !state.isRevoked(it.keyId) }.mapTo(HashSet()) { it.keyId }

    /**
     * Takes in the manifest's revocation notices, before any message is looked at. A notice counts only when a
     * built-in backup key signed it and it names a built-in main key: then that key is revoked for good, and
     * every signature naming it is ignored from now on. Anything else has no effect, so nobody but the
     * organisation can issue one.
     */
    fun revocations(list: JSONArray?) {
        failures = 0
        for (i in 0 until minOf(list?.length() ?: 0, MAX_NOTICES)) {
            try {
                val notice = list!!.optJSONObject(i) ?: continue
                val signed = notice.opt("signed") as? String ?: continue
                if (signed.length > MAX_NOTICE_CHARS) continue
                val signer = signerOf(digestOf(signed.toByteArray(Charsets.UTF_8)), notice.opt("signatures"), PURPOSE_REVOCATION, backupOnly = true, known = null)
                if (signer !is TrustedKey) continue
                // The text reads as a notice: exactly its five keys, each of the right kind
                val body = JSONObject(signed)
                if (body.opt("v") != 1 || body.opt("type") != "revocation" || body.length() != 5) continue
                if (!word(body.opt("org"), 64, ID_SIGNS) || whole(body, "issued_at", 0, MAX_TIME) == null) continue
                val named = body.opt("revoked_kid") as? String ?: continue
                if (named.length != 16 || !named.all { it in 'a'..'z' || it in '2'..'7' }) continue
                if (keys.any { it.keyId == named && it.role == KeyRole.LIVE }) state.revoke(named)
            } catch (_: Throwable) {
                // A notice that can't be read is no notice
            }
        }
    }

    /**
     * Checks one entry of the manifest. Returns the [SealedMessage], or the [SealFailure].
     *
     * [nowMs] is the phone's clock. [previewId]: this phone's own preview ID while it is paired with the dashboard
     * as a preview phone, else null. [asked]: the dashboard asked this paired test phone to show this very message
     * now ("Show now"). [known] says which key signed the bytes with a given digest when this phone checked and
     * stored them before (null: never), so bytes read back from the phone's own storage aren't put through the
     * slow part of the check twice; the key must still be trusted, unrevoked and of the right mode.
     */
    fun open(entry: JSONObject, nowMs: Long, previewId: String?, asked: Boolean, known: ((String) -> String?)?): Any = try {
        check(entry, nowMs, previewId, asked, known)
    } catch (_: Throwable) {
        SealFailure.MALFORMED
    }

    private fun check(entry: JSONObject, nowMs: Long, previewId: String?, asked: Boolean, known: ((String) -> String?)?): Any {
        val signed = entry.opt("signed") as? String ?: return SealFailure.MALFORMED
        // At most 1 MB of UTF-8: a text with more characters than that is over it already
        if (signed.length > MAX_BYTES) return SealFailure.MALFORMED
        val bytes = signed.toByteArray(Charsets.UTF_8)
        if (bytes.size > MAX_BYTES) return SealFailure.MALFORMED
        val digest = digestOf(bytes)
        val signer = signerOf(digest, entry.opt("signatures"), PURPOSE_MESSAGE, backupOnly = false, known = known)
        if (signer !is TrustedKey) return signer
        // The document's shape: exactly its twelve keys, each of the right kind and within its limits
        val doc = JSONObject(signed)
        if (doc.opt("v") != 1 || doc.opt("type") != "inapp_message" || doc.length() != 12) return SealFailure.MALFORMED
        if (!word(doc.opt("org"), 64, ID_SIGNS)) return SealFailure.MALFORMED
        val docMode = doc.opt("mode")
        if (docMode != ActivationGate.MODE_LIVE && docMode != ActivationGate.MODE_TEST) return SealFailure.MALFORMED
        val apps = doc.opt("apps")
        if (apps != "all" && !appList(apps)) return SealFailure.MALFORMED
        val id = doc.opt("message_id") as? String ?: return SealFailure.MALFORMED
        if (!word(id, 64, ID_SIGNS)) return SealFailure.MALFORMED
        val version = whole(doc, "version", 1, Int.MAX_VALUE.toLong())?.toInt() ?: return SealFailure.MALFORMED
        if (!doc.has("variant")) return SealFailure.MALFORMED
        val variant = if (doc.isNull("variant")) null else doc.opt("variant")
        if (variant != null && !(variant is String && variant.length <= 20 && variant.isNotEmpty() && variant.all { it in 'a'..'z' || it in '0'..'9' || it == '_' })) {
            return SealFailure.MALFORMED
        }
        // `false` for a published message; for a preview of a draft, the one phone it is for: exactly
        // `{"device": "<that phone's preview ID>"}`
        val preview = doc.opt("preview")
        val device = if (preview == false) null else {
            val phone = (preview as? JSONObject)?.takeIf { it.length() == 1 }?.opt("device") as? String ?: return SealFailure.MALFORMED
            if (phone.length < MIN_PREVIEW_ID || !word(phone, 64, ID_SIGNS)) return SealFailure.MALFORMED
            phone
        }
        val notBefore = time(doc, "not_before") ?: return SealFailure.MALFORMED
        val notAfter = time(doc, "not_after") ?: return SealFailure.MALFORMED
        if (notBefore != NONE && notAfter != NONE && notBefore >= notAfter) return SealFailure.MALFORMED
        // A preview is shown at once and always ends: it has no start, and it has an end
        if (device != null && (notBefore != NONE || notAfter == NONE)) return SealFailure.MALFORMED
        val message = doc.opt("message") as? JSONObject ?: return SealFailure.MALFORMED
        if (whole(message, "schema_version", 1, Int.MAX_VALUE.toLong()) == null) return SealFailure.MALFORMED

        if (docMode != mode) return SealFailure.WRONG_MODE
        if (apps is JSONArray && !forThisApp(apps)) return SealFailure.WRONG_APP
        // What the manifest lists the message under is only an index: it must say what was signed
        val listedVariant = if (entry.isNull("variant")) null else entry.opt("variant")
        if (entry.opt("id") != id || entry.opt("version") != version || listedVariant != variant) return SealFailure.MALFORMED
        // A preview is for one phone: the one whose preview ID it names, letter for letter. No other phone takes
        // it, and neither does a phone that isn't paired
        if (device != null && device != previewId) return SealFailure.WRONG_DEVICE
        // A published Test message the dashboard asked a paired test phone to show may be outside its window. A
        // preview never is, and nothing is with a live key
        val outside = mode == ActivationGate.MODE_TEST && asked && device == null
        if (notAfter != NONE && nowMs >= notAfter * 1000L && !outside) return SealFailure.EXPIRED
        if (device == null) {
            if (version < state.newest(id)) return SealFailure.OLDER_VERSION
            state.saw(id, version)
        }
        return SealedMessage(
            id, version, variant as? String, device != null, if (notBefore == NONE) 0L else notBefore * 1000L,
            if (notAfter == NONE) 0L else maxOf(1L, notAfter * 1000L), message, digest, signer.keyId,
        )
    }

    private fun digestOf(bytes: ByteArray): String = SigningKeys.hex(MessageDigest.getInstance("SHA-256").digest(bytes))

    /** A JSON integer from [least] to [most] under [key]: not `true`, not `"1"`, not `1.5`. Null for anything else. */
    private fun whole(o: JSONObject, key: String, least: Long, most: Long): Long? {
        val n = when (val value = o.opt(key)) {
            is Int -> value.toLong()
            is Long -> value
            else -> return null
        }
        return if (n in least..most) n else null
    }

    /** `null` reads as [NONE], Unix seconds as themselves; anything else is not a document. */
    private fun time(doc: JSONObject, key: String): Long? {
        if (!doc.has(key)) return null
        return if (doc.isNull(key)) NONE else whole(doc, key, 0, MAX_TIME)
    }

    /** A text of 1 to [most] characters, each a letter or digit of ASCII or one of [signs]. */
    private fun word(value: Any?, most: Int, signs: String): Boolean {
        if (value !is String || value.isEmpty() || value.length > most) return false
        return value.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it in signs }
    }

    /** A list of 1 to [MAX_APPS] apps, each exactly an ID, a platform and an identifier. */
    private fun appList(apps: Any?): Boolean {
        if (apps !is JSONArray || apps.length() !in 1..MAX_APPS) return false
        for (i in 0 until apps.length()) {
            val app = apps.opt(i) as? JSONObject ?: return false
            if (app.length() != 3 || !word(app.opt("id"), 64, ID_SIGNS) || !word(app.opt("identifier"), 255, IDENTIFIER_SIGNS)) return false
            val on = app.opt("platform")
            if (on != PLATFORM && on != "ios") return false
        }
        return true
    }

    private fun forThisApp(apps: JSONArray): Boolean {
        for (i in 0 until apps.length()) {
            val app = apps.optJSONObject(i) ?: continue
            if (app.opt("platform") == platform && app.opt("identifier") == identifier) return true
        }
        return false
    }

    /**
     * The built-in key that signed the bytes with the SHA-256 [digest] for [purpose], among the first
     * [MAX_SIGNATURES] of [signatures]; or why none did. A key is passed over when it isn't built in, is revoked,
     * or isn't one that signs for this mode (for a revocation notice: isn't a backup key).
     */
    private fun signerOf(digest: String, signatures: Any?, purpose: String, backupOnly: Boolean, known: ((String) -> String?)?): Any {
        val list = signatures as? JSONArray ?: return SealFailure.MALFORMED
        val before = known?.invoke(digest)
        var named = 0
        var revoked = 0
        var tried = 0
        for (i in 0 until minOf(list.length(), MAX_SIGNATURES)) {
            val item = list.optJSONObject(i) ?: continue
            val kid = item.opt("kid") as? String ?: continue
            val sig = item.opt("sig") as? String ?: continue
            for (key in keys) {
                if (key.keyId != kid) continue
                named++
                if (state.isRevoked(kid)) {
                    revoked++
                    continue
                }
                // Not a key that signs for this mode (for a revocation notice: not a backup key)
                if (if (backupOnly) key.role != KeyRole.BACKUP else !key.fits(mode)) continue
                tried++
                // These very bytes, checked with this key and stored by this phone before
                if (before == kid) return key
                val raw = SigningKeys.signatureBytes(sig) ?: continue
                // A signature that names a built-in key and doesn't hold never comes from the organisation. Once a
                // manifest has brought more than a handful, the rest of its signatures aren't worked through:
                // whoever sends them can't keep the phone busy checking
                if (failures >= MAX_FAILURES) continue
                if (key.verify(SigningKeys.signingInput(purpose, kid, digest), raw)) return key
                failures++
            }
        }
        return when {
            // No built-in key was named at all
            named == 0 -> SealFailure.UNKNOWN_KEY
            // A key that could have signed was named, and its signature doesn't hold
            tried > 0 -> SealFailure.BAD_SIGNATURE
            revoked > 0 -> SealFailure.KEY_REVOKED
            else -> SealFailure.WRONG_MODE
        }
    }

    companion object {
        /**
         * May a message that passed its check be on the screen at [nowMs], by the phone's own clock? Not before its
         * signed start ([notBeforeMs], 0: none) and not at or after its signed end ([notAfterMs], 0: none).
         *
         * One exception, with a test key only ([test]): a published Test message that the dashboard asked this
         * paired test phone to show now ([asked]) is shown outside its window. A [preview] follows its window like
         * any other message, and with a live key nothing is ever shown outside its window.
         */
        fun mayShow(test: Boolean, preview: Boolean, notBeforeMs: Long, notAfterMs: Long, nowMs: Long, asked: Boolean): Boolean {
            if (test && asked && !preview) return true
            return nowMs >= notBeforeMs && (notAfterMs == 0L || nowMs < notAfterMs)
        }

        /** True when [text] has the form of a phone's preview ID: 16 to 64 letters, digits, `_` and `-` of ASCII. */
        fun isPreviewId(text: String?): Boolean =
            text != null && text.length in MIN_PREVIEW_ID..64 && text.all { it in 'a'..'z' || it in 'A'..'Z' || it in '0'..'9' || it in ID_SIGNS }

        const val PURPOSE_MESSAGE = "inapp-message"
        const val PURPOSE_REVOCATION = "revocation"
        const val MAX_BYTES = 1_048_576
        const val MAX_SIGNATURES = 8
        private const val MAX_APPS = 50
        private const val MAX_NOTICES = 256
        private const val MAX_NOTICE_CHARS = 4_096

        /** Signatures that don't hold, by keys the app trusts, worked through for one manifest. */
        const val MAX_FAILURES = 24
        private const val MAX_TIME = 253_402_300_799L
        private const val ID_SIGNS = "_-"
        private const val MIN_PREVIEW_ID = 16
        private const val IDENTIFIER_SIGNS = "._-"
        private const val PLATFORM = "android"
        private const val NONE = -1L
    }
}
