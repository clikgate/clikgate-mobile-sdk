package com.clikgate.messages.internal.safety

import java.io.EOFException
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream

/**
 * The module's own small files (its state, the stored manifest, waiting events): read whole, written whole, and
 * removed, with the platform's streams and nothing else. Never on the main thread.
 */
internal object SmallFiles {
    /**
     * The bytes of [file]; null when there is no such file or it is larger than [max]. Throws when it can't be
     * read, like any stream.
     */
    fun bytes(file: File, max: Long): ByteArray? {
        if (!file.isFile) return null
        val length = file.length()
        if (length > max) return null
        val out = ByteArray(length.toInt())
        FileInputStream(file).use { stream ->
            var at = 0
            while (at < out.size) {
                val n = stream.read(out, at, out.size - at)
                if (n < 0) throw EOFException()
                at += n
            }
        }
        return out
    }

    /** [bytes] as UTF-8 text. */
    fun text(file: File, max: Long): String? = bytes(file, max)?.let { String(it, Charsets.UTF_8) }

    /**
     * Writes [file] whole or not at all: a temporary file, then renamed into place. With [sync] the bytes are
     * forced to the disk first, so a sudden power-off can't leave a renamed file without its content. Throws when
     * the file can't be written; false when it was written and couldn't be put in place.
     */
    fun write(file: File, bytes: ByteArray, sync: Boolean): Boolean {
        file.parentFile?.mkdirs()
        val tmp = File(file.path + ".tmp")
        FileOutputStream(tmp).use { out ->
            out.write(bytes)
            if (sync) out.fd.sync()
        }
        if (tmp.renameTo(file)) return true
        file.delete()
        return tmp.renameTo(file)
    }

    /**
     * Copies everything [input] gives to [file], a little at a time (what is copied may be several megabytes).
     * Throws when it can't be read or written, like any stream.
     */
    fun copy(input: InputStream, file: File) {
        FileOutputStream(file).use { out ->
            val buffer = ByteArray(16 * 1024)
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                out.write(buffer, 0, n)
            }
        }
    }

    /** Deletes [file] and, when it is a folder, everything in it. Never throws. */
    fun delete(file: File) {
        try {
            val inside = file.listFiles()
            if (inside != null) for (f in inside) delete(f)
            file.delete()
        } catch (_: Throwable) {
        }
    }
}
