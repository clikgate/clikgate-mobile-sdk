package com.clikgate.messages.internal.host

import android.app.Activity
import android.os.Build
import android.view.View
import android.view.ViewGroup
import android.window.OnBackInvokedCallback
import android.window.OnBackInvokedDispatcher
import com.clikgate.messages.internal.carousel.CarouselSlide
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.layout.Dismiss
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MessagePlan
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.runtime.ActionPerformer
import com.clikgate.messages.internal.runtime.ActionSource
import com.clikgate.messages.internal.runtime.CarouselChrome
import com.clikgate.messages.internal.runtime.DisplayListener
import com.clikgate.messages.internal.runtime.MessagePipeline
import com.clikgate.messages.internal.runtime.OverlayChrome
import com.clikgate.messages.internal.runtime.Prepared
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.view.Mounter
import java.lang.ref.WeakReference

/** A bottom sheet, dialog or full-screen message to show over the screen in front. */
internal class OverlayRequest(
    @JvmField val ref: MessageRef,
    @JvmField val format: MessageFormat,
    /**
     * Main thread: may the message still come up? Asked at the last moment, just before its views are put on
     * the screen, because getting a message ready takes from a few frames to seconds and the screen in front
     * may have changed meanwhile (to one where no pop-up may show). False gives the message up, without a report.
     */
    @JvmField val allowed: () -> Boolean = { true },
    /**
     * True for a message of an inline format (a banner, a card, a carousel) that is shown out of its place, in a
     * sheet over the screen in front: what a paired phone does with a previewed message whose place isn't on the
     * screen ("Show it here"). Made with [sheet].
     *
     * The sheet stands on the bottom edge like a bottom sheet ([format] is [MessageFormat.BOTTOM_SHEET]) and is as
     * wide as one. It shows the message as its place would, every slide of a carousel included, under a strip
     * that holds the close button, so nothing covers the message. It can always be closed: by its close button, a
     * tap outside, a swipe down and the back button, whatever the message's own layout says about closing. No
     * picture is taken of a message out of its place ([com.clikgate.messages.internal.runtime.MessagePictures]).
     */
    @JvmField val outOfPlace: Boolean = false,
    /** For a sheet ([outOfPlace]): the colour of the sheet behind and above the message; 0 for the host's own. */
    @JvmField val surface: Int = 0,
    /**
     * State thread: everything the layout engine needs for a message [widthPx] wide, as things are now (the
     * language, the theme), or null to give up. Called again after a rotation, a resize and [OverlayHost.redraw].
     */
    @JvmField val build: (widthPx: Int) -> RenderInput?,
) {
    companion object {
        /**
         * [ref]'s message, of an inline format, in a sheet over the screen in front (see [outOfPlace]). [surface]
         * is the colour of the sheet around the message (the app's own background, from its theme); with 0 the
         * sheet is white, or near black when the message is drawn in its dark colours.
         */
        fun sheet(ref: MessageRef, surface: Int = 0, build: (widthPx: Int) -> RenderInput?): OverlayRequest =
            OverlayRequest(ref, MessageFormat.BOTTOM_SHEET, { true }, true, surface, build)
    }
}

/**
 * The overlay host: shows one bottom sheet, dialog or full-screen message at a time over the screen in front, and
 * takes it away again without leaving anything behind.
 *
 * - **Where:** a view added on top of the screen's own content (never a window of its own, so there is no window
 *   token to go stale and nothing to leak when the screen closes).
 * - **Back:** the back button and the back gesture close the message, in every format, before the app sees them.
 * - **Keyboard:** no message opens while the keyboard is up; if it comes up later the message stays above it.
 * - **Rotation, split screen, resizing, a new language or theme ([redraw]):** the message is planned again and
 *   swapped in; when the screen itself is rebuilt, the message comes back on the new one. It counts as the same
 *   showing. A message that can't be drawn again closes.
 * - **Screen closed, app in the background:** the message goes with its screen; work still running for it is
 *   dropped. The host holds screens only weakly. If the app takes the message's views out of its screen itself
 *   (it replaces its whole content), the message has ended too.
 * - **Leaving:** a message that was told to close goes, whatever becomes of its animation: nothing waits for an
 *   animation to end.
 * - **Screen readers:** while a message is up, the screen underneath is hidden from the screen reader, and focus
 *   returns to where it was when the message closes.
 *
 * Main thread only.
 */
internal class OverlayHost(
    private val tracker: ActivityTracker,
    private val pipeline: MessagePipeline,
    private val mounter: Mounter,
    /** The number of the next showing, from the one counter that places use too. */
    private val nextShowId: () -> Long,
) : ScreenListener {

    private class Showing(
        val request: OverlayRequest,
        val showId: Long,
        val session: MessageSession,
        val activity: WeakReference<Activity>,
        val frameWidth: Int,
        /** The width the message was planned for. */
        val width: Int,
    ) {
        var frame: OverlayFrameView? = null
        /** The slides of a carousel shown in a sheet ([OverlayRequest.outOfPlace]). */
        var carousel: CarouselView? = null
        var leaving = false
        var reason = REASON_GONE
        var back: Any? = null
        /** The drawing this one is to take the place of (a redraw, a new width), until it has. */
        var replacing: Showing? = null
        /** How the message looked when this drawing was planned ([RenderInput.look]). */
        @Volatile var look: String? = null
        var hidden: ArrayList<Pair<WeakReference<View>, Int>>? = null
        var focus: WeakReference<View>? = null
    }

    /** A message accepted for a screen that hasn't been laid out yet (just created, just rotated). */
    private class Waiting(val request: OverlayRequest, val showId: Long, val activity: WeakReference<Activity>) {
        var content: WeakReference<View>? = null
        var listener: View.OnLayoutChangeListener? = null
    }

    private var current: Showing? = null
    private var preparing: Showing? = null
    private var waiting: Waiting? = null
    private var comeBack: Pair<OverlayRequest, Long>? = null

    @JvmField var chrome: OverlayChrome? = null
    /** The indicator of a carousel shown in a sheet ([OverlayRequest.outOfPlace]). */
    @JvmField var carousels: CarouselChrome? = null
    @JvmField var actions: ActionPerformer? = null
    @JvmField var listener: DisplayListener? = null

    /**
     * Asked before anything is presented and again as a message's views go up: false while the app's host lets
     * no pop-up message over the app (see [withdraw]).
     */
    @JvmField var allowed: () -> Boolean = { true }

    /** True while a message is up or about to be (carousels stop moving by themselves under it). */
    val showing: Boolean get() = current != null || preparing != null || waiting != null

    /** True while a message's views are on the screen (what the places show is under it). */
    val covering: Boolean get() = current != null

    /** The message that is up and not on its way out, if any. */
    val shown: MessageRef? get() = current?.takeIf { !it.leaving }?.request?.ref

    /**
     * The message that is on its way but not on the screen yet (being prepared, or waiting for its screen to be
     * laid out), if any: what [cancelPending] would give up.
     */
    val pending: MessageRef? get() = waiting?.request?.ref ?: preparing?.takeIf { it.replacing == null }?.request?.ref

    /** Told when [showing] changes. */
    @JvmField var onChanged: (() -> Unit)? = null

    init {
        tracker.addListener(this)
    }

    /**
     * True when a message could open right now: the app's host lets pop-ups through, a usable screen is in front,
     * nothing else is up, and no keyboard.
     */
    fun canShow(): Boolean {
        if (showing || !allowed()) return false
        val activity = tracker.current ?: return false
        return usable(activity) && !keyboardUp(activity)
    }

    /** Shows [request] over the screen in front. False when it can't open now (see [canShow]). */
    fun show(request: OverlayRequest): Boolean {
        if (!canShow()) return false
        val activity = tracker.current ?: return false
        return present(activity, request, nextShowId(), null)
    }

    /**
     * Gives up a message that is on its way but not on the screen yet: one being prepared, or one waiting for
     * its screen to be laid out. Returns which message that was (so its trigger can be kept for later), or null
     * when none was on its way. A message that is up stays, and so does a new drawing of it.
     */
    fun cancelPending(): MessageRef? {
        var ref: MessageRef? = null
        waiting?.let {
            ref = it.request.ref
            stopWaiting(it)
        }
        val p = preparing
        if (p != null && p.replacing == null) {
            ref = p.request.ref
            p.session.close()
        }
        return ref
    }

    /**
     * Draws the message that is up again as its request builds it now (another language, another theme): the new
     * drawing takes the old one's place without anything closing, as the same showing. If the request gives up or
     * the new drawing can't be made, the message closes: what is up is what the message is now, or nothing.
     * False when no message is up, it is leaving, or another drawing of it is already on its way.
     */
    fun redraw(): Boolean = redraw(always = true)

    /**
     * [always] false: only when the message would look different now (the screen went dark, the text size
     * changed) is it drawn again; a drawing that would come out the same stays as it is.
     */
    private fun redraw(always: Boolean): Boolean {
        val s = current ?: return false
        if (s.leaving || preparing != null) return false
        val activity = s.activity.get() ?: return false
        if (!usable(activity)) return false
        return present(activity, s.request, s.showId, s, always)
    }

    /**
     * The app's host lets no pop-up message over the app any more: the one that is up leaves (it wasn't the person
     * who closed it), one on its way is given up, and none comes back on a screen that is being rebuilt. Returns
     * the message that was on its way, if any, so that its moment can be kept.
     */
    fun withdraw(): MessageRef? {
        comeBack = null
        val pending = cancelPending()
        dismiss(REASON_GONE)
        return pending
    }

    /** Closes the message that is up ([reason] goes to the events). */
    fun dismiss(reason: String) {
        val s = current ?: return
        if (s.leaving) return
        s.leaving = true
        s.reason = reason
        val frame = s.frame ?: return s.session.close()
        frame.leave(true) { s.session.close() }
        // Whatever becomes of the animation (cut short by another one, never run because the screen stopped
        // drawing), the message goes: a message that never left would take every touch on its screen for good
        if (s.session.alive) MessageThreads.postMain({ s.session.close() }, OverlayFrameView.LEAVE_MS + LEAVE_MARGIN_MS)
    }

    private fun usable(activity: Activity): Boolean =
        !activity.isFinishing && !activity.isDestroyed && activity.window != null &&
            !(Build.VERSION.SDK_INT >= 24 && activity.isInPictureInPictureMode)

    private fun content(activity: Activity): ViewGroup? = activity.findViewById(android.R.id.content) as? ViewGroup

    private fun keyboardUp(activity: Activity): Boolean {
        val root = content(activity) ?: return false
        return WindowEdges.read(root, IntArray(4))
    }

    private fun present(activity: Activity, request: OverlayRequest, showId: Long, replace: Showing?, always: Boolean = true): Boolean {
        // However it got here (a new message, one drawn again, one coming back on a rebuilt screen)
        if (!allowed()) return false
        val content = content(activity)
        if (content == null) {
            // A screen without the usual content frame can't hold a pop-up
            Safety.note(request.ref, SkipReason.HOST_UNAVAILABLE)
            return false
        }
        val w = content.width
        val h = content.height
        // A screen that was only just created (or rebuilt after a rotation) has no size yet: wait for its layout
        if (w <= 0 || h <= 0) return replace == null && waitForLayout(activity, content, request, showId)
        val box = insetsOf(content)
        val density = activity.resources.displayMetrics.density
        val width = OverlayFrameView.availableWidth(request.format, w - box[0] - box[2], density)
        val session = MessageSession(request.ref)
        val s = Showing(request, showId, session, WeakReference(activity), w, width)
        s.replacing = replace
        session.onHide = Runnable { remove(s) }
        preparing = s
        changed()
        // If this is lost, the session ends and the host is free again (never stuck waiting for a message)
        MessageThreads.onState({ session.close() }) {
            val input = Guard.run(GuardSite.CALLBACK, session, null) { request.build(width) }
            if (input == null) return@onState session.close()
            val look = input.look()
            if (!always && replace != null && replace.look == look && replace.frameWidth == s.frameWidth) {
                // Drawn again it would come out the same: the drawing that is up stays
                MessageThreads.onMain {
                    s.replacing = null
                    session.close()
                }
                return@onState
            }
            s.look = look
            pipeline.prepare(session, input) { attach(s, it, replace) }
        }
        return true
    }

    private fun waitForLayout(activity: Activity, content: View, request: OverlayRequest, showId: Long): Boolean {
        if (waiting != null) return false
        val wait = Waiting(request, showId, WeakReference(activity))
        val listener = View.OnLayoutChangeListener { _, left, top, right, bottom, _, _, _, _ ->
            Guard.mainDo(GuardSite.CALLBACK, null) {
                if (right - left > 0 && bottom - top > 0 && waiting === wait) {
                    stopWaiting(wait)
                    // After this layout pass
                    MessageThreads.postMain({
                        Guard.mainDo(GuardSite.PRESENT, null) {
                            if (!showing && tracker.current === activity && usable(activity)) present(activity, request, showId, null)
                        }
                    })
                }
            }
        }
        wait.content = WeakReference(content)
        wait.listener = listener
        content.addOnLayoutChangeListener(listener)
        waiting = wait
        // Not for ever: a screen that never gets a size gets no message
        MessageThreads.postMain({ if (waiting === wait) stopWaiting(wait) }, LAYOUT_WAIT_MS)
        changed()
        return true
    }

    private fun stopWaiting(wait: Waiting) {
        val listener = wait.listener
        wait.listener = null
        if (listener != null) wait.content?.get()?.removeOnLayoutChangeListener(listener)
        if (waiting === wait) {
            waiting = null
            changed()
        }
    }

    private fun attach(s: Showing, prepared: Prepared, replace: Showing?) {
        val activity = s.activity.get()
        val frames = prepared.plan.frames
        if (activity == null || !usable(activity) || tracker.current !== activity || frames.isEmpty()) return s.session.close()
        val plan = frames[0]
        val settings = prepared.plan.carousel
        if (s.request.outOfPlace && frames.size > 1 && settings != null) {
            // A carousel out of its place: every slide, as its place would show them
            val slides = frames.map { CarouselSlide(it, mountContext(s, prepared, it, activity)) }
            val carousel = CarouselView(activity, mounter)
            carousel.session = s.session
            val bar = carousels?.indicator(activity, slides.size, settings, carousel::show)
            val height = slides.maxOf { it.frame.heightPx }
            val slideWidth = prepared.input.env.let { LayoutEngine.slideWidth(it.availableWidthPx, settings, it.density, slides.size) }
            carousel.setSlides(slides, settings, slideWidth, height, bar)
            carousel.appInFront = tracker.foreground
            carousel.onPage = { index -> carousel.slideAt(index)?.let { listener?.onSlide(s.request.ref, s.showId, it.frame.slideId, index) } }
            // Drawn again, it stays on the slide it was on
            val before = replace?.carousel?.current ?: 0
            if (before in 1 until slides.size) carousel.jumpTo(before)
            s.carousel = carousel
            put(s, activity, prepared, replace, carousel, s.width, height + (bar?.heightPx ?: 0), 0)
            // The slide in front when the sheet comes up is seen too
            if (current === s && replace == null) {
                carousel.slideAt(carousel.current)?.let { listener?.onSlide(s.request.ref, s.showId, it.frame.slideId, carousel.current) }
            }
            return
        }
        mounter.mount(activity, plan, mountContext(s, prepared, plan, activity)) { surface ->
            put(s, activity, prepared, replace, surface, plan.widthPx, plan.heightPx, OverlayFrameView.fillOf(plan))
        }
    }

    private fun mountContext(s: Showing, prepared: Prepared, frame: FramePlan, activity: Activity): MountContext =
        MountContext(s.session, frame, prepared.input.env, prepared.input.texts, prepared.bitmaps) { action, block ->
            act(s, action, ActionSource(s.session, frame, block, activity))
        }.also { it.onCountdownEnd = Runnable { redraw() } }

    /** Puts [view], the message's own views ([widthPx] by [heightPx]), on the screen in its frame. */
    private fun put(s: Showing, activity: Activity, prepared: Prepared, replace: Showing?, view: View, widthPx: Int, heightPx: Int, fill: Int) {
        val content = content(activity)
        if (content == null || !usable(activity)) return s.session.close()
        // The last moment to say no: the app's host for any drawing, the message's own moment for a new arrival (a
        // drawing that takes the place of one that is up isn't one)
        if (!allowed() || (replace == null && !Guard.main(GuardSite.CALLBACK, s.session, false) { s.request.allowed() })) {
            return s.session.close()
        }
        val sheet = s.request.outOfPlace
        val density = activity.resources.displayMetrics.density
        // A message out of its place has no say in how its sheet closes: it always can be closed
        val frame = OverlayFrameView(activity, s.request.format, if (sheet) SHEET_DISMISS else prepared.plan.dismiss)
        frame.session = s.session
        frame.outOfPlace = sheet
        val box = insetsOf(content)
        frame.setInsets(box[0], box[1], box[2], box[3])
        if (sheet) {
            val surface = if (s.request.surface != 0) s.request.surface else if (prepared.input.env.dark) SHEET_DARK else SHEET_LIGHT
            frame.setContent(view, widthPx, heightPx, surface, Math.round(SHEET_HEADER_DP * density), surface)
            // The sheet's own controls: the same close button every pop-up has, in the strip above the message
            val plan = prepared.plan
            val framed = Prepared(prepared.session, prepared.input, MessagePlan(plan.format, plan.frames, SHEET_DISMISS, plan.carousel, plan.env), prepared.bitmaps)
            chrome?.decorate(frame, framed) { dismiss(REASON_CLOSE) }
        } else {
            frame.setContent(view, widthPx, heightPx, fill)
            chrome?.decorate(frame, prepared) { dismiss(REASON_CLOSE) }
        }
        frame.onDismissRequest = { reason -> dismiss(reason) }
        frame.onResized = { w, _ -> resized(s, w) }
        // Light or dark, the text size, the language, on a screen that handles the change itself
        frame.onConfigured = {
            MessageThreads.postMain({ Guard.mainDo(GuardSite.PRESENT, s.session) { if (current === s) redraw(always = false) } })
        }
        // Above everything else in the screen's content, whatever its elevation
        frame.elevation = TOP_ELEVATION_DP * density
        val seen = IntArray(5)
        frame.setOnApplyWindowInsetsListener { v, insets ->
            Guard.mainDo(GuardSite.VIEW_STATE, s.session) {
                val now = insetsOf(content)
                frame.setInsets(now[0], now[1], now[2], now[3])
                // Before Android 11 the part of the window that can be seen is brought up to date just after
                // this call: for insets that are new it is asked once more, and that pass reads it as it is
                if (Build.VERSION.SDK_INT < 30 && WindowEdges.changed(insets, seen)) v.requestApplyInsets()
            }
            insets
        }
        // The app took the frame out of its screen itself (it replaced its whole content): the message has
        // ended. Not from inside the app's own removal: on the main thread's next turn
        frame.onDetached = {
            MessageThreads.postMain({
                if (s.frame === frame && s.session.alive) {
                    s.reason = REASON_GONE
                    s.session.close()
                }
            })
        }
        // Known to the host before it is attached: whatever happens next, remove() finds it and takes it out
        s.frame = frame
        content.addView(frame, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        takeOver(s, activity, content, frame, replace)
        if (!s.session.alive) {
            // It ended in the very moment it was attached: nothing of it may stay on the screen
            remove(s)
            return
        }
        current = s
        if (preparing === s) preparing = null
        // The old drawing goes only now that the new one is in
        s.replacing = null
        if (replace != null) {
            replace.reason = REASON_REDRAW
            replace.session.close()
        }
        frame.enter(replace == null)
        pipeline.shown(s.session)
        changed()
        if (replace == null) listener?.onShown(s.request.ref, s.showId, frame) else listener?.onRedrawn(s.request.ref, s.showId, frame)
    }

    private fun act(s: Showing, action: SafeAction, source: ActionSource) {
        if (current !== s || s.leaving) return
        val close = if (action.kind == SafeAction.Kind.CLOSE) true else actions?.perform(action, source) ?: false
        if (close) dismiss(if (action.kind == SafeAction.Kind.CLOSE) REASON_CLOSE else REASON_ACTION)
    }

    /** Takes [s]'s views away and puts the screen back as it was. Runs when its session ends, however it ends. */
    private fun remove(s: Showing) {
        val frame = s.frame
        s.frame = null
        if (frame != null) {
            // The host itself takes it out now
            frame.onDetached = null
            try {
                frame.stopMotion()
                frame.setOnApplyWindowInsetsListener(null)
            } catch (_: Throwable) {
            }
            // The one step that must never be skipped: a frame left behind would cover the screen
            try {
                (frame.parent as? ViewGroup)?.removeView(frame)
            } catch (_: Throwable) {
                frame.visibility = View.GONE
            }
            Guard.mainDo(GuardSite.DETACH, null) { giveBack(s) }
        }
        val wasShown = current === s
        if (current === s) current = null
        if (preparing === s) preparing = null
        changed()
        if (wasShown && s.reason != REASON_REDRAW) listener?.onHidden(s.request.ref, s.showId, s.reason)
        // A drawing that was to take another's place and never did (its request gave up, it couldn't be made): the
        // message as it is now can't be shown, so the drawing that is still up closes too
        val old = s.replacing
        s.replacing = null
        if (old != null && current === old && !old.leaving) {
            old.reason = REASON_GONE
            old.session.close()
        }
    }

    // ------------------------------------------------------------------------------------------ focus and back

    private fun takeOver(s: Showing, activity: Activity, content: ViewGroup, frame: OverlayFrameView, replace: Showing?) {
        if (replace != null) {
            // The same showing, drawn again: what the first drawing remembered about the screen passes on
            s.focus = replace.focus
            s.hidden = replace.hidden
            replace.focus = null
            replace.hidden = null
        } else {
            s.focus = activity.currentFocus?.let { WeakReference(it) }
            // The screen underneath is not there for a screen reader while the message is up
            val hidden = ArrayList<Pair<WeakReference<View>, Int>>()
            for (i in 0 until content.childCount) {
                val sibling = content.getChildAt(i)
                if (sibling === frame) continue
                hidden.add(WeakReference(sibling) to sibling.importantForAccessibility)
                sibling.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            }
            s.hidden = hidden
        }
        frame.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
        frame.requestFocus()
        if (Build.VERSION.SDK_INT >= 33) {
            val callback = OnBackInvokedCallback { Guard.mainDo(GuardSite.VIEW_TOUCH, s.session) { dismiss(OverlayFrameView.REASON_BACK) } }
            try {
                activity.onBackInvokedDispatcher.registerOnBackInvokedCallback(OnBackInvokedDispatcher.PRIORITY_OVERLAY, callback)
                s.back = callback
            } catch (_: Throwable) {
            }
        }
    }

    private fun giveBack(s: Showing) {
        s.hidden?.forEach { (ref, was) -> ref.get()?.importantForAccessibility = was }
        s.hidden = null
        s.focus?.get()?.let { if (it.isAttachedToWindow) it.requestFocus() }
        s.focus = null
        val back = s.back
        s.back = null
        if (Build.VERSION.SDK_INT >= 33 && back is OnBackInvokedCallback) {
            try {
                s.activity.get()?.onBackInvokedDispatcher?.unregisterOnBackInvokedCallback(back)
            } catch (_: Throwable) {
            }
        }
    }

    // ------------------------------------------------------------------------------------------ the screen moves

    /** The frame changed size on a screen that stayed (rotation the app handles itself, split screen). */
    private fun resized(s: Showing, w: Int) {
        if (current !== s || s.leaving || preparing != null) return
        val activity = s.activity.get() ?: return
        // Only a new width needs a new plan: the frame itself follows a new height
        if (w == s.frameWidth) return
        // After this layout pass, so the content's new size is in
        MessageThreads.postMain({
            if (current === s && !s.leaving && preparing == null && usable(activity)) {
                Guard.mainDo(GuardSite.PRESENT, s.session) { present(activity, s.request, s.showId, s) }
            }
        })
    }

    override fun onDestroyed(activity: Activity) {
        val wait = waiting
        if (wait != null && wait.activity.get().let { it == null || it === activity }) {
            if (activity.isChangingConfigurations) comeBack = wait.request to wait.showId
            stopWaiting(wait)
        }
        for (s in listOfNotNull(current, preparing)) {
            if (s.activity.get() !== activity) continue
            // A screen rebuilt for a rotation brings the message back; a screen that is really closed doesn't
            if (activity.isChangingConfigurations && !s.leaving) comeBack = s.request to s.showId
            s.reason = REASON_GONE
            s.session.close()
        }
    }

    /** A carousel in a sheet stops moving by itself while the app is in the background, like one in a place. */
    override fun onForeground(foreground: Boolean) {
        current?.carousel?.appInFront = foreground
    }

    override fun onResumed(activity: Activity) {
        val again = comeBack ?: return
        comeBack = null
        if (showing || !usable(activity)) return
        // Once the new screen has been laid out
        MessageThreads.postMain({
            if (!showing && tracker.current === activity && usable(activity)) {
                Guard.mainDo(GuardSite.PRESENT, null) { present(activity, again.first, again.second, null) }
            }
        })
    }

    private fun changed() {
        Guard.mainDo(GuardSite.CALLBACK, null) { onChanged?.invoke() }
    }

    /** The parts of [content] under the system bars, a cutout and the keyboard: left, top, right, bottom. */
    private fun insetsOf(content: View): IntArray {
        val out = IntArray(4)
        val root = content.rootView ?: return out
        val bars = IntArray(4)
        WindowEdges.read(content, bars)
        // The content may already sit inside the bars (a screen that isn't edge to edge): count only what overlaps
        val at = IntArray(2)
        content.getLocationInWindow(at)
        out[0] = maxOf(0, bars[0] - at[0])
        out[1] = maxOf(0, bars[1] - at[1])
        out[2] = maxOf(0, bars[2] - (root.width - at[0] - content.width))
        out[3] = maxOf(0, bars[3] - (root.height - at[1] - content.height))
        return out
    }

    companion object {
        const val REASON_CLOSE = "close"
        const val REASON_ACTION = "action"
        /** The screen closed, the app switched messages off, or the message failed. */
        const val REASON_GONE = "gone"
        private const val REASON_REDRAW = "redraw"
        private const val TOP_ELEVATION_DP = 1000f

        /** A sheet that holds a message out of its place: its strip for the close button, how it closes, its colours. */
        private const val SHEET_HEADER_DP = 52f
        private val SHEET_DISMISS = Dismiss(closeButton = true, tapOutside = true, swipe = true)
        private const val SHEET_LIGHT = 0xFFFFFFFF.toInt()
        private const val SHEET_DARK = 0xFF1C1C1E.toInt()
        private const val LAYOUT_WAIT_MS = 5_000L
        private const val LEAVE_MARGIN_MS = 240L
    }
}
