package com.clikgate.messages.guidance.internal

import com.clikgate.ClikgateRequestContext
import org.json.JSONArray
import org.json.JSONObject

/**
 * Tells Clikgate that this app version carries the add-on and which formats it draws, so a team can see how many
 * of its app users can see a guidance message, and only apps that draw it are sent one. Sent once per app version
 * and add-on version (and again after the time Clikgate names, 30 days today), never on every start. The body holds
 * the add-on's name and version, the app version and format names: nothing else.
 */
internal object AddonReport {
    private const val DEFAULT_AGAIN_S = 30L * 24 * 60 * 60

    /** Returns true when Clikgate answered and the marker was stored. Network thread. */
    fun report(
        net: Net,
        ctx: ClikgateRequestContext,
        store: Store,
        addon: String,
        version: String,
        capabilities: JSONArray,
        appVersion: String?,
        clock: () -> Long,
    ): Boolean {
        val hash = capabilities.toString().hashCode().toString(16)
        val marker = synchronized(store.lock) { store.read(store.reportFile, 4_096) }
        if (marker != null && marker.optString("app_version") == (appVersion ?: "") && marker.optString("addon_version") == version &&
            marker.optString("capabilities_hash") == hash &&
            clock() - marker.optLong("reported_at") < marker.optLong("again_s", DEFAULT_AGAIN_S) * 1000L
        ) {
            return false
        }
        val body = JSONObject().put("addon", addon).put("version", version).put("capabilities", capabilities)
        appVersion?.let { body.put("app_version", it) }
        val answer = net.call(ctx, "POST", "/v1/sdk/addons", body.toString().toByteArray(Charsets.UTF_8), 4_096, 10_000L) ?: return false
        // Not recorded yet (404), the key refused (401, 403), a body Clikgate didn't take (422) or busy: asked
        // again at the next start, no sooner
        if (answer.status != 200) return false
        val again = try {
            JSONObject(String(answer.body, Charsets.UTF_8)).optLong("report_again_after_seconds", DEFAULT_AGAIN_S)
        } catch (_: Exception) {
            DEFAULT_AGAIN_S
        }.coerceIn(3_600L, 90L * 24 * 60 * 60)
        val stored = JSONObject().put("app_version", appVersion ?: "").put("addon_version", version)
            .put("capabilities_hash", hash).put("reported_at", clock()).put("again_s", again)
        synchronized(store.lock) { store.write(store.reportFile, stored) }
        return true
    }
}
