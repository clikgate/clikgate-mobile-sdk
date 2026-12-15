package com.clikgate.messages.blocks

import android.graphics.Camera
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Shader
import android.os.SystemClock
import android.view.View
import com.clikgate.messages.internal.blocks.BlockView
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.view.MessageShapeView
import com.clikgate.messages.internal.view.MessageSurfaceView

/**
 * L96, L97: one change of a block drawn over time: a Reveal's animation (or its one fade when the phone removes
 * animations), or a Question's fade from one step to the next. It only draws: the views of the state that leaves
 * ([old], already out of the frame) and of the one that comes ([new], already in it at their planned boxes), with a
 * transform, an opacity or a clip, inside the block's [box]. No box moves and nothing is laid out. What a frame
 * shows comes from the time since the tap, so a frame that is late is never made up for by a longer animation.
 */
internal class Show(
    private val stage: Stage,
    private val surface: MessageSurfaceView,
    private val old: List<View>,
    private val new: List<View>,
    private val box: PlacedBlock,
    private val kind: Int,
    private val confetti: Boolean,
) {
    @JvmField val length: Long = LENGTHS[kind]

    /** When the reward is first seen, from the tap. */
    @JvmField val appears: Long = when (kind) {
        FLIP -> 300L
        SHINE -> 600L
        BURST -> 200L
        else -> 0L
    }
    private val view = MessageShapeView(surface.context)
    private val camera = Camera()
    private val matrix = Matrix()
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val path = Path()
    private val rect = RectF()
    private val density = surface.resources.displayMetrics.density
    private val rtl = surface.ctx?.env?.rtl == true
    private var colours = intArrayOf(BlockView.INK)
    private var radius = 0f
    private var startedAt = 0L
    private var ended = false

    fun start() {
        val frame = surface.frame
        // The clip: the block's box with the state container's corners
        val blocks = frame.blocks
        val shape = (if (kind == STEP) null else blocks.getOrNull(blocks.indexOfFirst { it.block.id == box.block.id } + 1)?.style) ?: box.style
        val w = box.widthPx.toFloat()
        val h = box.heightPx.toFloat()
        radius = if (shape.pill) h / 2f else minOf(shape.cornerRadius * frame.pxPerUnit.toFloat(), w / 2f, h / 2f)
        if (kind == BURST || confetti) {
            // Pieces in the cover's colours
            val found = ArrayList<Int>()
            for (v in old) {
                val s = (v.layoutParams as? MessageSurfaceView.Box)?.block?.style ?: continue
                if (s.background ushr 24 != 0 && s.background !in found) found.add(s.background)
                if (s.color ushr 24 != 0 && s.color !in found) found.add(s.color)
            }
            if (found.isNotEmpty()) colours = found.toIntArray()
        }
        view.session = stage.session
        view.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        view.painter = { canvas, _ ->
            val ms = SystemClock.uptimeMillis() - startedAt
            draw(canvas, ms)
            if (ms < total()) view.postInvalidateOnAnimation()
        }
        startedAt = SystemClock.uptimeMillis()
        // Over the whole frame (confetti falls over all of it), after every other view; it takes no touch
        surface.addView(view, -1, MessageSurfaceView.Box(blocks[0]))
        MessageThreads.postMain({ Guard.mainDo(GuardSite.ANIMATION, stage.session) { end() } }, length)
    }

    private fun total(): Long = if (confetti) maxOf(length, CONFETTI_MS) else length

    /** The animation's time is up, whether or not a frame of it was drawn. */
    private fun end() {
        if (ended) return
        ended = true
        if (kind != STEP) stage.revealed(new)
        val left = total() - length
        if (left <= 0) {
            surface.removeView(view)
        } else {
            view.invalidate()
            MessageThreads.postMain({ Guard.mainDo(GuardSite.ANIMATION, stage.session) { surface.removeView(view) } }, left)
        }
    }

    private fun ease(p: Float): Float = p * p * (3f - 2f * p)

    /** Turns what is drawn next by [degrees] about the vertical line at [x], with perspective. */
    private fun turn(c: Canvas, degrees: Float, x: Float, y: Float) {
        camera.save()
        camera.setLocation(0f, 0f, -8f * density)
        camera.rotateY(degrees)
        camera.getMatrix(matrix)
        camera.restore()
        matrix.preTranslate(-x, -y)
        matrix.postTranslate(x, y)
        c.concat(matrix)
    }

    /** Draws the views of a state where they are planned, at [alpha] of what they are. */
    private fun views(c: Canvas, list: List<View>, alpha: Float) {
        if (alpha <= 0f) return
        val all = if (alpha < 1f) c.saveLayerAlpha(rect, (alpha * 255f).toInt()) else c.save()
        for (v in list) {
            val one = c.save()
            c.translate(v.left.toFloat(), v.top.toFloat())
            if (v.alpha < 1f) c.saveLayerAlpha(0f, 0f, v.width.toFloat(), v.height.toFloat(), (v.alpha * 255f).toInt())
            v.draw(c)
            c.restoreToCount(one)
        }
        c.restoreToCount(all)
    }

    /** The frame [ms] after the tap, on the canvas of the view that covers the message's frame. */
    fun draw(c: Canvas, ms: Long) {
        val root = surface.frame.blocks[0]
        val outer = c.save()
        c.translate(-root.left.toFloat(), -root.top.toFloat())
        val l = box.left.toFloat()
        val t = box.top.toFloat()
        val r = box.right.toFloat()
        val b = box.bottom.toFloat()
        val cx = (l + r) / 2f
        val cy = (t + b) / 2f
        rect.set(l, t, r, b)
        if (ms < length && !ended) {
            val inner = c.save()
            path.reset()
            path.addRoundRect(rect, radius, radius, Path.Direction.CW)
            c.clipPath(path)
            val f = ms.toFloat()
            val p = f / length
            when (kind) {
                FLIP -> {
                    // The cover for the first half of the turn, the reward for the second, never mirrored
                    val a = ease(p) * 180f
                    turn(c, (if (a < 90f) a else a - 180f) * (if (rtl) -1f else 1f), cx, cy)
                    views(c, if (a < 90f) old else new, 1f)
                }
                OPEN -> {
                    // The reward underneath; the cover's halves swing out about their outer edges, gone in the last 200 ms
                    views(c, new, 1f)
                    val a = ease(p) * 90f
                    val doors = c.saveLayerAlpha(rect, (minOf(1f, (length - f) / 200f) * 255f).toInt())
                    c.save()
                    turn(c, -a, l, cy)
                    c.clipRect(l, t, cx, b)
                    views(c, old, 1f)
                    c.restore()
                    turn(c, a, r, cy)
                    c.clipRect(cx, t, r, b)
                    views(c, old, 1f)
                    c.restoreToCount(doors)
                }
                SHINE -> if (f < 600f) {
                    // A band of light a quarter of the block wide, tilted 20 degrees, from the start side to the end side
                    views(c, old, 1f)
                    val band = (r - l) / 4f
                    val x = l - band + (r - l + band) * (if (rtl) 1f - f / 600f else f / 600f)
                    c.rotate(20f, x + band / 2f, cy)
                    paint.shader = LinearGradient(x, 0f, x + band, 0f, intArrayOf(0x00FFFFFF, 0x99FFFFFF.toInt(), 0x00FFFFFF), null, Shader.TileMode.CLAMP)
                    paint.alpha = 255
                    c.drawRect(x, t - (r - l), x + band, b + (r - l), paint)
                    paint.shader = null
                } else {
                    views(c, new, 1f)
                    views(c, old, (length - f) / 400f)
                }
                BURST -> if (f < 200f) {
                    val s = 1f + 0.06f * ease(f / 200f)
                    c.scale(s, s, cx, cy)
                    views(c, old, 1f)
                } else {
                    // The cover is gone: its pieces fly out and fade while the reward grows in
                    val g = f - 200f
                    val q = minOf(1f, g / 300f)
                    val s = 0.9f + 0.1f * ease(q)
                    c.save()
                    c.scale(s, s, cx, cy)
                    views(c, new, q)
                    c.restore()
                    pieces(c, cx, cy, maxOf(r - l, b - t) * 0.6f, g / 800f, false)
                }
                FADE -> {
                    views(c, new, 1f)
                    views(c, old, 1f - p)
                }
                else -> views(c, old, 1f - p)
            }
            c.restoreToCount(inner)
        }
        // L96: confetti from the moment the reward appears, gone 1,500 ms after the tap at the latest
        if (confetti && ms >= appears && ms < CONFETTI_MS) {
            pieces(c, 0f, 0f, 0f, (ms - appears).toFloat() / (CONFETTI_MS - appears), true)
        }
        c.restoreToCount(outer)
    }

    /** Small pieces at [p] (0 to 1) of their way: flying out from a point and fading, or falling over the frame. */
    private fun pieces(c: Canvas, cx: Float, cy: Float, reach: Float, p: Float, falling: Boolean) {
        val count = if (falling) 36 else 18
        val w = surface.width.toFloat()
        val h = surface.height.toFloat()
        paint.shader = null
        for (i in 0 until count) {
            // The same pieces every frame: each one's own share of the way, from its number
            val a = (i * 7919 % 97) / 97f
            val e = (i * 104729 % 89) / 89f
            val x: Float
            val y: Float
            if (falling) {
                x = w * a + Math.sin((p * 6f + e * 6f).toDouble()).toFloat() * 12f * density
                y = (h + 20f * density) * p * (0.7f + 0.6f * e) - 10f * density
            } else {
                val angle = (i.toFloat() / count + a * 0.05f) * 6.2832
                val far = reach * (0.35f + 0.65f * e) * (1f - (1f - p) * (1f - p))
                x = cx + (Math.cos(angle) * far).toFloat()
                y = cy + (Math.sin(angle) * far).toFloat()
            }
            paint.color = colours[i % colours.size]
            paint.alpha = (minOf(1f, (1f - p) * (if (falling) 4f else 1f)) * 255f).toInt()
            c.save()
            c.rotate(a * 360f + p * 540f * (e - 0.5f), x, y)
            c.drawRect(x - 3f * density, y - 2f * density, x + 3f * density, y + 2f * density, paint)
            c.restore()
        }
    }

    companion object {
        const val FLIP = 0
        const val OPEN = 1
        const val SHINE = 2
        const val BURST = 3

        /** L97: the one fade of a Reveal when the phone removes animations. */
        const val FADE = 4

        /** L97: a Question from one step to the next. */
        const val STEP = 5

        /** L96, L97: how long each lasts, in milliseconds. */
        @JvmField val LENGTHS = longArrayOf(600L, 800L, 1000L, 1000L, 200L, 200L)
        const val CONFETTI_MS = 1500L
    }
}

/** Draws what the add-on draws itself: an option's mark and how a chosen option differs, stars and faces. Main thread. */
internal object Marks {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    private val path = Path()
    private val rect = RectF()

    /** A colour that shows on [colour]. */
    private fun on(colour: Int): Int =
        if (((colour shr 16 and 255) * 299 + (colour shr 8 and 255) * 587 + (colour and 255) * 114) / 1000 > 150) BlockView.INK else -1

    fun draw(c: Canvas, v: View, placed: PlacedBlock, piece: Piece, live: Live, unit: Float) {
        val ask = piece.ask ?: return
        val w = v.width.toFloat()
        val h = v.height.toFloat()
        val m = minOf(w, h)
        val cx = w / 2f
        val cy = h / 2f
        val bits = live.chosen[piece.at]
        val type = piece.type
        val chosen = if (type == "star") piece.n < bits else if (type == "face") piece.n + 1 == bits else bits shr piece.n and 1 == 1
        val colour = if (placed.style.color != 0) placed.style.color else BlockView.INK
        val line = maxOf(1f, m / 12f)
        paint.shader = null
        paint.color = colour
        paint.strokeWidth = line
        paint.strokeCap = Paint.Cap.ROUND
        paint.strokeJoin = Paint.Join.ROUND
        paint.style = if (chosen) Paint.Style.FILL else Paint.Style.STROKE
        when (type) {
            "option" -> {
                // L95, L97: a chosen option is drawn with its `selected` style, at once
                val s = piece.chosen
                if (!chosen || s == null) return
                val radius = if (s.pill) h / 2f else minOf(s.cornerRadius * unit, w / 2f, h / 2f)
                rect.set(0f, 0f, w, h)
                val stops = s.gradientStops
                if (stops != null) {
                    paint.shader = BlockView.gradient(s.gradientAngle, stops.map { it.argb }.toIntArray(), stops.map { it.at }.toFloatArray(), w, h)
                    paint.color = BlockView.INK
                } else {
                    paint.color = s.background
                }
                if (stops != null || s.background != 0) c.drawRoundRect(rect, radius, radius, paint)
                paint.shader = null
                if (s.borderWidth > 0f && s.borderColor != 0) {
                    val bw = s.borderWidth * unit
                    paint.style = Paint.Style.STROKE
                    paint.strokeWidth = bw
                    paint.color = s.borderColor
                    rect.inset(bw / 2f, bw / 2f)
                    val inner = maxOf(0f, radius - bw / 2f)
                    c.drawRoundRect(rect, inner, inner, paint)
                }
            }
            "mark" -> {
                // L91: a ring for a single choice, a square for several; filled, with a tick, when chosen
                rect.set(line, line, w - line, h - line)
                val corner = if (ask.kind == 0) m / 2f else m / 5f
                c.drawRoundRect(rect, corner, corner, paint)
                if (!chosen) return
                paint.color = on(colour)
                paint.style = Paint.Style.STROKE
                paint.strokeWidth = line * 1.2f
                path.reset()
                path.moveTo(w * 0.27f, h * 0.52f)
                path.lineTo(w * 0.43f, h * 0.68f)
                path.lineTo(w * 0.74f, h * 0.33f)
                c.drawPath(path, paint)
            }
            "star" -> {
                path.reset()
                for (k in 0 until 10) {
                    val angle = -Math.PI / 2 + k * Math.PI / 5
                    val far = m * if (k % 2 == 0) 0.38f else 0.16f
                    val x = cx + (Math.cos(angle) * far).toFloat()
                    val y = cy + m * 0.02f + (Math.sin(angle) * far).toFloat()
                    if (k == 0) path.moveTo(x, y) else path.lineTo(x, y)
                }
                path.close()
                paint.strokeWidth = line * 0.6f
                c.drawPath(path, paint)
            }
            else -> {
                // L95: of the faces only the chosen one is marked
                paint.strokeWidth = line * 0.6f
                c.drawCircle(cx, cy, m * 0.36f, paint)
                if (chosen) paint.color = on(colour)
                paint.style = Paint.Style.FILL
                c.drawCircle(cx - m * 0.13f, cy - m * 0.09f, m * 0.035f, paint)
                c.drawCircle(cx + m * 0.13f, cy - m * 0.09f, m * 0.035f, paint)
                // From the worst to the best: the mouth turns from down to up
                val turn = (piece.n - 2) / 2f
                val y = cy + m * 0.12f - turn * m * 0.04f
                paint.style = Paint.Style.STROKE
                path.reset()
                path.moveTo(cx - m * 0.15f, y)
                path.quadTo(cx, cy + m * 0.12f + turn * m * 0.16f, cx + m * 0.15f, y)
                c.drawPath(path, paint)
            }
        }
    }
}
