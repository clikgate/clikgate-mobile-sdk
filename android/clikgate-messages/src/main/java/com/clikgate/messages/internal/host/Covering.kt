package com.clikgate.messages.internal.host

import android.graphics.PixelFormat
import android.graphics.Rect
import android.view.SurfaceView
import android.view.TextureView
import android.view.View
import android.view.ViewGroup
import android.widget.ImageView

/**
 * Is a message that sits inside its window's bounds really to be seen, or has the app put something of its own
 * over it: a cover of its own, a sheet that came up over the screen, another screen laid on top of this one?
 *
 * Nine points spread over the message's visible part are looked at. At each, the views the window draws after the
 * message (later siblings of the message and of each of its parents, and those lifted above them) are searched for
 * one that paints there: a view with a background that isn't see-through, a picture, a video or drawing surface,
 * or anything like it inside a group. Text over a message, and groups with nothing of their own to paint, hide
 * nothing. What another window covers (a dialog, another screen) is not looked for here: the message's window has
 * lost the focus then.
 *
 * Main thread. Reads the view tree, changes nothing, keeps nothing.
 */
internal object Covering {
    private const val GRID = 3
    private const val MIN_ALPHA = 0.05f
    private const val MAX_DEPTH = 24
    private const val MAX_COVERS = 32

    /**
     * How many in a hundred of the points spread over [visible] nothing paints over. [visible] is the part of
     * [view] inside its window and its clipping parents, in the window's coordinates ([View.getGlobalVisibleRect]).
     */
    fun open(view: View, visible: Rect): Int {
        if (visible.isEmpty) return 0
        // What is drawn after the message and reaches into its visible part: usually nothing
        val covers = ArrayList<View>()
        val rect = Rect()
        var child = view
        var parent = child.parent
        var levels = 0
        while (parent is ViewGroup && levels++ < MAX_DEPTH) {
            val index = parent.indexOfChild(child)
            val z = child.z
            for (k in 0 until parent.childCount) {
                val other = parent.getChildAt(k)
                // Drawn later: lifted higher, or as high and later among its parent's children
                if (other === child || !(other.z > z || (other.z == z && k > index))) continue
                if (covers.size < MAX_COVERS && there(other) && other.getGlobalVisibleRect(rect) && Rect.intersects(rect, visible)) covers.add(other)
            }
            child = parent
            parent = child.parent
        }
        if (covers.isEmpty()) return 100
        var open = 0
        for (i in 0 until GRID) {
            for (j in 0 until GRID) {
                val x = visible.left + visible.width() * (2 * i + 1) / (2 * GRID)
                val y = visible.top + visible.height() * (2 * j + 1) / (2 * GRID)
                if (covers.none { paintsAt(it, x, y, rect, 0) }) open++
            }
        }
        return open * 100 / (GRID * GRID)
    }

    private fun there(v: View): Boolean = v.visibility == View.VISIBLE && v.alpha >= MIN_ALPHA && v.width > 0 && v.height > 0

    private fun paintsAt(v: View, x: Int, y: Int, rect: Rect, depth: Int): Boolean {
        if (!there(v) || !v.getGlobalVisibleRect(rect) || !rect.contains(x, y)) return false
        if (paints(v)) return true
        if (v !is ViewGroup || depth >= MAX_DEPTH) return false
        for (k in v.childCount - 1 downTo 0) if (paintsAt(v.getChildAt(k), x, y, rect, depth + 1)) return true
        return false
    }

    /** Something of the view's own that isn't see-through. */
    @Suppress("DEPRECATION")
    private fun paints(v: View): Boolean {
        val background = v.background
        if (background != null && background.isVisible && background.alpha > 0 && background.opacity != PixelFormat.TRANSPARENT) return true
        return when (v) {
            is SurfaceView, is TextureView -> true
            is ImageView -> v.drawable.let { it != null && it.opacity != PixelFormat.TRANSPARENT }
            else -> false
        }
    }
}
