package com.clikgate.messages.richpush.internal

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import com.clikgate.messages.internal.gate.SigningKeys
import java.security.MessageDigest

/**
 * Pictures of a design: decoded small. A notification's pictures travel to the system in one parcel, so each is cut
 * down to what a notification shows (at most [MAX_SIDE] pixels on its longer side). Only bytes whose SHA-256 is the
 * name the signed design gave them are ever decoded.
 */
internal object Pictures {
    const val MAX_SIDE = 1024
    /** A carousel's picture: smaller, as it is shown in the notification's own expanded view. */
    const val SLIDE_SIDE = 600
    const val ICON_SIDE = 256

    /** True when [bytes] are the picture named [sha]. */
    fun matches(sha: String, bytes: ByteArray): Boolean =
        SigningKeys.hex(MessageDigest.getInstance("SHA-256").digest(bytes)) == sha

    /** [bytes] decoded at most [side] pixels on the longer side; null when they aren't a picture. */
    fun decode(bytes: ByteArray, side: Int = MAX_SIDE): Bitmap? = try {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
        val w = bounds.outWidth
        val h = bounds.outHeight
        if (w <= 0 || h <= 0 || w > 8192 || h > 8192) {
            null
        } else {
            var sample = 1
            while (maxOf(w, h) / (sample * 2) >= side) sample *= 2
            val decoded = BitmapFactory.decodeByteArray(bytes, 0, bytes.size, BitmapFactory.Options().apply { inSampleSize = sample })
            if (decoded == null || maxOf(decoded.width, decoded.height) <= side) {
                decoded
            } else {
                val scale = side.toFloat() / maxOf(decoded.width, decoded.height)
                Bitmap.createScaledBitmap(decoded, maxOf(1, (decoded.width * scale).toInt()), maxOf(1, (decoded.height * scale).toInt()), true)
            }
        }
    } catch (_: Throwable) {
        null
    }
}
