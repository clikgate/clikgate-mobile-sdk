package com.clikgate.messages.internal.safety

import org.json.JSONObject
import java.io.File

/**
 * The module's small saved state (switches, the crash sentinel, the mode it belongs to): one JSON file in the
 * app's no-backup folder, written atomically. It is never read or written on the main thread, never backed up,
 * and a file that can't be read counts as empty.
 *
 * Several threads use it at once (the state thread and both work threads), so every call is one step under the
 * store's lock, nothing it hands out is the stored object itself, and a change that depends on what is stored
 * (add a note to a list of notes) is made with [edit], never by reading, changing and writing back.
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

    /** A copy of the object under [key]: changing it changes nothing in the store. */
    @Synchronized
    fun json(key: String): JSONObject? = loaded().optJSONObject(key)?.let { copy(it) }

    /** The number under [name] in the object under [key] (0 when either isn't there). */
    @Synchronized
    fun longIn(key: String, name: String): Long = loaded().optJSONObject(key)?.optLong(name, 0L) ?: 0L

    /**
     * One read-change-write that no other thread can come between. [change] gets the stored state itself, alters
     * it, and returns true when it changed anything; the file is then written. Returns false when the write
     * failed. [change] must not keep the object or anything inside it.
     */
    @Synchronized
    fun edit(change: (JSONObject) -> Boolean): Boolean {
        val d = loaded()
        return if (change(d)) write(d) else true
    }

    private fun copy(o: JSONObject): JSONObject = try {
        JSONObject(o.toString())
    } catch (_: Throwable) {
        JSONObject()
    }

    /** Sets [key] ([value] null removes it) and writes the file. Returns false when the write failed. */
    @Synchronized
    fun put(key: String, value: Any?): Boolean {
        val d = loaded()
        // An object is stored as a copy: the caller's own may go on changing
        if (value == null) d.remove(key) else d.put(key, if (value is JSONObject) copy(value) else value)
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
