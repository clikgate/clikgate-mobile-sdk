package com.clikgate.messages.internal.gate

import com.clikgate.messages.internal.safety.StateStore
import org.json.JSONObject

/**
 * The public keys Clikgate signs manifests with, by key id (base64url, 32 bytes each). They ship inside the SDK,
 * so a manifest is trusted only when Clikgate's own key signed it, whatever the network in between did.
 *
 * Keep two: the key in use and the next one, whose private half stays offline until a rotation. A release to
 * Maven Central fails while this list is empty (`checkManifestKeysPinned`): without a key, no manifest from
 * Clikgate's API would ever be accepted.
 */
internal object ManifestKeys {
    /** The production API host these keys belong to. */
    const val PRODUCTION_HOST = "sdk.clikgate.com"

    @JvmField
    val PINNED: Map<String, String> = mapOf()
}

/**
 * Which keys may sign a manifest.
 *
 * - **Clikgate's production API:** the pinned keys. A `/v1/sdk/inapp/keys` answer adds keys there only when the
 *   answer itself carries a `Clikgate-Signature` made with a key already trusted; an unsigned answer adds nothing,
 *   so a key nobody pinned is never trusted because the network said so.
 * - **Any other API address** (a development server set in `ClikgateOptions.apiBaseUrl`): the keys that server
 *   lists (`keys`: key id to key). Pins don't apply to it, and what was learned from it is never used for
 *   Clikgate's production API.
 *
 * State and work threads only.
 */
internal class KeyRing(
    private val production: Boolean,
    private val store: StateStore,
    private val pinned: Map<String, String> = ManifestKeys.PINNED,
) {
    private val extra = HashMap<String, ByteArray>()
    private var loaded = false
    /** Keys learned from a development server and keys vouched for on production are kept apart. */
    private val slot = if (production) K_SIGNED_KEYS else K_KEYS

    @Synchronized
    fun key(id: String): ByteArray? {
        if (production) pinned[id]?.let { return decodeKey(it) }
        if (!loaded) {
            loaded = true
            store.json(slot)?.let { saved ->
                val names = saved.keys()
                while (names.hasNext()) {
                    val name = names.next()
                    decodeKey(saved.optString(name))?.let { extra[name] = it }
                }
            }
        }
        return extra[id]
    }

    /**
     * A `/v1/sdk/inapp/keys` answer. On production it is used only when [signature] (its `Clikgate-Signature`
     * header) verifies with a key already trusted. Returns true when its keys are now trusted.
     */
    @Synchronized
    fun learn(body: ByteArray, signature: String?): Boolean {
        if (production && !ManifestSeal.verify(body, signature, this)) return false
        val keys = try {
            JSONObject(String(body, Charsets.UTF_8)).optJSONObject("keys") ?: return false
        } catch (_: Throwable) {
            return false
        }
        if (keys.length() > MAX_KEYS) return false
        val fresh = HashMap<String, ByteArray>()
        val saved = JSONObject()
        val names = keys.keys()
        while (names.hasNext()) {
            val name = names.next()
            val text = keys.optString(name)
            val key = decodeKey(text) ?: continue
            if (name.length > 32) continue
            fresh[name] = key
            saved.put(name, text)
        }
        if (fresh.isEmpty()) return false
        key("") // loads what is saved
        extra.clear()
        extra.putAll(fresh)
        store.put(slot, saved)
        return true
    }

    private fun decodeKey(text: String): ByteArray? = Base64Url.decode(text)?.takeIf { it.size == 32 }

    companion object {
        const val K_KEYS = "keys"
        const val K_SIGNED_KEYS = "keys_signed"
        private const val MAX_KEYS = 8

        /** True when [apiBaseUrl] is Clikgate's production API (where the pinned keys apply). */
        fun isProduction(apiBaseUrl: String): Boolean {
            val address = Address.parse(apiBaseUrl.trimEnd('/')) ?: return false
            return address.scheme == "https" && address.host == ManifestKeys.PRODUCTION_HOST
        }
    }
}

/**
 * The manifest's signature check: `Clikgate-Signature: keyid="<id>", sig="<base64url Ed25519 signature>"` over
 * the exact bytes of the body. A manifest that doesn't verify is dropped whole: nothing in it is ever shown.
 */
internal object ManifestSeal {
    /** Off the main thread (the check takes a few milliseconds on a slow phone). Never throws. */
    fun verify(body: ByteArray, header: String?, keys: KeyRing): Boolean {
        if (header == null || header.length > 400) return false
        val id = field(header, "keyid") ?: return false
        val signature = Base64Url.decode(field(header, "sig") ?: return false) ?: return false
        val key = keys.key(id) ?: return false
        return Ed25519.verify(key, body, signature)
    }

    /** The key id a signature names (to fetch `/keys` once when it is unknown). */
    fun keyId(header: String?): String? = header?.takeIf { it.length <= 400 }?.let { field(it, "keyid") }

    private fun field(header: String, name: String): String? {
        for (part in header.split(',')) {
            val eq = part.indexOf('=')
            if (eq < 0 || part.substring(0, eq).trim() != name) continue
            val value = part.substring(eq + 1).trim()
            if (value.length < 2 || !value.startsWith("\"") || !value.endsWith("\"")) return null
            return value.substring(1, value.length - 1).takeIf { it.isNotEmpty() && it.length <= 200 }
        }
        return null
    }
}
