package com.clikgate.messages.internal.host

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.content.Context
import android.graphics.Rect
import android.view.MotionEvent
import android.view.VelocityTracker
import android.view.View
import android.view.ViewConfiguration
import android.view.accessibility.AccessibilityNodeInfo
import com.clikgate.messages.internal.layout.Dismiss
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.view.GuardedGroup
import com.clikgate.messages.internal.view.MessageScrollView
import com.clikgate.messages.internal.view.MessageShapeView
import kotlin.math.abs

/**
 * A bottom sheet, dialog or full-screen message as views: the dimmed background, the message in its place, and
 * the gestures that close it. It is a plain view group with no tie to a window, so the same class presents a
 * message on a phone (inside [OverlayHost]) and in the screenshot tests.
 *
 * - **Bottom sheet:** at the bottom, as wide as the message, at most [SHEET_MAX_HEIGHT] of the height; swipe it
 *   down to close (when the message allows it).
 * - **Dialog:** centred, with a margin all round.
 * - **Full-screen:** the message at the top, at the height its design gives it; the rest of the frame takes the
 *   message's own colour (a message without one colour of its own gets the dimmed screen around it, like a sheet).
 *
 * A message taller than its room scrolls. Touches never reach the screen underneath. A tap outside the message
 * closes it when the message allows.
 */
internal class OverlayFrameView(
    context: Context,
    private val format: MessageFormat,
    private val dismiss: Dismiss,
) : GuardedGroup(context) {

    /** Asked to close: "outside", "swipe" or "back". The host decides. */
    @JvmField
    var onDismissRequest: ((String) -> Unit)? = null

    /** The message is of an inline format, shown out of its place in a sheet ([OverlayRequest.outOfPlace]). */
    @JvmField
    var outOfPlace: Boolean = false

    private class Chrome(val view: View, val width: Int, val height: Int, val place: (Rect, Rect) -> Unit)

    private val scrim = MessageShapeView(context)
    private val fill = MessageShapeView(context)
    private var scroller: MessageScrollView? = null
    private var panel: View? = null
    private var contentWidth = 0
    private var contentHeight = 0
    private val chrome = ArrayList<Chrome>()
    private val insets = Rect()
    private val panelBox = Rect()
    private val scratch = Rect()
    private val slop = ViewConfiguration.get(context).scaledTouchSlop
    private val density = context.resources.displayMetrics.density

    // The gesture in progress
    private var downX = 0f
    private var downY = 0f
    private var dragging = false
    private var downInside = false
    private var velocity: VelocityTracker? = null

    /** On its way out ([leave] was called): it takes every touch and does nothing with it. */
    private var leaving = false

    init {
        scrim.setBackgroundColor(SCRIM)
        addView(scrim)
        addView(fill)
        // The frame takes the back key, and keeps touches and a pointer hovering over it off the screen underneath
        isFocusable = true
        isFocusableInTouchMode = true
        isClickable = true
        clipChildren = false
    }

    /**
     * The frame holds the focus and takes every touch, but it is not a control. A screen reader is offered the
     * message's own parts one by one (its heading, its text, its buttons, the close button), never the whole pop-up
     * as one thing without a name.
     */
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
     * The message: [content] is [widthPx] x [heightPx]. [fillColor] (0 for none, see [fillOf]) paints the strip
     * between a bottom sheet and the screen's edge, and the whole frame behind a full-screen message, in the
     * message's own colour.
     *
     * For a message out of its place: [headerPx] of room above the message for the sheet's own controls, and
     * [surface], the colour of the sheet behind the message and that room (0 for none).
     */
    fun setContent(
        content: View, widthPx: Int, heightPx: Int, fillColor: Int, headerPx: Int = 0, surface: Int = 0, columnPx: Int = widthPx, around: Int = fillColor,
    ) {
        panel?.let { removeView(it) }
        scroller = null
        // L76, L79: the format's column; a frame narrower than it is centred, the colour around it filling the rest
        contentWidth = maxOf(widthPx, columnPx)
        contentHeight = heightPx + headerPx
        val holder = MessageScrollView(context)
        holder.session = session
        holder.isVerticalScrollBarEnabled = false
        holder.overScrollMode = View.OVER_SCROLL_NEVER
        holder.clipChildren = false
        if (surface != 0) holder.setBackgroundColor(surface) else if (contentWidth > widthPx && around != 0) holder.setBackgroundColor(around)
        // The scroller's own kind of layout parameters: its margin is kept whatever the app targets
        val params = android.widget.FrameLayout.LayoutParams(widthPx, heightPx, android.view.Gravity.CENTER_HORIZONTAL)
        params.topMargin = headerPx
        holder.addView(content, params)
        scroller = holder
        panel = holder
        fill.setBackgroundColor(fillColor)
        fill.visibility = if (fillColor != 0 && format != MessageFormat.DIALOG) View.VISIBLE else View.GONE
        // A full-screen message in its own colour covers the screen itself: nothing is dimmed behind it
        scrim.setBackgroundColor(if (format == MessageFormat.FULL_SCREEN && fillColor != 0) 0 else SCRIM)
        addView(holder, 2)
        requestLayout()
    }

    /**
     * Something the format adds around the message (a close button, a sheet handle). [place] gets the message's
     * box and writes the box of this view.
     */
    fun addChrome(view: View, widthPx: Int, heightPx: Int, place: (Rect, Rect) -> Unit) {
        chrome.add(Chrome(view, widthPx, heightPx, place))
        addView(view)
    }

    /** The message's box inside the frame, after layout. */
    fun panelBounds(): Rect = Rect(panelBox)

    /** True when the message has the room it was designed for: all of it is in view without scrolling. */
    val fits: Boolean get() = panel.let { it != null && it.width >= contentWidth && it.height >= contentHeight }

    /** On its way out: there is nothing left to take a picture of. */
    val isLeaving: Boolean get() = leaving

    /**
     * The box of the message alone inside the frame: the message, what continues it (the strip under a sheet, a
     * full-screen message's own colour) and its controls. Not the dimmed screen around it.
     */
    fun messageBounds(): Rect {
        val box = Rect(panelBox)
        if (fill.visibility == View.VISIBLE) box.union(fill.left, fill.top, fill.right, fill.bottom)
        for (c in chrome) box.union(c.view.left, c.view.top, c.view.right, c.view.bottom)
        if (!box.intersect(0, 0, width, height)) box.setEmpty()
        return box
    }

    /**
     * Draws the message alone (what [messageBounds] covers) on [canvas], whose origin is the frame's own: each
     * part where the layout put it and fully opaque, also while the message is still coming in or is being
     * dragged. Never the dimmed layer, so nothing of the app's screen is in it.
     */
    fun drawMessage(canvas: android.graphics.Canvas) {
        if (fill.visibility == View.VISIBLE) drawPart(canvas, fill)
        panel?.let { drawPart(canvas, it) }
        for (c in chrome) drawPart(canvas, c.view)
    }

    private fun drawPart(canvas: android.graphics.Canvas, part: View) {
        if (part.visibility != View.VISIBLE || part.width <= 0 || part.height <= 0) return
        val count = canvas.save()
        // A view draws itself from its own corner, with what it has scrolled already taken off
        canvas.translate((part.left - part.scrollX).toFloat(), (part.top - part.scrollY).toFloat())
        part.draw(canvas)
        canvas.restoreToCount(count)
    }

    override fun measureGuarded(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = MeasureSpec.getSize(widthMeasureSpec)
        val h = MeasureSpec.getSize(heightMeasureSpec)
        scrim.measure(exactly(w), exactly(h))
        val room = roomHeight(h)
        val pw = minOf(contentWidth, w)
        val ph = minOf(contentHeight, room)
        panel?.measure(exactly(pw), exactly(ph))
        fill.measure(exactly(w), exactly(h))
        for (c in chrome) c.view.measure(exactly(c.width), exactly(c.height))
        setMeasuredDimension(w, h)
    }

    private fun exactly(size: Int) = MeasureSpec.makeMeasureSpec(maxOf(0, size), MeasureSpec.EXACTLY)

    private fun roomHeight(h: Int): Int {
        val safe = h - insets.top - insets.bottom
        return when (format) {
            MessageFormat.BOTTOM_SHEET -> (safe * SHEET_MAX_HEIGHT).toInt()
            MessageFormat.DIALOG -> safe - (2 * DIALOG_MARGIN_DP * density).toInt()
            else -> safe
        }.coerceAtLeast(0)
    }

    override fun layoutGuarded(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val w = right - left
        val h = bottom - top
        scrim.layout(0, 0, w, h)
        val p = panel
        if (p == null) {
            panelBox.setEmpty()
            return
        }
        val pw = p.measuredWidth
        val ph = p.measuredHeight
        val x = insets.left + (w - insets.left - insets.right - pw) / 2
        val y = when (format) {
            MessageFormat.BOTTOM_SHEET -> h - insets.bottom - ph
            MessageFormat.DIALOG -> insets.top + (h - insets.top - insets.bottom - ph) / 2
            else -> insets.top
        }
        panelBox.set(x, y, x + pw, y + ph)
        p.layout(x, y, x + pw, y + ph)
        when (format) {
            // The strip under a sheet, down to the screen's edge
            MessageFormat.BOTTOM_SHEET -> fill.layout(x, y + ph, x + pw, h)
            MessageFormat.FULL_SCREEN -> fill.layout(0, 0, w, h)
            else -> fill.layout(0, 0, 0, 0)
        }
        for (c in chrome) {
            scratch.setEmpty()
            c.place(panelBox, scratch)
            c.view.layout(scratch.left, scratch.top, scratch.left + c.width, scratch.top + c.height)
        }
    }

    /** Told when the frame's size changed (rotation, split screen, the keyboard). */
    @JvmField
    var onResized: ((Int, Int) -> Unit)? = null

    /** Told when the screen changed without being rebuilt (light or dark, the text size, the language). */
    @JvmField
    var onConfigured: (() -> Unit)? = null

    /** Told when the frame leaves its window (when the host takes it out, the host stops listening first). */
    @JvmField
    var onDetached: (() -> Unit)? = null

    override fun onConfigurationChanged(newConfig: android.content.res.Configuration) {
        super.onConfigurationChanged(newConfig)
        Guard.mainDo(GuardSite.VIEW_STATE, session) { onConfigured?.invoke() }
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        Guard.mainDo(GuardSite.VIEW_STATE, session) {
            if (oldw != 0 && oldh != 0 && (w != oldw || h != oldh)) onResized?.invoke(w, h)
        }
    }

    override fun onDetachedFromWindow() {
        Guard.mainDo(GuardSite.VIEW_STATE, session) { onDetached?.invoke() }
        super.onDetachedFromWindow()
    }

    // ------------------------------------------------------------------------------------------------ keys

    /** The back key (and the back gesture, where it arrives as a key) closes the message, in every format. */
    override fun dispatchKeyEvent(event: android.view.KeyEvent): Boolean {
        // A message that has ended takes no keys either
        if (session?.alive == false) return false
        return Guard.main(GuardSite.VIEW_TOUCH, session, false) {
            if (event.keyCode == android.view.KeyEvent.KEYCODE_BACK) {
                if (event.action == android.view.KeyEvent.ACTION_UP && !event.isCanceled) onDismissRequest?.invoke(REASON_BACK)
                true
            } else {
                super.dispatchKeyEvent(event)
            }
        }
    }

    // ------------------------------------------------------------------------------------------------ touch

    /** When the message came up (0 for one drawn again in place). */
    private var shownAt = 0L

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        // A touch that began as the message appeared was aimed at the screen underneath: it does nothing
        if (shownAt != 0L && event.downTime - shownAt < TAP_GUARD_MS) return true
        return super.dispatchTouchEvent(event)
    }

    override fun onInterceptTouchEvent(event: MotionEvent): Boolean {
        // A message that is leaving keeps touches off the screen underneath, and off itself
        if (leaving) return true
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                downX = event.x
                downY = event.y
                dragging = false
                downInside = panelBox.contains(event.x.toInt(), event.y.toInt() - (panel?.translationY?.toInt() ?: 0))
            }
            MotionEvent.ACTION_MOVE -> {
                val dy = event.y - downY
                // A downward drag on a sheet that is scrolled to its top moves the sheet, not its content
                if (canSwipe() && downInside && dy > slop && dy > abs(event.x - downX) && (scroller?.scrollY ?: 0) == 0) {
                    dragging = true
                    velocity = VelocityTracker.obtain()
                    return true
                }
            }
        }
        return false
    }

    private fun canSwipe(): Boolean = dismiss.swipe && format == MessageFormat.BOTTOM_SHEET

    override fun onTouchEvent(event: MotionEvent): Boolean {
        if (leaving) return true
        val p = panel
        when (event.actionMasked) {
            MotionEvent.ACTION_MOVE -> if (dragging && p != null) {
                velocity?.addMovement(event)
                p.translationY = maxOf(0f, event.y - downY)
                fill.translationY = p.translationY
            }
            MotionEvent.ACTION_UP -> {
                if (dragging && p != null) {
                    val v = velocity
                    v?.computeCurrentVelocity(1000)
                    val fast = (v?.yVelocity ?: 0f) > FLING_DP_PER_SECOND * density
                    if (fast || p.translationY > p.height * SWIPE_CLOSE_SHARE) {
                        onDismissRequest?.invoke(REASON_SWIPE)
                    } else {
                        p.animate().translationY(0f).setDuration(SETTLE_MS).start()
                        fill.animate().translationY(0f).setDuration(SETTLE_MS).start()
                    }
                } else if (!downInside && dismiss.tapOutside && abs(event.x - downX) < slop && abs(event.y - downY) < slop) {
                    onDismissRequest?.invoke(REASON_OUTSIDE)
                }
                endGesture()
            }
            MotionEvent.ACTION_CANCEL -> {
                if (dragging && p != null) {
                    p.translationY = 0f
                    fill.translationY = 0f
                }
                endGesture()
            }
        }
        // Always consumed: the screen underneath gets no touch while a message covers it
        return true
    }

    private fun endGesture() {
        dragging = false
        velocity?.recycle()
        velocity = null
    }

    // ------------------------------------------------------------------------------------------------ motion

    /** Brings the message in ([animated] false, or animations off on the phone: at once). */
    fun enter(animated: Boolean) {
        if (animated) shownAt = android.os.SystemClock.uptimeMillis()
        val p = panel ?: return
        if (!animated || !Motion.animationsOn(context)) return
        scrim.alpha = 0f
        scrim.animate().alpha(1f).setDuration(ENTER_MS).start()
        when (format) {
            MessageFormat.BOTTOM_SHEET -> {
                val from = (contentHeight + insets.bottom).toFloat()
                p.translationY = from
                fill.translationY = from
                p.animate().translationY(0f).setDuration(ENTER_MS).start()
                fill.animate().translationY(0f).setDuration(ENTER_MS).start()
            }
            else -> {
                p.alpha = 0f
                p.animate().alpha(1f).setDuration(ENTER_MS).start()
            }
        }
    }

    /**
     * Takes the message out, then runs [done] (at once without animations). From here on the frame takes no
     * gesture: a drag in progress is over, and the message leaves from where it is. [done] runs when the
     * animation ends however it ends, cut short included; whoever calls this must still not depend on it (an
     * animation on a screen that has stopped drawing never ends).
     */
    fun leave(animated: Boolean, done: () -> Unit) {
        if (leaving) return
        leaving = true
        endGesture()
        val p = panel
        if (p == null || !animated || !Motion.animationsOn(context)) return done()
        scrim.animate().alpha(0f).setDuration(LEAVE_MS).start()
        val out = p.animate().setDuration(LEAVE_MS)
        if (format == MessageFormat.BOTTOM_SHEET) {
            out.translationY((p.height + insets.bottom).toFloat())
            fill.animate().translationY((p.height + insets.bottom).toFloat()).setDuration(LEAVE_MS).start()
        } else {
            out.alpha(0f)
        }
        // A listener, not an end action: the platform drops an end action when its animation is cancelled
        var ended = false
        out.setListener(object : AnimatorListenerAdapter() {
            override fun onAnimationEnd(animation: Animator) {
                Guard.mainDo(GuardSite.ANIMATION, session) {
                    p.animate().setListener(null)
                    if (!ended) {
                        ended = true
                        done()
                    }
                }
            }
        }).start()
    }

    /** Stops any motion (the frame is being removed). */
    fun stopMotion() {
        scrim.animate().cancel()
        fill.animate().cancel()
        panel?.animate()?.cancel()
    }

    companion object {
        const val REASON_OUTSIDE = "outside"
        const val REASON_SWIPE = "swipe"
        const val REASON_BACK = "back"
        const val SHEET_MAX_HEIGHT = 0.9f
        const val DIALOG_MARGIN_DP = 24f
        const val DIALOG_MAX_WIDTH_DP = 480f
        const val SHEET_MAX_WIDTH_DP = 640f
        const val COLUMN_MAX_WIDTH_DP = 600f
        private const val SCRIM = 0x66000000
        private const val ENTER_MS = 220L
        private const val TAP_GUARD_MS = 300L
        const val LEAVE_MS = 160L
        private const val SETTLE_MS = 160L
        private const val SWIPE_CLOSE_SHARE = 0.33f
        private const val FLING_DP_PER_SECOND = 800f

        /**
         * L79: the colour drawn around [plan]'s frame: a slide's or part's own background, else the root's own
         * colour, else [orElse] (the theme's surface for a pop-up, none inline: 0). A gradient or a picture can't be
         * continued, so it takes [orElse] too, as the shared suite has it.
         */
        fun fillOf(plan: FramePlan, orElse: Int = 0): Int {
            if (plan.background != 0) return plan.background
            val root = plan.blocks.firstOrNull()?.style ?: return orElse
            return if (root.gradientStops == null && root.backgroundImage == null && root.background != 0) root.background else orElse
        }

        /**
         * L3, L76: the width a message of [format] gets on a frame [frameWidthPx] wide with [density] pixels per dp,
         * centred in it: a dialog at most 480 dp, a sheet at most 640 dp, a full-screen message's column at most 600
         * dp (its background still fills the screen).
         */
        fun availableWidth(format: MessageFormat, frameWidthPx: Int, density: Float): Int = when (format) {
            MessageFormat.DIALOG ->
                minOf(frameWidthPx - (2 * DIALOG_MARGIN_DP * density).toInt(), (DIALOG_MAX_WIDTH_DP * density).toInt())
            MessageFormat.BOTTOM_SHEET -> minOf(frameWidthPx, (SHEET_MAX_WIDTH_DP * density).toInt())
            MessageFormat.FULL_SCREEN -> minOf(frameWidthPx, (COLUMN_MAX_WIDTH_DP * density).toInt())
            else -> frameWidthPx
        }.coerceAtLeast(1)
    }
}
