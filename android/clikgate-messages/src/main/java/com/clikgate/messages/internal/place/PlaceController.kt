package com.clikgate.messages.internal.place

import android.animation.ValueAnimator
import android.graphics.Rect
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import com.clikgate.messages.ClikgatePlaceView
import com.clikgate.messages.internal.carousel.CarouselSlide
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.host.ActivityTracker
import com.clikgate.messages.internal.host.Motion
import com.clikgate.messages.internal.layout.CarouselSettings
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.runtime.ActionSource
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.runtime.PlaceContent
import com.clikgate.messages.internal.runtime.Prepared
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.story.StoryCirclesView
import com.clikgate.messages.internal.story.StoryRow

/**
 * What a place does, behind [ClikgatePlaceView].
 *
 * - **Empty means gone:** with nothing to show the place is `GONE`, so it takes no height and its margins take
 *   none either: no gap, no placeholder. It learns its width without showing itself, from its parent's width and
 *   its own margins. Only where that can't tell (a width of "wrap content", a weight) is it there with zero
 *   height for one layout pass, to be measured.
 * - **No jumps:** a message is planned and its images decoded before the place changes at all, so the place goes
 *   straight to its final height, in one short animation (none with animations off). Nothing loads afterwards,
 *   so the height never changes again while the message is up; a carousel has the height of its tallest slide.
 * - **Gone screens:** every answer carries the request number it belongs to. An answer for an older request, or
 *   for a place that has left its window, is dropped and its session ended, so nothing is drawn into a screen
 *   that is gone and nothing is kept alive by it.
 * - **One showing:** the same messages drawn again are the same showing, also when the screen itself was rebuilt
 *   in between (a rotation, dark mode, a new text size: the place on the new screen goes on where the old one
 *   stopped), and when the views were given back for memory while the app was in the background.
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
        /** A row of story circles: no message's showing. */
        val circles: Boolean = false,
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

    /** Visible with no height, for one layout pass, to learn the width. */
    private var measuring = false
    private var parentWait: View.OnLayoutChangeListener? = null

    /** The messages and the showing that went while the app was in the background (given back for memory). */
    private var held: Pair<String, Long>? = null

    /**
     * Told the height the place is going to, in pixels, and whether it is on its way there (true) or there
     * (false): once for each change. For a host that lays the place out itself and gives it its room.
     */
    var onHeight: ((heightPx: Int, moving: Boolean) -> Unit)? = null
        set(value) {
            field = value
            toldHeight = -1
            // A place that already holds a message says so at once
            val s = shown
            if (value != null && s != null) tellHeight(s.height, animator != null)
        }
    private var toldHeight = -1
    private var toldMoving = false

    /**
     * The place's host takes it out of its screen and puts it back as it pleases (a view tree made again, a tab
     * switched): the same place with the same messages that is back within a few seconds goes on with the showing
     * it left, as on a screen that is rebuilt, so a view isn't counted twice.
     */
    @JvmField
    var remounts = false

    /**
     * The screen of the app this place sits on, when its host says so (an app whose screens share one window: a
     * screen under another is still attached and shown). While the app is on another screen, what the place shows
     * is seen by nobody and counts no view. Null: the place is on the screen in front, whichever that is.
     */
    var screen: String? = null
        set(value) {
            if (field == value) return
            field = value
            // The place is listed under its own screen from now on
            if (attached) refresh()
        }

    /**
     * The session of the message in the place when it holds exactly one (one message's carousel included): the
     * place's own measure, layout, draw and touch are that message's, so a failure or a slow call there is
     * traced to it. Null when the place is empty or rotates several messages.
     */
    val session: MessageSession? get() = shown?.sessions?.singleOrNull()

    /** The height the place takes right now (it moves during the short animation). */
    var height: Int = 0
        private set

    val content: View? get() = shown?.content
    val hasMessage: Boolean get() = shown != null

    /** A message is in the place and the place has stopped moving: it is as high as it is going to be. */
    val settled: Boolean get() = shown.let { it != null && animator == null && height == it.height }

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
        stopWaitingForParent()
        val s = shown
        val place = key
        // The screen is being rebuilt (a rotation, dark mode, a new text size), or the place's host takes it out
        // and puts it back: the place with this name that comes next goes on with the same showing
        if (s != null && place != null && (remounts || ActivityTracker.activityOf(view.context)?.isChangingConfigurations == true)) {
            keep("$place|${s.refs}", s.showId)
        }
        take(null, animate = false)
        held = null
        measuring = false
    }

    /** The place was measured: [width] is what it got (0 when its parent gave it none). */
    fun measuredWidth(width: Int) {
        if (width <= 0) {
            // A parent that gives no width can't hold a message: after this one pass the place is gone again
            if (measuring) MessageThreads.postMain({ Guard.mainDo(GuardSite.PRESENT, null) { stopMeasuring() } })
            return
        }
        if (width == widthKnown) return
        val first = widthKnown == 0
        widthKnown = width
        // After this layout pass
        if (attached && (first || shown != null)) MessageThreads.postMain({ if (attached) refresh() })
    }

    private fun stopMeasuring() {
        if (!measuring) return
        measuring = false
        applyVisibility()
    }

    /**
     * The width the place will get, worked out without showing it: a fixed width, or its parent's inner width
     * less its own margins when it is as wide as its parent. [WIDTH_LATER] while the parent hasn't been laid out
     * yet, 0 when only a real measure can tell.
     */
    private fun widthFromParent(): Int {
        val params = view.layoutParams ?: return 0
        val outer = when {
            params.width > 0 -> params.width
            params.width == ViewGroup.LayoutParams.MATCH_PARENT -> {
                val parent = view.parent as? ViewGroup ?: return 0
                if (!parent.isLaidOut || parent.width <= 0) return WIDTH_LATER
                val margins = params as? ViewGroup.MarginLayoutParams
                parent.width - parent.paddingLeft - parent.paddingRight - (margins?.leftMargin ?: 0) - (margins?.rightMargin ?: 0)
            }
            else -> return 0
        }
        return maxOf(0, outer - view.paddingLeft - view.paddingRight)
    }

    /** Asks again once the parent has been laid out (the place stays gone meanwhile). */
    private fun waitForParent() {
        if (parentWait != null) return
        val parent = view.parent as? View ?: return
        val listener = View.OnLayoutChangeListener { _, _, _, _, _, _, _, _, _ ->
            Guard.mainDo(GuardSite.CALLBACK, null) {
                stopWaitingForParent()
                // After this layout pass
                MessageThreads.postMain({ if (attached) refresh() })
            }
        }
        parentWait = listener
        parent.addOnLayoutChangeListener(listener)
    }

    private fun stopWaitingForParent() {
        val listener = parentWait ?: return
        parentWait = null
        (view.parent as? View)?.removeOnLayoutChangeListener(listener)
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
     * The host's own code around the place failed: every message the place shows or is preparing ends as failed
     * for [reason] (reported once, and kept away for the rest of the launch, as any failure), and the place is
     * emptied. Main thread.
     */
    fun fail(reason: SkipReason) {
        request++
        val sessions = shown?.sessions.orEmpty() + pending
        // One failure of the host's, however many messages the place rotates: each is reported and kept away, and
        // the failure counts once
        for ((i, s) in sessions.withIndex()) s.fail(reason, expected = i > 0)
        empty()
    }

    /** Tells the host where the place's height is going, once for each change. */
    private fun tellHeight(target: Int, moving: Boolean) {
        val listener = onHeight ?: return
        if (target == toldHeight && moving == toldMoving) return
        toldHeight = target
        toldMoving = moving
        Guard.mainDo(GuardSite.CALLBACK, null) { listener(target, moving) }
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
            val width = widthFromParent()
            if (width == WIDTH_LATER) return waitForParent()
            if (width <= 0) {
                // Only a measure can tell: be there, with no height, for one layout pass
                measuring = true
                applyVisibility()
                return
            }
            widthKnown = width
        }
        if (measuring) {
            measuring = false
            applyVisibility()
        }
        val width = widthKnown
        val on = screen
        val showing = showingNow(place)
        // If the question can't be asked or the answer breaks, the place is simply empty (never left waiting)
        val lost = { MessageThreads.onMain { if (id == request) empty() } }
        MessageThreads.onState(lost) {
            val content = source.forPlace(place, width, on, showing)
            MessageThreads.onMain {
                if (id == request && attached && !Guard.mainDo(GuardSite.PRESENT, null) { prepare(id, content) }) empty()
            }
        }
    }

    /**
     * The messages whose showing in this place is going on: those that are up, those taken down while the app
     * was away, and those a place of this name left moments ago to come back (a rebuilt screen, a host's remount).
     */
    private fun showingNow(place: String): Set<String> {
        val ids = HashSet<String>()
        shown?.sessions?.forEach { ids.add(it.ref.messageId) }
        held?.first?.let { idsOf(it, ids) }
        val now = SystemClock.uptimeMillis()
        val mine = "$place|"
        for ((name, entry) in kept) if (entry[1] >= now && name.startsWith(mine)) idsOf(name.substring(mine.length), ids)
        return ids
    }

    /** The message ids in a showing's list of messages (`id:version|id:version`). */
    private fun idsOf(refs: String, into: HashSet<String>) {
        for (ref in refs.split('|')) into.add(ref.substringBefore(':'))
    }

    private fun prepare(id: Int, content: PlaceContent?) {
        content?.circles?.let { return circles(it) }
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
        // Prepares the messages at [which] ([shared]: at that height, L63) and calls [then] exactly when the last
        // of them has answered (sessions that end later don't count again)
        fun round(which: List<Int>, shared: Double, then: () -> Unit) {
            var left = which.size
            for (i in which) {
                val session = sessions[i]
                // However the session ends before its answer arrives, it is counted once
                var counted = false
                val once = {
                    if (!counted) {
                        counted = true
                        if (--left == 0 && id == request) then()
                    }
                }
                session.onHide = Runnable { once() }
                // Once more at the shared height: with the words as they were filled in the first time
                val given = ready[i]?.input ?: requests[i].input
                val input = if (shared.isNaN()) given else RenderInput(given.format, given.content, given.texts, given.images, given.policy, given.env, shared)
                pipeline.prepare(session, input) { prepared ->
                    ready[i] = prepared
                    once()
                }
            }
        }
        val show = {
            val answers = ready.filterNotNull().filter { it.plan.frames.isNotEmpty() && it.session.alive }
            if (!Guard.mainDo(GuardSite.PRESENT, null) { build(id, sessions, answers, content?.rotation, wantedKey, refs) }) empty()
        }
        round(requests.indices.toList(), Double.NaN) {
            // L63: the messages of a rotating place share the height of the tallest, compared in device units. A
            // shorter one is prepared once more at that height, as the same showing (its pictures are the same ones)
            val heights = DoubleArray(requests.size) { i ->
                val p = ready[i]
                if (p == null || p.plan.frames.isEmpty() || !p.session.alive) Double.NaN else p.plan.frames[0].let { it.heightUnits * p.plan.env.scale(it.mode) }
            }
            var tallest = 0.0
            var there = 0
            for (h in heights) if (!h.isNaN()) {
                there++
                if (h > tallest) tallest = h
            }
            val shorter = if (there < 2) emptyList() else requests.indices.filter { tallest - heights[it] > SAME_HEIGHT }
            if (shorter.isEmpty()) show() else round(shorter, tallest, show)
        }
    }

    /**
     * The circles of the place's stories. Showing them is no view of any story: nobody is told they are up, and
     * the same row again changes nothing.
     */
    private fun circles(row: StoryRow) {
        val key = "stories~" + row.key + "@" + widthKnown
        if (shown?.key == key) return
        // A crash in the row ends its session, which empties the place
        val session = MessageSession(row.circles[0].ref)
        val view = StoryCirclesView(this.view.context, row, session)
        view.measure(View.MeasureSpec.makeMeasureSpec(maxOf(1, widthKnown), View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED))
        take(Shown(listOf(session), view, view.measuredHeight, key, "stories", MessagesRuntime.nextShowId(), circles = true), animate = true)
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
        // The messages that are up, drawn again, are the same showing (looked at in the moment they are put in):
        // also when they went for memory in the background, and when the screen was rebuilt around them
        val showing = {
            shown?.takeIf { it.refs == refs }?.showId
                ?: held?.takeIf { it.first == refs }?.second
                ?: this.key?.let { resume("$it|$refs") }
                ?: MessagesRuntime.nextShowId()
        }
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
        // The slide is as wide as the place gives it (L5); a frame that may not grow that wide (L3) sits in its middle
        val slideWidth = first.input.env.let { LayoutEngine.slideWidth(it.availableWidthPx, if (live.size == 1) settings else null, it.density, slides.size) }
        carousel.setSlides(slides, settings, slideWidth, slideHeight, bar)
        carousel.underOverlay = MessagesRuntime.overlayShowing
        carousel.appInFront = MessagesRuntime.tracker.foreground
        // Asked of the carousel itself: a slide taken out since (its message ended) moves the others up
        carousel.onPage = { index ->
            carousel.slideAt(index)?.let { MessagesRuntime.display?.onSlide(it.ctx.session.ref, showId, it.frame.slideId, index) }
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
            carousel.slideAt(carousel.current)?.let {
                MessagesRuntime.display?.onSlide(it.ctx.session.ref, showId, it.frame.slideId, carousel.current)
            }
        }
    }

    private fun mountContext(p: Prepared, frame: FramePlan): MountContext =
        MountContext(p.session, frame, p.input.env, p.input.texts, p.bitmaps) { action, block -> act(p.session, frame, action, block) }
            // L40: a countdown that hides at its end has ended: the message is laid out again, as the same showing
            .also { it.onCountdownEnd = Runnable { refresh() } }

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
        // Taken down while the app is away (its views and images given back for memory): the same messages coming
        // back when the person returns are the showing they left, not a new one
        held = if (next == null && old != null && !MessagesRuntime.tracker.foreground) old.refs to old.showId else null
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
            if (!redrawn && old.announced && !old.circles) MessagesRuntime.display?.onHidden(old.sessions[0].ref, old.showId, reason)
        }
        if (next != null) {
            // It ended while the old drawing was taken out: the place has already been emptied
            if (shown !== next) return
            view.addContent(next.content)
            // It can end in the very moment it is attached, too
            if (shown !== next) return
            if (!next.circles) {
                MessagesRuntime.pipeline.let { p -> for (s in next.sessions) p.shown(s) }
                val display = MessagesRuntime.display
                next.announced = true
                if (redrawn) display?.onRedrawn(next.sessions[0].ref, next.showId, next.content)
                else display?.onShown(next.sessions[0].ref, next.showId, next.content)
            }
        }
        applyVisibility()
        moveHeight(shown?.height ?: 0, animate && attached)
    }

    private fun moveHeight(target: Int, animate: Boolean) {
        animator?.cancel()
        animator = null
        // On a screen that hasn't been laid out yet (it is just opening) the place is simply at its height
        if (!animate || target == height || !Motion.animationsOn(view.context) || !onALaidOutScreen()) {
            setHeight(target)
            applyVisibility()
            (shown?.content as? CarouselView)?.recheck()
            tellHeight(target, false)
            return
        }
        tellHeight(target, true)
        val a = ValueAnimator.ofInt(height, target)
        a.duration = MOVE_MS
        a.addUpdateListener { Guard.mainDo(GuardSite.ANIMATION, null) { setHeight((it.animatedValue as Int?)!!) } }
        a.addListener(object : android.animation.AnimatorListenerAdapter() {
            override fun onAnimationEnd(animation: android.animation.Animator) {
                Guard.mainDo(GuardSite.ANIMATION, null) {
                    if (animator === a) {
                        animator = null
                        setHeight(target)
                        applyVisibility()
                        // Fully open now: a carousel that waited to be in view may start moving
                        (shown?.content as? CarouselView)?.recheck()
                        tellHeight(target, false)
                    }
                }
            }
        })
        animator = a
        a.start()
    }

    /** True when the screen around the place has been laid out (the place itself may have been gone until now). */
    private fun onALaidOutScreen(): Boolean = view.isLaidOut || (view.parent as? View)?.isLaidOut == true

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

    private fun applyVisibility() {
        val there = shown != null || height > 0 || animator != null || measuring
        view.setVisibilityInternal(if (wanted == View.VISIBLE && !there) View.GONE else wanted)
    }

    companion object {
        /** A place that shows eligible messages as a carousel shows at most this many. */
        const val MAX_ROTATING = 5
        private const val CLIP_REACH = 1 shl 20
        private const val MOVE_MS = 200L
        private const val WIDTH_LATER = -1

        /** How long a showing waits for the place on the rebuilt screen. */
        private const val KEEP_MS = 5_000L
        private const val KEPT_MOST = 16

        /** Showings whose screen is being rebuilt: place and messages, to the showing and until when it waits. Main thread. */
        private val kept = HashMap<String, LongArray>()

        private fun keep(name: String, showId: Long) {
            val now = SystemClock.uptimeMillis()
            kept.values.removeAll { it[1] < now }
            if (kept.size < KEPT_MOST) kept[name] = longArrayOf(showId, now + KEEP_MS)
        }

        private fun resume(name: String): Long? {
            val entry = kept.remove(name) ?: return null
            return if (SystemClock.uptimeMillis() <= entry[1]) entry[0] else null
        }

        /** Tests only. */
        fun resetForTests() = kept.clear()

        /** Two heights (device units) closer than this are the same height. */
        private const val SAME_HEIGHT = 1e-6
    }
}
