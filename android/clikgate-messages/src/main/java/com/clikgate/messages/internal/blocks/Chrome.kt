package com.clikgate.messages.internal.blocks

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.os.Bundle
import android.view.MotionEvent
import android.view.View
import android.view.accessibility.AccessibilityNodeInfo
import com.clikgate.messages.R
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.layout.CarouselSettings
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.runtime.CarouselChrome
import com.clikgate.messages.internal.runtime.CarouselIndicator
import com.clikgate.messages.internal.runtime.MessagePictures
import com.clikgate.messages.internal.runtime.OverlayChrome
import com.clikgate.messages.internal.runtime.Prepared
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.view.MessageShapeView

/**
 * What the formats add around a message: a pop-up's close button and a sheet's handle, a carousel's indicator
 * (labelled for screen readers, with next and previous as accessibility actions), and the "Preview" mark on a
 * message shown from the dashboard. All are guarded shape views, and each stays within the size the preview
 * service allows for controls.
 */
internal object Chrome : OverlayChrome, CarouselChrome {
    /** The close button's view: the area a finger can hit. Its mark (32 dp across) is drawn in the middle. */
    const val CLOSE_DP = 48f
    const val HANDLE_W_DP = 36f
    const val HANDLE_H_DP = 16f
    const val INDICATOR_DP = 20f

    override fun decorate(frame: OverlayFrameView, prepared: Prepared, close: () -> Unit) {
        val context = frame.context
        val d = context.resources.displayMetrics.density
        val rtl = prepared.input.env.rtl
        val dark = prepared.input.env.dark
        if (prepared.plan.dismiss.closeButton) {
            val size = Math.round(CLOSE_DP * d)
            // The mark's middle is 26 dp from the panel's top and its end edge
            val inset = Math.round(2f * d)
            val view = Mark(context, KIND_CLOSE, dark)
            view.session = prepared.session
            view.tag = "\$close"
            view.contentDescription = context.getString(R.string.clikgate_msg_close)
            view.isClickable = true
            view.isFocusable = true
            view.setOnClickListener { close() }
            frame.addChrome(view, size, size) { panel, out ->
                val x = if (rtl) panel.left + inset else panel.right - size - inset
                out.set(x, panel.top + inset, x + size, panel.top + inset + size)
            }
        }
        if (prepared.input.format == MessageFormat.BOTTOM_SHEET && prepared.plan.dismiss.swipe) {
            val w = Math.round(HANDLE_W_DP * d)
            val h = Math.round(HANDLE_H_DP * d)
            val view = Mark(context, KIND_HANDLE, dark)
            view.session = prepared.session
            view.tag = "\$handle"
            view.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            frame.addChrome(view, w, h) { panel, out ->
                val x = panel.left + (panel.width() - w) / 2
                out.set(x, panel.top, x + w, panel.top + h)
            }
        }
    }

    override fun indicator(context: Context, slides: Int, settings: CarouselSettings, onSelect: (Int) -> Unit): CarouselIndicator? {
        if (settings.indicator == "none") return null
        return Indicator(context, settings, onSelect)
    }

    /** The id the preview renderer draws with: its pictures carry no "Preview" mark. */
    private const val RENDERER_ID = "iam_00000000000000000000000000"

    /**
     * True for a message shown on a paired phone from the dashboard's "Preview on my phone". Not while its picture
     * is taken for the dashboard: the mark is the phone's own label, not part of the message.
     */
    fun marked(ref: MessageRef): Boolean = ref.preview && ref.messageId != RENDERER_ID && !MessagePictures.taking

    /** The "Preview" mark in the top corner of a message shown from the dashboard. */
    fun previewMark(context: Context, canvas: Canvas, w: Float, rtl: Boolean) {
        val d = context.resources.displayMetrics.density
        val p = Fonts.paint(Fonts.picked(600), 11f * d, 11f, 0f)
        val text = context.getString(R.string.clikgate_msg_preview)
        val tw = p.measureText(text) + 12f * d
        val h = 20f * d
        val x = if (rtl) 6f * d else w - tw - 6f * d
        val box = RectF(x, 6f * d, x + tw, 6f * d + h)
        val fill = Paint(Paint.ANTI_ALIAS_FLAG)
        fill.color = 0xCC1A1A1A.toInt()
        canvas.drawRoundRect(box, h / 2f, h / 2f, fill)
        p.color = 0xFFFFFFFF.toInt()
        val fm = p.fontMetrics
        canvas.drawText(text, x + 6f * d, box.top + (h - (fm.descent - fm.ascent)) / 2f - fm.ascent, p)
    }

    private const val KIND_CLOSE = 0
    private const val KIND_HANDLE = 1

    /** A close button or a sheet handle. */
    private class Mark(context: Context, private val kind: Int, private val dark: Boolean) : MessageShapeView(context) {
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)

        override fun getAccessibilityClassName(): CharSequence = if (kind == KIND_CLOSE) "android.widget.Button" else "android.view.View"

        override fun onDraw(canvas: Canvas) {
            val d = resources.displayMetrics.density
            val w = width.toFloat()
            val h = height.toFloat()
            if (kind == KIND_HANDLE) {
                paint.color = if (dark) 0x66FFFFFF else 0x66000000
                val box = RectF((w - 32f * d) / 2f, 6f * d, (w + 32f * d) / 2f, 10f * d)
                canvas.drawRoundRect(box, 2f * d, 2f * d, paint)
                return
            }
            paint.style = Paint.Style.FILL
            paint.color = 0x66000000
            canvas.drawCircle(w / 2f, h / 2f, 16f * d, paint)
            paint.color = 0xFFFFFFFF.toInt()
            paint.style = Paint.Style.STROKE
            paint.strokeWidth = 2f * d
            paint.strokeCap = Paint.Cap.ROUND
            val r = 5f * d
            canvas.drawLine(w / 2f - r, h / 2f - r, w / 2f + r, h / 2f + r, paint)
            canvas.drawLine(w / 2f + r, h / 2f - r, w / 2f - r, h / 2f + r, paint)
        }
    }

    /**
     * Dots with the current one stretched into a pill, plain dots, or a "2 / 4" counter. A screen reader hears
     * "Slide 2 of 4" whenever the slide changes and can move with the next and previous actions.
     */
    class Indicator(context: Context, private val settings: CarouselSettings, private val onSelect: (Int) -> Unit) :
        MessageShapeView(context), CarouselIndicator {
        private val d = context.resources.displayMetrics.density
        private val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        private var index = 0
        private var count = 0
        override val view: View get() = this
        override val heightPx: Int = Math.round(INDICATOR_DP * d)

        init {
            tag = "\$indicator"
            isFocusable = true
            accessibilityLiveRegion = View.ACCESSIBILITY_LIVE_REGION_POLITE
        }

        override fun onPage(index: Int, count: Int) {
            this.index = index
            this.count = count
            contentDescription = context.getString(R.string.clikgate_msg_slide, index + 1, count)
            invalidate()
        }

        private fun select(to: Int): Boolean {
            if (count < 2) return false
            val next = if (settings.loop) (to + count) % count else to.coerceIn(0, count - 1)
            if (next == index) return false
            onSelect(next)
            return true
        }

        override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
            super.onInitializeAccessibilityNodeInfo(info)
            Guard.mainDo(GuardSite.VIEW_ACCESSIBILITY, session) {
                if (count > 1) {
                    info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_FORWARD)
                    info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_BACKWARD)
                }
            }
        }

        override fun performAccessibilityAction(action: Int, arguments: Bundle?): Boolean =
            Guard.main(GuardSite.VIEW_ACCESSIBILITY, session, false) {
                when (action) {
                    AccessibilityNodeInfo.ACTION_SCROLL_FORWARD -> select(index + 1)
                    AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD -> select(index - 1)
                    else -> super.performAccessibilityAction(action, arguments)
                }
            }

        override fun onTouchEvent(event: MotionEvent): Boolean = Guard.main(GuardSite.VIEW_TOUCH, session, false) {
            if (event.actionMasked == MotionEvent.ACTION_UP) tapNear(event.x)
            true
        }

        override fun tapNear(x: Float) {
            if (count < 2) return
            // A tap on the left half goes back, on the right half forward (mirrored for right-to-left)
            val forward = (x > width / 2f) != (layoutDirection == View.LAYOUT_DIRECTION_RTL)
            select(index + if (forward) 1 else -1)
        }

        /** The part of the view the indicator draws on (its dots or its counter), in its own pixels. */
        fun drawn(): RectF {
            val dot = 6f * d
            val total = if (settings.indicator == "counter") 48f * d else (count - 1) * (dot + 6f * d) + (if (settings.indicator == "pill") 16f * d else dot)
            return RectF((width - total) / 2f, 0f, (width + total) / 2f, height.toFloat())
        }

        override fun onDraw(canvas: Canvas) {
            if (count < 2) return
            val cy = height / 2f
            // Near-black on a light screen, near-white on a dark one: the appearance the slides were planned with
            val ink = if ((parent as? CarouselView)?.dark == true) 0xF2F2F2 else 0x1A1A1A
            val dark = ink or 0xFF000000.toInt()
            val light = ink or 0x59000000
            if (settings.indicator == "counter") {
                val p = Fonts.paint(Fonts.picked(600), 12f * d, 12f, 0f)
                p.color = dark
                val text = (index + 1).toString() + " / " + count
                val fm = p.fontMetrics
                canvas.drawText(text, (width - p.measureText(text)) / 2f, cy - (fm.ascent + fm.descent) / 2f, p)
                return
            }
            val dot = 6f * d
            val gap = 6f * d
            val pill = if (settings.indicator == "pill") 16f * d else dot
            val total = (count - 1) * (dot + gap) + pill
            var x = (width - total) / 2f
            val rtl = layoutDirection == View.LAYOUT_DIRECTION_RTL
            for (k in 0 until count) {
                val i = if (rtl) count - 1 - k else k
                val w = if (i == index) pill else dot
                paint.color = if (i == index) dark else light
                canvas.drawRoundRect(RectF(x, cy - dot / 2f, x + w, cy + dot / 2f), dot / 2f, dot / 2f, paint)
                x += w + gap
            }
        }
    }
}
