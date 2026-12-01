package com.clikgate.messages.internal.blocks

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.BlurMaskFilter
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
import com.clikgate.messages.internal.layout.Align
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.layout.ResolvedStyle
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
    private val unit = ctx.frame.pxPerUnit
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
    private val rect = RectF()
    private val path = Path()
    private var ticking = false
    /** The shadow drawn once into a small picture, for canvases that don't draw shadows of shapes. */
    private var shadowPicture: Bitmap? = null
    private var shadowFor = 0L

    /** A countdown on a phone counts down from the moment it was shown; a preview stays at its clock. */
    private var startedAt = 0L
    private val tick = Runnable {
        ticking = false
        Guard.mainDo(GuardSite.TIMER, session) {
            invalidate()
            schedule()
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

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        Guard.mainDo(GuardSite.VIEW_STATE, session) {
            if (kind == BlockKind.COUNTDOWN && startedAt == 0L) startedAt = System.currentTimeMillis()
            schedule()
        }
    }

    override fun onDetachedFromWindow() {
        Guard.mainDo(GuardSite.VIEW_STATE, session) {
            stop()
            shadowPicture = null
        }
        super.onDetachedFromWindow()
    }

    // A countdown nobody can see (the app in the background, its screen covered) doesn't tick
    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        Guard.mainDo(GuardSite.VIEW_STATE, session) { if (visibility == View.VISIBLE) schedule() else stop() }
    }

    private fun schedule() {
        if (kind != BlockKind.COUNTDOWN || ticking || !isAttachedToWindow || windowVisibility != View.VISIBLE || session?.alive == false) return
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
                val inner = w - (s.padLeft + s.padRight) * unit
                var y = if (label) (h - words.lines.size * words.lineH * unit) / 2f else s.padTop * unit
                for (i in words.lines.indices) {
                    line(canvas, words, i, s.padLeft * unit, y, inner, color, s.letterSpacing)
                    y += words.lineH * unit
                }
            }
            BlockKind.IMAGE -> ctx.bitmaps[placed.block.id]?.let { picture(canvas, it, w, h, placed.block.cover) }
            BlockKind.ICON -> Icons.draw(canvas, placed.block.icon, w, h, color, paint)
            BlockKind.COUNTDOWN -> {
                val g = placed.payload as? Gauge ?: return
                var y = captionLines(canvas, g, w, color)
                if (g.caption != null) y += Blocks.COUNTDOWN_GAP * unit
                val digits = g.digits ?: return
                val now = if (startedAt == 0L) ctx.env.clockMs else ctx.env.clockMs + (System.currentTimeMillis() - startedAt)
                val text = Words(listOf(Blocks.countdown(placed.block.toMs, now)), digits.widths, digits.size, digits.weight, digits.lineH)
                line(canvas, text, 0, 0f, y, w, color, 0f)
            }
            BlockKind.PROGRESS_BAR -> {
                val g = placed.payload as? Gauge ?: return
                var y = captionLines(canvas, g, w, color)
                if (g.caption != null) y += Blocks.PROGRESS_GAP * unit
                val bar = Blocks.PROGRESS_BAR * unit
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
        for (i in cap.lines.indices) {
            line(canvas, cap, i, 0f, y, w, color, 0f)
            y += cap.lineH * unit
        }
        return y
    }

    /** Line [i] of [words] in the area starting at [x], [y] (pixels), [width] wide, on its baseline. */
    private fun line(canvas: Canvas, words: Words, i: Int, x: Float, y: Float, width: Float, color: Int, spacing: Float) {
        val text = words.lines[i]
        if (text.isEmpty()) return
        val p = Fonts.paint(words.weight, words.size * unit, words.size, spacing)
        p.color = color
        val lineW = p.measureText(text)
        val start = x + when (Blocks.textAlign(placed, ctx.env.rtl)) {
            Align.CENTER -> (width - lineW) / 2f
            Align.END -> width - lineW
            Align.START -> 0f
        }
        val fm = p.fontMetrics
        val baseline = y + (words.lineH * unit - (fm.descent - fm.ascent)) / 2f - fm.ascent
        canvas.drawText(text, start, baseline, p)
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
            if (sdk < 28 && canvas.isHardwareAccelerated) {
                // Before Android 9 a hardware canvas draws the shadow layer of text only: the shadow is drawn once,
                // in software, into a small picture, and that is drawn instead
                paint.clearShadowLayer()
                shadowPicture(s, shape, sigma, w, h)?.let { (picture, box) ->
                    paint.color = s.shadowColor
                    canvas.drawBitmap(picture, null, box, paint)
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

    /**
     * The blurred shape of the shadow (only its coverage: the colour is the paint's when it is drawn) and where it
     * goes, in this view's pixels. A blurred edge has no detail to lose, so the picture is drawn at a fraction of
     * the size (a quarter for a wide blur) and at most [SHADOW_MOST_PIXELS] pixels: a few tens of kilobytes, made
     * once for the block's size and kept while the view is attached.
     */
    private fun shadowPicture(s: ResolvedStyle, shape: Path, sigma: Float, w: Float, h: Float): Pair<Bitmap, RectF>? {
        val reach = 3f * sigma + 1f
        val grow = s.shadowSpread * unit
        val box = RectF(-grow - reach, -grow - reach, w + grow + reach, h + grow + reach)
        box.offset(s.shadowX * unit, s.shadowY * unit)
        if (box.width() <= 0f || box.height() <= 0f) return null
        var scale = when {
            sigma >= 8f -> 0.25f
            sigma >= 3f -> 0.5f
            else -> 1f
        }
        val area = box.width() * box.height()
        if (area * scale * scale > SHADOW_MOST_PIXELS) scale = Math.sqrt(SHADOW_MOST_PIXELS / area.toDouble()).toFloat()
        val pw = maxOf(1, Math.ceil((box.width() * scale).toDouble()).toInt())
        val ph = maxOf(1, Math.ceil((box.height() * scale).toDouble()).toInt())
        val key = (pw.toLong() shl 32) or ph.toLong()
        val held = shadowPicture
        if (held != null && shadowFor == key && !held.isRecycled) return held to box
        val picture = Bitmap.createBitmap(pw, ph, Bitmap.Config.ALPHA_8)
        val c = Canvas(picture)
        c.scale(pw / box.width(), ph / box.height())
        c.translate(-box.left + s.shadowX * unit, -box.top + s.shadowY * unit)
        val p = Paint(Paint.ANTI_ALIAS_FLAG)
        p.color = 0xFF000000.toInt()
        // The same radius the shadow layer gets on newer phones (the blur follows the picture's smaller scale)
        if (sigma > 0.5f) p.maskFilter = BlurMaskFilter((sigma - 0.5f) / 0.57735f, BlurMaskFilter.Blur.NORMAL)
        c.drawPath(shape, p)
        shadowPicture = picture
        shadowFor = key
        return picture to box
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
        private const val SHADOW_MOST_PIXELS = 65_536f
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
