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
import com.clikgate.messages.internal.story.Story
import com.clikgate.messages.internal.story.StoryFrameView
import com.clikgate.messages.internal.story.StoryHost

/*
 * Where the rest of the module plugs into the safety layer and the renderer core. Everything here is called
 * inside the guard, on the thread each method names.
 */

/**
 * One message to draw: which one, and everything the layout engine needs. [look] names whatever else decides how
 * the same message is drawn and isn't in [input] (the app's theme): when it changes, or the words, the pictures,
 * the direction, light or dark or the text size in [input] change, a place draws the message again where it is.
 */
internal class RenderRequest(@JvmField val ref: MessageRef, @JvmField val input: RenderInput, @JvmField val look: String = "")

/** What a place shows: one message, or several as a carousel ("Show eligible messages as a carousel"). */
internal class PlaceContent(
    @JvmField val requests: List<RenderRequest>,
    /** How several messages rotate; null for a single message. */
    @JvmField val rotation: CarouselSettings? = null,
    /** The circles of the place's stories, shown instead of any message; null for none. */
    @JvmField val circles: com.clikgate.messages.internal.story.StoryRow? = null,
)

/** Picks what each place shows. Decides audiences on the phone, schedules, limits, priority and language. */
internal interface MessageSource {
    /**
     * State thread. What the place named [placeKey] shows now, laid out for [availableWidthPx]; null when
     * nothing is eligible (the place then takes no space).
     */
    fun forPlace(placeKey: String, availableWidthPx: Int): PlaceContent?

    /**
     * The same, with what the place knows of itself: [on], the screen of the app it sits on when its host said so
     * (else null), and [showing], the messages it has up right now or is about to go on showing (a screen that
     * is rebuilt, a host that takes the place out and puts it back). A source that needs neither answers as above.
     */
    fun forPlace(placeKey: String, availableWidthPx: Int, on: String?, showing: Set<String>): PlaceContent? =
        forPlace(placeKey, availableWidthPx)
}

/** Where a tap came from. */
internal class ActionSource(
    @JvmField val session: MessageSession,
    @JvmField val frame: FramePlan,
    /** The button or tappable block tapped; null for a tap on the whole message or slide. */
    @JvmField val block: PlacedBlock?,
    @JvmField val context: Context,
    /** The part of a story the tap was on; null anywhere else. */
    @JvmField val partId: String? = null,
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

    /**
     * A tap landed just above the indicator, on nothing of the slide that takes taps, at [x] across the carousel:
     * it counts as a tap on the indicator, whose own strip is lower than a finger needs.
     */
    fun tapNear(x: Float) {}
}

/**
 * A view that shows several slides with one in front (a carousel). Whoever counts views asks it, so that a slide,
 * or a message of a place that rotates several, is only counted while it is the one the person is looking at.
 */
internal interface SlideHost {
    /**
     * Main thread. True while the slide in front (at least half of it in view) belongs to the message
     * [messageId] and, when [slideId] isn't null, is that slide.
     */
    fun inFront(messageId: String, slideId: String?): Boolean
}

/** Hears what happens to messages on screen (views, time on screen, dismissals, slides), to report events. */
internal interface DisplayListener {
    /**
     * A message's views were attached. [showId] names this showing. A pop-up that comes back on a screen rebuilt
     * after a rotation is reported hidden and then shown again with the same [showId]: one showing, not two.
     */
    fun onShown(ref: MessageRef, showId: Long, view: View) {}
    fun onHidden(ref: MessageRef, showId: Long, reason: String) {}

    /**
     * A message that is up was drawn again as it is now (another language or theme, light or dark, a new width):
     * the same showing, in new views. Nothing was hidden and nothing new is shown.
     */
    fun onRedrawn(ref: MessageRef, showId: Long, view: View) {}

    /** The slide of a carousel that is in front: the first one when the carousel is shown, then each one moved to. */
    fun onSlide(ref: MessageRef, showId: Long, slideId: String?, index: Int) {}
}

/** Adds what a story shows over its parts: the progress bars, the header, the close button, next and back. */
internal interface StoryChrome {
    /**
     * Main thread, as a story's frame goes up. Adds its views with [StoryFrameView.addChrome] and returns what the
     * player tells about the story as it plays, or null. [controls] move the story; they may be called from a tap.
     */
    fun decorate(frame: StoryFrameView, story: Story, controls: StoryControls): StoryProgress?
}

/** What a story's own controls can do. Main thread. */
internal interface StoryControls {
    fun next()
    fun previous()
    fun close()
}

/** Told how a story is getting on, to draw its progress. Main thread. */
internal interface StoryProgress {
    /**
     * Part [index] of [count] is up, [elapsedMs] of its [durationMs] gone, and its time is [running] or standing
     * still. Called whenever any of that changes; while it runs, time goes on by the clock from [elapsedMs].
     */
    fun onPart(index: Int, count: Int, durationMs: Long, elapsedMs: Long, running: Boolean)

    /**
     * [on]: parts don't move on by themselves (the phone is set to remove animations, or a screen reader or
     * another accessibility service is in use), so next and back buttons must be on show.
     */
    fun onAssist(on: Boolean)
}

/** Hears how far people get in a story. No word of a story and nothing about the person is in any of it. */
internal interface StoryListener {
    /** Part [index] of [count] came up. [first]: this showing of the story hadn't got as far before. */
    fun onPart(ref: MessageRef, showId: Long, partId: String, index: Int, count: Int, first: Boolean) {}

    /**
     * The story left the screen while part [index] was up, for [reason] (see [StoryHost]). [watched]: its last
     * part had run to its end, or the person had tapped on past it.
     */
    fun onLeft(ref: MessageRef, showId: Long, partId: String?, index: Int, reason: String, watched: Boolean) {}
}
