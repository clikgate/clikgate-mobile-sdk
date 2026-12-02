package com.clikgate.messages.internal.image

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.SkipReason
import java.io.File
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min

/**
 * Decodes a stored image file with the platform's own decoder, at the size it is shown: never at the file's full
 * size when the view is smaller, never larger than the file. Runs on a work thread.
 */
internal object ImageDecoder {
    /** An image file is at most this many pixels a side, and this many in all: a larger one isn't decoded at all. */
    const val MAX_SOURCE_SIDE = 4_096
    const val MAX_SOURCE_AREA = 8_000_000L

    /** True when a picture of [width] x [height] pixels is larger than a message image may be. */
    fun tooLarge(width: Int, height: Int): Boolean =
        width > MAX_SOURCE_SIDE || height > MAX_SOURCE_SIDE || width.toLong() * height > MAX_SOURCE_AREA

    /**
     * The size of the image in [file], without decoding it. Throws [Refused] when it isn't an image, isn't a PNG,
     * JPEG or WebP, or is larger than a message image may be.
     */
    fun bounds(file: File): IntArray {
        val o = BitmapFactory.Options()
        o.inJustDecodeBounds = true
        BitmapFactory.decodeFile(file.path, o)
        if (o.outWidth <= 0 || o.outHeight <= 0) throw Refused(SkipReason.IMAGE_DECODE_FAILED)
        val type = o.outMimeType
        if (type != null && type != "image/png" && type != "image/jpeg" && type != "image/webp") {
            throw Refused(SkipReason.IMAGE_FORMAT_UNSUPPORTED)
        }
        if (tooLarge(o.outWidth, o.outHeight)) throw Refused(SkipReason.IMAGE_TOO_LARGE)
        return intArrayOf(o.outWidth, o.outHeight)
    }

    /**
     * The size to decode a [srcW] x [srcH] image at so it fills ([cover]) or fits a [viewW] x [viewH] view,
     * divided by [shrink] (1, 2 or 4: used when memory is short). Never larger than the source.
     */
    fun targetSize(srcW: Int, srcH: Int, viewW: Int, viewH: Int, cover: Boolean, shrink: Int): IntArray {
        val sx = viewW.toDouble() / srcW
        val sy = viewH.toDouble() / srcH
        val scale = min(1.0, if (cover) max(sx, sy) else min(sx, sy)) / shrink
        return intArrayOf(max(1, ceil(srcW * scale).toInt()), max(1, ceil(srcH * scale).toInt()))
    }

    /**
     * How many pixels a side the decoder skips for a picture of [targetW] x [targetH]: in whole steps (1, 2, 4...),
     * as long as both halved sides still cover it.
     */
    fun sample(srcW: Int, srcH: Int, targetW: Int, targetH: Int): Int {
        var sample = 1
        while (srcW / (sample * 2) >= targetW && srcH / (sample * 2) >= targetH) sample *= 2
        return sample
    }

    /**
     * What the decoder holds while it decodes with [sample]: the whole sampled picture, at four bytes a pixel. It
     * scales that to the picture's size only afterwards, so this can be several times what the picture takes (a
     * large file drawn small).
     */
    fun working(srcW: Int, srcH: Int, sample: Int): Long = max(1, srcW / sample).toLong() * max(1, srcH / sample) * 4

    /**
     * Decodes [file] to about [targetW] x [targetH] pixels: the decoder first skips pixels in whole steps ([sample],
     * so the full image never sits in memory), then scales the rest to the exact size. Given one step more than
     * that size needs, the picture comes out smaller than asked, and is drawn a little larger.
     */
    fun decode(file: File, srcW: Int, srcH: Int, targetW: Int, targetH: Int, sample: Int, lowMemory: Boolean, deadline: Deadline?): Bitmap {
        deadline?.check()
        Guard.at(GuardSite.DECODE)
        val o = BitmapFactory.Options()
        o.inSampleSize = sample
        val sampledW = max(1, srcW / sample)
        if (sampledW > targetW) {
            // Scale to the exact width during the decode (the density pair is only used as a ratio)
            o.inScaled = true
            o.inDensity = sampledW
            o.inTargetDensity = targetW
        } else {
            o.inScaled = false
        }
        o.inPreferredConfig = if (lowMemory) Bitmap.Config.RGB_565 else Bitmap.Config.ARGB_8888
        o.inMutable = false
        val bitmap = BitmapFactory.decodeFile(file.path, o) ?: throw Refused(SkipReason.IMAGE_DECODE_FAILED)
        bitmap.density = Bitmap.DENSITY_NONE
        if (bitmap.width <= 0 || bitmap.height <= 0) {
            bitmap.recycle()
            throw Refused(SkipReason.IMAGE_DECODE_FAILED)
        }
        deadline?.check()
        return bitmap
    }
}
