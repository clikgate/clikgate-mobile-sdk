package com.clikgate.messages.internal.host

import android.animation.ValueAnimator
import android.content.Context
import android.os.Build
import android.provider.Settings
import android.view.accessibility.AccessibilityManager

/** The person's motion and screen reader settings. Messages follow them; none can be overridden by a message. */
internal object Motion {
    /** False when the phone is set to remove animations: messages appear and go without moving. */
    fun animationsOn(context: Context): Boolean = try {
        if (Build.VERSION.SDK_INT >= 26) {
            ValueAnimator.areAnimatorsEnabled()
        } else {
            Settings.Global.getFloat(context.contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) != 0f
        }
    } catch (_: Throwable) {
        true
    }

    /** True when a screen reader is exploring the screen by touch (TalkBack). */
    fun screenReaderOn(context: Context): Boolean = try {
        val manager = context.getSystemService(Context.ACCESSIBILITY_SERVICE) as? AccessibilityManager
        manager != null && manager.isEnabled && manager.isTouchExplorationEnabled
    } catch (_: Throwable) {
        false
    }

    /** Carousels move by themselves only when animations are on and no screen reader is in use. */
    fun autoMoveAllowed(context: Context): Boolean = animationsOn(context) && !screenReaderOn(context)
}
