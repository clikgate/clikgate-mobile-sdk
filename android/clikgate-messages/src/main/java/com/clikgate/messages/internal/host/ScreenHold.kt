package com.clikgate.messages.internal.host

import android.app.Activity
import android.os.Build
import android.view.View
import android.view.ViewGroup
import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageSession
import java.lang.ref.WeakReference

/**
 * What a frame that covers the screen takes from that screen while it is up, and gives back when it goes: the
 * screen underneath is hidden from a screen reader, the focus moves to the frame (and returns to where it was),
 * and the back button and gesture come to the frame before the app sees them. Views are held only weakly.
 * Main thread.
 */
internal class ScreenHold {
    private var hidden: ArrayList<Pair<WeakReference<View>, Int>>? = null
    private var focus: WeakReference<View>? = null
    private var back: Any? = null

    /**
     * [frame], just added to [content], takes over. [from] is the hold of the frame it takes the place of (the
     * same showing drawn again): what that one remembered about the screen passes on. [onBack] runs for the back
     * button and gesture, inside the guard.
     */
    fun take(activity: Activity, content: ViewGroup, frame: View, session: MessageSession, from: ScreenHold?, onBack: () -> Unit) {
        if (from != null) {
            focus = from.focus
            hidden = from.hidden
            from.focus = null
            from.hidden = null
        } else {
            focus = activity.currentFocus?.let { WeakReference(it) }
            // The screen underneath is not there for a screen reader while the frame is up
            val under = ArrayList<Pair<WeakReference<View>, Int>>()
            for (i in 0 until content.childCount) {
                val sibling = content.getChildAt(i)
                if (sibling === frame) continue
                under.add(WeakReference(sibling) to sibling.importantForAccessibility)
                sibling.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            }
            hidden = under
        }
        frame.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
        frame.requestFocus()
        if (Build.VERSION.SDK_INT >= 33) {
            val callback = OnBackInvokedCallback { Guard.mainDo(GuardSite.VIEW_TOUCH, session) { onBack() } }
            try {
                activity.onBackInvokedDispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_OVERLAY, callback)
                back = callback
            } catch (_: Throwable) {
            }
        }
    }

    /** Puts the screen back as it was. */
    fun giveBack(activity: Activity?) {
        hidden?.forEach { (ref, was) -> ref.get()?.importantForAccessibility = was }
        hidden = null
        focus?.get()?.let { if (it.isAttachedToWindow) it.requestFocus() }
        focus = null
        val callback = back
        back = null
        if (Build.VERSION.SDK_INT >= 33 && callback is OnBackInvokedCallback) {
            try {
                activity?.onBackInvokedDispatcher?.unregisterOnBackInvokedCallback(callback)
            } catch (_: Throwable) {
            }
        }
    }
}
