package com.clikgate.messages.internal.carousel

import android.content.Context
import android.graphics.Outline
import android.graphics.Rect
import android.os.Bundle
import android.view.MotionEvent
import android.view.VelocityTracker
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewOutlineProvider
import android.view.ViewTreeObserver
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityManager
import android.view.accessibility.AccessibilityNodeInfo
import android.view.animation.Interpolator
import android.widget.OverScroller
import com.clikgate.messages.R
import com.clikgate.messages.internal.host.Motion
import com.clikgate.messages.internal.layout.CarouselSettings
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.runtime.CarouselIndicator
import com.clikgate.messages.internal.runtime.SlideHost
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.view.GuardedGroup
import com.clikgate.messages.internal.view.Mounter
import kotlin.math.abs
import kotlin.math.sin

/** One slide: its planned frame and what building its views needs (its session, images, actions). */
internal class CarouselSlide(@JvmField val frame: FramePlan, @JvmField val ctx: MountContext)

/**
 * The carousel engine: 2 to 8 slides of one message (or the messages of a place that rotates several) in a row
 * that moves sideways and comes to rest on one slide at a time.
 *
 * - **Paging:** the module's own small pager, built from the platform's parts (its scroller, its velocity
 *   tracker, its touch slop and fling speeds), so a swipe feels like every other swipe on the phone: the row
 *   follows the finger, a flick moves one slide on, anything less settles on the nearest slide, and a touch
 *   catches a row that is still moving. In a peeking carousel the slides are narrower: with "peek" the next one
 *   shows at the end, with "centered_peek" the slide in front is centred with a neighbour on each side (L5, L49).
 *   A carousel that loops shows the wrapped neighbour (the last slide before the first, the first after the last)
 *   and moves on to it, never back across the row. Nothing here comes from a library: every callback of it runs
 *   inside the guard.
 * - **Recycling:** only the slide in front and its neighbours have views; a slide that moves away gives its
 *   views up and gets new ones when it comes back. Images are decoded once for the whole carousel and never
 *   reloaded while swiping, so a slide never appears with a blank image.
 * - **Height:** every slide has the height of the tallest, so the place never changes size while swiping.
 * - **Auto-swipe:** one timer, and only while all of this holds: the carousel is attached, its window is visible
 *   and has focus, at least half of it is on screen, the app is in the foreground, no pop-up message is open,
 *   nobody is touching it, no keyboard's or switch's focus is inside it, and the phone has animations on and no
 *   accessibility service (a screen reader, Switch Access, Voice Access) in use. When any of these stops holding,
 *   the timer is removed (it doesn't keep ticking). After a touch it starts again [RESUME_AFTER_TOUCH_MS] later. The reduced-motion and screen reader rules can't be overridden by a message.
 * - **Screen readers:** the row says it is a pager with so many pages, offers "next page" and "previous page",
 *   tells when the page changed ("Slide 2 of 4": the indicator's words, or the row's own when it has none), and
 *   brings a slide to the front when focus moves into it. Only the slide in front is read, never what shows of
 *   its neighbours. All of this holds whatever the indicator is, also with none.
 *
 * Slides are added to and taken out of the row only between passes over it (never from inside its own layout,
 * draw or touch), so a slide whose message ends while the row is moving simply goes.
 */
internal class CarouselView(context: Context, private val mounter: Mounter) : GuardedGroup(context), SlideHost {
    private val pager = Pager(context)
    private val slides = ArrayList<CarouselSlide>()
    private var settings = CarouselSettings(false, false, 5, false, "none", false)
    private var slideWidth = 0
    private var slideHeight = 0
    private var indicator: CarouselIndicator? = null
    private val density = context.resources.displayMetrics.density
    /** L5: the space between two slides, and before the slide in front of a centred carousel (pixels). */
    private var gap = 0
    private var lead = 0
    /** A carousel that loops and shows its neighbours: the row goes on past its ends (L49). */
    private val wrap: Boolean get() = settings.loop && settings.slideSize > 0 && slides.size > 1
    private val visible = Rect()

    private var touching = false
    private var ticking = false
    private var resumeDelay = 0L
    private var page = 0

    /** Set by the place: a pop-up message is open over the screen. */
    var underOverlay: Boolean = false
        set(value) {
            field = value
            evaluate()
        }

    /** Set by the place: the app is in the foreground. */
    var appInFront: Boolean = true
        set(value) {
            field = value
            evaluate()
        }

    /** Told when another slide comes to the front (by a swipe or by itself). */
    @JvmField
    var onPage: ((Int) -> Unit)? = null

    val count: Int get() = slides.size

    /** The slide at [index] as the row is now (slides may have been taken out since it was set up). */
    fun slideAt(index: Int): CarouselSlide? = slides.getOrNull(index)

    /** The slide in front (0 is the first). */
    val current: Int get() = page
    val currentIndex: Int get() = page
    /** True while the auto-swipe timer is scheduled. */
    val autoSwiping: Boolean get() = ticking

    /** The slides were planned dark (the phone's or the app's dark appearance): what is drawn around them follows. */
    val dark: Boolean get() = slides.firstOrNull()?.ctx?.env?.dark == true

    private val tick = Runnable {
        ticking = false
        Guard.mainDo(GuardSite.TIMER, session) { advance() }
    }
    private val onScroll = ViewTreeObserver.OnScrollChangedListener { Guard.mainDo(GuardSite.VIEW_STATE, session) { evaluate() } }
    // Focus that comes into it or leaves it, also for a view elsewhere on the screen (no call reaches the carousel then)
    private val onFocus = ViewTreeObserver.OnGlobalFocusChangeListener { _, _ -> Guard.mainDo(GuardSite.VIEW_STATE, session) { evaluate() } }
    // After any layout of the screen the carousel may have come into view (its place has just opened) or left it
    private val onLaidOut = ViewTreeObserver.OnGlobalLayoutListener { Guard.mainDo(GuardSite.VIEW_STATE, session) { evaluate() } }
    // An accessibility service (a screen reader, a switch, voice control) turned on or off while it is up
    private val onAccessibility =
        AccessibilityManager.AccessibilityStateChangeListener { Guard.mainDo(GuardSite.VIEW_STATE, session) { evaluate() } }

    init {
        addView(pager)
    }

    /**
     * Shows [list]. [slideWidthPx] x [slideHeightPx] is the size of every slide. [bar] is the indicator the
     * format adds under the slides, if any.
     */
    fun setSlides(list: List<CarouselSlide>, config: CarouselSettings, slideWidthPx: Int, slideHeightPx: Int, bar: CarouselIndicator?) {
        stop()
        pager.session = session
        slides.clear()
        slides.addAll(list)
        settings = config
        slideWidth = slideWidthPx
        slideHeight = slideHeightPx
        val place = list.firstOrNull()?.ctx?.env?.availableWidthPx ?: slideWidthPx
        gap = LayoutEngine.slideGap(place, slideWidthPx, config, density)
        // L5, L78: a centred carousel, or one slide narrower than its place, sits in the middle
        lead = if (config.slideSize == 2 || list.size < 2) maxOf(0, place - slideWidthPx) / 2 else 0
        indicator?.let { removeView(it.view) }
        indicator = bar
        bar?.let { addView(it.view) }
        page = 0
        pager.reset()
        bar?.onPage(0, list.size)
        requestLayout()
        evaluate()
    }

    /** Takes one slide out (its message ended). Returns how many are left. */
    fun removeSlide(slide: CarouselSlide): Int {
        val at = slides.indexOf(slide)
        if (at < 0) return slides.size
        val front = slides.getOrNull(page)
        slides.removeAt(at)
        // The row stays on the slide it shows; when that is the one that went, the next one takes its place
        val moved = front === slide
        page = if (moved || front == null) minOf(at, slides.size - 1).coerceAtLeast(0) else slides.indexOf(front).coerceAtLeast(0)
        pager.slideRemoved()
        indicator?.onPage(page, slides.size)
        if (moved && slides.isNotEmpty()) onPage?.invoke(page)
        evaluate()
        return slides.size
    }

    /** The next slide (for "next" buttons and screen readers). Wraps to the first when the carousel loops. */
    fun next() = go(if (page + 1 < slides.size) page + 1 else if (!settings.loop) page else if (wrap) slides.size else 0)

    fun previous() = go(if (page > 0) page - 1 else if (!settings.loop) page else if (wrap) -1 else slides.size - 1)

    /**
     * Puts slide [index] in front at once, without moving there and without reporting it as a slide moved to: for
     * a carousel drawn again that goes back to where it was.
     */
    fun jumpTo(index: Int) {
        if (index !in 0 until slides.size || index == page) return
        page = index
        pager.jumpTo(index)
        indicator?.onPage(index, slides.size)
        evaluate()
    }

    /** Brings slide [index] to the front. */
    fun show(index: Int) {
        if (index in 0 until slides.size) go(index)
    }

    /** Brings the slide at row position [to] to the front: one before the first or after the last when the row wraps. */
    private fun go(to: Int) {
        if (to == page || slides.isEmpty()) return
        if (Motion.animationsOn(context) && isLaidOut && isAttachedToWindow) {
            pager.glideTo(to, 0)
        } else {
            val index = to.mod(slides.size)
            pager.jumpTo(index)
            setPage(index)
        }
    }

    override fun inFront(messageId: String, slideId: String?): Boolean {
        val slide = slides.getOrNull(pager.nearest()) ?: return false
        if (slide.ctx.session.ref.messageId != messageId) return false
        return slideId == null || slide.frame.slideId == slideId
    }

    /** The row has come to rest on slide [index]. */
    private fun setPage(index: Int) {
        if (index == page || index !in 0 until slides.size) return
        page = index
        indicator?.onPage(index, slides.size)
        onPage?.invoke(index)
        pager.announce()
        // The indicator says "Slide 2 of 4" itself; without one (set to "none"), the row says it
        if (indicator == null && slides.size > 1) {
            @Suppress("DEPRECATION")
            pager.announceForAccessibility(context.getString(R.string.clikgate_msg_slide, index + 1, slides.size))
        }
    }

    // ------------------------------------------------------------------------------------------ auto-swipe

    private fun mayRun(): Boolean {
        if (session?.alive == false) return false
        if (!settings.autoSwipe || slides.size < 2 || touching || underOverlay || !appInFront) return false
        if (!isAttachedToWindow || windowVisibility != View.VISIBLE || !isShown || !hasWindowFocus()) return false
        // Never while a keyboard's or a switch's focus is inside it: the control it is on would move away
        if (hasFocus()) return false
        if (!Motion.autoMoveAllowed(context)) return false
        if (!settings.loop && page >= slides.size - 1) return false
        // At least half of it on screen
        if (width <= 0 || height <= 0 || !getGlobalVisibleRect(visible)) return false
        return visible.width().toLong() * visible.height() * 2 >= width.toLong() * height
    }

    /** Looks again at whether the carousel may move by itself (its place finished opening, for example). */
    fun recheck() = evaluate()

    /** Starts or stops the timer to match the moment. Called whenever anything it depends on may have changed. */
    private fun evaluate() {
        if (mayRun()) {
            if (!ticking) {
                ticking = true
                val delay = if (resumeDelay > 0) resumeDelay else settings.intervalSeconds * 1000L
                resumeDelay = 0
                MessageThreads.postMain(tick, delay)
            }
        } else {
            stop()
        }
    }

    private fun stop() {
        if (ticking) {
            ticking = false
            MessageThreads.cancelMain(tick)
        }
    }

    private fun advance() {
        if (!mayRun()) return
        next()
        evaluate()
    }

    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        Guard.mainDo(GuardSite.VIEW_TOUCH, session) {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    touching = true
                    stop()
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    touching = false
                    // It starts again a while after the finger lifts
                    resumeDelay = RESUME_AFTER_TOUCH_MS
                    evaluate()
                }
            }
        }
        return super.dispatchTouchEvent(event)
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        Guard.mainDo(GuardSite.VIEW_STATE, session) {
            viewTreeObserver.addOnScrollChangedListener(onScroll)
            viewTreeObserver.addOnGlobalLayoutListener(onLaidOut)
            viewTreeObserver.addOnGlobalFocusChangeListener(onFocus)
            accessibility()?.addAccessibilityStateChangeListener(onAccessibility)
            pager.resume()
            evaluate()
        }
    }

    override fun onDetachedFromWindow() {
        Guard.mainDo(GuardSite.VIEW_STATE, session) {
            stop()
            pager.rest()
            viewTreeObserver.removeOnScrollChangedListener(onScroll)
            viewTreeObserver.removeOnGlobalLayoutListener(onLaidOut)
            viewTreeObserver.removeOnGlobalFocusChangeListener(onFocus)
            accessibility()?.removeAccessibilityStateChangeListener(onAccessibility)
        }
        super.onDetachedFromWindow()
    }

    private fun accessibility(): AccessibilityManager? =
        context.getSystemService(Context.ACCESSIBILITY_SERVICE) as? AccessibilityManager

    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        Guard.mainDo(GuardSite.VIEW_STATE, session) { evaluate() }
    }

    override fun onVisibilityChanged(changedView: View, visibility: Int) {
        super.onVisibilityChanged(changedView, visibility)
        Guard.mainDo(GuardSite.VIEW_STATE, session) { evaluate() }
    }

    override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
        super.onWindowFocusChanged(hasWindowFocus)
        Guard.mainDo(GuardSite.VIEW_STATE, session) { evaluate() }
    }

    // ------------------------------------------------------------------------------------------ layout

    override fun measureGuarded(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = MeasureSpec.getSize(widthMeasureSpec)
        val bar = indicator
        pager.session = session
        pager.measure(MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(slideHeight, MeasureSpec.EXACTLY))
        bar?.view?.measure(MeasureSpec.makeMeasureSpec(w, MeasureSpec.EXACTLY), MeasureSpec.makeMeasureSpec(bar.heightPx, MeasureSpec.EXACTLY))
        setMeasuredDimension(w, slideHeight + (bar?.heightPx ?: 0))
    }

    override fun layoutGuarded(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        val w = right - left
        pager.layout(0, 0, w, slideHeight)
        indicator?.let { it.view.layout(0, slideHeight, w, slideHeight + it.heightPx) }
        if (changed) evaluate()
    }

    /**
     * A slide's cell: exactly one slide wide and high, whatever is inside, at row position [pos] (the slide's index,
     * one lap before or after it when the row wraps). L49: a corner radius clips it, its background included.
     */
    private class SlideCell(context: Context, val slide: CarouselSlide, val w: Int, val h: Int, @JvmField var pos: Int, radius: Float) : GuardedGroup(context) {
        init {
            session = slide.ctx.session
            clipChildren = false
            if (radius > 0f) {
                outlineProvider = Corners(radius)
                clipToOutline = true
            }
        }

        override fun measureGuarded(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            for (i in 0 until childCount) getChildAt(i).measure(widthMeasureSpec, heightMeasureSpec)
            setMeasuredDimension(w, h)
        }

        override fun layoutGuarded(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
            // L77: a design frame is never drawn wider than its cap: a wider slide centres it
            for (i in 0 until childCount) getChildAt(i).let {
                val x = maxOf(0, w - it.measuredWidth) / 2
                it.layout(x, 0, x + it.measuredWidth, it.measuredHeight)
            }
        }
    }

    /** A slide cell's rounded outline. */
    private class Corners(private val radius: Float) : ViewOutlineProvider() {
        override fun getOutline(view: View, outline: Outline) = outline.setRoundRect(0, 0, view.width, view.height, radius)
    }

    /**
     * The row of slides. Its children are the cells of the slides near the front, each at its place on the
     * screen: the row moves by moving them, [scroll] pixels from where the first slide is in front. A row that
     * wraps goes one slide past each end (to the last slide before the first, the first after the last) and,
     * at rest there, is the same row one lap along.
     */
    private inner class Pager(context: Context) : GuardedGroup(context) {
        private val config = ViewConfiguration.get(context)
        private val slop = config.scaledTouchSlop
        private val flingSpeed = config.scaledMinimumFlingVelocity
        private val topSpeed = config.scaledMaximumFlingVelocity
        private val scroller = OverScroller(context, SETTLE)

        /** How far the row has moved: 0 with the first slide in front, [pitch] more for each slide after it. */
        private var scroll = 0
        private var gliding = false
        private var target = 0

        // The gesture in progress
        private var dragging = false
        private var gaveUp = false
        private var pointer = -1
        private var downX = 0f
        private var downY = 0f
        private var lastX = 0f
        private var carry = 0f
        private var velocity: VelocityTracker? = null

        private val frame = Runnable { Guard.mainDo(GuardSite.ANIMATION, session) { glide() } }
        private val sync = Runnable { Guard.mainDo(GuardSite.MOUNT, session) { populate() } }

        /** From one slide's leading edge to the next one's (L5). */
        private val pitch: Int get() = slideWidth + gap
        private val last: Int get() = maxOf(0, slides.size - 1) * pitch
        private val rtl: Boolean get() = layoutDirection == View.LAYOUT_DIRECTION_RTL

        /** The row position nearest the front: the one with at least half of itself in view. */
        private fun front(): Int = maxOf(1, pitch).let { p -> (scroll + p / 2).floorDiv(p) }

        /** The slide nearest the front. */
        fun nearest(): Int = if (slides.isEmpty()) 0 else front().mod(slides.size)

        /** The slide at row position [pos]. */
        private fun slideAt(pos: Int): CarouselSlide? = slides.getOrNull(if (wrap) pos.mod(slides.size) else pos)

        // ---------------------------------------------------------------------------------- the slides' cells

        /** New slides: nothing of the old ones is kept. */
        fun reset() {
            halt()
            scroll = 0
            removeAllViews()
            populate()
        }

        /** A slide was taken out of the list: the row goes to rest on the slide in front; the cells follow. */
        fun slideRemoved() {
            halt()
            scroll = page * pitch
            // Each cell goes with its slide; the cell of the slide taken out stays where it is until it is removed
            for (i in 0 until childCount) (getChildAt(i) as? SlideCell)?.let { it.pos = slides.indexOf(it.slide).let { at -> if (at < 0) NO_POS else at } }
            // Not from inside whatever pass over the row this is called in: on the main thread's next turn
            MessageThreads.postMain(sync)
        }

        fun jumpTo(index: Int) {
            halt()
            scroll = index * pitch
            populate(index)
        }

        /** The view left its window: a move in progress ends on the slide the row last rested on. */
        fun rest() {
            halt()
            scroll = page * pitch
        }

        /** Back in a window: the cells are brought in line after this pass. */
        fun resume() {
            MessageThreads.postMain(sync)
        }

        private fun cellAt(pos: Int): SlideCell? {
            for (i in 0 until childCount) (getChildAt(i) as? SlideCell)?.let { if (it.pos == pos) return it }
            return null
        }

        /**
         * Brings the cells in line with the slides and the row's position: a cell for every row position in view
         * and, at rest, for the neighbours of the one in front ([around]); none for the rest. Never called from
         * inside a pass over the row's children.
         */
        private fun populate(around: Int = page) {
            val p = pitch
            if (p <= 0 || slides.isEmpty() || slideWidth <= 0) {
                if (childCount > 0) removeAllViews()
                return
            }
            val room = if (width > 0) width else slideWidth
            // What is in view now: every position whose cell reaches into the row
            var from = (scroll - lead - slideWidth).floorDiv(p) + 1
            var to = (scroll - lead + room - 1).floorDiv(p)
            // At rest the neighbours are made ready, so the next swipe finds its slide there; while the row
            // moves, only what comes into view is built, and what is already there stays
            val resting = !dragging && !gliding
            if (resting) {
                from = minOf(from, around - 1)
                to = maxOf(to, around + 1)
            }
            // A row that doesn't wrap has nothing before its first slide or after its last (L49: empty space)
            if (!wrap) {
                from = maxOf(0, from)
                to = minOf(slides.size - 1, to)
            }
            // While it moves, a cell just out of view stays (the finger may turn back)
            val spare = if (resting) 0 else 1
            var i = childCount - 1
            while (i >= 0) {
                val cell = getChildAt(i) as? SlideCell
                if (cell == null || cell.pos < from - spare || cell.pos > to + spare || slideAt(cell.pos) !== cell.slide || cellAt(cell.pos) !== cell) removeViewAt(i)
                i--
            }
            for (at in from..to) {
                if (cellAt(at) != null) continue
                val slide = slideAt(at) ?: continue
                val cell = SlideCell(context, slide, slideWidth, slideHeight, at, settings.radiusDp * density)
                // Built in one go: the slide is coming into view now
                val surface = mounter.mountNow(context, slide.frame, slide.ctx)
                if (surface != null) cell.addView(surface) else MessageThreads.postMain({ Guard.mainDo(GuardSite.TIMER, session) { evaluate() } })
                addView(cell)
                cell.measure(exactly(slideWidth), exactly(slideHeight))
                val x = leftOf(at)
                cell.layout(x, 0, x + slideWidth, slideHeight)
            }
            place()
        }

        private fun exactly(size: Int) = MeasureSpec.makeMeasureSpec(maxOf(0, size), MeasureSpec.EXACTLY)

        /** Where the left edge of the cell at row position [index] is now. */
        private fun leftOf(index: Int): Int {
            val along = lead + index * pitch - scroll
            return if (rtl) (if (width > 0) width else slideWidth) - slideWidth - along else along
        }

        /** Puts every cell where its slide is now. Only the slide in front is read by a screen reader. */
        private fun place() {
            val front = front()
            for (i in 0 until childCount) {
                val cell = getChildAt(i) as? SlideCell ?: continue
                if (cell.pos == NO_POS) continue
                val dx = leftOf(cell.pos) - cell.left
                if (dx != 0) cell.offsetLeftAndRight(dx)
                cell.importantForAccessibility = if (cell.pos == front) IMPORTANT_FOR_ACCESSIBILITY_AUTO else IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
            }
        }

        private fun moveTo(position: Int) {
            val to = if (wrap) position.coerceIn(-pitch, slides.size * pitch) else position.coerceIn(0, last)
            if (to == scroll) return
            scroll = to
            populate()
        }

        override fun measureGuarded(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            for (i in 0 until childCount) getChildAt(i).measure(exactly(slideWidth), exactly(slideHeight))
            setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), MeasureSpec.getSize(heightMeasureSpec))
        }

        override fun layoutGuarded(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
            for (i in 0 until childCount) {
                val cell = getChildAt(i) as? SlideCell ?: continue
                // A cell whose slide has just been taken out stays where it is until it is removed (it draws nothing)
                val x = if (cell.pos == NO_POS) cell.left else leftOf(cell.pos)
                cell.layout(x, 0, x + slideWidth, slideHeight)
            }
            // A new width shows more or less of the row: after this pass
            if (changed) MessageThreads.postMain(sync)
        }

        // ---------------------------------------------------------------------------------- moving by itself

        /**
         * Moves the row to rest on row position [index] (a slide, or one past an end of a row that wraps), as fast
         * as [speed] (pixels a second) asks, 0 for a calm move.
         */
        fun glideTo(index: Int, speed: Int) {
            val to = if (wrap) index.coerceIn(-1, slides.size) else index.coerceIn(0, maxOf(0, slides.size - 1))
            val dx = to * pitch - scroll
            if (dx == 0) {
                gliding = false
                arrived(to)
                return
            }
            if (!Motion.animationsOn(context)) {
                // Animations off: the row is at rest on the slide at once, without moving there
                gliding = false
                moveTo(to * pitch)
                arrived(to)
                return
            }
            target = to
            gliding = true
            scroller.startScroll(scroll, 0, dx, 0, duration(dx, speed))
            postOnAnimation(frame)
        }

        /** How long a move of [dx] pixels takes: the platform pager's own rule (faster for a faster flick, never long). */
        private fun duration(dx: Int, speed: Int): Int {
            val w = maxOf(1, if (width > 0) width else slideWidth)
            val half = w / 2f
            val ratio = minOf(1f, abs(dx).toFloat() / w)
            val distance = half + half * sin(((ratio - 0.5f) * 0.3f * Math.PI / 2.0).toFloat())
            val v = abs(speed)
            val ms = if (v > 0) 4 * Math.round(1000 * abs(distance / v)) else ((abs(dx).toFloat() / maxOf(1, pitch) + 1) * 100).toInt()
            return ms.coerceIn(1, MAX_SETTLE_MS)
        }

        private fun glide() {
            if (!gliding) return
            if (scroller.computeScrollOffset()) moveTo(scroller.currX)
            if (scroller.isFinished) {
                gliding = false
                moveTo(target * pitch)
                arrived(target)
            } else {
                postOnAnimation(frame)
            }
        }

        /** The row is at rest on row position [index]. */
        private fun arrived(index: Int) {
            val at = if (slides.isEmpty()) 0 else index.mod(slides.size)
            if (at != index) {
                // Past an end of a row that wraps: the same picture, one lap along
                val laps = at - index
                scroll += laps * pitch
                for (i in 0 until childCount) (getChildAt(i) as? SlideCell)?.let { if (it.pos != NO_POS) it.pos += laps }
            }
            setPage(at)
            // The new neighbours are built after this frame, not in it
            MessageThreads.postMain(sync)
            evaluate()
        }

        /** Stops a move where it is (a finger caught the row, the slides changed, the view left its window). */
        fun halt() {
            removeCallbacks(frame)
            MessageThreads.cancelMain(sync)
            if (gliding) {
                gliding = false
                scroller.abortAnimation()
            }
            endDrag()
        }

        // ---------------------------------------------------------------------------------- moving by hand

        override fun onInterceptTouchEvent(event: MotionEvent): Boolean {
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    begin(event)
                    // A finger on a row that is still moving catches it there
                    if (gliding) {
                        removeCallbacks(frame)
                        gliding = false
                        scroller.abortAnimation()
                        startDrag()
                    }
                }
                MotionEvent.ACTION_MOVE -> if (!dragging && !gaveUp) watch(event)
                MotionEvent.ACTION_POINTER_UP -> pointerUp(event)
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> if (!dragging) endDrag()
            }
            velocity?.addMovement(event)
            return dragging
        }

        override fun onTouchEvent(event: MotionEvent): Boolean {
            if (slides.size < 2) return false
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> if (pointer < 0) begin(event)
                MotionEvent.ACTION_MOVE -> {
                    if (!dragging && !gaveUp) watch(event)
                    if (dragging) {
                        val i = event.findPointerIndex(pointer)
                        if (i >= 0) {
                            val x = event.getX(i)
                            dragBy(x - lastX)
                            lastX = x
                        }
                    }
                }
                MotionEvent.ACTION_POINTER_DOWN -> {
                    // The newest finger leads
                    val i = event.actionIndex
                    pointer = event.getPointerId(i)
                    lastX = event.getX(i)
                }
                MotionEvent.ACTION_POINTER_UP -> pointerUp(event)
                MotionEvent.ACTION_UP -> {
                    if (dragging) {
                        velocity?.addMovement(event)
                        velocity?.computeCurrentVelocity(1000, topSpeed.toFloat())
                        release(velocity?.getXVelocity(pointer) ?: 0f)
                    } else if (!gaveUp && abs(event.x - downX) <= slop && abs(event.y - downY) <= slop) {
                        // A tap that nothing of the slide took (a button or a slide that opens something takes
                        // its own): just above the indicator it is a tap on the indicator, which gives its low
                        // strip the height a finger needs without making the carousel any higher
                        val bar = indicator
                        if (bar != null && downY >= height - maxOf(0, Math.round(TAP_TARGET_DP * density) - bar.heightPx)) bar.tapNear(event.x)
                    }
                    endDrag()
                    return true
                }
                MotionEvent.ACTION_CANCEL -> {
                    if (dragging) release(0f)
                    endDrag()
                    return true
                }
            }
            velocity?.addMovement(event)
            return true
        }

        private fun begin(event: MotionEvent) {
            endDrag()
            pointer = event.getPointerId(0)
            downX = event.x
            downY = event.y
            lastX = downX
            carry = 0f
            velocity = VelocityTracker.obtain()
        }

        /** Decides what a moving finger is doing: a sideways drag is the row's; an up-and-down one is the screen's. */
        private fun watch(event: MotionEvent) {
            val i = event.findPointerIndex(pointer)
            if (i < 0 || slides.size < 2) return
            val dx = event.getX(i) - downX
            val dy = event.getY(i) - downY
            if (abs(dx) > slop && abs(dx) * 0.5f > abs(dy)) {
                // Before the first slide or past the last of a carousel that doesn't loop, the drag is the screen's
                // (a pager or a drawer of the app around it)
                val later = (dx < 0) != rtl
                if (!settings.loop && (if (later) scroll >= last else scroll <= 0)) {
                    gaveUp = true
                    return
                }
                // The row starts from where the finger is now, not with a jump of the slop
                lastX = downX + if (dx > 0) slop else -slop
                startDrag()
            } else if (abs(dy) > slop) {
                gaveUp = true
            }
        }

        private fun startDrag() {
            dragging = true
            carry = 0f
            // The screen around the carousel (a page that scrolls up and down) leaves this gesture to the row
            parent?.requestDisallowInterceptTouchEvent(true)
        }

        private fun dragBy(fingerDx: Float) {
            // The row follows the finger: towards later slides when the finger moves against the reading direction
            val wanted = (if (rtl) fingerDx else -fingerDx) + carry
            val whole = wanted.toInt()
            carry = wanted - whole
            if (whole != 0) moveTo(scroll + whole)
        }

        /** The finger lifted with [speed] (pixels a second along the screen): the row goes to rest on a slide. */
        private fun release(speed: Float) {
            val p = maxOf(1, pitch)
            // Along the row: positive towards later slides
            val along = if (rtl) speed else -speed
            val to = if (abs(along) >= flingSpeed) {
                // A flick: one slide on in its direction from where the row is
                if (along > 0) scroll.floorDiv(p) + 1 else (scroll + p - 1).floorDiv(p) - 1
            } else {
                (scroll + p / 2).floorDiv(p)
            }
            dragging = false
            glideTo(to, along.toInt())
        }

        private fun pointerUp(event: MotionEvent) {
            val i = event.actionIndex
            if (event.getPointerId(i) != pointer) return
            // The finger that led has lifted: another one that is still down takes over, without a jump
            val other = if (i == 0) 1 else 0
            if (other < event.pointerCount) {
                pointer = event.getPointerId(other)
                lastX = event.getX(other)
                velocity?.clear()
            }
        }

        private fun endDrag() {
            dragging = false
            gaveUp = false
            pointer = -1
            velocity?.recycle()
            velocity = null
        }

        // ---------------------------------------------------------------------------------- screen readers

        override fun getAccessibilityClassName(): CharSequence = PAGER_CLASS

        override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
            super.onInitializeAccessibilityNodeInfo(info)
            Guard.mainDo(GuardSite.VIEW_ACCESSIBILITY, session) {
                info.className = PAGER_CLASS
                val many = slides.size > 1
                info.isScrollable = many
                info.collectionInfo = AccessibilityNodeInfo.CollectionInfo.obtain(1, slides.size, false)
                if (many && (page < slides.size - 1 || settings.loop)) info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_FORWARD)
                if (many && (page > 0 || settings.loop)) info.addAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_SCROLL_BACKWARD)
            }
        }

        override fun onInitializeAccessibilityEvent(event: AccessibilityEvent) {
            super.onInitializeAccessibilityEvent(event)
            Guard.mainDo(GuardSite.VIEW_ACCESSIBILITY, session) {
                event.className = PAGER_CLASS
                event.isScrollable = slides.size > 1
                if (event.eventType == AccessibilityEvent.TYPE_VIEW_SCROLLED) {
                    event.itemCount = slides.size
                    event.fromIndex = page
                    event.toIndex = page
                }
            }
        }

        override fun performAccessibilityAction(action: Int, arguments: Bundle?): Boolean =
            Guard.main(GuardSite.VIEW_ACCESSIBILITY, session, false) {
                when (action) {
                    AccessibilityNodeInfo.ACTION_SCROLL_FORWARD -> turn { next() }
                    AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD -> turn { previous() }
                    else -> super.performAccessibilityAction(action, arguments)
                }
            }

        private inline fun turn(move: () -> Unit): Boolean {
            val before = if (gliding) target else page
            move()
            return (if (gliding) target else page) != before
        }

        /** Tells a screen reader that another slide is in front. */
        fun announce() {
            sendAccessibilityEvent(AccessibilityEvent.TYPE_VIEW_SCROLLED)
        }

        // Focus that moves into a slide that isn't in front (a screen reader, a keyboard) brings that slide there

        override fun requestChildRectangleOnScreen(child: View, rectangle: Rect, immediate: Boolean): Boolean =
            Guard.main(GuardSite.VIEW_ACCESSIBILITY, session, false) { reveal(child) }

        override fun requestChildFocus(child: View, focused: View?) {
            super.requestChildFocus(child, focused)
            Guard.mainDo(GuardSite.VIEW_ACCESSIBILITY, session) { reveal(child) }
        }

        private fun reveal(child: View): Boolean {
            val cell = child as? SlideCell ?: return false
            if (cell.pos == NO_POS || cell.pos == front() || dragging) return false
            // Focus moves in the middle of other things (a touch, a layout): the row moves after them
            MessageThreads.postMain({
                Guard.mainDo(GuardSite.VIEW_ACCESSIBILITY, session) {
                    if (slideAt(cell.pos) === cell.slide && !dragging) go(cell.pos)
                }
            })
            return true
        }
    }

    companion object {
        const val RESUME_AFTER_TOUCH_MS = 5_000L

        /** The row position of a cell whose slide was taken out. */
        private const val NO_POS = Int.MIN_VALUE

        /** The longest the row takes to come to rest. */
        private const val MAX_SETTLE_MS = 600

        /** What a screen reader calls a row of pages (the name it knows a pager by). */
        private const val PAGER_CLASS = "androidx.viewpager.widget.ViewPager"

        /** How high the indicator's tap area is, the strip itself and the part of the slides just above it together. */
        private const val TAP_TARGET_DP = 48f

        /** Fast at first, then easing into place: the curve the platform's pagers settle with. */
        private val SETTLE = Interpolator { t ->
            val u = t - 1f
            u * u * u * u * u + 1f
        }
    }
}
