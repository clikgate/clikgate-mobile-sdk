package com.clikgate.richpush.internal

import android.content.Context
import android.os.SystemClock
import com.clikgate.ClikgateRequestContext
import com.clikgate.richpush.internal.kit.SmallFiles
import com.clikgate.richpush.internal.kit.Threads
import java.io.File
import org.json.JSONObject

/**
 * What the add-on stands on without Clikgate Engage: its own threads, the keys the app gave at install, and the
 * app's own handler for a design's in-app message and custom actions.
 */
internal object Host {
    fun isMain(): Boolean = Threads.isMain()

    /** Short work: drawing again from what the phone holds, writing an event down. */
    fun work(task: () -> Unit): Boolean = Threads.onWork(task)

    /** Work that waits on the network (the start, sending what waits, a push handed over on the main thread). */
    fun lane(task: () -> Unit): Boolean = Threads.onLane(task)

    fun main(delayMs: Long = 0L, task: () -> Unit) = Threads.postMain(task, delayMs)

    /** Runs [task] after [delayMs] (a time limit's cut-off); the returned task cancels it. */
    fun later(delayMs: Long, task: () -> Unit): () -> Unit = Threads.later(delayMs, task)

    /** The organisation's public signing keys the app gave at install, else those it gave last time. */
    fun keys(store: Store): List<String> = Settings.keys.ifEmpty { synchronized(store.lock) { store.keys() } }

    /**
     * Signed settings come with Clikgate Engage's in-app manifest, which an app without Engage doesn't have: a
     * design's web buttons are held to the design's own signed links and the https rule only.
     */
    @Suppress("UNUSED_PARAMETER")
    fun settings(context: Context, mode: String): JSONObject? = null

    private val lock = Any()

    private fun file(context: Context): File = File(context.noBackupFilesDir, "clikgate_rpc/reach.json")

    /**
     * What a call needs, as the core gave it last (the key, its mode, the API address, the SDK version and the
     * installation), for a process where the app hasn't configured the core yet: a push that started the app. In the
     * app's private no-backup folder; never the identity token or the user id.
     */
    fun saved(context: Context?): ClikgateRequestContext? = try {
        val o = synchronized(lock) { context?.let { SmallFiles.text(file(it), 4_096L) } }?.let { JSONObject(it) }
        if (o == null) {
            null
        } else {
            ClikgateRequestContext(
                o.getString("installation_id"), o.getString("sdk_key"), o.getString("environment"), o.getString("api"), null, null,
                o.getString("sdk_version"), o.optString("native_version").takeIf { it.isNotEmpty() },
            )
        }
    } catch (_: Throwable) {
        null
    }

    fun seen(context: Context?, ctx: ClikgateRequestContext) {
        val c = context ?: return
        try {
            val o = JSONObject().put("installation_id", ctx.installationId).put("sdk_key", ctx.sdkKey).put("environment", ctx.environment)
                .put("api", ctx.apiBaseUrl).put("sdk_version", ctx.sdkVersion).put("native_version", ctx.nativeSdkVersion ?: "")
            val bytes = o.toString().toByteArray(Charsets.UTF_8)
            synchronized(lock) {
                val f = file(c)
                if (SmallFiles.text(f, 4_096L) == o.toString()) return
                f.parentFile?.mkdirs()
                SmallFiles.write(f, bytes, sync = false)
            }
        } catch (_: Throwable) {
        }
    }

    /** The core said no call may be made (opted out, no consent): nothing it gave earlier is used again. */
    fun forget(context: Context?) {
        val c = context ?: return
        try {
            synchronized(lock) { file(c).delete() }
        } catch (_: Throwable) {
        }
    }

    /** Another in-app message: the app opens, and its handler, when it set one, is given the message's id. */
    fun message(context: Context, id: String, data: Map<String, String>): Boolean = handled(context, "message", id, data)

    /** The app's own action [key]: the app opens, and its handler is given it. */
    fun custom(context: Context, key: String, data: Map<String, String>): Boolean = handled(context, "custom", key, data)

    private fun handled(context: Context, type: String, target: String, data: Map<String, String>): Boolean {
        val handler = Settings.onAction
        if (!Taps.launch(context)) return false
        if (handler != null) {
            main { handler(type, target, data) }
        } else {
            // The tap may have started the app, which sets its handler as it starts: kept for a minute, in memory
            synchronized(lock) { waiting = Waiting(type, target, data, SystemClock.elapsedRealtime()) }
        }
        return true
    }

    private class Waiting(val type: String, val target: String, val data: Map<String, String>, val at: Long)

    private var waiting: Waiting? = null

    /** The app set its handler: a tap kept for it in the last minute is given to it now. */
    fun handlerSet(handler: (String, String, Map<String, String>) -> Boolean) {
        val w = synchronized(lock) { waiting.also { waiting = null } } ?: return
        if (SystemClock.elapsedRealtime() - w.at <= WAIT_MS) main { handler(w.type, w.target, w.data) }
    }

    private const val WAIT_MS = 60_000L
}
