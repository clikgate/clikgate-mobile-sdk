package com.clikgate.messages.internal.blocks

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Region
import android.os.Build
import android.graphics.Shader
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import com.clikgate.messages.internal.layout.Align
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.layout.ResolvedStyle
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.theme.Styles
import com.clikgate.messages.internal.view.MessageShapeView

/**
 * The view of one block: its box (shadow, colour, gradient or picture fill, rounded corners, border) and its
 * content (lines of text exactly as the layout engine broke them, a picture, an icon, a countdown, a progress
 * bar), drawn on the guarded shape view. Nothing is measured here: the box is the planned one.
 */
internal class BlockView(context: Context, @JvmField val placed: PlacedBlock, private val ctx: MountContext) : MessageShapeView(context) {
    private val kind = placed.block.kind
    /** Pixels per design unit. Drawing is in float pixels; [px] brings a laid-out length (a double, L64) to them. */
    private val units = ctx.frame.pxPerUnit
    private val unit = units.toFloat()

    private fun px(length: Double): Float = (length * units).toFloat()
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val rect = RectF()
    private val path = Path()
    private var ticking = false

    /**
     * A countdown on a phone counts down from the moment it was shown, by the module's clock; a preview stays at its
     * clock.
     */
    private var startedAt = 0L

    /** The time on the message's clock now. */
    private fun now(): Long = if (startedAt == 0L) ctx.env.clockMs else ctx.env.clockMs + (MessagesRuntime.clock() - startedAt)
    private val tick = Runnable {
        ticking = false
        Guard.mainDo(GuardSite.TIMER, session) {
            invalidate()
            // L40: a countdown that hides at its end goes, with its gap: the message is laid out again, once
            val end = ctx.onCountdownEnd
            if (end != null && placed.block.hideAtEnd && now() >= placed.block.toMs) {
                ctx.onCountdownEnd = null
                end.run()
            } else {
                schedule()
            }
        }
    }

    init {
        session = ctx.session
        // Shadows are painted outside the box
        setWillNotDraw(false)
    }

    override fun getAccessibilityClassName(): CharSequence = when {
        kind == BlockKind.BUTTON || hasOnClickListeners() -> "android.widget.Button"
        kind == BlockKind.IMAGE -> "android.widget.ImageView"
        kind == BlockKind.PROGRESS_BAR -> "android.widget.ProgressBar"
        else -> "android.widget.TextView"
    }

    // A screen reader hears a countdown's time left and a progress bar's value as they are when it reads them
    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        Guard.mainDo(GuardSite.VIEW_ACCESSIBILITY, session) {
            if (kind == BlockKind.COUNTDOWN || kind == BlockKind.PROGRESS_BAR) {
                info.contentDescription = Blocks.spoken(placed, ctx, context, now())
                (placed.payload as? Gauge)?.let {
                    if (kind == BlockKind.PROGRESS_BAR) {
                        info.rangeInfo = AccessibilityNodeInfo.RangeInfo.obtain(
                            AccessibilityNodeInfo.RangeInfo.RANGE_TYPE_INT, 0f, it.total.toFloat(), it.done.toFloat(),
                        )
                    }
                }
            } else if (placed.block.id == ctx.frame.rootId && ctx.frame.tapAction != null) {
                info.contentDescription = Blocks.whole(ctx, context, now())
            }
        }
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        Guard.mainDo(GuardSite.VIEW_STATE, session) {
            if (startedAt == 0L) startedAt = MessagesRuntime.clock()
            schedule()
        }
    }

    override fun onDetachedFromWindow() {
        Guard.mainDo(GuardSite.VIEW_STATE, session) { stop() }
        super.onDetachedFromWindow()
    }

    // A countdown nobody can see (the app in the background, its screen covered) doesn't tick
    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        Guard.mainDo(GuardSite.VIEW_STATE, session) { if (visibility == View.VISIBLE) schedule() else stop() }
    }

    private fun schedule() {
        if (kind != BlockKind.COUNTDOWN || ticking || !isAttachedToWindow || windowVisibility != View.VISIBLE || session?.alive == false) return
        // A countdown that shows zero at its end has nothing more to count once it is there
        if (!placed.block.hideAtEnd && now() >= placed.block.toMs) return
        ticking = true
        MessageThreads.postMain(tick, 1000L)
    }

    private fun stop() {
        if (ticking) MessageThreads.cancelMain(tick)
        ticking = false
    }

    override fun onDraw(canvas: Canvas) {
        val s = placed.style
        val w = width.toFloat()
        val h = height.toFloat()
        val radius = maxOf(0f, if (s.pill) h / 2f else minOf(s.cornerRadius * unit, w / 2f, h / 2f))
        rect.set(0f, 0f, w, h)
        path.reset()
        path.addRoundRect(rect, radius, radius, Path.Direction.CW)
        paintBox(canvas, s, w, h, radius)
        val color = if (s.color != 0) s.color else INK
        when (kind) {
            BlockKind.HEADING, BlockKind.TEXT, BlockKind.BADGE, BlockKind.BUTTON -> {
                val words = placed.payload as? Words ?: return
                val label = kind == BlockKind.BADGE || kind == BlockKind.BUTTON
                val inner = w - px(s.padLeft + s.padRight)
                var y = if (label) (h - px(words.lines.size * words.lineH)) / 2f else px(s.padTop)
                var open = 0
                for (i in words.lines.indices) {
                    open = line(canvas, words, i, px(s.padLeft), y, inner, color, s.letterSpacing, open)
                    y += px(words.lineH)
                }
            }
            BlockKind.IMAGE -> ctx.bitmaps[placed.block.id]?.let { picture(canvas, it, w, h, placed.block.cover) }
            BlockKind.ICON -> Icons.draw(canvas, placed.block.icon, w, h, color, paint)
            BlockKind.COUNTDOWN -> {
                val g = placed.payload as? Gauge ?: return
                var y = captionLines(canvas, g, w, color)
                if (g.caption != null) y += px(Blocks.COUNTDOWN_GAP)
                val digits = g.digits ?: return
                val text = Words(listOf(Blocks.countdown(placed.block.toMs, now())), digits.widths, digits.size, digits.weight, digits.lineH)
                line(canvas, text, 0, 0f, y, w, color, 0.0, 0, digits = true)
            }
            BlockKind.PROGRESS_BAR -> {
                val g = placed.payload as? Gauge ?: return
                var y = captionLines(canvas, g, w, color)
                if (g.caption != null) y += px(Blocks.PROGRESS_GAP)
                val bar = px(Blocks.PROGRESS_BAR)
                paint.shader = null
                paint.style = Paint.Style.FILL
                paint.color = if (s.track != 0) s.track else FAINT
                rect.set(0f, y, w, y + bar)
                canvas.drawRoundRect(rect, bar / 2f, bar / 2f, paint)
                if (g.total > 0 && g.done > 0) {
                    paint.color = color
                    val end = maxOf(bar, w * g.done / g.total)
                    // The filled part starts at the start of the line: the right edge for right-to-left
                    if (ctx.env.rtl) rect.set(w - end, y, w, y + bar) else rect.set(0f, y, end, y + bar)
                    canvas.drawRoundRect(rect, bar / 2f, bar / 2f, paint)
                }
            }
            BlockKind.CONTAINER -> if (Chrome.marked(ctx.session.ref) && placed.block.id == ctx.frame.rootId) Chrome.previewMark(context, canvas, w, ctx.env.rtl)
            else -> Unit
        }
    }

    private fun captionLines(canvas: Canvas, g: Gauge, w: Float, color: Int): Float {
        val cap = g.caption ?: return 0f
        var y = 0f
        var open = 0
        for (i in cap.lines.indices) {
            open = line(canvas, cap, i, 0f, y, w, color, 0.0, open)
            y += px(cap.lineH)
        }
        return y
    }

    /**
     * Line [i] of [words] in the area starting at [x], [y] (pixels), [width] wide. L2: the text is drawn at its frame
     * size (as at a scale of 1) and the canvas is scaled by the frame's scale, never drawn with a font of size × s.
     * L45: its ascent and descent centred in the line height. L40: [digits] use fixed-width figures and are scaled
     * down to fit the width, never cut.
     *
     * L53, L62: the line is set in its paragraph's direction (a strong mark before it), and a filled-in value cut
     * by the line's end is closed there and opened again on the next line ([open]: the values still open before
     * this line; the answer: after it). Neither mark has a width: the line's width
     * and its alignment are the line's own (L51, L18, L62).
     */
    private fun line(canvas: Canvas, words: Words, i: Int, x: Float, y: Float, width: Float, color: Int, spacing: Double, open: Int, digits: Boolean = false): Int {
        val text = words.lines[i]
        if (text.isEmpty()) return open
        var after = open
        for (c in text) if (c in '\u2066'..'\u2068') after++ else if (c == '\u2069' && after > 0) after--
        val drawn = StringBuilder(text.length + 2 + open + after)
        words.rtl?.let { drawn.append(if (it[i]) '\u200F' else '\u200E') }
        repeat(open) { drawn.append('\u2068') }
        drawn.append(text)
        repeat(after) { drawn.append('\u2069') }
        val d = ctx.env.density
        val s = unit / d
        val p = Fonts.paint(words.weight, (words.size * d).toFloat(), words.size.toFloat(), spacing.toFloat())
        p.color = color
        if (digits) p.fontFeatureSettings = "tnum"
        // L51: the letter spacing after every letter, the last too (a paint leaves the last one out)
        var lineW = (p.measureText(text) + (spacing * d).toFloat()) * s
        val fit = if (digits && lineW > width && lineW > 0f) width / lineW else 1f
        lineW *= fit
        val start = x + when (Blocks.textAlign(placed, ctx.env.rtl)) {
            Align.CENTER -> (width - lineW) / 2f
            Align.END -> width - lineW
            Align.START -> 0f
        }
        val lineH = (words.lineH * d).toFloat()
        val fm = p.fontMetrics
        val save = canvas.save()
        canvas.translate(start, y)
        canvas.scale(s, s)
        if (fit < 1f) {
            canvas.translate(0f, lineH * (1f - fit) / 2f)
            canvas.scale(fit, fit)
        }
        canvas.drawText(drawn.toString(), 0f, (lineH - (fm.descent - fm.ascent)) / 2f - fm.ascent, p)
        canvas.restoreToCount(save)
        return after
    }

    private fun paintBox(canvas: Canvas, s: ResolvedStyle, w: Float, h: Float, radius: Float) {
        paint.style = Paint.Style.FILL
        paint.shader = null
        if (s.shadowColor != 0) {
            // A CSS blur is twice the shadow's standard deviation
            val sigma = s.shadowBlur * unit / 2f
            paint.color = if (s.background != 0) s.background else 0xFFFFFFFF.toInt()
            paint.setShadowLayer(maxOf(0.01f, (sigma - 0.5f) / 0.57735f), s.shadowX * unit, s.shadowY * unit, s.shadowColor)
            // Only outside the box, as CSS draws it: a box without a fill shows what is under it. The spread grows
            // (or shrinks) the shape on every side, and its corners with it, before the blur
            val grow = s.shadowSpread * unit
            val shape = if (grow == 0f) path else Path().also {
                val r = maxOf(0f, radius + grow)
                it.addRoundRect(RectF(-grow, -grow, w + grow, h + grow), r, r, Path.Direction.CW)
            }
            canvas.save()
            if (Build.VERSION.SDK_INT >= 26) canvas.clipOutPath(path) else @Suppress("DEPRECATION") canvas.clipPath(path, Region.Op.DIFFERENCE)
            if (Shadows.needed(sdk) && canvas.isHardwareAccelerated) {
                // Before Android 9 a hardware canvas draws the shadow layer of text only: the shadow was drawn
                // into a small picture while the message was prepared, and that is drawn instead
                paint.clearShadowLayer()
                val picture = ctx.bitmaps[placed.block.id + Shadows.KEY]
                if (picture != null && !picture.isRecycled) {
                    paint.color = s.shadowColor
                    canvas.drawBitmap(picture, null, Shadows.box(s, w, h, unit, rect), paint)
                }
            } else if (grow > 0f) {
                // The shadow layer also paints the shape itself, which a spread makes larger than the box: the
                // shape is drawn far outside the view and its shadow moved back, so only the shadow shows
                paint.setShadowLayer(maxOf(0.01f, (sigma - 0.5f) / 0.57735f), s.shadowX * unit + FAR, s.shadowY * unit, s.shadowColor)
                canvas.translate(-FAR, 0f)
                canvas.drawPath(shape, paint)
            } else {
                canvas.drawPath(shape, paint)
            }
            canvas.restore()
            paint.clearShadowLayer()
        }
        val stops = s.gradientStops
        val fill = ctx.bitmaps[Blocks.backgroundKey(placed.block.id)]
        if (stops != null) {
            paint.shader = gradient(s.gradientAngle, stops.map { it.argb }.toIntArray(), stops.map { it.at }.toFloatArray(), w, h)
            paint.color = 0xFF000000.toInt()
            canvas.drawPath(path, paint)
            paint.shader = null
        } else if (fill != null) {
            picture(canvas, fill, w, h, true)
        } else if (s.background != 0) {
            paint.color = s.background
            canvas.drawPath(path, paint)
        }
        if (s.borderWidth > 0f && s.borderColor != 0) {
            val bw = s.borderWidth * unit
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = bw
            paint.color = s.borderColor
            rect.set(bw / 2f, bw / 2f, w - bw / 2f, h - bw / 2f)
            val r = maxOf(0f, radius - bw / 2f)
            canvas.drawRoundRect(rect, r, r, paint)
            paint.style = Paint.Style.FILL
        }
    }

    /** [bitmap] filling ([cover]) or fitting the box, inside its rounded corners. */
    private fun picture(canvas: Canvas, bitmap: Bitmap, w: Float, h: Float, cover: Boolean) {
        if (bitmap.isRecycled || bitmap.width <= 0 || bitmap.height <= 0) return
        val sx = w / bitmap.width
        val sy = h / bitmap.height
        val scale = if (cover) maxOf(sx, sy) else minOf(sx, sy)
        val m = Matrix()
        m.setScale(scale, scale)
        m.postTranslate((w - bitmap.width * scale) / 2f, (h - bitmap.height * scale) / 2f)
        val shader = BitmapShader(bitmap, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
        shader.setLocalMatrix(m)
        paint.shader = shader
        paint.color = 0xFF000000.toInt()
        if (cover) {
            canvas.drawPath(path, paint)
        } else {
            canvas.save()
            canvas.clipPath(path)
            canvas.drawRect((w - bitmap.width * scale) / 2f, (h - bitmap.height * scale) / 2f,
                (w + bitmap.width * scale) / 2f, (h + bitmap.height * scale) / 2f, paint)
            canvas.restore()
        }
        paint.shader = null
    }

    companion object {
        const val INK = 0xFF1A1A1A.toInt()
        const val FAINT = 0xFFE0E0E0.toInt()
        private const val FAR = 100_000f

        /** The Android version drawing is for (tests draw as an older phone does). */
        @JvmField var sdk: Int = Build.VERSION.SDK_INT

        /** A linear gradient at a CSS angle (0 upwards, 90 to the right) across a [w] x [h] box. */
        fun gradient(angle: Float, colors: IntArray, at: FloatArray, w: Float, h: Float): Shader {
            val rad = Math.toRadians(angle.toDouble())
            val dx = Math.sin(rad).toFloat()
            val dy = -Math.cos(rad).toFloat()
            val half = (Math.abs(w * dx) + Math.abs(h * dy)) / 2f
            val cx = w / 2f
            val cy = h / 2f
            return LinearGradient(cx - dx * half, cy - dy * half, cx + dx * half, cy + dy * half, colors, at, Shader.TileMode.CLAMP)
        }
    }
}
