package com.clikgate.internal

import android.content.Context
import org.json.JSONObject
import java.io.File
import java.io.FileOutputStream
import java.util.UUID

/**
 * Key-value state in one JSON file in the app's no-backup folder: it is never part of a backup or a device
 * transfer, whatever backup rules the app declares. One store per file in the process. What an earlier build kept
 * in SharedPreferences `clikgate.prefs` is moved over once, and removed there only after it is safely written.
 *
 * A file that is there and can't be read is never taken for a first launch: it is left as it is, tracking counts
 * as off and consent as not given, and nothing is written until the app sets tracking or consent again. Only then
 * does the SDK start anew, with a new installation ID (the old one was in the file).
 */
internal class StateFile private constructor(private val file: File, private val context: Context) {
    private var json: JSONObject? = null

    /** True while the file on the disk couldn't be read and the app hasn't said anew what it allows. */
    private var unread = false

    private fun data(): JSONObject {
        json?.let { return it }
        var o: JSONObject? = null
        try {
            if (file.exists()) o = JSONObject(file.readText())
        } catch (_: Exception) {
            unread = true
            o = JSONObject().put(Storage.K_TRACKING, false)
        }
        if (o == null) {
            o = JSONObject()
            try {
                val old = context.getSharedPreferences(Storage.PREFS_NAME, Context.MODE_PRIVATE)
                val all = old.all
                if (all.isNotEmpty()) {
                    for ((k, v) in all) if (v is String || v is Boolean || v is Long || v is Int) o.put(k, v)
                    if (write(o)) old.edit().clear().apply()
                }
            } catch (_: Exception) {
            }
        }
        json = o
        return o
    }

    private fun write(o: JSONObject): Boolean = try {
        file.parentFile?.mkdirs()
        val tmp = File(file.path + ".tmp")
        FileOutputStream(tmp).use {
            it.write(o.toString().toByteArray(Charsets.UTF_8))
            it.fd.sync()
        }
        tmp.renameTo(file)
    } catch (_: Exception) {
        false
    }

    @Synchronized fun has(key: String): Boolean = data().has(key)

    @Synchronized fun string(key: String): String? = data().let { if (it.has(key)) it.optString(key) else null }

    @Synchronized fun bool(key: String, fallback: Boolean): Boolean = data().optBoolean(key, fallback)

    @Synchronized fun long(key: String): Long = data().optLong(key, 0)

    /** Stores [value] (null removes the key) and writes the file before it returns. */
    @Synchronized
    fun put(key: String, value: Any?) {
        val o = data()
        if (value == null) o.remove(key) else o.put(key, value)
        if (unread && key != Storage.K_TRACKING && key != Storage.K_CONSENT) return
        unread = false
        write(o)
    }

    companion object {
        private val stores = HashMap<String, StateFile>()

        fun of(context: Context): StateFile = synchronized(stores) {
            val file = File(context.noBackupFilesDir, "clikgate.prefs.json")
            stores.getOrPut(file.path) { StateFile(file, context.applicationContext ?: context) }
        }
    }
}

/** Persistent SDK state, kept in the app's no-backup folder (see [StateFile]). */
internal class Storage(context: Context) {
    private val prefs = StateFile.of(context)

    /** Returns the installation id, creating (and persisting) a UUIDv4 on first use. */
    @Synchronized
    fun installationId(): String {
        prefs.string(K_INSTALLATION_ID)?.let { return it }
        val id = UUID.randomUUID().toString().lowercase()
        prefs.put(K_INSTALLATION_ID, id)
        return id
    }

    var installId: String?
        get() = prefs.string(K_INSTALL_ID)
        set(v) = put(K_INSTALL_ID, v)

    var installDone: Boolean
        get() = prefs.bool(K_INSTALL_DONE, false)
        set(v) = prefs.put(K_INSTALL_DONE, v)

    /** Raw `attribution` object from the last `/install` response. */
    var attributionJson: String?
        get() = prefs.string(K_ATTRIBUTION)
        set(v) = put(K_ATTRIBUTION, v)

    var referrerDone: Boolean
        get() = prefs.bool(K_REFERRER_DONE, false)
        set(v) = prefs.put(K_REFERRER_DONE, v)

    /** Install referrer details as the `install_referrer` JSON object (null = none). */
    var referrerJson: String?
        get() = prefs.string(K_REFERRER)
        set(v) = put(K_REFERRER, v)

    var configJson: String?
        get() = prefs.string(K_CONFIG)
        set(v) = put(K_CONFIG, v)

    var configFetchedAt: Long
        get() = prefs.long(K_CONFIG_AT)
        set(v) = prefs.put(K_CONFIG_AT, v)

    var pushToken: String?
        get() = prefs.string(K_PUSH_TOKEN)
        set(v) = put(K_PUSH_TOKEN, v)

    var pushProvider: String?
        get() = prefs.string(K_PUSH_PROVIDER)
        set(v) = put(K_PUSH_PROVIDER, v)

    /** SHA-256 of provider + token (+ the push preferences, when sent) of the last successful send. */
    var pushSentHash: String?
        get() = prefs.string(K_PUSH_SENT_HASH)
        set(v) = put(K_PUSH_SENT_HASH, v)

    /** `setPushOptOut`: the app's own push opt-out; null until the app sets it. */
    var pushOptOut: Boolean?
        get() = if (prefs.has(K_PUSH_OPT_OUT)) prefs.bool(K_PUSH_OPT_OUT, false) else null
        set(v) = if (v == null) prefs.put(K_PUSH_OPT_OUT, null) else prefs.put(K_PUSH_OPT_OUT, v)

    /** The delivery IDs of the last opened pushes reported, comma-separated, oldest first. */
    var recentPushOpens: String?
        get() = prefs.string(K_RECENT_PUSH_OPENS)
        set(v) = put(K_RECENT_PUSH_OPENS, v)

    var customerUserId: String?
        get() = prefs.string(K_USER_ID)
        set(v) = put(K_USER_ID, v)

    var identityToken: String?
        get() = prefs.string(K_IDENTITY_TOKEN)
        set(v) = put(K_IDENTITY_TOKEN, v)

    /** True while the stored identity hasn't been sent to `/identify` yet. */
    /** A label from identifyUser() not sent yet ("" clears it on the server). */
    var pendingLabel: String?
        get() = prefs.string(K_PENDING_LABEL)
        set(v) = put(K_PENDING_LABEL, v)

    var identifyPending: Boolean
        get() = prefs.bool(K_IDENTIFY_PENDING, false)
        set(v) = prefs.put(K_IDENTIFY_PENDING, v)

    var trackingEnabled: Boolean
        get() = prefs.bool(K_TRACKING, true)
        set(v) = prefs.put(K_TRACKING, v)

    /** Pending `/opt-out` value not yet acknowledged by the server: "true", "false" or null. */
    var pendingOptOut: Boolean?
        get() = if (prefs.has(K_PENDING_OPT_OUT)) prefs.bool(K_PENDING_OPT_OUT, true) else null
        set(v) {
            if (v == null) prefs.put(K_PENDING_OPT_OUT, null)
            else prefs.put(K_PENDING_OPT_OUT, v)
        }

    var lastOpenAt: Long
        get() = prefs.long(K_LAST_OPEN)
        set(v) = prefs.put(K_LAST_OPEN, v)

    var lastBackgroundAt: Long
        get() = prefs.long(K_LAST_BACKGROUND)
        set(v) = prefs.put(K_LAST_BACKGROUND, v)

    var lastAttestedAt: Long
        get() = prefs.long(K_LAST_ATTESTED)
        set(v) = prefs.put(K_LAST_ATTESTED, v)

    // ---- consent ----

    /** [ConsentValues] as JSON (purposes, updated_at, region hint); null = never set. */
    var consentJson: String?
        get() = prefs.string(K_CONSENT)
        set(v) = put(K_CONSENT, v)

    /** True while a `/consent` record hasn't been acknowledged. */
    var consentSendPending: Boolean
        get() = prefs.bool(K_CONSENT_PENDING, false)
        set(v) = prefs.put(K_CONSENT_PENDING, v)

    /** When buffering for consent started (0 = not buffering). */
    var consentPendingSince: Long
        get() = prefs.long(K_CONSENT_SINCE)
        set(v) = prefs.put(K_CONSENT_SINCE, v)

    var installPingSent: Boolean
        get() = prefs.bool(K_INSTALL_PING, false)
        set(v) = prefs.put(K_INSTALL_PING, v)

    /** Latest `{click_id, link_id}` of a matched deep link (attributionMetadata). */
    var lastClickJson: String?
        get() = prefs.string(K_LAST_CLICK)
        set(v) = put(K_LAST_CLICK, v)

    /** Last app instance id the server acknowledged. */
    var appInstanceIdSent: String?
        get() = prefs.string(K_APP_INSTANCE_ID)
        set(v) = put(K_APP_INSTANCE_ID, v)

    var firebaseAttributionLogged: Boolean
        get() = prefs.bool(K_FIREBASE_LOGGED, false)
        set(v) = prefs.put(K_FIREBASE_LOGGED, v)

    /**
     * Referral links saved for the signed-in customer (Engage `createLink` answers with them
     * at once, offline too): `{"c": sha256(customer ID), "l": {programId: link JSON}}`. Cleared on sign-out
     * and when another customer signs in.
     */
    var savedLinksJson: String?
        get() = prefs.string(K_SAVED_LINKS)
        set(v) = put(K_SAVED_LINKS, v)

    private fun put(key: String, v: String?) = prefs.put(key, v)

    companion object {
        const val PREFS_NAME = "clikgate.prefs"
        private const val K_INSTALLATION_ID = "installation_id"
        private const val K_INSTALL_ID = "install_id"
        private const val K_INSTALL_DONE = "install_done"
        private const val K_ATTRIBUTION = "attribution"
        private const val K_REFERRER_DONE = "install_referrer_done"
        private const val K_REFERRER = "install_referrer"
        private const val K_CONFIG = "config"
        private const val K_CONFIG_AT = "config_fetched_at"
        private const val K_PUSH_TOKEN = "push_token"
        private const val K_PUSH_PROVIDER = "push_provider"
        private const val K_PUSH_SENT_HASH = "push_sent_hash"
        private const val K_PUSH_OPT_OUT = "push_opt_out"
        private const val K_RECENT_PUSH_OPENS = "recent_push_opens"
        private const val K_USER_ID = "customer_user_id"
        private const val K_IDENTITY_TOKEN = "identity_token"
        private const val K_IDENTIFY_PENDING = "identify_pending"
        private const val K_PENDING_LABEL = "pending_label"
        const val K_TRACKING = "tracking_enabled"
        private const val K_PENDING_OPT_OUT = "pending_opt_out"
        private const val K_LAST_OPEN = "last_open_at"
        private const val K_LAST_BACKGROUND = "last_background_at"
        private const val K_LAST_ATTESTED = "last_attested_at"
        const val K_CONSENT = "consent"
        private const val K_CONSENT_PENDING = "consent_send_pending"
        private const val K_CONSENT_SINCE = "consent_pending_since"
        private const val K_INSTALL_PING = "install_ping_sent"
        private const val K_LAST_CLICK = "last_click"
        private const val K_APP_INSTANCE_ID = "app_instance_id_sent"
        private const val K_FIREBASE_LOGGED = "firebase_attribution_logged"
        private const val K_SAVED_LINKS = "saved_referral_links"
    }
}
