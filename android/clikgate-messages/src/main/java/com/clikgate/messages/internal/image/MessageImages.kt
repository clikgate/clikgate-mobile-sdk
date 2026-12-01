package com.clikgate.messages.internal.image

import android.graphics.Bitmap
import com.clikgate.messages.internal.safety.BudgetExceeded
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.Releasable
import com.clikgate.messages.internal.safety.SkipReason
import java.io.File

/**
 * The decoded images of one message (one [MessageSession]). Every image is decoded off the main thread at the size
 * it will be shown, counted against the message's and the module's memory limits, and given back when the session
 * ends. If the images don't fit, they are decoded at half, then a quarter of the size; if they still don't fit,
 * the message isn't shown ([SkipReason.MEMORY_LOW]).
 */
internal class MessageImages(private val session: MessageSession, private val memory: ImageMemory) {
    private var bytes = 0L

    /**
     * The bitmap of the stored (and already checksum-verified) image [file] for a view of [viewW] x [viewH]
     * pixels. Work thread. Throws [Refused] when it can't be decoded or doesn't fit in memory.
     */
    fun load(file: File, sha256: String, viewW: Int, viewH: Int, cover: Boolean, deadline: Deadline?): Bitmap {
        if (viewW <= 0 || viewH <= 0 || viewW > MAX_VIEW_PIXELS || viewH > MAX_VIEW_PIXELS) throw Refused(SkipReason.INVALID_LAYOUT)
        val src = ImageDecoder.bounds(file)
        var shrink = if (memory.tightUntil > System.currentTimeMillis()) 2 else 1
        while (true) {
            val size = ImageDecoder.targetSize(src[0], src[1], viewW, viewH, cover, shrink)
            // Four bytes a pixel until the decoded bitmap says less (an image with transparency never takes two)
            val estimate = size[0].toLong() * size[1] * 4
            val key = sha256 + ":" + size[0] + "x" + size[1]
            val held = memory.acquire(key)
            if (held != null) return keep(key, held)
            if (bytes + estimate <= memory.messageLimit && memory.fits(estimate)) {
                val decoded = try {
                    ImageDecoder.decode(file, src[0], src[1], size[0], size[1], memory.lowMemoryPhone, deadline)
                } catch (e: OutOfMemoryError) {
                    // Not enough memory for this size right now: try a smaller one
                    null
                } catch (e: Refused) {
                    throw e
                } catch (e: BudgetExceeded) {
                    throw e
                } catch (e: Throwable) {
                    // The file passed its checksum but the platform can't decode it
                    throw Refused(SkipReason.IMAGE_DECODE_FAILED)
                }
                if (decoded != null) {
                    val stored = memory.put(key, decoded)
                    if (stored != null) return keep(key, stored)
                }
            }
            if (shrink >= MAX_SHRINK) throw Refused(SkipReason.MEMORY_LOW)
            shrink *= 2
        }
    }

    /**
     * Takes in a picture the message made for itself (the shadow of a box, for phones that need one drawn):
     * counted against the same limits as its images and given back when the session ends. Null, and the picture
     * recycled, when there is no room for it: the message goes without. Work thread.
     */
    fun adopt(name: String, bitmap: Bitmap): Bitmap? {
        val size = ImageMemory.sizeOf(bitmap)
        if (bytes + size > memory.messageLimit || !memory.fits(size)) {
            bitmap.recycle()
            return null
        }
        // The session's own: never shared with another message
        val key = "own:" + System.identityHashCode(session) + ":" + name
        val stored = memory.put(key, bitmap) ?: return null
        return keep(key, stored)
    }

    private fun keep(key: String, bitmap: Bitmap): Bitmap {
        bytes += ImageMemory.sizeOf(bitmap)
        if (!session.hold(Releasable { memory.release(key) })) throw Refused(SkipReason.INTERNAL_ERROR)
        return bitmap
    }

    companion object {
        private const val MAX_SHRINK = 4
        const val MAX_VIEW_PIXELS = 8_192
    }
}
