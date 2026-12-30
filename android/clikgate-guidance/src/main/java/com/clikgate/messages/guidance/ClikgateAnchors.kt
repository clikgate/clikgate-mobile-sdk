@file:JvmName("ClikgateAnchors")

package com.clikgate.messages.guidance

import android.view.View
import com.clikgate.messages.guidance.internal.Anchors

/**
 * Marks this view as an element your team may point a tooltip, spotlight or coach mark at, under a stable [name]
 * (lowercase letters, digits and `_`, starting with a letter, at most 60: for example `deposit_button`). Null takes
 * the mark off. Mark each element once; the name is what your team picks in the dashboard.
 *
 * Only the name and where the view is on screen are used: nothing it shows is read. In an app with a test SDK key,
 * the names on each screen are reported to Clikgate so the dashboard can list them.
 *
 * From Java: `ClikgateAnchors.clikgateAnchor(view, "deposit_button")`.
 */
public fun View.clikgateAnchor(name: String?) {
    Anchors.mark(this, name)
}
