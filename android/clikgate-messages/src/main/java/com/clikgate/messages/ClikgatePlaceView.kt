package com.clikgate.messages

import android.content.Context
import android.content.res.Configuration
import android.graphics.Canvas
import android.util.AttributeSet
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.place.PlaceController
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite

/**
 * A named place in one of your screens where your team can show an in-app message from the Clikgate dashboard
 * (an inline banner, a card or a carousel). Add it once, in a layout or in code, and give it a name:
 *
 * ```xml
 * <com.clikgate.messages.ClikgatePlaceView
 *     android:layout_width="match_parent"
 *     android:layout_height="wrap_content"
 *     app:clikgatePlace="home_top" />
 * ```
 *
 * While there is no message for this person, the place takes no space at all: it is gone from the layout, with
 * no gap and no placeholder. When a message is ready (its content and every image already on the phone), the
 * place opens to the message's height in one short animation, or at once when the phone has animations off.
 *
 * Give the place the width the message should have and leave its height to it. Every call into the message
 * runs inside a guard with a time limit: a message that fails or runs too long is taken out, and the place
 * stays empty.
 */
public class ClikgatePlaceView @JvmOverloads constructor(
    context: Context,
    attrs: AttributeSet? = null,
    defStyleAttr: Int = 0,
) : ViewGroup(context, attrs, defStyleAttr) {

    private val controller = PlaceController(this)

    /**
     * The place's name, as it appears in the dashboard: lowercase letters, digits and `_`, starting with a
     * letter, for example `home_top`. Null (or a name that isn't one) shows nothing.
     */
    public var placeKey: String?
        get() = controller.key
        set(value) {
            controller.key = value?.takeIf { key ->
                key.length in 1..60 && key[0] in 'a'..'z' && key.all { it in 'a'..'z' || it in '0'..'9' || it == '_' }
            }
        }

    init {
        // Nothing here touches a file, the network or a thread: an empty place costs nothing at startup
        clipChildren = false
        Guard.run(GuardSite.CALLBACK, null, Unit) {
            Messages.remember(context)
            MessagesRuntime.attach(context)
            if (attrs != null) {
                val a = context.obtainStyledAttributes(attrs, R.styleable.ClikgatePlaceView, defStyleAttr, 0)
                try {
                    placeKey = a.getString(R.styleable.ClikgatePlaceView_clikgatePlace)
                } finally {
                    a.recycle()
                }
            }
            // What the layout asked for (android:visibility) is what the app wants; the place itself starts empty
            controller.wanted = visibility
        }
    }

    /**
     * `VISIBLE` lets the place show messages (it is still gone while it has none); `INVISIBLE` or `GONE` hides it
     * whatever it holds.
     */
    override fun setVisibility(visibility: Int) {
        // The platform sets the visibility of a view while it is still being constructed
        @Suppress("UNNECESSARY_SAFE_CALL", "SENSELESS_COMPARISON")
        if (controller == null) super.setVisibility(visibility) else controller.wanted = visibility
    }

    internal fun setVisibilityInternal(visibility: Int) {
        if (getVisibility() != visibility) super.setVisibility(visibility)
    }

    /** True when the place holds a message and has stopped moving (it is as high as it is going to be). */
    internal val settled: Boolean get() = controller.settled

    /** For [ClikgateMessagesHost]: the place's own controller. */
    internal val host: PlaceController get() = controller

    internal fun addContent(content: View) {
        if (content.parent !== this) addView(content, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT))
    }

    internal fun removeContent(content: View) {
        if (content.parent === this) removeView(content)
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        Guard.mainDo(GuardSite.VIEW_STATE, null) { controller.attached() }
    }

    override fun onDetachedFromWindow() {
        Guard.mainDo(GuardSite.VIEW_STATE, null) { controller.detached() }
        super.onDetachedFromWindow()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        Guard.mainDo(GuardSite.VIEW_STATE, null) { controller.configurationChanged() }
    }

    // A place that holds one message measures, lays out, draws and takes touches for that message: its guard
    // carries that message's session, so a failure or a call that holds a frame here ends that message, by name

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val ok = Guard.mainDo(GuardSite.VIEW_MEASURE, controller.session) {
            val content = controller.content
            // The width comes from the screen's layout; a place with no rule for it is as wide as its message
            val width = when (MeasureSpec.getMode(widthMeasureSpec)) {
                MeasureSpec.UNSPECIFIED -> content?.let { it.layoutParams.width.takeIf { w -> w > 0 } } ?: 0
                else -> MeasureSpec.getSize(widthMeasureSpec)
            }
            if (content != null) {
                content.measure(
                    MeasureSpec.makeMeasureSpec(maxOf(0, width - paddingLeft - paddingRight), MeasureSpec.AT_MOST),
                    MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED),
                )
            }
            val height = if (controller.height > 0) controller.height + paddingTop + paddingBottom else 0
            setMeasuredDimension(width, resolveSize(height, heightMeasureSpec))
            controller.measuredWidth(width - paddingLeft - paddingRight)
        }
        if (!ok) {
            setMeasuredDimension(0, 0)
            controller.broke()
        }
    }

    override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val ok = Guard.mainDo(GuardSite.VIEW_LAYOUT, controller.session) {
            val content = controller.content ?: return@mainDo
            // L76, L77: a message is never drawn wider than its column or frame cap: a wider place centres it
            val left = paddingLeft + maxOf(0, width - paddingLeft - paddingRight - content.measuredWidth) / 2
            content.layout(left, paddingTop, left + content.measuredWidth, paddingTop + content.measuredHeight)
        }
        if (!ok) controller.broke()
    }

    override fun dispatchDraw(canvas: Canvas) {
        val count = canvas.save()
        val ok = Guard.mainDo(GuardSite.VIEW_DRAW, controller.session) { super.dispatchDraw(canvas) }
        try {
            canvas.restoreToCount(count)
        } catch (_: Throwable) {
        }
        if (!ok) controller.broke()
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean =
        Guard.main(GuardSite.VIEW_TOUCH, controller.session, false) { super.dispatchTouchEvent(event) }

    override fun shouldDelayChildPressedState(): Boolean = false
}
