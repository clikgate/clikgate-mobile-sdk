package com.clikgate.messages.internal.view

import android.content.Context
import android.view.MotionEvent
import android.view.View
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MainBudget
import com.clikgate.messages.internal.safety.MessageSession
import com.clikgate.messages.internal.safety.MessageThreads

/**
 * One planned frame as views: a flat group whose children sit exactly at the boxes the layout engine worked out.
 * Measuring and laying it out is one pass over at most thirty children with fixed sizes: no nested measuring, no
 * weights, nothing a layout could make slow. Children are painted in the plan's order (no elevation: a shadow is
 * painted by the block itself), and may paint outside their box (shadows).
 */
internal class MessageSurfaceView(context: Context, @JvmField val frame: FramePlan) : GuardedGroup(context) {
    private class Box(val block: PlacedBlock) : LayoutParams(block.widthPx, block.heightPx)

    /** What the frame's views were built with (its pictures, how it is drawn). Null until the frame is mounted. */
    @JvmField
    var ctx: MountContext? = null

    init {
        clipChildren = false
        clipToPadding = false
        // The tests find the frame's views by block id
        tag = frame.rootId
    }

    /** Adds [view] as the view of [block]. Main thread. */
    fun addBlock(view: View, block: PlacedBlock) {
        // Painting order is the plan's order: nothing may lift a view above its neighbours
        view.elevation = 0f
        view.translationZ = 0f
        view.stateListAnimator = null
        view.alpha = block.opacity
        view.tag = block.block.id
        addView(view, Box(block))
    }

    /** The view of the block with [blockId], if it has one. */
    fun viewOf(blockId: String): View? {
        for (i in 0 until childCount) getChildAt(i).let { if (it.tag == blockId) return it }
        return null
    }

    override fun measureGuarded(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        for (i in 0 until childCount) {
            val child = getChildAt(i)
            val box = child.layoutParams as Box
            child.measure(
                MeasureSpec.makeMeasureSpec(box.block.widthPx, MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(box.block.heightPx, MeasureSpec.EXACTLY),
            )
        }
        setMeasuredDimension(frame.widthPx, frame.heightPx)
    }

    override fun layoutGuarded(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) {
        for (i in 0 until childCount) {
            val child = getChildAt(i)
            val b = (child.layoutParams as Box).block
            child.layout(b.left, b.top, b.right, b.bottom)
        }
    }

    override fun checkLayoutParams(p: LayoutParams?): Boolean = p is Box

    /** The button that a touch beside it was given to, for the rest of that touch. */
    private var given: View? = null

    /**
     * A button smaller than a finger still takes one. A touch that is on no button, but within the
     * [MIN_TOUCH_DP] around a button's middle, goes to that button (the nearest, of two), as if it had landed in
     * its middle. No box moves for it, and the area never reaches outside the frame.
     */
    override fun dispatchTouchEvent(event: MotionEvent): Boolean {
        if (session?.alive == false) return false
        return Guard.main(GuardSite.VIEW_TOUCH, session, false) { touch(event) }
    }

    private fun touch(event: MotionEvent): Boolean {
        val action = event.actionMasked
        if (action == MotionEvent.ACTION_DOWN) given = near(event.x, event.y)
        val button = given ?: return super.dispatchTouchEvent(event)
        if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) given = null
        // As the platform's own touch delegate does it: the button sees the touch in its middle
        val moved = MotionEvent.obtain(event)
        moved.setLocation(button.width / 2f, button.height / 2f)
        try {
            return button.dispatchTouchEvent(moved)
        } finally {
            moved.recycle()
        }
    }

    private fun near(x: Float, y: Float): View? {
        val least = MIN_TOUCH_DP * resources.displayMetrics.density
        var best: View? = null
        var nearest = Float.MAX_VALUE
        for (i in 0 until childCount) {
            val c = getChildAt(i)
            if (!c.isClickable || (c.layoutParams as Box).block.block.kind != BlockKind.BUTTON) continue
            // On a button itself: the touch is that button's, as ever
            if (x >= c.left && x < c.right && y >= c.top && y < c.bottom) return null
            val dx = maxOf(0f, (least - c.width) / 2f)
            val dy = maxOf(0f, (least - c.height) / 2f)
            if (x < c.left - dx || x >= c.right + dx || y < c.top - dy || y >= c.bottom + dy) continue
            val mx = x - (c.left + c.right) / 2f
            val my = y - (c.top + c.bottom) / 2f
            if (mx * mx + my * my < nearest) {
                nearest = mx * mx + my * my
                best = c
            }
        }
        return best
    }

    private companion object {
        /** The least width and height of the area a finger can hit a button in. */
        const val MIN_TOUCH_DP = 48f
    }

    override fun onGuardFailure() {
        // Not during the pass that failed: take the children out on the next turn of the main thread
        MessageThreads.postMain({ Guard.mainDo(GuardSite.DETACH, null) { removeAllViews() } })
    }
}

/**
 * Builds a frame's views on the main thread without ever holding it long: a slice of at most
 * [MainBudget.SLICE_MS] at a time, the rest on the next turn of the main thread. The frame is handed over only
 * when it is complete, so nothing is ever shown half-built.
 */
internal class Mounter(private val components: BlockComponents) {

    /** Builds every view now. For small frames, carousel slides and tests. Null when it failed. Main thread. */
    fun mountNow(context: Context, frame: FramePlan, ctx: MountContext): MessageSurfaceView? {
        val surface = newSurface(context, frame, ctx) ?: return null
        for (block in frame.blocks) if (!add(context, surface, block, ctx)) return null
        return surface
    }

    /**
     * Builds the views in slices and calls [done] with the finished frame, on the main thread. [done] isn't called
     * when the session ended meanwhile (its screen closed, or a view failed to build).
     */
    fun mount(context: Context, frame: FramePlan, ctx: MountContext, done: (MessageSurfaceView) -> Unit) {
        MessageThreads.onMain { Slices(context, frame, ctx, done).run() }
    }

    private fun newSurface(context: Context, frame: FramePlan, ctx: MountContext): MessageSurfaceView? =
        Guard.main(GuardSite.MOUNT, ctx.session, null) {
            MessageSurfaceView(context, frame).also {
                it.session = ctx.session
                it.ctx = ctx
            }
        }

    private fun add(context: Context, surface: MessageSurfaceView, block: PlacedBlock, ctx: MountContext): Boolean {
        val session = ctx.session
        if (!session.alive) return false
        val component = components.of(block.block.kind) ?: return true
        val view = Guard.main(GuardSite.CREATE_VIEW, session, null) { component.createView(context, block, ctx) }
        if (!session.alive) return false
        if (view != null) return Guard.mainDo(GuardSite.MOUNT, session) { surface.addBlock(view, block) }
        return true
    }

    private inner class Slices(
        val context: Context,
        val frame: FramePlan,
        val ctx: MountContext,
        val done: (MessageSurfaceView) -> Unit,
    ) : Runnable {
        var surface: MessageSurfaceView? = null
        var next = 0

        override fun run() {
            // One slice is one guarded call: its whole time counts against the frame it runs in
            Guard.mainDo(GuardSite.MOUNT, ctx.session) { slice() }
        }

        private fun slice() {
            val session: MessageSession = ctx.session
            if (!session.alive) return
            val start = System.nanoTime()
            val s = surface ?: newSurface(context, frame, ctx)?.also { surface = it } ?: return
            while (next < frame.blocks.size) {
                if (!add(context, s, frame.blocks[next], ctx)) return
                next++
                if (System.nanoTime() - start > MainBudget.SLICE_MS * 1_000_000L && next < frame.blocks.size) {
                    MessageThreads.postMain(this)
                    return
                }
            }
            if (session.alive) done(s)
        }
    }
}
