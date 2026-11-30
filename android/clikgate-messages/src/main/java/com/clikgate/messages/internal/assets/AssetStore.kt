package com.clikgate.messages.internal.assets

import com.clikgate.messages.internal.safety.Deadline
import java.io.File
import java.io.InputStream
import java.security.MessageDigest

/**
 * The image files of in-app messages on the phone's disk: the app's own cache folder, one file per image, named
 * by the image's SHA-256. The same image used by several messages, slides or versions is one file, downloaded
 * once, and still there after the app is closed, the phone restarts or the app is updated.
 *
 * A file counts only when it is whole and its content matches its name: it is checked while it is downloaded and
 * once per launch before it is used. A file that fails is deleted, so it is fetched fresh.
 *
 * At most [CAP_BYTES] are kept. When room is needed, files no message uses go first, then the least recently used
 * of the others, but never a file a message that is live now needs. Nothing is downloaded while the phone has
 * less than [LOW_STORAGE_BYTES] free.
 *
 * Work threads only (it reads and writes files).
 */
internal class AssetStore(
    private val dir: File,
    private val freeBytes: () -> Long,
    private val clock: () -> Long = System::currentTimeMillis,
) {
    enum class Ingest { STORED, CORRUPT, TOO_BIG, NO_ROOM, LOW_STORAGE, FAILED }

    private val verified = HashSet<String>()
    private val touched = HashMap<String, Long>()
    private var live: Set<String> = emptySet()
    private var wanted: Set<String> = emptySet()
    private var swept = false

    fun file(sha256: String): File = File(dir, sha256)

    /** The files messages that are live now need (never removed), and those any live or coming message needs. */
    @Synchronized
    fun setInUse(liveNow: Set<String>, liveOrComing: Set<String>) {
        live = liveNow.filterTo(HashSet()) { isSha(it) }
        wanted = liveOrComing.filterTo(HashSet()) { isSha(it) } + live
    }

    /**
     * True when the image is stored whole and its content matches [sha256]. The first call per launch reads the
     * file to check it; a file that fails is deleted.
     */
    @Synchronized
    fun ready(sha256: String, bytes: Long, deadline: Deadline? = null): Boolean {
        if (!isSha(sha256)) return false
        val f = file(sha256)
        if (!f.isFile) {
            verified.remove(sha256)
            return false
        }
        val length = f.length()
        if (length <= 0 || length > MAX_FILE_BYTES || (bytes > 0 && length != bytes)) {
            discard(sha256)
            return false
        }
        if (sha256 in verified) {
            touch(sha256, f)
            return true
        }
        val actual = try {
            f.inputStream().use { hash(it, deadline) }
        } catch (_: Throwable) {
            null
        }
        if (actual != sha256) {
            // An unfinished check (out of time) isn't proof of damage: only a wrong checksum deletes the file
            if (actual != null) discard(sha256)
            return false
        }
        verified.add(sha256)
        touch(sha256, f)
        return true
    }

    /**
     * Stores a download: [input] is copied to a temporary file while its checksum is worked out, and only a whole
     * file with the right size and checksum takes its place in the store.
     */
    fun ingest(sha256: String, bytes: Long, input: InputStream, deadline: Deadline? = null): Ingest {
        if (!isSha(sha256) || bytes > MAX_FILE_BYTES) return Ingest.TOO_BIG
        if (lowStorage()) return Ingest.LOW_STORAGE
        if (!makeRoom(if (bytes > 0) bytes else MAX_FILE_BYTES)) return Ingest.NO_ROOM
        val tmpDir = File(dir, TMP)
        val tmp = File(tmpDir, sha256 + "." + System.nanoTime() + ".part")
        try {
            tmpDir.mkdirs()
            val limit = if (bytes > 0) bytes else MAX_FILE_BYTES
            val digest = MessageDigest.getInstance("SHA-256")
            var total = 0L
            tmp.outputStream().use { out ->
                val buffer = ByteArray(16 * 1024)
                while (true) {
                    deadline?.check()
                    val n = input.read(buffer)
                    if (n < 0) break
                    total += n
                    if (total > limit) return Ingest.TOO_BIG
                    digest.update(buffer, 0, n)
                    out.write(buffer, 0, n)
                }
                out.fd.sync()
            }
            if (total == 0L || (bytes > 0 && total != bytes) || hex(digest.digest()) != sha256) return Ingest.CORRUPT
            synchronized(this) {
                val target = file(sha256)
                if (!tmp.renameTo(target)) {
                    target.delete()
                    if (!tmp.renameTo(target)) return Ingest.FAILED
                }
                verified.add(sha256)
                touch(sha256, target)
            }
            return Ingest.STORED
        } catch (_: Throwable) {
            return Ingest.FAILED
        } finally {
            try {
                tmp.delete()
            } catch (_: Throwable) {
            }
        }
    }

    /** True when the phone's free space is below [LOW_STORAGE_BYTES]: new downloads wait. */
    fun lowStorage(): Boolean = try {
        freeBytes() < LOW_STORAGE_BYTES
    } catch (_: Throwable) {
        true
    }

    /**
     * Housekeeping, once after the manifest changes: leftovers of interrupted downloads and files that don't
     * belong go; files no live or coming message has used for [UNUSED_GRACE_MS] go; and the store is brought back
     * under [CAP_BYTES].
     */
    @Synchronized
    fun sweep() {
        val now = clock()
        if (!swept) {
            swept = true
            try {
                File(dir, TMP).listFiles()?.forEach { it.delete() }
            } catch (_: Throwable) {
            }
        }
        for (f in files()) {
            val name = f.name
            if (!isSha(name) || f.length() > MAX_FILE_BYTES) {
                f.delete()
                verified.remove(name)
            } else if (name !in wanted && now - f.lastModified() > UNUSED_GRACE_MS) {
                discard(name)
            }
        }
        makeRoom(0)
    }

    /** Frees room for [incoming] more bytes. False when that would need a file a live message uses. */
    @Synchronized
    private fun makeRoom(incoming: Long): Boolean {
        val all = files().filter { isSha(it.name) }
        var used = all.sumOf { it.length() }
        if (used + incoming <= CAP_BYTES) return true
        // Unused files first, then files of messages that haven't started yet; within each, the oldest use first
        val order = all.filter { it.name !in live }
            .sortedWith(compareBy<File> { it.name in wanted }.thenBy { it.lastModified() })
        for (f in order) {
            if (used + incoming <= CAP_BYTES) break
            used -= f.length()
            discard(f.name)
        }
        return used + incoming <= CAP_BYTES
    }

    @Synchronized
    fun usedBytes(): Long = files().filter { isSha(it.name) }.sumOf { it.length() }

    /** Deletes everything (the developer's "Clear cache", and a change of mode or key). */
    @Synchronized
    fun clear() {
        for (f in files()) f.delete()
        try {
            File(dir, TMP).listFiles()?.forEach { it.delete() }
        } catch (_: Throwable) {
        }
        verified.clear()
        touched.clear()
    }

    private fun files(): List<File> = try {
        dir.listFiles()?.filter { it.isFile } ?: emptyList()
    } catch (_: Throwable) {
        emptyList()
    }

    private fun discard(sha256: String) {
        verified.remove(sha256)
        touched.remove(sha256)
        try {
            file(sha256).delete()
        } catch (_: Throwable) {
        }
    }

    /** Remembers the use (the file's modified time), at most once an hour per file. */
    private fun touch(sha256: String, f: File) {
        val now = clock()
        val last = touched[sha256]
        if (last != null && now - last < TOUCH_EVERY_MS) return
        touched[sha256] = now
        try {
            f.setLastModified(now)
        } catch (_: Throwable) {
        }
    }

    companion object {
        const val CAP_BYTES = 10L * 1024 * 1024
        const val LOW_STORAGE_BYTES = 50L * 1024 * 1024
        /** No stored image may be larger than this (the dashboard compresses every image to 300 KB or less). */
        const val MAX_FILE_BYTES = 512L * 1024
        const val UNUSED_GRACE_MS = 24 * 60 * 60 * 1000L
        private const val TOUCH_EVERY_MS = 60 * 60 * 1000L
        private const val TMP = "tmp"
        const val DIR_NAME = "clikgate_messages/assets"

        fun isSha(name: String): Boolean = name.length == 64 && name.all { it in '0'..'9' || it in 'a'..'f' }

        /** The lowercase hex SHA-256 of [input], or null when [deadline] ran out. */
        fun hash(input: InputStream, deadline: Deadline?): String? {
            val digest = MessageDigest.getInstance("SHA-256")
            val buffer = ByteArray(16 * 1024)
            while (true) {
                if (deadline != null && deadline.expired) return null
                val n = input.read(buffer)
                if (n < 0) break
                digest.update(buffer, 0, n)
            }
            return hex(digest.digest())
        }

        fun hex(bytes: ByteArray): String {
            val out = StringBuilder(bytes.size * 2)
            for (b in bytes) {
                val v = b.toInt() and 0xff
                out.append("0123456789abcdef"[v ushr 4]).append("0123456789abcdef"[v and 15])
            }
            return out.toString()
        }
    }
}
