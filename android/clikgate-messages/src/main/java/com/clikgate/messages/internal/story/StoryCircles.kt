package com.clikgate.messages.internal.story

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapShader
import android.graphics.Canvas
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.Shader
import android.text.TextPaint
import android.text.TextUtils
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import com.clikgate.messages.R
import com.clikgate.messages.internal.blocks.Fonts
import com.clikgate.messages.internal.image.MessageImages
import com.clikgate.messages.internal.layout.ImageSource
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.view.GuardedGroup
import com.clikgate.messages.internal.view.MessageShapeView

/** One story's circle: its label in the app's language, its picture (null: the label's first letter), seen or not. */
internal class StoryCircle(
    @JvmField val ref: MessageRef,
    @JvmField val label: String,
    @JvmField val image: ImageSource?,
    @JvmField val seen: Boolean,
)

/**
 * The stories of a place, as its row of circles shows them (unseen first, then by priority). [open] opens the
 * story at an index of [circles], with the rest of the row to move through. [accent] rings an unseen story.
 */
internal class StoryRow(
    @JvmField val circles: List<StoryCircle>,
    @JvmField val accent: Int,
    @JvmField val rtl: Boolean,
    @JvmField val open: (Int) -> Unit,
) {
    /** What decides how the row looks: the same key, the same row. */
    val key: String get() = circles.joinToString("|") { it.ref.key + ":" + it.seen + ":" + it.label + ":" + (it.image?.sha256 ?: "") } + "~$accent~$rtl"

    companion object {
        /** A place shows at most this many stories. */
        const val MAX = 8
    }
}

/**
 * A place's row of story circles: up to [StoryRow.MAX], sliding sideways when they don't all fit. A ring in the
 * theme's colour marks a story not seen yet, a grey one a story seen. Each circle is a button for screen readers
 * ("Story: Offers, not seen"), at least 44 dp across, with its label under it. Showing the row is not a view of
 * any story: only opening one is.
 *
 * Pictures are decoded off the main thread at the circle's size, counted against the module's image memory, and
 * given back with [session]. Main thread.
 */
internal class StoryCirclesView(context: Context, private val row: StoryRow, session: MessageSession) : GuardedGroup(context) {
    private val d = context.resources.displayMetrics.density
    private val scale = RenderEnvironment.textScale(context, 2f).toFloat()
    private val cell = Math.round(CELL_DP * d)
    private val gap = Math.round(GAP_DP * d)
    private val side = Math.round(SIDE_DP * d)
    private val ring = Math.round(RING_DP * d)
    private val labelSize = LABEL_SP * d * scale
    private val tall = side / 2 + ring + Math.round(LABEL_GAP_DP * d) + Math.round(labelSize * 1.4f) + side / 2
    private val slop = ViewConfiguration.get(context).scaledTouchSlop
    private var downX = 0f
    private var lastX = 0f
    private var dragging = false
    private val content: Int get() = 2 * side + row.circles.size * cell + (row.circles.size - 1).coerceAtLeast(0) * gap

    init {
        this.session = session
        layoutDirection = if (row.rtl) View.LAYOUT_DIRECTION_RTL else View.LAYOUT_DIRECTION_LTR
        for ((i, circle) in row.circles.withIndex()) {
            val view = Circle(context, circle, row.accent, labelSize, ring)
            view.session = session
            view.tag = "\$story_circle"
            view.contentDescription = context.getString(if (circle.seen) R.string.clikgate_msg_story_seen else R.string.clikgate_msg_story_new, circle.label)
            view.isClickable = true
            view.isFocusable = true
            view.setOnClickListener { row.open(i) }
            addView(view)
            circle.image?.let { load(view, it, session) }
        }
    }

    /** Decodes [image] for [view] on a work thread; nothing when the memory has no room (the letter stays). */
    private fun load(view: Circle, image: ImageSource, session: MessageSession) {
        val size = ring
        MessageThreads.onWork({}) {
            val bitmap = Guard.run(GuardSite.CALLBACK, session, null) {
                if (!session.alive) null else MessageImages(session, MessagesRuntime.memory).load(image.file, image.sha256, size, size, true, null)
            } ?: return@onWork
            MessageThreads.onMain {
                if (session.alive) {
                    view.picture = bitmap
                    view.invalidate()
                }
            }
        }
    }

    override fun measureGuarded(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = MeasureSpec.getSize(widthMeasureSpec).let { if (MeasureSpec.getMode(widthMeasureSpec) == MeasureSpec.UNSPECIFIED) content else it }
        for (i in 0 until childCount) getChildAt(i).measure(exactly(cell), exactly(tall))
        setMeasuredDimension(w, tall)
        scrollX = scrollX.coerceIn(minScroll(), maxScroll())
    }

    private fun exactly(size: Int) = MeasureSpec.makeMeasureSpec(size, MeasureSpec.EXACTLY)

    override fun layoutGuarded(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val w = right - left
        for (i in 0 until childCount) {
            val start = side + i * (cell + gap)
            // Right to left: the first circle at the right edge, the row going left
            val x = if (row.rtl) w - start - cell else start
            getChildAt(i).layout(x, 0, x + cell, tall)
        }
    }

    /** Right to left the row runs from the right edge, so it slides to the left (negative scroll). */
    private fun minScroll(): Int = if (row.rtl) -(content - width).coerceAtLeast(0) else 0
    private fun maxScroll(): Int = if (row.rtl) 0 else (content - width).coerceAtLeast(0)

    override fun onInterceptTouchEvent(event: MotionEvent): Boolean = Guard.main(GuardSite.VIEW_TOUCH, session, false) {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                downX = event.x
                lastX = event.x
                dragging = false
            }
            MotionEvent.ACTION_MOVE -> if (!dragging && Math.abs(event.x - downX) > slop && content > width) {
                dragging = true
                lastX = event.x
                parent?.requestDisallowInterceptTouchEvent(true)
            }
        }
        dragging
    }

    override fun onTouchEvent(event: MotionEvent): Boolean = Guard.main(GuardSite.VIEW_TOUCH, session, false) {
        when (event.actionMasked) {
            MotionEvent.ACTION_MOVE -> {
                scrollX = (scrollX + (lastX - event.x).toInt()).coerceIn(minScroll(), maxScroll())
                lastX = event.x
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> dragging = false
        }
        true
    }

    /** A screen reader moving to a circle that is out of view slides the row to it. */
    override fun requestChildRectangleOnScreen(child: View, rectangle: Rect, immediate: Boolean): Boolean {
        return Guard.main(GuardSite.VIEW_TOUCH, session, false) { slideTo(child, rectangle) }
    }

    private fun slideTo(child: View, rectangle: Rect): Boolean {
        val left = child.left + rectangle.left - scrollX
        val right = child.left + rectangle.right - scrollX
        val by = when {
            left < 0 -> left - side
            right > width -> right - width + side
            else -> 0
        }
        if (by == 0) return false
        scrollX = (scrollX + by).coerceIn(minScroll(), maxScroll())
        return true
    }

    override fun getAccessibilityClassName(): CharSequence = "android.widget.HorizontalScrollView"

    /** One circle: the ring, the picture or the label's first letter, and the label under it. */
    private class Circle(
        context: Context, private val circle: StoryCircle, private val accent: Int, private val labelSize: Float, private val ring: Int,
    ) : MessageShapeView(context) {
        private val d = context.resources.displayMetrics.density
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private val matrix = Matrix()
        var picture: Bitmap? = null

        override fun getAccessibilityClassName(): CharSequence = "android.widget.Button"

        init {
            onPress = { pressed -> alpha = if (pressed) 0.6f else 1f }
        }

        override fun onDraw(canvas: Canvas) {
            val cx = width / 2f
            val top = (StoryCirclesView.SIDE_DP / 2) * d
            val r = ring / 2f
            val cy = top + r
            paint.shader = null
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = RING_WIDTH_DP * d
            paint.color = if (circle.seen) SEEN else accent
            canvas.drawCircle(cx, cy, r - paint.strokeWidth / 2, paint)
            paint.style = Paint.Style.FILL
            val inner = r - (RING_WIDTH_DP + RING_GAP_DP) * d
            val bitmap = picture?.takeIf { !it.isRecycled }
            if (bitmap != null) {
                val shader = BitmapShader(bitmap, Shader.TileMode.CLAMP, Shader.TileMode.CLAMP)
                // Cover the circle, centred
                val s = maxOf(2 * inner / bitmap.width, 2 * inner / bitmap.height)
                matrix.setScale(s, s)
                matrix.postTranslate(cx - bitmap.width * s / 2, cy - bitmap.height * s / 2)
                shader.setLocalMatrix(matrix)
                paint.shader = shader
                canvas.drawCircle(cx, cy, inner, paint)
                paint.shader = null
            } else {
                paint.color = accent
                canvas.drawCircle(cx, cy, inner, paint)
                val letter = circle.label.trim().let { if (it.isEmpty()) "" else it.substring(0, it.offsetByCodePoints(0, 1)) }
                if (letter.isNotEmpty()) {
                    val p = Fonts.paint(Fonts.picked(700), inner, inner / d, 0f)
                    p.color = LETTER
                    canvas.drawText(letter, cx - p.measureText(letter) / 2, cy - (p.ascent() + p.descent()) / 2, p)
                }
            }
            val text = Fonts.paint(Fonts.picked(if (circle.seen) 400 else 600), labelSize, labelSize / d, 0f)
            text.color = if (circle.seen) LABEL_SEEN else LABEL
            val shown = TextUtils.ellipsize(circle.label, TextPaint(text), width - 4 * d, TextUtils.TruncateAt.END).toString()
            canvas.drawText(shown, cx - text.measureText(shown) / 2, cy + r + LABEL_GAP_DP * d - text.ascent(), text)
        }
    }

    companion object {
        /** A circle's cell, at least 44 dp across, and its picture's ring. */
        const val CELL_DP = 76f
        const val RING_DP = 68f
        const val GAP_DP = 4f
        const val SIDE_DP = 12f
        const val LABEL_SP = 12f
        const val LABEL_GAP_DP = 4f
        const val RING_WIDTH_DP = 2.5f
        const val RING_GAP_DP = 2f
        private const val SEEN = 0xFFBDBDBD.toInt()
        private const val LETTER = 0xFFFFFFFF.toInt()
        private const val LABEL = 0xFF1A1A1A.toInt()
        private const val LABEL_SEEN = 0xFF6B6B6B.toInt()
    }
}
