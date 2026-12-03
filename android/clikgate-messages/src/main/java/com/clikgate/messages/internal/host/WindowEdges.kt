package com.clikgate.messages.internal.host

import android.annotation.TargetApi
import android.graphics.Point
import android.graphics.Rect
import android.os.Build
import android.view.View
import android.view.WindowInsets

/**
 * How far the system bars, a display cutout and the keyboard reach into a window, and whether the keyboard is up.
 * The platform itself is asked, in the way each Android version offers:
 *
 * - **Android 11 and later:** the window's insets by kind (system bars, cutout, keyboard) and the keyboard's own
 *   "is visible".
 * - **Android 6 to 10:** the window's system insets (the bars, and the keyboard when the window makes room for
 *   it), the cutout's safe insets (Android 9 and 10), and the part of the window a person can see, which is the
 *   only thing that shows a keyboard over a window that is moved up for it instead. The keyboard is up when
 *   either reaches further than the bars do by themselves (the stable inset).
 * - **Android 5.0 and 5.1:** a window can't be asked for its insets there. What a person can see of the window
 *   says where the bars and the keyboard are, and the keyboard is up when more of the window's bottom is covered
 *   than the navigation bar takes (the display's whole height less the height apps get).
 *
 * Main thread. It only reads: no listener is ever set on a view of the app.
 */
internal object WindowEdges {

    /**
     * Writes left, top, right and bottom into [out] (pixels, from the edges of the window [view] is in) and
     * returns true when the keyboard is up. All zero and false for a view that is in no window. [sdk] is the
     * Android version this runs on (tests name others).
     */
    fun read(view: View, out: IntArray, sdk: Int = Build.VERSION.SDK_INT): Boolean {
        out[0] = 0
        out[1] = 0
        out[2] = 0
        out[3] = 0
        if (!view.isAttachedToWindow) return false
        return when {
            sdk >= 30 -> Api30.read(view, out)
            sdk >= 23 -> Api23.read(view, out, sdk)
            else -> {
                out[3] = covered(view, out)
                out[3] > navigationBar(view)
            }
        }
    }

    /**
     * True when [insets] aren't the ones seen last, which [last] holds (five numbers, all zero at first). Before
     * Android 11 the part of a window that can be seen is brought up to date just after new insets are handed to
     * the views, not before: whoever reads it in that moment asks for the insets once more.
     */
    @Suppress("DEPRECATION")
    fun changed(insets: WindowInsets, last: IntArray): Boolean {
        val l = insets.systemWindowInsetLeft
        val t = insets.systemWindowInsetTop
        val r = insets.systemWindowInsetRight
        val b = insets.systemWindowInsetBottom
        if (last[4] == 1 && last[0] == l && last[1] == t && last[2] == r && last[3] == b) return false
        last[0] = l
        last[1] = t
        last[2] = r
        last[3] = b
        last[4] = 1
        return true
    }

    /**
     * How much of the bottom of [view]'s window a person can't see, because a bar or the keyboard is over it.
     * With [sides] the same for the left, the top and the right is written into it.
     */
    private fun covered(view: View, sides: IntArray?): Int {
        val root = view.rootView ?: return 0
        val w = root.width
        val h = root.height
        if (w <= 0 || h <= 0) return 0
        val seen = Rect()
        root.getWindowVisibleDisplayFrame(seen)
        // No answer from the system: nothing is known to be covered
        if (seen.isEmpty) return 0
        val at = IntArray(2)
        root.getLocationOnScreen(at)
        if (sides != null) {
            sides[0] = maxOf(0, minOf(w, seen.left - at[0]))
            sides[1] = maxOf(0, minOf(h, seen.top - at[1]))
            sides[2] = maxOf(0, minOf(w, at[0] + w - seen.right))
        }
        return maxOf(0, minOf(h, at[1] + h - seen.bottom))
    }

    /** How high the navigation bar at the bottom of the display is: what the display has and apps don't get. */
    @Suppress("DEPRECATION")
    private fun navigationBar(view: View): Int {
        val display = view.display ?: return 0
        val whole = Point()
        val apps = Point()
        display.getRealSize(whole)
        display.getSize(apps)
        return maxOf(0, whole.y - apps.y)
    }

    @TargetApi(23)
    private object Api23 {
        @Suppress("DEPRECATION")
        fun read(view: View, out: IntArray, sdk: Int): Boolean {
            val insets = view.rootWindowInsets ?: return false
            // What the bars take by themselves, and what is taken now
            val stable = insets.stableInsetBottom
            val system = insets.systemWindowInsetBottom
            // The keyboard is in the window's own bottom inset when the window makes room for it. When the window
            // is moved up for it instead, only the part of the window that can be seen shows it
            val keyboard = if (system > stable) system else covered(view, null).takeIf { it > stable } ?: 0
            out[0] = insets.systemWindowInsetLeft
            out[1] = insets.systemWindowInsetTop
            out[2] = insets.systemWindowInsetRight
            out[3] = maxOf(minOf(system, stable), keyboard)
            if (sdk >= 28) Api28.cutout(insets, out)
            return keyboard > 0
        }
    }

    @TargetApi(28)
    private object Api28 {
        fun cutout(insets: WindowInsets, out: IntArray) {
            val cutout = insets.displayCutout ?: return
            out[0] = maxOf(out[0], cutout.safeInsetLeft)
            out[1] = maxOf(out[1], cutout.safeInsetTop)
            out[2] = maxOf(out[2], cutout.safeInsetRight)
            out[3] = maxOf(out[3], cutout.safeInsetBottom)
        }
    }

    @TargetApi(30)
    private object Api30 {
        fun read(view: View, out: IntArray): Boolean {
            val insets = view.rootWindowInsets ?: return false
            val edges = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout() or WindowInsets.Type.ime())
            out[0] = edges.left
            out[1] = edges.top
            out[2] = edges.right
            out[3] = edges.bottom
            return insets.isVisible(WindowInsets.Type.ime())
        }
    }
}
