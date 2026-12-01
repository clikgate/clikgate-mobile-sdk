package com.clikgate.messages.internal.place

import android.animation.ValueAnimator
import android.graphics.Rect
import android.view.View
import android.view.ViewGroup
import com.clikgate.messages.ClikgatePlaceView
import com.clikgate.messages.internal.carousel.CarouselSlide
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.host.Motion
import com.clikgate.messages.internal.layout.CarouselSettings
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.runtime.ActionSource
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.runtime.PlaceContent
import com.clikgate.messages.internal.runtime.Prepared
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.MessageThreads

/**
 * What a place does, behind [ClikgatePlaceView].
 *
 * - **Empty means gone:** with nothing to show the place is `GONE`, so it takes no height and its margins take
 *   none either: no gap, no placeholder. (Only while it doesn't know its width yet, on an active module, is it
 *   there with zero height for a moment.)
 * - **No jumps:** a message is planned and its images decoded before the place changes at all, so the place goes
 *   straight to its final height, in one short animation (none with animations off). Nothing loads afterwards,
 *   so the height never changes again while the message is up; a carousel has the height of its tallest slide.
 * - **Gone screens:** every answer carries the request number it belongs to. An answer for an older request, or
 *   for a place that has left its window, is dropped and its session ended, so nothing is drawn into a screen
 *   that is gone and nothing is kept alive by it.
 *
 * Main thread only.
 */
internal class PlaceController(private val view: ClikgatePlaceView) {
    private class Shown(
        val sessions: List<MessageSession>,
        val content: View,
        val height: Int,
        /** The messages, how they look and the width they were drawn for. */
        val key: String,
        /** The messages alone: the same ones drawn again are the same showing. */
        val refs: String,
        val showId: Long,
    ) {
        /** Whoever listens has been told this showing is up (so it is told when it ends, and only then). */
        var announced = false
    }

    var key: String? = null
        set(value) {
            if (field == value) return
            field = value
            if (attached) refresh()
        }

    /** What the app asked for with `setVisibility`. The place is shown only when this is VISIBLE and it has a message. */
    var wanted: Int = View.VISIBLE
        set(value) {
            field = value
            applyVisibility()
        }

    private var attached = false
    private var request = 0
    private var shown: Shown? = null
    private var pending: List<MessageSession> = emptyList()
    private var widthKnown = 0
    private var animator: ValueAnimator? = null

    /** The height the place takes right now (it moves during the short animation). */
    var height: Int = 0
        private set

    val content: View? get() = shown?.content
    val hasMessage: Boolean get() = shown != null

    fun attached() {
        attached = true
        MessagesRuntime.places.add(this)
        MessagesRuntime.tracker.noticed(view.context)
        refresh()
    }

    fun detached() {
        attached = false
        MessagesRuntime.places.remove(this)
        request++
        endPending()
        take(null, animate = false)
    }

    /** The place got a width (or a new one). */
    fun measuredWidth(width: Int) {
        if (width <= 0 || width == widthKnown) return
        val first = widthKnown == 0
        widthKnown = width
        // After this layout pass
        if (attached && (first || shown != null)) MessageThreads.postMain({ if (attached) refresh() })
    }

    /** The screen's shape changed while the place was gone: its width must be measured again. */
    fun configurationChanged() {
        if (shown == null) widthKnown = 0
        if (attached) refresh()
    }

    /**
     * Asks what the place shows now and brings it in. Called when the place is attached, gets a width, its key
     * changes, or anything that decides messages changes (the manifest, the language, a limit, the off switches).
     */
    fun refresh() {
        if (!Guard.mainDo(GuardSite.PRESENT, null) { refreshGuarded() }) empty()
    }

    /** One of the place's own view callbacks failed: after this pass, the place is emptied. */
    fun broke() {
        request++
        MessageThreads.postMain({ empty() })
    }

    /**
     * Whatever went wrong on the way to a message, the place ends up empty and gone: never visible with nothing
     * in it, never waiting for an answer that won't come.
     */
    private fun empty() {
        if (!Guard.mainDo(GuardSite.PRESENT, null) { take(null, animate = false) }) {
            // Even that failed: at the very least the place is out of the layout
            try {
                shown = null
                height = 0
                view.setVisibilityInternal(if (wanted == View.VISIBLE) View.GONE else wanted)
            } catch (_: Throwable) {
            }
        }
    }

    private fun refreshGuarded() {
        val id = ++request
        endPending()
        val place = key
        val source = MessagesRuntime.source
        if (!attached || place == null || source == null || !MessagesRuntime.mayShow) return take(null, animate = shown != null)
        if (widthKnown <= 0) {
            // Be there, with no height, long enough to learn the width
            applyVisibility(measuring = true)
            return
        }
        val width = widthKnown
        // If the question can't be asked or the answer breaks, the place is simply empty (never left waiting)
        val lost = { MessageThreads.onMain { if (id == request) empty() } }
        MessageThreads.onState(lost) {
            val content = source.forPlace(place, width)
            MessageThreads.onMain {
                if (id == request && attached && !Guard.mainDo(GuardSite.PRESENT, null) { prepare(id, content) }) empty()
            }
        }
    }

    private fun prepare(id: Int, content: PlaceContent?) {
        val requests = content?.requests.orEmpty().take(MAX_ROTATING)
        if (requests.isEmpty()) return take(null, animate = true)
        val refs = requests.joinToString("|") { it.ref.key }
        // The same messages are drawn again when anything about how they look has changed
        val wantedKey = refs + "~" + requests.joinToString("|") { it.look + ":" + it.input.look() } + "@" + widthKnown
        if (shown?.key == wantedKey) return
        val pipeline = MessagesRuntime.pipeline
        val sessions = requests.map { MessageSession(it.ref) }
        pending = sessions
        val ready = arrayOfNulls<Prepared>(requests.size)
        var left = requests.size
        val settle = fun() {
            // Exactly when the last one has answered (sessions that end later don't count again)
            if (--left != 0 || id != request) return
            val answers = ready.filterNotNull().filter { it.plan.frames.isNotEmpty() && it.session.alive }
            if (!Guard.mainDo(GuardSite.PRESENT, null) { build(id, sessions, answers, content?.rotation, wantedKey, refs) }) empty()
        }
        for ((i, r) in requests.withIndex()) {
            val session = sessions[i]
            // However the session ends before its answer arrives, it is counted once
            var counted = false
            val once = {
                if (!counted) {
                    counted = true
                    settle()
                }
            }
            session.onHide = Runnable { once() }
            pipeline.prepare(session, r.input) { prepared ->
                ready[i] = prepared
                once()
            }
        }
    }

    private fun build(
        id: Int, sessions: List<MessageSession>, ready: List<Prepared>, rotation: CarouselSettings?, key: String, refs: String,
    ) {
        if (id != request || !attached) return endAll(sessions)
        // Sessions whose message had nothing to show are done
        for (s in sessions) if (ready.none { it.session === s }) s.close()
        if (ready.isEmpty()) {
            pending = emptyList()
            return take(null, animate = true)
        }
        val live = ready.map { it.session }
        // The messages that are up, drawn again, are the same showing (looked at in the moment they are put in)
        val showing = { shown?.takeIf { it.refs == refs }?.showId ?: MessagesRuntime.nextShowId() }
        val slides = ArrayList<CarouselSlide>()
        for (p in ready) for (frame in p.plan.frames) slides.add(CarouselSlide(frame, mountContext(p, frame)))
        val first = ready[0]
        if (slides.size == 1) {
            val slide = slides[0]
            // If the message ends while its views are being built, the place is simply empty: also when it was
            // being drawn again (what the message is now can't be shown, so its earlier drawing goes too)
            live[0].onHide = Runnable { if (id == request && shown.let { it == null || it.refs == refs }) empty() }
            MessagesRuntime.mounter.mount(view.context, slide.frame, slide.ctx) { surface ->
                if (id != request || !attached) return@mount endAll(live)
                take(Shown(live, surface, slide.frame.heightPx, key, refs, showing()), animate = true)
            }
            return
        }
        val settings = rotation ?: first.plan.carousel
        if (settings == null) {
            endAll(live)
            return take(null, animate = false)
        }
        val showId = showing()
        val before = (shown?.takeIf { it.showId == showId }?.content as? CarouselView)?.current ?: 0
        val carousel = CarouselView(view.context, MessagesRuntime.mounter)
        // One message's slides share its session; rotating messages each have their own
        carousel.session = if (live.size == 1) live[0] else null
        val slideHeight = slides.maxOf { it.frame.heightPx }
        val bar = MessagesRuntime.carouselChrome?.indicator(view.context, slides.size, settings, carousel::show)
        carousel.setSlides(slides, settings, slides[0].frame.widthPx, slideHeight, bar)
        carousel.underOverlay = MessagesRuntime.overlayShowing
        carousel.appInFront = MessagesRuntime.tracker.foreground
        carousel.onPage = { index ->
            slides.getOrNull(index)?.let { MessagesRuntime.display?.onSlide(it.ctx.session.ref, showId, it.frame.slideId, index) }
        }
        if (live.size > 1) {
            // A rotating message that ends takes only its own slides out
            for (s in live) {
                s.onHide = Runnable {
                    var left = carousel.count
                    for (slide in slides.filter { it.ctx.session === s }) left = carousel.removeSlide(slide)
                    if (left == 0 && shown?.content === carousel) take(null, animate = true)
                }
            }
        }
        // Drawn again, it stays on the slide it was on
        if (before in 1 until slides.size) carousel.jumpTo(before)
        val next = Shown(live, carousel, slideHeight + (bar?.heightPx ?: 0), key, refs, showId)
        val redrawn = shown?.showId == showId
        take(next, animate = true)
        // The slide in front when the carousel comes up is seen too
        if (shown === next && !redrawn) {
            slides.getOrNull(carousel.current)?.let {
                MessagesRuntime.display?.onSlide(it.ctx.session.ref, showId, it.frame.slideId, carousel.current)
            }
        }
    }

    private fun mountContext(p: Prepared, frame: FramePlan): MountContext =
        MountContext(p.session, frame, p.input.env, p.input.texts, p.bitmaps) { action, block -> act(p.session, frame, action, block) }

    private fun act(session: MessageSession, frame: FramePlan, action: SafeAction, block: PlacedBlock?) {
        if (!session.alive) return
        val close = if (action.kind == SafeAction.Kind.CLOSE) true else
            MessagesRuntime.actions?.perform(action, ActionSource(session, frame, block, view.context)) ?: false
        if (close) {
            val s = shown
            if (s != null && session in s.sessions && s.sessions.size == 1) take(null, animate = true, reason = "close") else session.close()
        }
    }

    /** The carousels in this place stop moving by themselves under a pop-up and in the background. */
    fun surroundings(underOverlay: Boolean, appInFront: Boolean) {
        (shown?.content as? CarouselView)?.let {
            it.underOverlay = underOverlay
            it.appInFront = appInFront
        }
    }

    // ------------------------------------------------------------------------------------------ swapping

    private fun endPending() {
        val old = pending
        pending = emptyList()
        val keep = shown?.sessions.orEmpty()
        for (s in old) if (s !in keep) s.close()
    }

    private fun endAll(sessions: List<MessageSession>) {
        for (s in sessions) s.close()
        if (pending === sessions || pending.all { it in sessions }) pending = emptyList()
    }

    /**
     * Puts [coming] in the place of what is shown (null: nothing), moving the height there in one go. A message
     * that has ended by the time it would be put in (or ends while the old one is taken out) leaves the place empty.
     */
    private fun take(coming: Shown?, animate: Boolean, reason: String = "gone") {
        val next = coming?.takeIf { c -> c.sessions.any { it.alive } }
        val old = shown
        if (old == null && next == null) {
            setHeight(0)
            applyVisibility()
            return
        }
        pending = emptyList()
        shown = next
        // The same showing drawn again (a new look, a new width) is neither hidden nor shown: only its views change
        val redrawn = old != null && next != null && old.showId == next.showId
        if (next != null) {
            next.announced = redrawn
            // From here on a single message's end empties the place, whenever it comes: also while the old drawing
            // is being taken out
            if (next.sessions.size == 1) next.sessions[0].onHide = Runnable { if (shown === next) take(null, animate = false) }
        }
        if (old != null) {
            view.removeContent(old.content)
            for (s in old.sessions) {
                s.onHide = null
                s.close()
            }
            if (!redrawn && old.announced) MessagesRuntime.display?.onHidden(old.sessions[0].ref, old.showId, reason)
        }
        if (next != null) {
            // It ended while the old drawing was taken out: the place has already been emptied
            if (shown !== next) return
            view.addContent(next.content)
            // It can end in the very moment it is attached, too
            if (shown !== next) return
            MessagesRuntime.pipeline.let { p -> for (s in next.sessions) p.shown(s) }
            val display = MessagesRuntime.display
            next.announced = true
            if (redrawn) display?.onRedrawn(next.sessions[0].ref, next.showId, next.content)
            else display?.onShown(next.sessions[0].ref, next.showId, next.content)
        }
        applyVisibility()
        moveHeight(shown?.height ?: 0, animate && attached)
    }

    private fun moveHeight(target: Int, animate: Boolean) {
        animator?.cancel()
        animator = null
        if (!animate || target == height || !Motion.animationsOn(view.context) || !view.isLaidOut) {
            setHeight(target)
            applyVisibility()
            (shown?.content as? CarouselView)?.recheck()
            return
        }
        val a = ValueAnimator.ofInt(height, target)
        a.duration = MOVE_MS
        a.addUpdateListener { Guard.mainDo(GuardSite.ANIMATION, null) { setHeight(it.animatedValue as Int) } }
        a.addListener(object : android.animation.AnimatorListenerAdapter() {
            override fun onAnimationEnd(animation: android.animation.Animator) {
                if (animator === a) {
                    animator = null
                    setHeight(target)
                    applyVisibility()
                    // Fully open now: a carousel that waited to be in view may start moving
                    (shown?.content as? CarouselView)?.recheck()
                }
            }
        })
        animator = a
        a.start()
    }

    private fun setHeight(value: Int) {
        // While the place is lower than its message, the message is cut at the place's edge, so it never covers
        // what is below (a place lets its content paint outside it otherwise, for shadows)
        val full = shown?.height ?: 0
        val clip = if (value < full) Rect(-CLIP_REACH, -CLIP_REACH, CLIP_REACH, value) else null
        if (height == value && view.clipBounds == clip) return
        height = value
        view.clipBounds = clip
        view.requestLayout()
    }

    private fun applyVisibility(measuring: Boolean = false) {
        val there = shown != null || height > 0 || animator != null || measuring
        view.setVisibilityInternal(if (wanted == View.VISIBLE && !there) View.GONE else wanted)
    }

    companion object {
        /** A place that shows eligible messages as a carousel shows at most this many. */
        const val MAX_ROTATING = 5
        private const val CLIP_REACH = 1 shl 20
        private const val MOVE_MS = 200L
    }
}
