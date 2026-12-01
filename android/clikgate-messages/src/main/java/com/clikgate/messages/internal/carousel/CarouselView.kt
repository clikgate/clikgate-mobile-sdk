package com.clikgate.messages.internal.carousel

import android.content.Context
import android.graphics.Rect
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import android.view.ViewTreeObserver
import android.view.accessibility.AccessibilityManager
import androidx.recyclerview.widget.LinearLayoutManager
import androidx.recyclerview.widget.PagerSnapHelper
import androidx.recyclerview.widget.RecyclerView
import com.clikgate.messages.internal.host.Motion
import com.clikgate.messages.internal.layout.CarouselSettings
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.runtime.CarouselIndicator
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.view.GuardedGroup
import com.clikgate.messages.internal.view.Mounter

/** One slide: its planned frame and what building its views needs (its session, images, actions). */
internal class CarouselSlide(@JvmField val frame: FramePlan, @JvmField val ctx: MountContext)

/**
 * The carousel engine: 2 to 8 slides in a horizontal list that snaps to one slide at a time.
 *
 * - **Paging:** the platform's own list with page snapping, so a swipe feels like every other swipe on the phone.
 *   In a "peek" carousel the slides are narrower and the next one shows at the edge.
 * - **Recycling:** only the slide in front and its neighbours have views; a slide that scrolls away gives its
 *   views up and gets new ones when it comes back. Images are decoded once for the whole carousel and never
 *   reloaded while swiping, so a slide never appears with a blank image.
 * - **Height:** every slide has the height of the tallest, so the place never changes size while swiping.
 * - **Auto-swipe:** one timer, and only while all of this holds: the carousel is attached, its window is visible
 *   and has focus, at least half of it is on screen, the app is in the foreground, no pop-up message is open,
 *   nobody is touching it, and the phone has animations on and no screen reader exploring by touch. When any of
 *   these stops holding, the timer is removed (it doesn't keep ticking). After a touch it starts again
 *   [RESUME_AFTER_TOUCH_MS] later. The reduced-motion and screen reader rules can't be overridden by a message.
 */
internal class CarouselView(context: Context, private val mounter: Mounter) : GuardedGroup(context) {
    private val pager = Pager(context)
    private val layout = LinearLayoutManager(context, RecyclerView.HORIZONTAL, false)
    private val slides = ArrayList<CarouselSlide>()
    private var settings = CarouselSettings(false, false, 5, false, "none", false)
    private var slideWidth = 0
    private var slideHeight = 0
    private var indicator: CarouselIndicator? = null
    private val density = context.resources.displayMetrics.density
    private val gap = Math.round(LayoutEngine.SLIDE_GAP_DP * density)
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

    /** The slide in front (0 is the first). */
    val current: Int get() = page
    val currentIndex: Int get() = page
    /** True while the auto-swipe timer is scheduled. */
    val autoSwiping: Boolean get() = ticking

    private val tick = Runnable {
        ticking = false
        Guard.mainDo(GuardSite.TIMER, session) { advance() }
    }
    private val onScroll = ViewTreeObserver.OnScrollChangedListener { evaluate() }
    // After any layout of the screen the carousel may have come into view (its place has just opened) or left it
    private val onLaidOut = ViewTreeObserver.OnGlobalLayoutListener { evaluate() }
    private val onTouchExploration = AccessibilityManager.TouchExplorationStateChangeListener { evaluate() }

    init {
        pager.layoutManager = layout
        pager.overScrollMode = View.OVER_SCROLL_NEVER
        pager.isNestedScrollingEnabled = false
        pager.setHasFixedSize(true)
        pager.setItemViewCacheSize(1)
        pager.itemAnimator = null
        pager.clipToPadding = false
        PagerSnapHelper().attachToRecyclerView(pager)
        pager.addItemDecoration(object : RecyclerView.ItemDecoration() {
            override fun getItemOffsets(outRect: Rect, view: View, parent: RecyclerView, state: RecyclerView.State) {
                // The gap sits after each slide (before it, for right-to-left)
                if (!settings.peek) return
                if (parent.layoutDirection == View.LAYOUT_DIRECTION_RTL) outRect.left = gap else outRect.right = gap
            }
        })
        pager.addOnScrollListener(object : RecyclerView.OnScrollListener() {
            override fun onScrollStateChanged(recyclerView: RecyclerView, newState: Int) {
                if (newState == RecyclerView.SCROLL_STATE_IDLE) Guard.mainDo(GuardSite.TIMER, session) { settled() }
            }
        })
        addView(pager)
    }

    /**
     * Shows [list]. [slideWidthPx] x [slideHeightPx] is the size of every slide. [bar] is the indicator the
     * format adds under the slides, if any.
     */
    fun setSlides(list: List<CarouselSlide>, config: CarouselSettings, slideWidthPx: Int, slideHeightPx: Int, bar: CarouselIndicator?) {
        stop()
        slides.clear()
        slides.addAll(list)
        settings = config
        slideWidth = slideWidthPx
        slideHeight = slideHeightPx
        indicator?.let { removeView(it.view) }
        indicator = bar
        bar?.let { addView(it.view) }
        // Room after the slide for the gap and the edge of the next one
        val peek = if (config.peek) Math.round(LayoutEngine.PEEK_DP * density) else 0
        pager.setPaddingRelative(0, 0, peek, 0)
        pager.recycledViewPool.clear()
        for (i in list.indices) pager.recycledViewPool.setMaxRecycledViews(i, 0)
        pager.adapter = Slides()
        page = 0
        bar?.onPage(0, list.size)
        requestLayout()
        evaluate()
    }

    /** Takes one slide out (its message ended). Returns how many are left. */
    fun removeSlide(slide: CarouselSlide): Int {
        val at = slides.indexOf(slide)
        if (at >= 0) {
            slides.removeAt(at)
            pager.recycledViewPool.clear()
            pager.adapter = Slides()
            page = minOf(page, maxOf(0, slides.size - 1))
            if (slides.isNotEmpty()) pager.scrollToPosition(page)
            indicator?.onPage(page, slides.size)
            evaluate()
        }
        return slides.size
    }

    /** The next slide (for "next" buttons and screen readers). Wraps to the first when the carousel loops. */
    fun next() = show(if (page + 1 < slides.size) page + 1 else if (settings.loop) 0 else page)

    fun previous() = show(if (page > 0) page - 1 else if (settings.loop) slides.size - 1 else page)

    /**
     * Puts slide [index] in front at once, without moving there and without reporting it as a slide moved to: for
     * a carousel drawn again that goes back to where it was.
     */
    fun jumpTo(index: Int) {
        if (index !in 0 until slides.size || index == page) return
        pager.scrollToPosition(index)
        page = index
        indicator?.onPage(index, slides.size)
        evaluate()
    }

    /** Brings slide [index] to the front. */
    fun show(index: Int) {
        if (index !in 0 until slides.size || index == page) return
        if (Motion.animationsOn(context) && isLaidOut) pager.smoothScrollToPosition(index) else {
            pager.scrollToPosition(index)
            setPage(index)
        }
    }

    private fun settled() {
        val first = layout.findFirstCompletelyVisibleItemPosition()
        if (first != RecyclerView.NO_POSITION) setPage(first)
    }

    private fun setPage(index: Int) {
        if (index == page || index !in 0 until slides.size) return
        page = index
        indicator?.onPage(index, slides.size)
        onPage?.invoke(index)
    }

    // ------------------------------------------------------------------------------------------ auto-swipe

    private fun mayRun(): Boolean {
        if (session?.alive == false) return false
        if (!settings.autoSwipe || slides.size < 2 || touching || underOverlay || !appInFront) return false
        if (!isAttachedToWindow || windowVisibility != View.VISIBLE || !isShown || !hasWindowFocus()) return false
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
        return super.dispatchTouchEvent(event)
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        Guard.mainDo(GuardSite.VIEW_STATE, session) {
            viewTreeObserver.addOnScrollChangedListener(onScroll)
            viewTreeObserver.addOnGlobalLayoutListener(onLaidOut)
            accessibility()?.addTouchExplorationStateChangeListener(onTouchExploration)
            evaluate()
        }
    }

    override fun onDetachedFromWindow() {
        Guard.mainDo(GuardSite.VIEW_STATE, session) {
            stop()
            viewTreeObserver.removeOnScrollChangedListener(onScroll)
            viewTreeObserver.removeOnGlobalLayoutListener(onLaidOut)
            accessibility()?.removeTouchExplorationStateChangeListener(onTouchExploration)
        }
        super.onDetachedFromWindow()
    }

    private fun accessibility(): AccessibilityManager? =
        context.getSystemService(Context.ACCESSIBILITY_SERVICE) as? AccessibilityManager

    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        evaluate()
    }

    override fun onVisibilityChanged(changedView: View, visibility: Int) {
        super.onVisibilityChanged(changedView, visibility)
        evaluate()
    }

    override fun onWindowFocusChanged(hasWindowFocus: Boolean) {
        super.onWindowFocusChanged(hasWindowFocus)
        evaluate()
    }

    // ------------------------------------------------------------------------------------------ layout

    override fun measureGuarded(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        val w = MeasureSpec.getSize(widthMeasureSpec)
        val bar = indicator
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

    private inner class Slides : RecyclerView.Adapter<RecyclerView.ViewHolder>() {
        override fun getItemCount(): Int = slides.size

        /** Every slide is its own kind: a slide's views are never handed to another slide. */
        override fun getItemViewType(position: Int): Int = position

        override fun onCreateViewHolder(parent: ViewGroup, viewType: Int): RecyclerView.ViewHolder {
            val slide = slides.getOrNull(viewType)
            val holder = SlideView(parent.context, slideWidth, slideHeight)
            if (slide != null) {
                holder.session = slide.ctx.session
                // Built in one go: the list needs the view now (it prepares the next slide ahead of the swipe)
                val surface = mounter.mountNow(parent.context, slide.frame, slide.ctx)
                if (surface != null) holder.addView(surface) else MessageThreads.postMain({ evaluate() })
            }
            return object : RecyclerView.ViewHolder(holder) {}
        }

        override fun onBindViewHolder(holder: RecyclerView.ViewHolder, position: Int) {}
    }

    /** A slide's cell: exactly one slide wide and high, whatever is inside. */
    private class SlideView(context: Context, val w: Int, val h: Int) : GuardedGroup(context) {
        init {
            layoutParams = RecyclerView.LayoutParams(w, h)
            clipChildren = false
        }

        override fun measureGuarded(widthMeasureSpec: Int, heightMeasureSpec: Int) {
            for (i in 0 until childCount) getChildAt(i).measure(widthMeasureSpec, heightMeasureSpec)
            setMeasuredDimension(w, h)
        }

        override fun layoutGuarded(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
            for (i in 0 until childCount) getChildAt(i).let { it.layout(0, 0, it.measuredWidth, it.measuredHeight) }
        }
    }

    /** The platform list, with its own callbacks guarded too. */
    private inner class Pager(context: Context) : RecyclerView(context) {
        override fun onMeasure(widthSpec: Int, heightSpec: Int) {
            if (!Guard.mainDo(GuardSite.VIEW_MEASURE, session) { super.onMeasure(widthSpec, heightSpec) }) setMeasuredDimension(0, 0)
        }

        override fun onLayout(changed: Boolean, l: Int, t: Int, r: Int, b: Int) {
            Guard.mainDo(GuardSite.VIEW_LAYOUT, session) { super.onLayout(changed, l, t, r, b) }
        }

        override fun draw(canvas: android.graphics.Canvas) {
            val count = canvas.save()
            Guard.mainDo(GuardSite.VIEW_DRAW, session) { super.draw(canvas) }
            try {
                canvas.restoreToCount(count)
            } catch (_: Throwable) {
            }
        }
    }

    companion object {
        const val RESUME_AFTER_TOUCH_MS = 5_000L
    }
}
