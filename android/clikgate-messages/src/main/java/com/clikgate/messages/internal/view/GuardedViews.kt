package com.clikgate.messages.internal.view

import android.content.Context
import android.graphics.Canvas
import android.graphics.drawable.BitmapDrawable
import android.os.Build
import android.util.TypedValue
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.ImageView
import android.widget.TextView
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageSession

/*
 * The only view classes a message is built from. The system calls a view's measure, layout, draw, touch and
 * accessibility methods directly, sometimes without going through the view's parent, so each of these guards its
 * own: an error there ends the message, never the app. A view whose session has ended draws nothing.
 *
 * Block components must build their views from these classes (or subclasses of them), never from plain platform
 * views: a plain TextView or ImageView that threw while drawing would take the app down.
 */

/** Restores [canvas] after a draw that may have failed half-way. */
private fun restore(canvas: Canvas, count: Int) {
    try {
        canvas.restoreToCount(count)
    } catch (_: Throwable) {
    }
}

/** Text. */
internal open class MessageTextView(context: Context) : TextView(context) {
    /**
     * Message text is sized by the layout engine, in pixels, already multiplied by the capped text scale. It is
     * never sized in sp: the system would scale it a second time (and not evenly, from Android 14).
     */
    final override fun setTextSize(size: Float) = super.setTextSize(TypedValue.COMPLEX_UNIT_PX, size)

    final override fun setTextSize(unit: Int, size: Float) =
        super.setTextSize(if (unit == TypedValue.COMPLEX_UNIT_SP) TypedValue.COMPLEX_UNIT_DIP else unit, size)

    @JvmField
    var session: MessageSession? = null

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        if (!Guard.mainDo(GuardSite.VIEW_MEASURE, session) { super.onMeasure(widthMeasureSpec, heightMeasureSpec) }) {
            setMeasuredDimension(0, 0)
        }
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        Guard.mainDo(GuardSite.VIEW_LAYOUT, session) { super.onLayout(changed, left, top, right, bottom) }
    }

    override fun draw(canvas: Canvas) {
        if (session?.alive == false) return
        val count = canvas.save()
        Guard.mainDo(GuardSite.VIEW_DRAW, session) { super.draw(canvas) }
        restore(canvas, count)
    }

    override fun onTouchEvent(event: MotionEvent): Boolean =
        Guard.main(GuardSite.VIEW_TOUCH, session, false) { super.onTouchEvent(event) }

    override fun performClick(): Boolean = Guard.main(GuardSite.ACTION, session, false) { super.performClick() }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        Guard.mainDo(GuardSite.VIEW_ACCESSIBILITY, session) { super.onInitializeAccessibilityNodeInfo(info) }
    }
}

/** An image. It never draws a bitmap that has been recycled. */
internal open class MessageImageView(context: Context) : ImageView(context) {
    @JvmField
    var session: MessageSession? = null

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        if (!Guard.mainDo(GuardSite.VIEW_MEASURE, session) { super.onMeasure(widthMeasureSpec, heightMeasureSpec) }) {
            setMeasuredDimension(0, 0)
        }
    }

    override fun draw(canvas: Canvas) {
        if (session?.alive == false) return
        val count = canvas.save()
        Guard.mainDo(GuardSite.VIEW_DRAW, session) {
            val shown = drawable
            if (!(shown is BitmapDrawable && shown.bitmap?.isRecycled != false)) super.draw(canvas)
        }
        restore(canvas, count)
    }

    override fun onTouchEvent(event: MotionEvent): Boolean =
        Guard.main(GuardSite.VIEW_TOUCH, session, false) { super.onTouchEvent(event) }

    override fun performClick(): Boolean = Guard.main(GuardSite.ACTION, session, false) { super.performClick() }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        Guard.mainDo(GuardSite.VIEW_ACCESSIBILITY, session) { super.onInitializeAccessibilityNodeInfo(info) }
    }
}

/** A plain box: a background, a shape, or anything a component paints itself with [painter]. */
internal open class MessageShapeView(context: Context) : View(context) {
    @JvmField
    var session: MessageSession? = null

    /** Paints the view's own content (after its background). Runs inside the guard. */
    @JvmField
    var painter: ((Canvas, View) -> Unit)? = null

    /** Told when a finger comes down on the view and when it lets go (a view that takes taps). Runs inside the guard. */
    @JvmField
    var onPress: ((Boolean) -> Unit)? = null

    override fun dispatchSetPressed(pressed: Boolean) {
        Guard.mainDo(GuardSite.VIEW_STATE, session) {
            super.dispatchSetPressed(pressed)
            onPress?.invoke(pressed)
        }
    }

    private var heading = false

    /** Marks the view as a heading for screen readers (they let people move from one heading to the next). */
    fun markHeading() {
        heading = true
        if (Build.VERSION.SDK_INT >= 28) isAccessibilityHeading = true
    }

    override fun draw(canvas: Canvas) {
        if (session?.alive == false) return
        val count = canvas.save()
        Guard.mainDo(GuardSite.VIEW_DRAW, session) {
            super.draw(canvas)
            painter?.invoke(canvas, this)
        }
        restore(canvas, count)
    }

    override fun onTouchEvent(event: MotionEvent): Boolean =
        Guard.main(GuardSite.VIEW_TOUCH, session, false) { super.onTouchEvent(event) }

    override fun performClick(): Boolean = Guard.main(GuardSite.ACTION, session, false) { super.performClick() }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        Guard.mainDo(GuardSite.VIEW_ACCESSIBILITY, session) {
            super.onInitializeAccessibilityNodeInfo(info)
            // Before Android 9 a node has no heading flag of its own: screen readers read it from this entry
            if (heading && Build.VERSION.SDK_INT < 28) {
                info.extras?.let { it.putInt(HEADING_KEY, it.getInt(HEADING_KEY, 0) or HEADING_BIT) }
            }
        }
    }

    private companion object {
        const val HEADING_KEY = "androidx.view.accessibility.AccessibilityNodeInfoCompat.BOOLEAN_PROPERTY_KEY"
        const val HEADING_BIT = 2
    }
}

/**
 * The base of every container the module adds to a screen. Subclasses implement [measureGuarded] and
 * [layoutGuarded] instead of the platform methods; if either fails, the view takes no space.
 */
internal abstract class GuardedGroup(context: Context) : ViewGroup(context) {
    @JvmField
    var session: MessageSession? = null

    init {
        // Screen readers and other assistance apps still read it, as they did
        if (Build.VERSION.SDK_INT >= 34) setAccessibilityDataSensitive(ACCESSIBILITY_DATA_SENSITIVE_NO)
    }

    /** Must call [setMeasuredDimension]. */
    protected abstract fun measureGuarded(widthMeasureSpec: Int, heightMeasureSpec: Int)

    protected abstract fun layoutGuarded(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int)

    /** Called on the main thread after a guarded callback of this view failed. */
    protected open fun onGuardFailure() {}

    final override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        if (!Guard.mainDo(GuardSite.VIEW_MEASURE, session) { measureGuarded(widthMeasureSpec, heightMeasureSpec) }) {
            setMeasuredDimension(0, 0)
            onGuardFailure()
        }
    }

    final override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        if (!Guard.mainDo(GuardSite.VIEW_LAYOUT, session) { layoutGuarded(changed, left, top, right, bottom) }) onGuardFailure()
    }

    override fun dispatchDraw(canvas: Canvas) {
        if (session?.alive == false) return
        val count = canvas.save()
        val ok = Guard.mainDo(GuardSite.VIEW_DRAW, session) { super.dispatchDraw(canvas) }
        restore(canvas, count)
        if (!ok) onGuardFailure()
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        // A message that has ended takes no touches: whatever is left of it can never block the screen
        if (session?.alive == false) return false
        // A touch that reaches a message through another app's window drawn over it does nothing a button says
        // ([Guard.coveredAt]). It still closes the message, by its close button or beside it: a message can always be left
        // `FLAG_WINDOW_IS_OBSCURED` and `FLAG_WINDOW_IS_PARTIALLY_OBSCURED`
        return Guard.main(GuardSite.VIEW_TOUCH, session, false) {
            if (event.flags and 3 != 0) Guard.coveredAt = event.eventTime
            super.dispatchTouchEvent(event)
        }
    }

    override fun performClick(): Boolean = Guard.main(GuardSite.ACTION, session, false) { super.performClick() }

    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        Guard.mainDo(GuardSite.VIEW_ACCESSIBILITY, session) { super.onInitializeAccessibilityNodeInfo(info) }
    }

    override fun shouldDelayChildPressedState(): Boolean = false
}

/** A vertical scroller for a message taller than the room it has (a long sheet or dialog). */
internal class MessageScrollView(context: Context) : android.widget.ScrollView(context) {
    @JvmField
    var session: MessageSession? = null

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        if (!Guard.mainDo(GuardSite.VIEW_MEASURE, session) { super.onMeasure(widthMeasureSpec, heightMeasureSpec) }) {
            setMeasuredDimension(0, 0)
        }
    }

    override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
        Guard.mainDo(GuardSite.VIEW_LAYOUT, session) { super.onLayout(changed, l, t, r, b) }
    }

    override fun draw(canvas: Canvas) {
        if (session?.alive == false) return
        val count = canvas.save()
        Guard.mainDo(GuardSite.VIEW_DRAW, session) {
            // The frame around lets a message paint outside its box (for its shadow). A message taller than its
            // room must not: what is scrolled out of the room above or below isn't painted over the screen
            val content = getChildAt(0)
            if (content != null && content.bottom > height) {
                canvas.clipRect(scrollX - width, scrollY, scrollX + 2 * width, scrollY + height)
            }
            super.draw(canvas)
        }
        restore(canvas, count)
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean =
        Guard.main(GuardSite.VIEW_TOUCH, session, false) { super.dispatchTouchEvent(event) }
}
