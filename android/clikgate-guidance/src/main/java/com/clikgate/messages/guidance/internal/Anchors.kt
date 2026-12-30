package com.clikgate.messages.guidance.internal

import android.graphics.Rect
import android.view.View
import java.lang.ref.WeakReference

/**
 * The elements the app marked, by name: for a view, the view itself (held weakly), asked where it is only when a
 * message needs it; for a Compose element, where it was last laid out. Nothing else of the screen is looked at.
 * Main thread.
 */
internal object Anchors {
    private val NAME = Regex("^[a-z][a-z0-9_]{0,59}$")

    /** [window]: for a Compose element, the root view of the window it is laid out in. */
    private class Mark(@JvmField val window: WeakReference<View>?, @JvmField var bounds: Rect?, @JvmField val name: String)

    /** By the view, or by the Compose element's own key. */
    private val marks = LinkedHashMap<Any, Mark>()
    private val views = java.util.WeakHashMap<View, Mark>()

    /** Told when the set of names on screen may have changed. */
    @Volatile
    @JvmField
    var changed: Runnable? = null

    /**
     * Finders the app added: given a window's root view, the elements it knows by name (a framework that names its
     * views itself). Asked only for a name the marks don't have, and for the list in Test mode.
     */
    @JvmField
    val finders = java.util.concurrent.CopyOnWriteArrayList<(View) -> Map<String, View>>()

    fun valid(name: String?): Boolean = name != null && NAME.matches(name)

    fun mark(view: View, name: String?) {
        views.remove(view)
        if (valid(name)) views[view] = Mark(WeakReference(view), null, name!!)
        changed?.run()
    }

    fun place(key: Any, name: String, window: View?, left: Int, top: Int, right: Int, bottom: Int) {
        if (!valid(name)) return
        val m = marks[key]
        val known = m != null && m.name == name && m.window?.get() === window
        if (!known) marks[key] = Mark(window?.let { WeakReference(it) }, Rect(left, top, right, bottom), name) else m!!.bounds = Rect(left, top, right, bottom)
        if (!known) changed?.run()
    }

    fun remove(key: Any) {
        if (marks.remove(key) != null) changed?.run()
    }

    /**
     * Where the element named [name] is in [root]'s window, when it is attached, shown, has a size and is at least
     * partly on screen; null otherwise. The first such mark wins.
     */
    fun find(name: String, root: View): Rect? {
        for ((view, m) in views.entries.toList()) {
            if (m.name != name || view.rootView !== root.rootView) continue
            box(view)?.let { return it }
        }
        val w = root.rootView.width
        val h = root.rootView.height
        for (m in marks.values) {
            val b = m.bounds ?: continue
            // Only an element of this window: a screen underneath keeps its marks until it is gone
            val window = m.window?.get()
            if (m.name != name || b.width() <= 0 || b.height() <= 0 || window == null || window !== root.rootView) continue
            if (b.right <= 0 || b.bottom <= 0 || b.left >= w || b.top >= h) continue
            return Rect(b)
        }
        for (f in finders) {
            val v = found(f, root)[name] ?: continue
            if (v.rootView === root.rootView) box(v)?.let { return it }
        }
        return null
    }

    /** What finder [f] knows in [root]'s window; nothing when it fails. */
    private fun found(f: (View) -> Map<String, View>, root: View): Map<String, View> = try {
        f(root.rootView)
    } catch (_: Throwable) {
        emptyMap()
    }

    /** Where [view] is in its window, when it is attached, shown, has a size and is at least partly on screen. */
    private fun box(view: View): Rect? {
        if (!view.isAttachedToWindow || !view.isShown || view.width <= 0 || view.height <= 0) return null
        if (!view.getGlobalVisibleRect(Rect())) return null
        val at = IntArray(2)
        view.getLocationInWindow(at)
        return Rect(at[0], at[1], at[0] + view.width, at[1] + view.height)
    }


    /** The names marked on [root]'s screen now (for the report in Test mode), sorted, at most 100. */
    fun names(root: View): List<String> {
        val out = java.util.TreeSet<String>()
        for ((view, m) in views.entries.toList()) if (view.isAttachedToWindow && view.rootView === root.rootView) out.add(m.name)
        for (m in marks.values) if (m.window?.get() === root.rootView) out.add(m.name)
        for (f in finders) for ((n, v) in found(f, root)) if (valid(n) && v.isAttachedToWindow) out.add(n)
        return out.take(100)
    }

    fun clearForTests() {
        marks.clear()
        views.clear()
    }
}
