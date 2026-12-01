package com.clikgate.messages.internal.host

import android.app.Activity
import android.app.Application
import android.content.ComponentCallbacks2
import android.content.Context
import android.content.ContextWrapper
import android.content.res.Configuration
import android.os.Bundle
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import java.lang.ref.WeakReference
import java.util.concurrent.CopyOnWriteArrayList

/** What the rest of the module hears about the app's screens. Every call is on the main thread. */
internal interface ScreenListener {
    fun onResumed(activity: Activity) {}
    fun onPaused(activity: Activity) {}
    fun onDestroyed(activity: Activity) {}
    /** The app came to the front (its first screen started) or left it (its last screen stopped). */
    fun onForeground(foreground: Boolean) {}
    /** The system says memory is short: [critical] means give everything back now. Also sent in the background. */
    fun onMemory(critical: Boolean) {}
}

/**
 * Follows the app's screens with the platform's own callbacks: which screen is in front, whether the app is in the
 * foreground, and when a screen is destroyed. It never holds a screen strongly, so it can't keep one alive.
 * Registering it is all the module does at startup.
 */
internal class ActivityTracker : Application.ActivityLifecycleCallbacks, ComponentCallbacks2 {
    private val listeners = CopyOnWriteArrayList<ScreenListener>()
    private var front: WeakReference<Activity>? = null

    /** The screens that are started (each once, whatever the callbacks repeat). Main thread only. */
    private val started = ArrayList<WeakReference<Activity>>()
    private var installed = false

    /** Whoever listens has been told that the app is in front. */
    private var told = false

    val current: Activity? get() = front?.get()?.takeIf { !it.isFinishing && !it.isDestroyed }
    val foreground: Boolean get() = started.isNotEmpty()

    private fun isStarted(activity: Activity): Boolean = started.any { it.get() === activity }

    private fun forget(activity: Activity) {
        val each = started.iterator()
        while (each.hasNext()) each.next().get().let { if (it == null || it === activity) each.remove() }
    }

    fun addListener(listener: ScreenListener) = listeners.add(listener)

    /** Main thread, once. */
    fun install(app: Application) {
        if (installed) return
        installed = true
        app.registerActivityLifecycleCallbacks(this)
        app.registerComponentCallbacks(this)
    }

    /**
     * A view of the module was attached inside [context]'s screen: if the module started after that screen came
     * to the front, this is how it learns of it.
     */
    fun noticed(context: Context) {
        if (front?.get() != null) return
        val activity = activityOf(context) ?: return
        front = WeakReference(activity)
        if (!isStarted(activity)) started.add(WeakReference(activity))
    }

    /**
     * The module was started after [activity] had come to the front (an app made with another framework starts it
     * from its own code, with its first screen already up): whoever listens hears what the screen's start and its
     * coming to the front would have told them. A screen whose window isn't up yet says so itself in a moment;
     * one that everybody has heard of already is left alone. Main thread.
     */
    fun arrived(activity: Activity) {
        Guard.mainDo(GuardSite.LIFECYCLE, null) {
            if (!installed || activity.isFinishing || activity.isDestroyed) return@mainDo
            if (activity.window?.decorView?.isAttachedToWindow != true) return@mainDo
            if (told && front?.get() === activity) return@mainDo
            if (!isStarted(activity)) started.add(WeakReference(activity))
            front = WeakReference(activity)
            if (!told) {
                told = true
                tell { it.onForeground(true) }
            }
            tell { it.onResumed(activity) }
        }
    }

    private inline fun tell(block: (ScreenListener) -> Unit) {
        for (l in listeners) Guard.mainDo(GuardSite.LIFECYCLE, null) { block(l) }
    }

    // These are the app's own lifecycle calls: whatever goes wrong in here ends in the guard, never in the app

    override fun onActivityStarted(activity: Activity) {
        Guard.mainDo(GuardSite.LIFECYCLE, null) {
            if (isStarted(activity)) return@mainDo
            started.add(WeakReference(activity))
            // Also when a screen was only noticed before (the module started late): told once, now
            if (!told) {
                told = true
                tell { it.onForeground(true) }
            }
        }
    }

    override fun onActivityResumed(activity: Activity) {
        Guard.mainDo(GuardSite.LIFECYCLE, null) {
            front = WeakReference(activity)
            tell { it.onResumed(activity) }
        }
    }

    override fun onActivityPaused(activity: Activity) {
        Guard.mainDo(GuardSite.LIFECYCLE, null) { tell { it.onPaused(activity) } }
    }

    override fun onActivityStopped(activity: Activity) {
        Guard.mainDo(GuardSite.LIFECYCLE, null) {
            val wasInFront = foreground
            forget(activity)
            left(wasInFront)
        }
    }

    /** The last started screen is gone: whoever listens hears that the app is no longer in front. */
    private fun left(wasInFront: Boolean) {
        if (!wasInFront || foreground) return
        told = false
        tell { it.onForeground(false) }
    }

    override fun onActivityDestroyed(activity: Activity) {
        Guard.mainDo(GuardSite.LIFECYCLE, null) {
            if (front?.get() === activity) front = null
            val wasInFront = foreground
            forget(activity)
            left(wasInFront)
            tell { it.onDestroyed(activity) }
        }
    }

    override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {}
    override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
    override fun onConfigurationChanged(newConfig: Configuration) {}

    // Both of these also arrive while the app is in the background (the system asks every process for memory):
    // whoever listens looks at [foreground] to tell a message the person lost from memory simply given back

    @Deprecated("Deprecated in Java")
    override fun onLowMemory() {
        Guard.mainDo(GuardSite.LIFECYCLE, null) { tell { it.onMemory(true) } }
    }

    // The "running" levels are no longer sent by Android 14 and later; older versions still send them
    @Suppress("DEPRECATION")
    override fun onTrimMemory(level: Int) {
        Guard.mainDo(GuardSite.LIFECYCLE, null) {
            if (level == ComponentCallbacks2.TRIM_MEMORY_RUNNING_CRITICAL || level >= ComponentCallbacks2.TRIM_MEMORY_COMPLETE) {
                tell { it.onMemory(true) }
            } else if (level == ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW) {
                tell { it.onMemory(false) }
            }
        }
    }

    /** Tests only: as before [install]. */
    fun resetForTests(app: Application?) {
        if (installed && app != null) {
            app.unregisterActivityLifecycleCallbacks(this)
            app.unregisterComponentCallbacks(this)
        }
        installed = false
        listeners.clear()
        front = null
        started.clear()
        told = false
    }

    companion object {
        /** The screen a view's context belongs to, if any. */
        fun activityOf(context: Context?): Activity? {
            var c = context
            var hops = 0
            while (c is ContextWrapper && hops++ < 20) {
                if (c is Activity) return c
                c = c.baseContext
            }
            return null
        }
    }
}
