package com.clikgate.messages.internal.story

import android.content.Context
import android.graphics.Rect
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.accessibility.AccessibilityNodeInfo
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.view.GuardedGroup
import com.clikgate.messages.internal.view.MessageScrollView
import com.clikgate.messages.internal.view.MessageShapeView
import com.clikgate.messages.internal.view.MessageSurfaceView

/**
 * A story as views: one frame that covers the screen for as long as the story is up, and the part that is showing
 * inside it. Parts are swapped inside the frame, so a finger that is down, the header and a screen reader's place
 * all stay through a change of part.
 *
 * - **The part** sits in a column in the middle of the safe area, as wide as it was planned for (the host plans it
 *   for at most [StoryHost.MAX_COLUMN_DP]), from the top. The frame around it takes the part's own colour, or
 *   black. A part taller than the room it has scrolls; it is never scaled down or cut.
 * - **Touches** never reach the screen underneath. What a touch means is decided by [StoryGestures]; a touch on a
 *   button of the part is the button's.
 * - **Back** (the key, or the gesture where it arrives as one) asks to close.
 *
 * It is a plain view group with no tie to a window, like a pop-up's frame.
 */
internal class StoryFrameView(context: Context, out: StoryGestures.Out) : GuardedGroup(context) {
    private class Chrome(val view: View, val width: Int, val height: Int, val place: (Rect, Rect) -> Unit)

    private val backdrop = MessageShapeView(context)
    private var scroller: MessageScrollView? = null
    private var contentWidth = 0
    private var contentHeight = 0
    private val chrome = ArrayList<Chrome>()
    private val insets = Rect()
    private val column = Rect()
    private val scratch = Rect()

    /** The part that is showing. */
    var part: MessageSurfaceView? = null
        private set

    private val gestures = StoryGestures(
        ViewConfiguration.get(context).scaledTouchSlop.toFloat(),
        context.resources.displayMetrics.density,
        { task, delay -> MessageThreads.postMain(task, delay) },
        { task -> MessageThreads.cancelMain(task) },
        out,
    )

    /** Asked to close by the back key. The host decides. */
    @JvmField var onBack: (() -> Unit)? = null
    /** The frame's size changed (rotation, split screen, a window resized). */
    @JvmField var onResized: ((Int, Int) -> Unit)? = null
    /** The screen changed without being rebuilt (light or dark, the text size, the language). */
    @JvmField var onConfigured: (() -> Unit)? = null
    /** The frame left its window (when the host takes it out, the host stops listening first). */
    @JvmField var onDetached: (() -> Unit)? = null
    /** The frame's window got or lost the focus (a call, the notification shade, another window). */
    @JvmField var onFocus: ((Boolean) -> Unit)? = null

    init {
        backdrop.setBackgroundColor(BLACK)
        addView(backdrop)
        // The frame takes the back key, and keeps touches and a pointer hovering over it off the screen underneath
        isFocusable = true
        isFocusableInTouchMode = true
        isClickable = true
    }

    /** The frame holds the focus and takes every touch, but it is not a control: its parts are read one by one. */
    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        Guard.mainDo(GuardSite.VIEW_ACCESSIBILITY, session) {
            super.onInitializeAccessibilityNodeInfo(info)
            info.isFocusable = false
            info.isClickable = false
            info.removeAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_FOCUS)
            info.removeAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_CLICK)
        }
    }

    /** The parts of the frame under system bars and the keyboard (pixels). */
    fun setInsets(left: Int, top: Int, right: Int, bottom: Int) {
        if (insets.left == left && insets.top == top && insets.right == right && insets.bottom == bottom) return
        insets.set(left, top, right, bottom)
        requestLayout()
    }

    /**
     * Shows [surface], a part [widthPx] by [heightPx], in place of the part that was showing. [fillColor] is the
     * part's own colour (0 for none): the frame around the part takes it.
     */
    fun setPart(surface: MessageSurfaceView, widthPx: Int, heightPx: Int, fillColor: Int) {
        scroller?.let { removeView(it) }
        contentWidth = widthPx
        contentHeight = heightPx
        val holder = MessageScrollView(context)
        holder.session = surface.session
        holder.isVerticalScrollBarEnabled = false
        holder.overScrollMode = View.OVER_SCROLL_NEVER
        holder.addView(surface, android.widget.FrameLayout.LayoutParams(widthPx, heightPx))
        scroller = holder
        part = surface
        backdrop.setBackgroundColor(if (fillColor != 0) fillColor else BLACK)
        // Over the backdrop, under the story's own controls
        addView(holder, 1)
        requestLayout()
    }

    /**
     * Something the story shows over its parts (the progress bars, the header, next and back). [place] gets the
     * column the part sits in, over the whole height of the safe area, and writes the box of this view.
     */
    fun addChrome(view: View, widthPx: Int, heightPx: Int, place: (Rect, Rect) -> Unit) {
        chrome.add(Chrome(view, widthPx, heightPx, place))
        addView(view)
    }

    /** The column the part sits in, after layout. */
    fun columnBounds(): Rect = Rect(column)

    /** True when the part has the room it was designed for: all of it is in view without scrolling. */
    val fits: Boolean get() = scroller.let { it != null && it.width >= contentWidth && it.height >= contentHeight }

    /** Moves the whole story down with the finger that pulls it ([dy] pixels; 0 puts it back). */
    fun pulled(dy: Float) {
        translationY = dy
        alpha = if (dy <= 0f || height <= 0) 1f else 1f - minOf(0.5f, dy / height)
    }

    override fun measureGuarded(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = MeasureSpec.getSize(widthMeasureSpec)
        val h = MeasureSpec.getSize(heightMeasureSpec)
        backdrop.measure(exactly(w), exactly(h))
        val roomW = w - insets.left - insets.right
        val roomH = h - insets.top - insets.bottom
        scroller?.measure(exactly(minOf(contentWidth, roomW)), exactly(minOf(contentHeight, roomH)))
        for (c in chrome) c.view.measure(exactly(c.width), exactly(c.height))
        setMeasuredDimension(w, h)
    }

    private fun exactly(size: Int) = MeasureSpec.makeMeasureSpec(maxOf(0, size), MeasureSpec.EXACTLY)

    override fun layoutGuarded(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val w = right - left
        val h = bottom - top
        backdrop.layout(0, 0, w, h)
        val p = scroller
        val pw = p?.measuredWidth ?: minOf(contentWidth, w - insets.left - insets.right)
        val x = insets.left + (w - insets.left - insets.right - pw) / 2
        column.set(x, insets.top, x + pw, h - insets.bottom)
        p?.layout(x, insets.top, x + pw, insets.top + p.measuredHeight)
        for (c in chrome) {
            scratch.setEmpty()
            c.place(column, scratch)
            c.view.layout(scratch.left, scratch.top, scratch.left + c.width, scratch.top + c.height)
        }
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        Guard.mainDo(GuardSite.VIEW_STATE, session) {
            if (oldw != 0 && oldh != 0 && (w != oldw || h != oldh)) onResized?.invoke(w, h)
        }
    }

    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        Guard.mainDo(GuardSite.VIEW_STATE, session) { onConfigured?.invoke() }
    }

    override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
        super.onWindowFocusChanged(hasWindowFocus)
        Guard.mainDo(GuardSite.VIEW_STATE, session) { onFocus?.invoke(hasWindowFocus) }
    }

    override fun onDetachedFromWindow() {
        Guard.mainDo(GuardSite.VIEW_STATE, session) {
            gestures.cancel()
            onDetached?.invoke()
        }
        super.onDetachedFromWindow()
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        // A story that has ended takes no keys either
        if (session?.alive == false) return false
        return Guard.main(GuardSite.VIEW_TOUCH, session, false) {
            if (event.keyCode == KeyEvent.KEYCODE_BACK) {
                if (event.action == KeyEvent.ACTION_UP && !event.isCanceled) onBack?.invoke()
                true
            } else {
                super.dispatchKeyEvent(event)
            }
        }
    }

    // Every touch passes here: first while a view inside has it, then, once the story takes it over or when
    // nothing inside wanted it, as the frame's own
    override fun onInterceptTouchEvent(event: MotionEvent): Boolean = feed(event)

    override fun onTouchEvent(event: MotionEvent): Boolean {
        feed(event)
        // Always consumed: the screen underneath gets no touch while a story covers it
        return true
    }

    private fun feed(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                gestures.width = width
                gestures.height = height
                gestures.rtl = layoutDirection == LAYOUT_DIRECTION_RTL
                gestures.down(event.x, event.y, event.eventTime, onControl(event.x, event.y))
            }
            MotionEvent.ACTION_MOVE -> return gestures.move(event.x, event.y, (scroller?.scrollY ?: 0) == 0)
            MotionEvent.ACTION_UP -> gestures.up(event.x, event.y, event.eventTime)
            MotionEvent.ACTION_CANCEL -> gestures.cancel()
        }
        return false
    }

    /** True when ([x], [y]) is on one of the story's own controls or on something of the part that takes taps. */
    private fun onControl(x: Float, y: Float): Boolean {
        for (c in chrome) {
            val v = c.view
            if (v.isClickable && v.visibility == VISIBLE && x >= v.left && x < v.right && y >= v.top && y < v.bottom) return true
        }
        val holder = scroller ?: return false
        val surface = part ?: return false
        if (x < holder.left || x >= holder.right || y < holder.top || y >= holder.bottom) return false
        return surface.takesTap(x - holder.left + holder.scrollX - surface.left, y - holder.top + holder.scrollY - surface.top)
    }

    private companion object {
        const val BLACK = 0xFF000000.toInt()
    }
}
