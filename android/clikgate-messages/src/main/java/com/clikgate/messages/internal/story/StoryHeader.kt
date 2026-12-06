package com.clikgate.messages.internal.story

import android.content.Context
import android.graphics.Canvas
import android.graphics.LinearGradient
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Shader
import android.os.SystemClock
import android.text.TextUtils
import android.view.View
import com.clikgate.messages.R
import com.clikgate.messages.internal.blocks.Fonts
import com.clikgate.messages.internal.runtime.StoryChrome
import com.clikgate.messages.internal.runtime.StoryControls
import com.clikgate.messages.internal.runtime.StoryProgress
import com.clikgate.messages.internal.view.MessageShapeView

/** What a story's header says: the app's name, the story's label, and the direction to draw them in. */
internal class StoryTitle(@JvmField val app: String, @JvmField val label: String, @JvmField val rtl: Boolean)

/**
 * What a story shows over its parts: a bar for each part (the one that is up filling as its time goes), the app's
 * name and the story's label, a close button, and next and back buttons while parts don't move on by themselves.
 * Every control is at least 44 dp across, is named for screen readers, and sits inside the part's column.
 *
 * [title] is asked once, as the story goes up (main thread); null leaves the words out.
 */
internal class StoryHeader(private val title: (Story) -> StoryTitle?) : StoryChrome {
    override fun decorate(frame: StoryFrameView, story: Story, controls: StoryControls): StoryProgress? {
        val context = frame.context
        val d = context.resources.displayMetrics.density
        val words = title(story)
        val rtl = words?.rtl == true
        val header = Header(context, words)
        header.session = frame.session
        header.tag = "\$story_header"
        header.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
        val wide = Math.round(StoryHost.MAX_COLUMN_DP * d)
        val tall = Math.round(HEADER_DP * d)
        frame.addChrome(header, wide, tall) { column, out ->
            header.span = column.width()
            out.set(column.left, column.top, column.left + wide, column.top + tall)
        }
        val size = Math.round(BUTTON_DP * d)
        val close = button(context, frame, KIND_CLOSE, context.getString(R.string.clikgate_msg_close), "\$story_close") { controls.close() }
        frame.addChrome(close, size, size) { column, out ->
            val x = if (rtl) column.left else column.right - size
            val y = column.top + Math.round(BAR_TOP_DP * d + BAR_DP * d)
            out.set(x, y, x + size, y + size)
        }
        val next = button(context, frame, KIND_NEXT, context.getString(R.string.clikgate_msg_next), "\$story_next") { controls.next() }
        val back = button(context, frame, KIND_BACK, context.getString(R.string.clikgate_msg_previous), "\$story_back") { controls.previous() }
        for (b in arrayOf(next, back)) b.visibility = View.GONE
        frame.addChrome(next, size, size) { column, out ->
            val x = if (rtl) column.left else column.right - size
            val y = column.top + (column.height() - size) / 2
            out.set(x, y, x + size, y + size)
        }
        frame.addChrome(back, size, size) { column, out ->
            val x = if (rtl) column.right - size else column.left
            val y = column.top + (column.height() - size) / 2
            out.set(x, y, x + size, y + size)
        }
        return object : StoryProgress {
            override fun onPart(index: Int, count: Int, durationMs: Long, elapsedMs: Long, running: Boolean) {
                header.part(index, count, durationMs, elapsedMs, running)
            }

            override fun onAssist(on: Boolean) {
                val shown = if (on) View.VISIBLE else View.GONE
                next.visibility = shown
                back.visibility = shown
            }
        }
    }

    private fun button(context: Context, frame: StoryFrameView, kind: Int, name: String, tag: String, onTap: () -> Unit): Control {
        val view = Control(context, kind)
        view.session = frame.session
        view.tag = tag
        view.contentDescription = name
        view.isClickable = true
        view.isFocusable = true
        view.setOnClickListener { onTap() }
        return view
    }

    /** The bars, the app's name and the story's label, over a shade that keeps them readable on any part. */
    private class Header(context: Context, private val words: StoryTitle?) : MessageShapeView(context) {
        private val d = context.resources.displayMetrics.density
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private var index = 0
        private var count = 0
        private var durationMs = 1L
        private var elapsedMs = 0L
        private var running = false
        private var since = 0L
        private var shade: LinearGradient? = null

        /** The width of the part's column: the header draws in it alone. */
        var span = 0
            set(value) {
                if (field != value) shade = null
                field = value
                invalidate()
            }

        fun part(index: Int, count: Int, durationMs: Long, elapsedMs: Long, running: Boolean) {
            this.index = index
            this.count = count
            this.durationMs = maxOf(1L, durationMs)
            this.elapsedMs = elapsedMs
            this.running = running
            since = SystemClock.uptimeMillis()
            invalidate()
        }

        override fun onDraw(canvas: Canvas) {
            val w = (if (span > 0) span else width).toFloat()
            val h = height.toFloat()
            val top = shade ?: LinearGradient(0f, 0f, 0f, h, SHADE, 0, Shader.TileMode.CLAMP).also { shade = it }
            paint.shader = top
            canvas.drawRect(0f, 0f, w, h, paint)
            paint.shader = null
            if (count > 0) {
                val side = SIDE_DP * d
                val gap = GAP_DP * d
                val bar = BAR_DP * d
                val y = BAR_TOP_DP * d
                val each = (w - 2 * side - (count - 1) * gap) / count
                val now = if (running) elapsedMs + (SystemClock.uptimeMillis() - since) else elapsedMs
                val share = (now.toFloat() / durationMs).coerceIn(0f, 1f)
                val rtl = words?.rtl == true
                for (k in 0 until count) {
                    val x = if (rtl) w - side - (k + 1) * each - k * gap else side + k * (each + gap)
                    paint.color = TRACK
                    canvas.drawRoundRect(RectF(x, y, x + each, y + bar), bar / 2, bar / 2, paint)
                    val filled = when {
                        k < index -> 1f
                        k == index -> share
                        else -> 0f
                    }
                    if (filled > 0f) {
                        paint.color = FILL
                        val start = if (rtl) x + each * (1 - filled) else x
                        canvas.drawRoundRect(RectF(start, y, start + each * filled, y + bar), bar / 2, bar / 2, paint)
                    }
                }
                // While a part's time runs the bar moves on by itself, one frame at a time
                if (running && share < 1f) postInvalidateOnAnimation()
            }
            val text = words ?: return
            val size = 14f * d
            val strong = Fonts.paint(Fonts.picked(600), size, 14f, 0f)
            val light = Fonts.paint(Fonts.picked(400), size, 14f, 0f)
            strong.color = FILL
            light.color = LABEL
            val room = w - 2 * SIDE_DP * d - BUTTON_DP * d
            val baseline = (BAR_TOP_DP + BAR_DP) * d + BUTTON_DP * d / 2 - (strong.ascent() + strong.descent()) / 2
            val app = TextUtils.ellipsize(text.app, android.text.TextPaint(strong), room / 2, TextUtils.TruncateAt.END).toString()
            val appWidth = strong.measureText(app)
            val label = TextUtils.ellipsize(text.label, android.text.TextPaint(light), room - appWidth - GAP_DP * 2 * d, TextUtils.TruncateAt.END).toString()
            if (text.rtl) {
                var x = w - SIDE_DP * d - appWidth
                canvas.drawText(app, x, baseline, strong)
                x -= GAP_DP * 2 * d + light.measureText(label)
                canvas.drawText(label, x, baseline, light)
            } else {
                canvas.drawText(app, SIDE_DP * d, baseline, strong)
                canvas.drawText(label, SIDE_DP * d + appWidth + GAP_DP * 2 * d, baseline, light)
            }
        }
    }

    /** Close, next or back: a mark on a round shade, in a target at least 44 dp across. */
    private class Control(context: Context, private val kind: Int) : MessageShapeView(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)

        override fun getAccessibilityClassName(): CharSequence = "android.widget.Button"

        override fun onDraw(canvas: Canvas) {
            val d = resources.displayMetrics.density
            val cx = width / 2f
            val cy = height / 2f
            paint.style = Paint.Style.FILL
            paint.color = 0x66000000
            canvas.drawCircle(cx, cy, 16f * d, paint)
            paint.color = FILL
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = 2f * d
            paint.strokeCap = Paint.Cap.ROUND
            val r = 5f * d
            val rtl = layoutDirection == View.LAYOUT_DIRECTION_RTL
            when (kind) {
                KIND_CLOSE -> {
                    canvas.drawLine(cx - r, cy - r, cx + r, cy + r, paint)
                    canvas.drawLine(cx + r, cy - r, cx - r, cy + r, paint)
                }
                else -> {
                    // A chevron that points the way the button goes, mirrored for right-to-left
                    val forward = (kind == KIND_NEXT) != rtl
                    val tip = if (forward) cx + r / 2 else cx - r / 2
                    val tail = if (forward) cx - r / 2 else cx + r / 2
                    canvas.drawLine(tail, cy - r, tip, cy, paint)
                    canvas.drawLine(tip, cy, tail, cy + r, paint)
                }
            }
        }
    }

    companion object {
        /** A control's target: never under 44 dp. */
        const val BUTTON_DP = 48f
        const val HEADER_DP = 72f
        const val BAR_DP = 3f
        const val BAR_TOP_DP = 8f
        const val SIDE_DP = 8f
        const val GAP_DP = 4f
        private const val KIND_CLOSE = 0
        private const val KIND_NEXT = 1
        private const val KIND_BACK = 2
        private const val FILL = 0xFFFFFFFF.toInt()
        private const val TRACK = 0x66FFFFFF
        private const val LABEL = 0xCCFFFFFF.toInt()
        private const val SHADE = 0x59000000
    }
}
