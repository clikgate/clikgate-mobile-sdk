package com.clikgate.messages.internal.view

import android.content.Context
import android.view.View
import com.clikgate.messages.internal.layout.BlockComponents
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
