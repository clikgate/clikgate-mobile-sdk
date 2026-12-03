package com.clikgate.messages.internal.image

import android.graphics.Bitmap
import com.clikgate.messages.internal.safety.MessageThreads

/**
 * The memory the module's decoded images may use, and who uses what.
 *
 * - A total limit for all messages on screen ([totalLimit]) and a limit per message ([messageLimit]); both are
 *   halved on phones with little memory. An image that doesn't fit is decoded smaller, and if that isn't enough
 *   the message isn't shown: it never takes memory the app needs.
 * - One decoded copy per (image, size): the same picture in two slides or two places is held once and counted
 *   once, with a use count.
 * - When the last user lets go, the bitmap is recycled on the main thread, a moment after its views are gone.
 * - Under memory pressure everything is given back at once ([dropAll]).
 */
internal class ImageMemory(maxHeapBytes: Long, @JvmField val lowMemoryPhone: Boolean) {
    private class Entry(val bitmap: Bitmap, val bytes: Long) {
        var uses = 0
    }

    private val entries = HashMap<String, Entry>()
    private var used = 0L

    @JvmField
    val totalLimit: Long = if (lowMemoryPhone) minOf(maxHeapBytes / 10, 12L * MB) else minOf(maxHeapBytes / 6, 32L * MB)

    @JvmField
    val messageLimit: Long = minOf(totalLimit, if (lowMemoryPhone) 8L * MB else 16L * MB)

    /** After the system said memory is running low: new images are decoded at half size for a while. */
    @Volatile
    @JvmField
    var tightUntil: Long = 0

    val usedBytes: Long get() = synchronized(entries) { used }
    val count: Int get() = synchronized(entries) { entries.size }

    /** The decoded copy for [key] if one is held, with its use count raised. */
    fun acquire(key: String): Bitmap? = synchronized(entries) {
        val e = entries[key] ?: return null
        if (e.bitmap.isRecycled) {
            entries.remove(key)
            used -= e.bytes
            return null
        }
        e.uses++
        e.bitmap
    }

    /** True when [bytes] more would still fit under the total limit. */
    fun fits(bytes: Long): Boolean = synchronized(entries) { used + bytes <= totalLimit }

    /**
     * Takes [bitmap] in under [key] with one use. False (and the bitmap is recycled) when it doesn't fit under the
     * total limit. If another thread stored the same key meanwhile, that copy is used and this one recycled.
     */
    fun put(key: String, bitmap: Bitmap): Bitmap? {
        val bytes = sizeOf(bitmap)
        synchronized(entries) {
            val existing = entries[key]
            if (existing != null && !existing.bitmap.isRecycled) {
                existing.uses++
                if (existing.bitmap !== bitmap) recycleLater(bitmap)
                return existing.bitmap
            }
            if (used + bytes > totalLimit) {
                recycleLater(bitmap)
                return null
            }
            entries[key] = Entry(bitmap, bytes).also { it.uses = 1 }
            used += bytes
            return bitmap
        }
    }

    /** One user of [key] is done. The last one frees the bitmap. */
    fun release(key: String) {
        synchronized(entries) {
            val e = entries[key] ?: return
            if (--e.uses > 0) return
            entries.remove(key)
            used -= e.bytes
            recycleLater(e.bitmap)
        }
    }

    /** Memory pressure: forget everything. Callers have taken their views down first. */
    fun dropAll() {
        synchronized(entries) {
            for (e in entries.values) recycleLater(e.bitmap)
            entries.clear()
            used = 0
        }
    }

    private fun recycleLater(bitmap: Bitmap) {
        // On the main thread, after the frame that still showed it: nothing draws a recycled bitmap
        MessageThreads.postMain({
            try {
                if (!bitmap.isRecycled) bitmap.recycle()
            } catch (_: Throwable) {
            }
        }, RECYCLE_DELAY_MS)
    }

    companion object {
        const val MB = 1024L * 1024L
        private const val RECYCLE_DELAY_MS = 120L

        fun sizeOf(bitmap: Bitmap): Long = try {
            bitmap.allocationByteCount.toLong()
        } catch (_: Throwable) {
            bitmap.width.toLong() * bitmap.height * 4
        }
    }
}
