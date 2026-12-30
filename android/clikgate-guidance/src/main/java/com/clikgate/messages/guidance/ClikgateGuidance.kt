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
     * Adds a way to name views without marking each one: [reader] is given views of the screen in front and returns
     * an element's name, or null. Meant for frameworks whose views carry an id of their own (React Native's
     * `nativeID`, say). A reader looks at a view's id only, never at what it shows. Main thread.
     */
    @JvmStatic
    public fun addAnchorNameReader(reader: (android.view.View) -> String?) {
        Anchors.readers.addIfAbsent(reader)
    }

    private fun compatible(): Boolean = try {
        BlockAddOn.version == BUILT_FOR
    } catch (_: Throwable) {
        false
    }

    /** The Clikgate Engage this add-on was compiled with. */
    private const val BUILT_FOR = Compatibility.ENGAGE
}
