package com.clikgate.messages.internal.runtime

import android.content.Context
import android.view.View
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.layout.CarouselSettings
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession

/*
 * Where the rest of the module plugs into the safety layer and the renderer core. Everything here is called
 * inside the guard, on the thread each method names.
 */

/** One message to draw: which one, and everything the layout engine needs. */
internal class RenderRequest(@JvmField val ref: MessageRef, @JvmField val input: RenderInput)

/** What a place shows: one message, or several as a carousel ("Show eligible messages as a carousel"). */
internal class PlaceContent(
    @JvmField val requests: List<RenderRequest>,
    /** How several messages rotate; null for a single message. */
    @JvmField val rotation: CarouselSettings? = null,
)

/** Picks what each place shows. Decides audiences on the phone, schedules, limits, priority and language. */
internal interface MessageSource {
    /**
     * State thread. What the place named [placeKey] shows now, laid out for [availableWidthPx]; null when
     * nothing is eligible (the place then takes no space).
     */
    fun forPlace(placeKey: String, availableWidthPx: Int): PlaceContent?
}

/** Where a tap came from. */
internal class ActionSource(
    @JvmField val session: MessageSession,
    @JvmField val frame: FramePlan,
    /** The button tapped; null for a tap on the whole message or slide. */
    @JvmField val block: PlacedBlock?,
    @JvmField val context: Context,
)

/** Carries out a checked action. */
internal interface ActionPerformer {
    /**
     * Main thread. Does what [action] says (it has passed the safety check; fill in its placeholders with
     * [SafeAction.resolved]). Returns true when the message should close afterwards.
     */
    fun perform(action: SafeAction, source: ActionSource): Boolean
}

/** Adds what a format shows around the message: a close button, a sheet's handle. */
internal interface OverlayChrome {
    /** Main thread, before the frame is shown. [close] closes the message. */
    fun decorate(frame: OverlayFrameView, prepared: Prepared, close: () -> Unit)
}

/** Adds what a carousel shows around its slides: the dots, the counter, next and previous for screen readers. */
internal interface CarouselChrome {
    /** Main thread. Returns the indicator view (placed under the slides, [heightPx] tall), or null for none. */
    fun indicator(context: Context, slides: Int, settings: CarouselSettings, onSelect: (Int) -> Unit): CarouselIndicator?
}

internal interface CarouselIndicator {
    val view: View
    val heightPx: Int
    /** The slide in front changed. */
    fun onPage(index: Int, count: Int)
}

/** Hears what happens to messages on screen (views, time on screen, dismissals, slides), to report events. */
internal interface DisplayListener {
    /** A message's views were attached. [showId] stays the same when it is redrawn after a rotation. */
    fun onShown(ref: MessageRef, showId: Long, view: View) {}
    fun onHidden(ref: MessageRef, showId: Long, reason: String) {}
    fun onSlide(ref: MessageRef, showId: Long, slideId: String?, index: Int) {}
}
