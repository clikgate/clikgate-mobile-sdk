package com.clikgate.messages.internal.story

import android.app.Activity
import android.os.Build
import android.os.SystemClock
import android.view.View
import android.view.ViewGroup
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.host.ActivityTracker
import com.clikgate.messages.internal.host.Motion
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.host.OverlayHost
import com.clikgate.messages.internal.host.ScreenHold
import com.clikgate.messages.internal.host.ScreenListener
import com.clikgate.messages.internal.host.WindowEdges
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.runtime.ActionPerformer
import com.clikgate.messages.internal.runtime.ActionSource
import com.clikgate.messages.internal.runtime.DisplayListener
import com.clikgate.messages.internal.runtime.MessagePipeline
import com.clikgate.messages.internal.runtime.Prepared
import com.clikgate.messages.internal.runtime.StoryChrome
import com.clikgate.messages.internal.runtime.StoryControls
import com.clikgate.messages.internal.runtime.StoryListener
import com.clikgate.messages.internal.runtime.StoryProgress
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.internal.view.Mounter
import java.lang.ref.WeakReference

/** One part of a story: a full-screen layout of its own, and how long it stays. */
internal class StoryPart(
    @JvmField val id: String,
    /** Milliseconds the part stays; 0 for the usual 5 seconds. Kept between 3 and 15 seconds. */
    @JvmField val durationMs: Long,
    /**
     * State thread: everything the layout engine needs for the part [widthPx] wide, as things are now (the
     * language, the theme), in the full-screen format, or null to give the story up. Called again whenever the
     * part is drawn: when it comes up, after a rotation or a resize, and once before the story opens.
     */
    @JvmField val build: (widthPx: Int) -> RenderInput?,
) {
    /** L79: the colour around the part's column (ARGB), 0 for the part's own root colour or the theme's surface. */
    @JvmField
    var background: Int = 0
}

/** One story: a message of its own, of 1 to [StoryHost.MAX_PARTS] parts. */
internal class Story(
    @JvmField val ref: MessageRef,
    @JvmField val parts: List<StoryPart>,
    /** The person has seen it before: it is not what opens by itself after another story. */
    @JvmField val seen: Boolean = false,
    /**
     * Main thread, as the story is about to come up, and again whenever what the phone holds has changed: false
     * gives it up, without a report (see the pop-up's). [up]: the person is already in the story or in its row, so
     * only whether its message still stands is asked, not whether the screen takes one now.
     */
    @JvmField val allowed: (up: Boolean) -> Boolean = { true },
)

/** The stories of one row, in the row's order, and the one to open. */
internal class StoryRequest(@JvmField val stories: List<Story>, @JvmField val start: Int = 0)

/**
 * The story player: shows one story at a time over the screen in front, part after part, and takes it away
 * again without leaving anything behind.
 *
 * - **Where:** a view added on top of the screen's own content, like a pop-up message (never a window of its
 *   own). A story and a pop-up are never up together.
 * - **All or nothing:** a story opens only when every one of its parts can be drawn as things are: each is read
 *   and checked, its buttons pass the safety check and its pictures are on the phone. The switches that stop
 *   every message stop a story too, at every part.
 * - **Time:** a part stays for its time, then the next one comes up. The time stands still while a finger is
 *   held on the story, while it is pulled, after a tap on a button (until the next touch on the story), while
 *   the app is in the background or another screen is in front, while something is over the window (a call, the
 *   notification shade), while the keyboard is up, and while a part is being got ready or drawn again. With the
 *   phone set to remove animations, or an accessibility service in use, parts never move on by themselves.
 * - **After the last part** the next story of the row that the person hasn't seen opens; when there is none, the
 *   story closes. A swipe sideways goes to the next or the previous story of the row.
 * - **Memory:** only the part that is up and the one after it hold decoded pictures, each decoded at the size it
 *   is shown and counted against the same limits as any message. A part's pictures are given back as soon as it
 *   is replaced. When the system says memory is getting low, the part made ahead is given back and no more are
 *   made ahead; when it is critically low the story goes, like every message.
 * - **Rotation, split screen, resizing:** the part that is up is planned again for the new width and swapped in,
 *   its time kept; when the screen itself is rebuilt, the story comes back on the new one at the same part. It
 *   counts as the same showing.
 * - **Screen closed:** the story goes with its screen; work still running for it is dropped. Screens are held
 *   only weakly.
 * - **A part that fails** ends the story (reported once, with its reason): nothing is shown half.
 *
 * Main thread only.
 */
internal class StoryHost(
    private val tracker: ActivityTracker,
    private val pipeline: MessagePipeline,
    private val mounter: Mounter,
    /** True on a phone with little memory: no part is made ahead. */
    private val lowMemoryPhone: Boolean,
    private val nextShowId: () -> Long,
) : ScreenListener {

    /** One part, prepared for a width: its own session holds its pictures. */
    private class Slot(val index: Int, val session: MessageSession) {
        var prepared: Prepared? = null
        /** The turn ([Playing.turn]) this part is wanted for; -1 for a part made ahead that nobody waits for yet. */
        var turn = -1
        /** Given up by the host itself (replaced, not needed any more): its end means nothing. */
        var dropped = false
    }

    private inner class Playing(
        val stories: List<Story>,
        val at: Int,
        val showId: Long,
        val session: MessageSession,
        val activity: WeakReference<Activity>,
        /** The keys of the stories opened since the row was opened. */
        val seenNow: HashSet<String>,
    ) : StoryGestures.Out, StoryControls {
        val story = stories[at]
        var frame: StoryFrameView? = null
        val hold = ScreenHold()
        /** The width parts are planned for, and the frame's own when that was worked out. */
        var width = 0
        var frameWidth = 0
        /** The part that is up (-1 before the first), and its slot. */
        var part = -1
        var current: Slot? = null
        /** A part being got ready, or ready and not up: the one [wanted], or the one made ahead. */
        var ahead: Slot? = null
        /** The part to bring up, while [arriving]; where its time starts. */
        var wanted = 0
        var arriving = false
        /** Counts the times a part was asked for: only the part asked for last comes up. */
        var turn = 0
        /** Its frame is on the screen. */
        var up = false
        var startAt = 0L
        var reached = -1
        var watched = false
        var lean = lowMemoryPhone
        var leaving = false
        var reason = REASON_GONE
        var replacing: Playing? = null
        var again = false
        var progress: StoryProgress? = null
        val clock = StoryClock(
            SystemClock::uptimeMillis,
            { task, delay -> MessageThreads.postMain(task, delay) },
            { task -> MessageThreads.cancelMain(task) },
            { Guard.mainDo(GuardSite.TIMER, session) { forward(this) } },
            { told(this) },
        )

        /** The part the person is at: the one coming up, else the one that is up. */
        val here: Int get() = if (arriving) wanted else part

        override fun hold(down: Boolean) = if (down) clock.pause(Pause.HOLD) else clock.resume(Pause.HOLD or Pause.ACTION)

        override fun tap(forward: Boolean) {
            clock.resume(Pause.ACTION)
            if (forward) forward(this) else backward(this)
        }

        override fun pull(dy: Float) {
            frame?.pulled(dy)
            if (dy > 0f) clock.pause(Pause.DRAG) else clock.resume(Pause.DRAG)
        }

        override fun pulledAway() = dismiss(REASON_SWIPE)

        override fun close() = dismiss(REASON_CLOSE)

        override fun side(forward: Boolean) {
            if (this !== this@StoryHost.current || leaving) return
            if (!forward) {
                if (at > 0) switchTo(this, at - 1, REASON_PREVIOUS)
            } else if (at + 1 < stories.size) {
                switchTo(this, at + 1, REASON_NEXT)
            } else {
                dismiss(REASON_END)
            }
        }

        override fun next() = tap(true)
        override fun previous() = tap(false)
    }

    /** A story to bring back on a screen that is being rebuilt, where it was. */
    private class ComeBack(val stories: List<Story>, val at: Int, val showId: Long, val part: Int, val elapsed: Long, val reached: Int)

    private var current: Playing? = null
    private var preparing: Playing? = null
    private var comeBack: ComeBack? = null
    /** Counts the waits for a screen that has no size yet; a newer wait ends an older one. */
    private var waits = 0
    private var waiting = false

    @JvmField var chrome: StoryChrome? = null
    @JvmField var actions: ActionPerformer? = null
    @JvmField var listener: DisplayListener? = null
    @JvmField var stories: StoryListener? = null

    /** False while the app's host lets nothing of the module over the app. */
    @JvmField var allowed: () -> Boolean = { true }

    /** True while something else of the module covers the screen (a pop-up message). */
    @JvmField var busy: () -> Boolean = { false }

    /** Told when [showing] changes. */
    @JvmField var onChanged: (() -> Unit)? = null

    /** True while a story is up or about to be. */
    val showing: Boolean get() = current != null || preparing != null || waiting

    /** True while a story's views are on the screen. */
    val covering: Boolean get() = current != null

    /** The story that is up and not on its way out, and the part of it that is up (-1 before its first). */
    val shown: MessageRef? get() = current?.takeIf { !it.leaving }?.story?.ref
    val part: Int get() = current?.part ?: -1

    /** True while the time of the part that is up is running. */
    val running: Boolean get() = current?.clock?.running == true

    /** Why the part's time stands still ([Pause]); 0 when it runs or nothing is up. */
    val pausedFor: Int get() = current?.clock?.pausedFor ?: 0

    /** How many parts hold decoded pictures right now (never more than two). */
    val partsHeld: Int get() = listOfNotNull(current, preparing).sumOf { p -> listOfNotNull(p.current, p.ahead).count { it.prepared != null } }

    init {
        tracker.addListener(this)
    }

    /** True when a story could open right now: nothing else is up, a usable screen is in front, and no keyboard. */
    fun canShow(): Boolean {
        if (showing || busy() || !allowed()) return false
        val activity = tracker.current ?: return false
        return usable(activity) && !keyboardUp(activity)
    }

    /** Opens [request]'s story over the screen in front. False when it can't open now (see [canShow]). */
    fun show(request: StoryRequest): Boolean {
        if (!canShow() || request.start !in request.stories.indices) return false
        val activity = tracker.current ?: return false
        return open(activity, request.stories, request.start, nextShowId(), null, null, HashSet())
    }

    /** Closes the story that is up ([reason] goes to the events). One on its way is given up. */
    fun dismiss(reason: String) {
        comeBack = null
        waiting = false
        waits++
        val p = current
        if (p != null && !p.leaving) {
            p.leaving = true
            p.reason = reason
            p.session.close()
        }
        preparing?.session?.close()
    }

    /**
     * What the phone holds has changed, or a start or an end has passed: the story that is up goes when its
     * message may no longer be shown (stopped, removed, run out, or signed with a key that was revoked).
     */
    fun check() {
        val p = current ?: return
        if (!p.leaving && !Guard.main(GuardSite.CALLBACK, p.session, false) { p.story.allowed(true) }) dismiss(REASON_GONE)
    }

    private fun usable(activity: Activity): Boolean =
        !activity.isFinishing && !activity.isDestroyed && activity.window != null &&
            !(Build.VERSION.SDK_INT >= 24 && activity.isInPictureInPictureMode)

    private fun content(activity: Activity): ViewGroup? = activity.findViewById(android.R.id.content) as? ViewGroup

    private fun keyboardUp(activity: Activity): Boolean {
        val root = content(activity) ?: return false
        return WindowEdges.read(root, IntArray(4))
    }

    // ------------------------------------------------------------------------------------------ opening

    /**
     * [replace]: the story of the same row that is up and makes way once this one is. [back]: where the story was
     * on the screen this one was rebuilt from (the same showing goes on).
     */
    private fun open(
        activity: Activity, all: List<Story>, at: Int, showId: Long, replace: Playing?, back: ComeBack?,
        seenNow: HashSet<String>, tries: Int = 0,
    ): Boolean {
        if (!allowed()) return false
        val story = all[at]
        if (story.parts.isEmpty() || story.parts.size > MAX_PARTS) {
            Safety.note(story.ref, SkipReason.LIMIT_EXCEEDED)
            return false
        }
        val content = content(activity)
        if (content == null) {
            Safety.note(story.ref, SkipReason.HOST_UNAVAILABLE)
            return false
        }
        if (content.width <= 0 || content.height <= 0) {
            // A screen that was only just made (or rebuilt after a rotation) has no size yet: once it has
            if (replace != null || tries >= LAYOUT_TRIES) return false
            waiting = true
            val wait = ++waits
            MessageThreads.postMain({
                if (waiting && waits == wait) {
                    waiting = false
                    Guard.mainDo(GuardSite.PRESENT, null) {
                        val ok = tracker.current === activity && usable(activity) && current == null && preparing == null &&
                            open(activity, all, at, showId, null, back, seenNow, tries + 1)
                        if (!ok) changed()
                    }
                }
            }, LAYOUT_RETRY_MS)
            changed()
            return true
        }
        val session = MessageSession(story.ref)
        val p = Playing(all, at, showId, session, WeakReference(activity), seenNow)
        p.frameWidth = content.width
        p.width = columnWidth(content)
        p.replacing = replace
        p.again = back != null
        p.reached = back?.reached ?: -1
        val part = back?.part ?: 0
        val elapsed = back?.elapsed ?: 0L
        session.onHide = Runnable { remove(p) }
        preparing = p
        changed()
        val width = p.width
        // If this is lost, the session ends and the host is free again
        MessageThreads.onState({ session.close() }) {
            val inputs = Guard.run(GuardSite.CALLBACK, session, null) {
                val list = ArrayList<RenderInput>(story.parts.size)
                for (each in story.parts) list.add(each.build(width) ?: return@run null)
                list
            }
            if (inputs == null) return@onState session.close()
            // Only a story that can be shown whole starts
            pipeline.vet(session, inputs) { if (preparing === p) go(p, part.coerceIn(0, story.parts.size - 1), elapsed) }
        }
        return true
    }

    /** L79: the colour around a part: its own, else its root's, else the theme's surface. */
    private fun fill(part: StoryPart, plan: FramePlan, slot: Slot): Int =
        if (part.background != 0) part.background else OverlayFrameView.fillOf(plan, OverlayHost.surfaceOf(slot.prepared?.input?.env?.dark == true))

    /** The width a part is planned for on [content]: its safe width, at most [MAX_COLUMN_DP]. */
    private fun columnWidth(content: View): Int {
        val box = OverlayHost.edgesOf(content)
        val density = content.resources.displayMetrics.density
        return minOf(content.width - box[0] - box[2], Math.round(MAX_COLUMN_DP * density)).coerceAtLeast(1)
    }

    // ------------------------------------------------------------------------------------------ parts

    /** Brings part [index] up: now when it is ready, else as soon as it is. Its time starts at [elapsed]. */
    private fun go(p: Playing, index: Int, elapsed: Long = 0L) {
        if (p.leaving || !p.session.alive) return
        p.wanted = index
        p.arriving = true
        p.turn++
        p.startAt = elapsed
        p.clock.pause(Pause.LOADING)
        val made = p.ahead
        if (made != null && made.index == index && made.turn < 0) {
            // Made ahead: up at once when it is ready, else as soon as it is
            made.turn = p.turn
            // It was set aside with nothing of it being drawn: noted as being drawn again before its views are built
            if (made.prepared != null) pipeline.wake(made.session) { if (p.ahead === made && made.turn == p.turn) mount(p, made) }
            return
        }
        drop(p, made)
        load(p, index, p.turn)
    }

    /** Gets part [index] ready, off the main thread: planned for the width now, its pictures decoded for it. */
    private fun load(p: Playing, index: Int, turn: Int) {
        val slot = Slot(index, MessageSession(p.story.ref))
        slot.turn = turn
        slot.session.onHide = Runnable { lost(p, slot) }
        p.ahead = slot
        val each = p.story.parts[index]
        val width = p.width
        MessageThreads.onState({ slot.session.close() }) {
            val input = Guard.run(GuardSite.CALLBACK, slot.session, null) { each.build(width) }
            if (input == null) return@onState slot.session.close()
            pipeline.prepare(slot.session, input) { prepared ->
                slot.prepared = prepared
                // Made ahead: nothing of it is drawn until the story gets to it
                if (p.arriving && slot.turn == p.turn) mount(p, slot) else pipeline.rest(slot.session)
            }
        }
    }

    /** Builds [slot]'s views, a few at a time, and shows them when all are there. */
    private fun mount(p: Playing, slot: Slot) {
        val activity = p.activity.get()
        val prepared = slot.prepared
        val plan = prepared?.plan?.frames?.firstOrNull()
        if (activity == null || prepared == null || plan == null || !usable(activity)) return end(p)
        val each = p.story.parts[slot.index]
        val ctx = MountContext(slot.session, plan, prepared.input.env, prepared.input.texts, prepared.bitmaps) { action, block ->
            act(p, slot, action, ActionSource(slot.session, plan, block, activity, each.id))
        }
        // A countdown that hides at its end: the part is laid out again, its time kept
        ctx.onCountdownEnd = Runnable { if (p.current === slot && !p.arriving) go(p, slot.index, p.clock.elapsedMs) }
        // L95: a question holds the part's time from its first touch; the thank-you then gets the part's whole time
        ctx.onHold = { hold ->
            if (p.current === slot) {
                if (hold) p.clock.pause(Pause.ANSWERING) else {
                    p.clock.start(p.clock.durationMs)
                    p.clock.resume(Pause.ANSWERING)
                }
            }
        }
        mounter.mount(activity, plan, ctx) { surface -> arrive(p, slot, surface) }
        // Its views failed to build, or its screen went meanwhile: the slot's own end says so (see lost)
    }

    private fun arrive(p: Playing, slot: Slot, surface: MessageSurfaceView) {
        if (p.leaving || !p.session.alive || !p.arriving || slot.turn != p.turn) return drop(p, slot)
        val frame = p.frame ?: put(p) ?: return drop(p, slot)
        val plan = surface.frame
        val old = p.current
        frame.setPart(surface, plan.widthPx, plan.heightPx, fill(p.story.parts[slot.index], plan, slot))
        p.current = slot
        // Only now is it no longer the part on its way: one that is asked for while this one's views were being
        // built gives this one up first, so never more than two parts hold pictures
        p.ahead = null
        p.part = slot.index
        p.arriving = false
        // The part that was up: its views are out, so its pictures go back
        if (old !== slot) drop(p, old)
        pipeline.shown(slot.session)
        val first = slot.index > p.reached
        if (first) p.reached = slot.index
        val each = p.story.parts[slot.index]
        Guard.mainDo(GuardSite.CALLBACK, null) { stories?.onPart(p.story.ref, p.showId, each.id, slot.index, p.story.parts.size, first) }
        assist(p)
        p.clock.start(StoryClock.duration(each.durationMs), p.startAt)
        p.startAt = 0L
        p.clock.resume(Pause.LOADING)
        preload(p)
    }

    /** Parts move on by themselves only when the phone's settings let things move by themselves. */
    private fun assist(p: Playing) {
        val activity = p.activity.get() ?: return
        val auto = Motion.autoMoveAllowed(activity)
        p.clock.auto = auto
        Guard.mainDo(GuardSite.CALLBACK, p.session) { p.progress?.onAssist(!auto) }
    }

    /** Gets the part after the one that is up ready ahead of time, when memory allows. */
    private fun preload(p: Playing) {
        if (p.lean || p.ahead != null || p.leaving) return
        val index = p.part + 1
        if (index < p.story.parts.size) load(p, index, -1)
    }

    /** Gives [slot] up: its pictures go back to the image memory. */
    private fun drop(p: Playing, slot: Slot?) {
        if (slot == null) return
        slot.dropped = true
        if (p.ahead === slot) p.ahead = null
        slot.session.close()
    }

    /** [slot]'s session ended. Not by the host's own doing: it failed, or everything was taken down. */
    private fun lost(p: Playing, slot: Slot) {
        if (slot.dropped) return
        if (p.ahead === slot) p.ahead = null
        // The part that is up, or the one the story is waiting for: the story can't go on. A part made ahead that
        // failed is got ready again when the story gets to it; what failed it the first time ends the story then
        if (p.current === slot || (p.arriving && slot.turn == p.turn)) end(p)
    }

    private fun end(p: Playing) {
        if (!p.session.alive) return
        p.reason = REASON_GONE
        p.session.close()
    }

    private fun told(p: Playing) {
        val progress = p.progress ?: return
        if (p.part < 0) return
        val clock = p.clock
        Guard.mainDo(GuardSite.CALLBACK, p.session) {
            progress.onPart(p.part, p.story.parts.size, clock.durationMs, clock.elapsedMs, clock.running)
        }
    }

    // ------------------------------------------------------------------------------------------ moving on

    private fun forward(p: Playing) {
        if (p !== current || p.leaving) return
        val index = p.here + 1
        if (index < p.story.parts.size) return go(p, index)
        p.watched = true
        // The next story of the row that the person hasn't seen; when there is none, the story closes
        var next = p.at + 1
        while (next < p.stories.size && (p.stories[next].seen || p.stories[next].ref.key in p.seenNow)) next++
        if (next < p.stories.size) switchTo(p, next, REASON_NEXT) else dismiss(REASON_END)
    }

    private fun backward(p: Playing) {
        if (p !== current || p.leaving) return
        val index = p.here - 1
        when {
            index >= 0 -> go(p, index)
            p.at > 0 -> switchTo(p, p.at - 1, REASON_PREVIOUS)
            // The first part of the first story starts again
            else -> go(p, 0)
        }
    }

    /** Opens story [at] of the row in place of [p]: [p] stays up, its time standing still, until the other is. */
    private fun switchTo(p: Playing, at: Int, reason: String) {
        if (p.leaving || preparing != null) return
        val activity = p.activity.get()
        p.clock.pause(Pause.LOADING)
        p.reason = reason
        if (activity == null || !usable(activity) || !open(activity, p.stories, at, nextShowId(), p, null, p.seenNow)) dismiss(reason)
    }

    private fun act(p: Playing, slot: Slot, action: SafeAction, source: ActionSource) {
        if (current !== p || p.leaving || p.current !== slot) return
        // A tap on a button stops the part's time, until the next touch on the story
        p.clock.pause(Pause.ACTION)
        val close = if (action.kind == SafeAction.Kind.CLOSE) true else actions?.perform(action, source) ?: false
        if (close) dismiss(if (action.kind == SafeAction.Kind.CLOSE) REASON_CLOSE else REASON_ACTION)
    }

    // ------------------------------------------------------------------------------------------ the frame

    /** Puts [p]'s frame on the screen, as its first part is ready. Null when it can't go up (the story has ended). */
    private fun put(p: Playing): StoryFrameView? {
        val activity = p.activity.get()
        val content = activity?.let { content(it) }
        val old = p.replacing
        // The last moment to say no: the app's host for anything, the story's own for itself (one that follows
        // another of its row, or comes back on a rebuilt screen, is asked only whether its message still stands)
        if (activity == null || content == null || !usable(activity) || tracker.current !== activity || !allowed() ||
            !Guard.main(GuardSite.CALLBACK, p.session, false) { p.story.allowed(old != null || p.again) }
        ) {
            end(p)
            return null
        }
        val frame = StoryFrameView(activity, p)
        frame.session = p.session
        val box = OverlayHost.edgesOf(content)
        frame.setInsets(box[0], box[1], box[2], box[3])
        frame.onBack = { dismiss(OverlayFrameView.REASON_BACK) }
        frame.onResized = { w, _ -> resized(p, w) }
        frame.onConfigured = { again(p) }
        frame.onFocus = { has ->
            if (has) {
                assist(p)
                p.clock.resume(Pause.FOCUS)
            } else {
                p.clock.pause(Pause.FOCUS)
            }
        }
        frame.elevation = OverlayHost.TOP_ELEVATION_DP * activity.resources.displayMetrics.density
        val seen = IntArray(5)
        frame.setOnApplyWindowInsetsListener { v, insets ->
            Guard.mainDo(GuardSite.VIEW_STATE, p.session) {
                val now = IntArray(4)
                val keyboard = WindowEdges.read(content, now)
                val edges = OverlayHost.edgesOf(content)
                frame.setInsets(edges[0], edges[1], edges[2], edges[3])
                if (keyboard) p.clock.pause(Pause.KEYBOARD) else p.clock.resume(Pause.KEYBOARD)
                if (Build.VERSION.SDK_INT < 30 && WindowEdges.changed(insets, seen)) v.requestApplyInsets()
            }
            insets
        }
        // The app took the frame out of its screen itself: the story has ended, on the main thread's next turn
        frame.onDetached = { MessageThreads.postMain({ if (p.frame === frame) end(p) }) }
        // Known to the host before it is attached: whatever happens next, remove() finds it and takes it out
        p.frame = frame
        content.addView(frame, ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        p.hold.take(activity, content, frame, p.session, old?.hold) { dismiss(OverlayFrameView.REASON_BACK) }
        if (!p.session.alive) {
            remove(p)
            return null
        }
        current = p
        p.up = true
        if (preparing === p) preparing = null
        p.seenNow.add(p.story.ref.key)
        // The story this one follows goes only now that this one is in
        p.replacing = null
        old?.session?.close()
        p.progress = Guard.main(GuardSite.CALLBACK, p.session, null) { chrome?.decorate(frame, p.story, p) }
        if (!p.session.alive) return null
        changed()
        Guard.mainDo(GuardSite.CALLBACK, null) { listener?.onShown(p.story.ref, p.showId, frame) }
        return frame
    }

    /** Takes [p]'s views away and puts the screen back as it was. Runs when its session ends, however it ends. */
    private fun remove(p: Playing) {
        p.clock.stop()
        val part = p.part
        drop(p, p.current)
        drop(p, p.ahead)
        p.current = null
        val frame = p.frame
        p.frame = null
        if (frame != null) {
            frame.onDetached = null
            try {
                frame.setOnApplyWindowInsetsListener(null)
            } catch (_: Throwable) {
            }
            // The one step that must never be skipped: a frame left behind would cover the screen
            try {
                (frame.parent as? ViewGroup)?.removeView(frame)
            } catch (_: Throwable) {
                frame.visibility = View.GONE
            }
            Guard.mainDo(GuardSite.DETACH, null) { p.hold.giveBack(p.activity.get()) }
        }
        val wasShown = p.up
        p.up = false
        if (current === p) current = null
        if (preparing === p) preparing = null
        changed()
        if (wasShown) {
            Guard.mainDo(GuardSite.CALLBACK, null) {
                stories?.onLeft(p.story.ref, p.showId, p.story.parts.getOrNull(part)?.id, part, p.reason, p.watched)
            }
            Guard.mainDo(GuardSite.CALLBACK, null) { listener?.onHidden(p.story.ref, p.showId, p.reason) }
        }
        // A story that was to follow another and never came up: the row has ended, so the one still up closes too
        val old = p.replacing
        p.replacing = null
        if (old != null && current === old && !old.leaving) {
            old.leaving = true
            old.reason = REASON_END
            old.session.close()
        }
    }

    // ------------------------------------------------------------------------------------------ the screen moves

    /** The frame changed size on a screen that stayed (a rotation the app handles itself, split screen, a resize). */
    private fun resized(p: Playing, w: Int) {
        if (current !== p || p.leaving || w == p.frameWidth) return
        // After this layout pass, so the content's new size is in
        MessageThreads.postMain({
            Guard.mainDo(GuardSite.PRESENT, p.session) {
                val content = p.activity.get()?.let { content(it) }
                if (current === p && !p.leaving && content != null && content.width > 0) {
                    p.frameWidth = content.width
                    val width = columnWidth(content)
                    // Only a new width for the part needs a new plan: the frame itself follows the rest
                    if (width != p.width) {
                        p.width = width
                        again(p)
                    }
                }
            }
        })
    }

    /** Draws the part the person is at again as it is built now (a new width, light or dark, the text size). */
    private fun again(p: Playing) {
        if (current !== p || p.leaving || p.part < 0) return
        // What was made ahead was made for how things were
        drop(p, p.ahead)
        if (p.arriving) go(p, p.wanted, p.startAt) else go(p, p.part, p.clock.elapsedMs)
    }

    override fun onPaused(activity: Activity) {
        current?.let { if (it.activity.get() === activity) it.clock.pause(Pause.AWAY) }
    }

    override fun onForeground(foreground: Boolean) {
        if (!foreground) current?.clock?.pause(Pause.AWAY)
    }

    override fun onMemory(critical: Boolean) {
        // Getting low: what was made ahead goes back, and nothing more is made ahead for this story
        val p = current ?: preparing ?: return
        p.lean = true
        val made = p.ahead
        if (made != null && made.turn < 0) drop(p, made)
    }

    override fun onDestroyed(activity: Activity) {
        for (p in listOfNotNull(current, preparing)) {
            if (p.activity.get() !== activity) continue
            // A screen rebuilt for a rotation brings the story back at its part; a screen that is closed doesn't
            if (activity.isChangingConfigurations && !p.leaving && p.replacing == null) {
                comeBack = ComeBack(p.stories, p.at, p.showId, maxOf(0, p.here), if (p.arriving) p.startAt else p.clock.elapsedMs, p.reached)
            }
            end(p)
        }
        if (waiting && !activity.isChangingConfigurations) {
            waiting = false
            waits++
            changed()
        }
    }

    override fun onResumed(activity: Activity) {
        current?.let {
            if (it.activity.get() === activity) {
                assist(it)
                it.clock.resume(Pause.AWAY)
            }
        }
        val back = comeBack ?: return
        comeBack = null
        if (showing || busy() || !usable(activity)) return
        // Once the new screen has been laid out
        MessageThreads.postMain({
            if (!showing && tracker.current === activity && usable(activity)) {
                Guard.mainDo(GuardSite.PRESENT, null) {
                    open(activity, back.stories, back.at, back.showId, null, back, HashSet())
                }
            }
        })
    }

    private fun changed() {
        Guard.mainDo(GuardSite.CALLBACK, null) { onChanged?.invoke() }
    }

    companion object {
        const val MAX_PARTS = 10
        /** The widest a story's part is drawn, in dp: on a wider window it sits in the middle. */
        const val MAX_COLUMN_DP = 600f

        const val REASON_CLOSE = "close"
        const val REASON_ACTION = "action"
        const val REASON_SWIPE = "swipe"
        /** The last part of the last story ran out, or the person went on past it. */
        const val REASON_END = "end"
        /** The story made way for the next, or the previous, story of its row. */
        const val REASON_NEXT = "next"
        const val REASON_PREVIOUS = "previous"
        /** The screen closed, the app switched messages off, or the story failed. */
        const val REASON_GONE = "gone"
        private const val LAYOUT_RETRY_MS = 50L
        private const val LAYOUT_TRIES = 100
    }
}
