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

    /** True when any accessibility service is on: a screen reader, Switch Access, Voice Access and the like. */
    fun assistanceOn(context: Context): Boolean = try {
        (context.getSystemService(Context.ACCESSIBILITY_SERVICE) as? AccessibilityManager)?.isEnabled == true
    } catch (_: Throwable) {
        false
    }

    /** Carousels move by themselves only when animations are on and no accessibility service is in use. */
    fun autoMoveAllowed(context: Context): Boolean = animationsOn(context) && !assistanceOn(context)
}
