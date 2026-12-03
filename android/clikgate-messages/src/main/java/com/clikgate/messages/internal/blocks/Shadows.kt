package com.clikgate.messages.internal.blocks

import android.graphics.Bitmap
import android.graphics.BlurMaskFilter
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import com.clikgate.messages.internal.layout.ResolvedStyle

/**
 * The shadow of a box as a small picture, for the canvases that don't draw the shadows of shapes: before Android 9
 * a hardware canvas draws the shadow layer of text only. The picture is made once, in software, while the message
 * is prepared (off the main thread, counted with the message's images), and the block's view draws it under its
 * box.
 */
internal object Shadows {
    /** What follows a block's id in the name of its shadow picture among the message's pictures. */
    const val KEY = "\$shadow"

    private const val MOST_PIXELS = 65_536f

    /** True on a system whose hardware canvas leaves the shadows of shapes out. */
    fun needed(sdk: Int): Boolean = sdk < 28

    /** Half of a CSS blur: the shadow's standard deviation, in pixels. */
    fun sigma(s: ResolvedStyle, unit: Float): Float = s.shadowBlur * unit / 2f

    /** Where the shadow of a box of [w] x [h] pixels goes, in the box's own pixels. Written into [out]. */
    fun box(s: ResolvedStyle, w: Float, h: Float, unit: Float, out: RectF): RectF {
        val reach = 3f * sigma(s, unit) + 1f
        val grow = s.shadowSpread * unit
        out.set(-grow - reach, -grow - reach, w + grow + reach, h + grow + reach)
        out.offset(s.shadowX * unit, s.shadowY * unit)
        return out
    }

    /**
     * The blurred shape of the shadow of a box of [w] x [h] pixels (only its coverage: the colour is the paint's
     * when it is drawn), to be drawn into [box]. A blurred edge has no detail to lose, so the picture is drawn at
     * a fraction of the size (a quarter for a wide blur) and at most [MOST_PIXELS] pixels: a few tens of kilobytes.
     * Null when there is nothing to draw. Any thread.
     */
    fun picture(s: ResolvedStyle, w: Float, h: Float, unit: Float): Bitmap? {
        if (s.shadowColor == 0 || w <= 0f || h <= 0f) return null
        val sigma = sigma(s, unit)
        val box = box(s, w, h, unit, RectF())
        if (box.width() <= 0f || box.height() <= 0f) return null
        var scale = when {
            sigma >= 8f -> 0.25f
            sigma >= 3f -> 0.5f
            else -> 1f
        }
        val area = box.width() * box.height()
        if (area * scale * scale > MOST_PIXELS) scale = Math.sqrt(MOST_PIXELS / area.toDouble()).toFloat()
        val pw = maxOf(1, Math.ceil((box.width() * scale).toDouble()).toInt())
        val ph = maxOf(1, Math.ceil((box.height() * scale).toDouble()).toInt())
        // The box's own shape, grown (or shrunk) on every side by the spread, and its corners with it
        val radius = maxOf(0f, if (s.pill) h / 2f else minOf(s.cornerRadius * unit, w / 2f, h / 2f))
        val grow = s.shadowSpread * unit
        val shape = Path()
        val r = maxOf(0f, radius + grow)
        shape.addRoundRect(RectF(-grow, -grow, w + grow, h + grow), r, r, Path.Direction.CW)
        val picture = Bitmap.createBitmap(pw, ph, Bitmap.Config.ALPHA_8)
        val c = Canvas(picture)
        c.scale(pw / box.width(), ph / box.height())
        c.translate(-box.left + s.shadowX * unit, -box.top + s.shadowY * unit)
        val p = Paint(Paint.ANTI_ALIAS_FLAG)
        p.color = 0xFF000000.toInt()
        // The same radius the shadow layer gets on newer phones (the blur follows the picture's smaller scale)
        if (sigma > 0.5f) p.maskFilter = BlurMaskFilter((sigma - 0.5f) / 0.57735f, BlurMaskFilter.Blur.NORMAL)
        c.drawPath(shape, p)
        return picture
    }
}
