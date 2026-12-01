package com.clikgate.messages.internal.blocks

import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF

/**
 * The fixed icon set, drawn as vectors on a 24 x 24 grid scaled to the icon's box: the same few strokes as the
 * dashboard's preview draws. Each icon is a list of shapes: `op, count, numbers…` where op is 0 a line through points,
 * 1 a closed outline, 2 a filled outline, 3 a rounded rectangle, 4 a filled one, 5 an ellipse, 7 a dot.
 */
internal object Icons {
    private fun shapes(name: String?): FloatArray = when (name) {
        "arrow_right" -> floatArrayOf(0f, 4f, 4f, 12f, 19f, 12f, 0f, 6f, 13f, 6f, 19f, 12f, 13f, 18f)
        "bell" -> floatArrayOf(0f, 16f, 6f, 17f, 6f, 11f, 8f, 6f, 12f, 4f, 16f, 6f, 18f, 11f, 18f, 17f, 6f, 17f, 0f, 4f, 10f, 20f, 14f, 20f)
        "calendar" -> floatArrayOf(3f, 4f, 4f, 6f, 20f, 20f, 0f, 4f, 4f, 10f, 20f, 10f, 0f, 4f, 8f, 3f, 8f, 7f)
        "check" -> floatArrayOf(0f, 6f, 5f, 12f, 10f, 17f, 19f, 7f)
        "clock" -> floatArrayOf(5f, 4f, 3f, 3f, 21f, 21f, 0f, 6f, 12f, 7f, 12f, 12f, 16f, 14f)
        "close" -> floatArrayOf(0f, 4f, 6f, 6f, 18f, 18f, 0f, 4f, 18f, 6f, 6f, 18f)
        "gift" -> floatArrayOf(3f, 4f, 4f, 10f, 20f, 20f, 3f, 4f, 3f, 7f, 21f, 10f, 0f, 4f, 12f, 7f, 12f, 20f)
        "heart" -> floatArrayOf(2f, 20f, 12f, 20f, 4f, 12f, 4f, 8f, 7f, 5f, 10f, 5f, 12f, 8f, 14f, 5f, 17f, 5f, 20f, 8f, 20f, 12f)
        "info" -> floatArrayOf(5f, 4f, 3f, 3f, 21f, 21f, 0f, 4f, 12f, 11f, 12f, 17f, 7f, 2f, 12f, 7.5f)
        "lock" -> floatArrayOf(4f, 4f, 5f, 11f, 19f, 20f, 0f, 10f, 8f, 11f, 8f, 7f, 12f, 4f, 16f, 7f, 16f, 11f)
        "megaphone" -> floatArrayOf(2f, 8f, 4f, 10f, 14f, 5f, 14f, 19f, 4f, 14f, 0f, 4f, 17f, 9f, 20f, 7f)
        "phone" -> floatArrayOf(3f, 4f, 7f, 3f, 17f, 21f, 0f, 4f, 11f, 18f, 13f, 18f)
        "shield" -> floatArrayOf(1f, 12f, 12f, 3f, 19f, 6f, 19f, 12f, 12f, 21f, 5f, 12f, 5f, 6f)
        "shopping_bag" -> floatArrayOf(3f, 4f, 5f, 8f, 19f, 20f, 0f, 10f, 9f, 8f, 9f, 6f, 12f, 4f, 15f, 6f, 15f, 8f)
        "star" -> floatArrayOf(2f, 20f, 12f, 3f, 14.6f, 9f, 21f, 9.3f, 16f, 13.4f, 17.6f, 20f, 12f, 16.4f, 6.4f, 20f, 8f, 13.4f, 3f, 9.3f, 9.4f, 9f)
        "tag" -> floatArrayOf(1f, 10f, 3f, 12f, 12f, 3f, 21f, 3f, 21f, 12f, 12f, 21f, 7f, 2f, 16.5f, 7.5f)
        "ticket" -> floatArrayOf(3f, 4f, 3f, 7f, 21f, 17f, 0f, 4f, 14f, 7f, 14f, 17f)
        "trophy" -> floatArrayOf(2f, 10f, 7f, 4f, 17f, 4f, 16f, 11f, 12f, 14f, 8f, 11f, 0f, 8f, 12f, 14f, 12f, 18f, 8f, 20f, 16f, 20f)
        "user" -> floatArrayOf(5f, 4f, 8f, 4f, 16f, 12f, 0f, 10f, 4f, 21f, 6f, 16f, 12f, 14f, 18f, 16f, 20f, 21f)
        "users" -> floatArrayOf(5f, 4f, 4f, 5f, 11f, 12f, 5f, 4f, 13f, 5f, 20f, 12f, 0f, 10f, 2f, 20f, 7f, 15f, 12f, 18f, 17f, 15f, 22f, 20f)
        "wallet" -> floatArrayOf(3f, 4f, 3f, 6f, 21f, 19f, 4f, 4f, 14f, 10f, 21f, 15f)
        "warning" -> floatArrayOf(1f, 6f, 12f, 3f, 22f, 20f, 2f, 20f, 0f, 4f, 12f, 9f, 12f, 14f, 7f, 2f, 12f, 17f)
        else -> floatArrayOf(6f, 4f, 5f, 5f, 19f, 19f)
    }

    /** Draws icon [name] centred in a [w] x [h] box in [color]. */
    fun draw(canvas: Canvas, name: String?, w: Float, h: Float, color: Int, paint: Paint) {
        val unit = minOf(w, h) / 24f
        val left = (w - 24f * unit) / 2f
        val top = (h - 24f * unit) / 2f
        paint.shader = null
        paint.color = color
        paint.strokeWidth = maxOf(1f, Math.round(2f * unit).toFloat())
        paint.strokeJoin = Paint.Join.ROUND
        paint.strokeCap = Paint.Cap.ROUND
        val s = shapes(name)
        val path = Path()
        val r = RectF()
        var i = 0
        while (i < s.size) {
            val op = s[i].toInt()
            val n = s[i + 1].toInt()
            val at = i + 2
            fun x(k: Int) = left + s[at + k] * unit
            fun y(k: Int) = top + s[at + k + 1] * unit
            when (op) {
                0, 1, 2 -> {
                    path.reset()
                    path.moveTo(x(0), y(0))
                    var k = 2
                    while (k < n) {
                        path.lineTo(x(k), y(k))
                        k += 2
                    }
                    if (op != 0) path.close()
                    stroke(canvas, path, paint, op == 2)
                }
                3, 4 -> {
                    r.set(x(0), y(0), x(2), y(2))
                    path.reset()
                    path.addRoundRect(r, 2f * unit, 2f * unit, Path.Direction.CW)
                    stroke(canvas, path, paint, op == 4)
                }
                5, 6 -> {
                    r.set(x(0), y(0), x(2), y(2))
                    path.reset()
                    path.addOval(r, Path.Direction.CW)
                    stroke(canvas, path, paint, op == 6)
                }
                else -> {
                    paint.style = Paint.Style.FILL
                    canvas.drawCircle(x(0), y(0), 1.3f * unit, paint)
                }
            }
            i = at + n
        }
        paint.style = Paint.Style.FILL
    }

    private fun stroke(canvas: Canvas, path: Path, paint: Paint, filled: Boolean) {
        if (filled) {
            paint.style = Paint.Style.FILL
            canvas.drawPath(path, paint)
        }
        paint.style = Paint.Style.STROKE
        canvas.drawPath(path, paint)
    }
}
