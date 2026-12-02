package com.clikgate.messages.internal.image

import android.graphics.Bitmap
import com.clikgate.messages.internal.safety.BudgetExceeded
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.Releasable
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import java.io.File

/**
 * The decoded images of one message (one [MessageSession]). Every image is decoded off the main thread at the size
 * it will be shown, counted against the message's and the module's memory limits, and given back when the session
 * ends. What is counted is what the decoder holds while it works: the whole sampled picture, which can be several
 * times the picture it gives. An image that doesn't fit is decoded with one more step of pixels skipped (it is
 * then drawn a little larger than it was decoded), then for half and for a quarter of its size; if it still
 * doesn't fit, the message isn't shown ([SkipReason.MEMORY_LOW]). A decode within these limits that runs out of
 * memory all the same means the app's memory is used up: every message comes down and all image memory is given
 * back.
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
            val key = sha256 + ":" + size[0] + "x" + size[1]
            val held = memory.acquire(key)
            if (held != null) return keep(key, held)
            // What must fit is what the decoder holds while it works: the whole sampled picture, at four bytes a
            // pixel until the decoded bitmap says less (an image with transparency never takes two). When it
            // doesn't fit, one more step of pixels is skipped: the picture then comes out smaller than it is drawn,
            // but never under a quarter of that size
            var sample = ImageDecoder.sample(src[0], src[1], size[0], size[1])
            if (shrink < MAX_SHRINK && !room(ImageDecoder.working(src[0], src[1], sample))) sample *= 2
            if (room(ImageDecoder.working(src[0], src[1], sample))) {
                val decoded = try {
                    ImageDecoder.decode(file, src[0], src[1], size[0], size[1], sample, memory.lowMemoryPhone, deadline)
                } catch (e: OutOfMemoryError) {
                    // What was asked for is within the limits, so it wasn't its size: the app's memory is used up.
                    // As when any other code of a message runs out, every message comes down and all image memory
                    // is given back. Nothing more is asked of that memory: no smaller try
                    Safety.onOutOfMemory()
                    throw Refused(SkipReason.MEMORY_LOW)
                } catch (e: Refused) {
                    throw e
                } catch (e: BudgetExceeded) {
                    throw e
                } catch (e: Throwable) {
                    // The file passed its checksum but the platform can't decode it
                    throw Refused(SkipReason.IMAGE_DECODE_FAILED)
                }
                val stored = memory.put(key, decoded)
                if (stored != null) return keep(key, stored)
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

    /** True when [needed] more bytes fit under this message's limit and under the module's. */
    private fun room(needed: Long): Boolean = bytes + needed <= memory.messageLimit && memory.fits(needed)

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
