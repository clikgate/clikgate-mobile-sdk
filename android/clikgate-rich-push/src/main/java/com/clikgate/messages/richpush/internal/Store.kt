package com.clikgate.messages.richpush.internal

import android.content.Context
import com.clikgate.messages.internal.safety.SmallFiles
import java.io.File
import org.json.JSONObject

/**
 * What the add-on keeps on the phone, in the app's no-backup folder: signed designs as they came (checked again
 * each time one is used), pictures by their SHA-256, the clean-ups of the last 7 days (push group ids), events not
 * yet sent and when the add-on last told Clikgate it is in the app. A push's values and plain text are kept only
 * for a reminder the person asked for, until it is shown or no longer due; never anything else about the person.
 * Small, and trimmed as it grows. Not thread-safe by itself: callers hold [lock].
 */
internal class Store(context: Context) {
    val lock = Any()
    val root = File(context.applicationContext.noBackupFilesDir, "clikgate_rich_push")
    private val designs = File(root, "designs")
    private val pictures = File(root, "pictures")
    private val dismissedFile = File(root, "cleaned.json")
    val tagsFile = File(root, "tags.json")
    val eventsFile = File(root, "events.json")
    val reportFile = File(root, "report.json")
    val waitFile = File(root, "wait.json")
    private val remindersFile = File(root, "reminders.json")
    private val keysFile = File(root, "keys.json")

    private fun name(push: Push): String = push.designId + "-" + push.version + "-" + (push.variant ?: "_") + ".json"

    /** The design [push] names as it came from Clikgate (signed), or null. */
    fun design(push: Push): JSONObject? = read(File(designs, name(push)), DesignSeal.MAX_BYTES * 2L)

    /** The design as it came from Clikgate, with the tag it came with (`etag`, beside the signed parts). */
    fun keepDesign(push: Push, envelope: JSONObject) {
        designs.mkdirs()
        write(File(designs, name(push)), envelope)
        trim(designs, MAX_DESIGNS, Long.MAX_VALUE)
    }

    /** How long ago the kept design of [push] was fetched or found unchanged. */
    fun designAge(push: Push): Long = System.currentTimeMillis() - File(designs, name(push)).lastModified()

    fun touchDesign(push: Push) {
        File(designs, name(push)).setLastModified(System.currentTimeMillis())
    }

    fun dropDesign(push: Push) {
        File(designs, name(push)).delete()
    }

    fun picture(sha: String): ByteArray? = try {
        File(pictures, sha).takeIf { it.exists() }?.also { it.setLastModified(System.currentTimeMillis()) }?.let { SmallFiles.bytes(it, MAX_PICTURE.toLong()) }
    } catch (_: Throwable) {
        null
    }

    fun keepPicture(sha: String, bytes: ByteArray) {
        pictures.mkdirs()
        SmallFiles.write(File(pictures, sha), bytes, sync = false)
        trim(pictures, MAX_PICTURES, MAX_PICTURE_BYTES)
    }

    /** True when the push of [group] was cleaned up in the last 7 days (a late original isn't shown). */
    fun dismissed(group: String, now: Long): Boolean = (read(dismissedFile, 64 * 1024)?.optLong(group, 0L) ?: 0L) > now - WEEK_MS

    fun dismiss(group: String, now: Long) {
        val o = read(dismissedFile, 64 * 1024) ?: JSONObject()
        for (k in o.keys().asSequence().toList()) if (o.optLong(k) <= now - WEEK_MS) o.remove(k)
        o.put(group, now)
        while (o.length() > 500) o.remove(o.keys().next())
        write(dismissedFile, o)
    }

    /** The reminders waiting, by push group: when each is due and the push's own data (as its taps carry it). */
    fun reminders(): JSONObject = read(remindersFile, 64 * 1024) ?: JSONObject()

    fun keepReminder(group: String, atMs: Long, data: JSONObject) {
        val o = reminders()
        o.put(group, JSONObject().put("at", atMs).put("push", data))
        while (o.length() > MAX_REMINDERS) o.remove(o.keys().next())
        write(remindersFile, o)
    }

    fun dropReminder(group: String) {
        val o = reminders()
        if (o.remove(group) != null) write(remindersFile, o)
    }

    /**
     * The public signing keys the app gave last time (a push can arrive in a process where the app hasn't started
     * the add-on yet). Public keys only: nothing secret is ever kept.
     */
    fun keys(): List<String> = read(keysFile, 16 * 1024)?.optJSONArray("keys")?.let { a -> (0 until a.length()).mapNotNull { a.opt(it) as? String } } ?: emptyList()

    fun keepKeys(keys: List<String>) {
        if (keys != keys()) write(keysFile, JSONObject().put("keys", org.json.JSONArray(keys)))
    }

    fun read(file: File, max: Long): JSONObject? = try {
        SmallFiles.text(file, max)?.let { JSONObject(it) }
    } catch (_: Throwable) {
        null
    }

    fun write(file: File, o: JSONObject) {
        root.mkdirs()
        SmallFiles.write(file, o.toString().toByteArray(Charsets.UTF_8), sync = false)
    }

    /** Keeps the [most] files of [dir] used last, within [bytes] together. */
    private fun trim(dir: File, most: Int, bytes: Long) {
        val files = dir.listFiles()?.sortedByDescending { it.lastModified() } ?: return
        var total = 0L
        files.forEachIndexed { i, f ->
            total += f.length()
            if (i >= most || total > bytes) f.delete()
        }
    }

    companion object {
        private const val MAX_DESIGNS = 20
        private const val MAX_REMINDERS = 20
        private const val WEEK_MS = 7 * 24 * 60 * 60 * 1000L
        private const val MAX_PICTURES = 30
        const val MAX_PICTURE = 300 * 1024
        private const val MAX_PICTURE_BYTES = 3L * 1024 * 1024
    }
}
