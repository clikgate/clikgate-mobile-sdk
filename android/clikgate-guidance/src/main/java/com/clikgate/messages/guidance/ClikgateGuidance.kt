package com.clikgate.messages.guidance

import android.content.Context
import com.clikgate.messages.guidance.internal.Anchors
import com.clikgate.messages.guidance.internal.Guide
import com.clikgate.messages.internal.gate.Compatibility
import com.clikgate.messages.internal.layout.BlockAddOn
import com.clikgate.messages.internal.safety.MessageThreads

/**
 * In-app guidance: tooltips, spotlights and coach-mark tours your team designs in Clikgate and points at elements of
 * your screens. Mark those elements with `clikgateAnchor("name")` (a view) or `Modifier.clikgateAnchor("name")`
 * (Jetpack Compose), and call [install] once when the app starts, after Clikgate Engage.
 *
 * Guidance follows Clikgate Engage's own rules: the same signing keys, limits, quiet screens and Test mode, and it
 * never shows on top of an in-app message or the keyboard. When the element a guide points at isn't on screen,
 * nothing is shown and the guide is reported as skipped ("anchor not found"). Every guide can be closed with the
 * back button, and a spotlight or a tour always has a close control.
 */
public object ClikgateGuidance {
    /**
     * Starts the add-on. Safe to call from any thread, and more than once. Returns false, and changes nothing, when
     * the Clikgate Engage in the app isn't the version this add-on was made for: the two are released together and
     * always have the same version.
     */
    @JvmStatic
    public fun install(context: Context): Boolean {
        if (!compatible()) return false
        val app = context.applicationContext
        MessageThreads.onMain { Guide.start(app, BUILT_FOR) }
        return true
    }

    /**
     * Adds a way to find elements without marking each view: [finder] is given the root view of the window in front
     * and returns the elements it knows, by name. Meant for frameworks whose views carry a name of their own (React
     * Native's `nativeID`, say). Asked only for a name no mark has, and for the names reported in Test mode; a
     * finder should look at views' ids only, never at what they show. Main thread.
     */
    @JvmStatic
    public fun addAnchorFinder(finder: (android.view.View) -> Map<String, android.view.View>) {
        Anchors.finders.addIfAbsent(finder)
    }

    private fun compatible(): Boolean = try {
        BlockAddOn.version == BUILT_FOR
    } catch (_: Throwable) {
        false
    }

    /** The Clikgate Engage this add-on was compiled with. */
    private const val BUILT_FOR = Compatibility.ENGAGE
}
