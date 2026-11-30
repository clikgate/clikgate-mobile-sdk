package com.clikgate.messages.internal.safety

import org.json.JSONObject
import java.io.File

/**
 * The module's small saved state (switches, the crash sentinel, the mode it belongs to): one JSON file in the
 * app's no-backup folder, written atomically. It is never read or written on the main thread, never backed up,
 * and a file that can't be read counts as empty.
 */
internal class StateStore(private val file: File) {
    private var data: JSONObject? = null

    @Synchronized
    private fun loaded(): JSONObject {
        data?.let { return it }
        val read = try {
            if (file.isFile && file.length() in 1..MAX_BYTES) JSONObject(file.readText()) else JSONObject()
        } catch (_: Throwable) {
            try {
                file.delete()
            } catch (_: Throwable) {
            }
            JSONObject()
        }
        data = read
        return read
    }

    @Synchronized
    fun string(key: String): String? = loaded().let { if (it.isNull(key)) null else it.optString(key, "").ifEmpty { null } }

    @Synchronized
    fun long(key: String): Long = loaded().optLong(key, 0L)

    @Synchronized
    fun boolean(key: String, default: Boolean): Boolean = loaded().optBoolean(key, default)

    @Synchronized
    fun json(key: String): JSONObject? = loaded().optJSONObject(key)

    /** Sets [key] ([value] null removes it) and writes the file. Returns false when the write failed. */
    @Synchronized
    fun put(key: String, value: Any?): Boolean {
        val d = loaded()
        if (value == null) d.remove(key) else d.put(key, value)
        return write(d)
    }

    @Synchronized
    fun clear(keep: Set<String>) {
        val d = loaded()
        val names = ArrayList<String>()
        val it = d.keys()
        while (it.hasNext()) names.add(it.next())
        for (n in names) if (n !in keep) d.remove(n)
        write(d)
    }

    private fun write(d: JSONObject): Boolean = try {
        file.parentFile?.mkdirs()
        val tmp = File(file.path + ".tmp")
        tmp.writeText(d.toString())
        if (!tmp.renameTo(file)) {
            file.delete()
            tmp.renameTo(file)
        } else {
            true
        }
    } catch (_: Throwable) {
        false
    }

    companion object {
        private const val MAX_BYTES = 256 * 1024L
        const val FILE_NAME = "clikgate_messages/state.json"
    }
}
