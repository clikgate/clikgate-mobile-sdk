package com.clikgate.messages.internal.view

import android.content.Context
import android.view.MotionEvent
import android.view.View
import com.clikgate.messages.internal.gate.SafeAction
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
internal class MessageSurfaceView(context: Context, frame: FramePlan) : GuardedGroup(context) {
    class Box(@JvmField val block: PlacedBlock) : LayoutParams(block.widthPx, block.heightPx)

    /** The frame the views show. It only ever changes to the same frame in another state of its block (L88). */
    @JvmField
    var frame: FramePlan = frame

    /** What the frame's views were built with (its pictures, how it is drawn). Null until the frame is mounted. */
    @JvmField
    var ctx: MountContext? = null

    /**
     * For each block inside a tappable block, that block's id (and for the tappable block, its own). Null when the
     * frame has no tappable block: a frame without one is built and behaves exactly as before there were any.
     */
    @JvmField
    var owner: Map<String, String>? = owners(frame)

    init {
        clipChildren = false
        clipToPadding = false
        // The tests find the frame's views by block id
        tag = frame.rootId
    }

    fun owners(frame: FramePlan): Map<String, String>? {
        var out: HashMap<String, String>? = null
        var tap: PlacedBlock? = null
        // The plan lists a box, then everything inside it, then what follows it
        for (b in frame.blocks) {
            if (tap != null && b.depth <= tap.depth) tap = null
            if (tap == null && b.block.kind != BlockKind.BUTTON && frame.actions.containsKey(b.block.id)) tap = b
            if (tap != null) (out ?: HashMap<String, String>().also { out = it })[b.block.id] = tap.block.id
        }
        return out
    }

    /** True for a block that takes a tap of its own: a button, or a tappable block. */
    private fun tappable(block: PlacedBlock): Boolean =
        block.block.kind == BlockKind.BUTTON || block.block.extra != null || owner?.get(block.block.id) == block.block.id

    /**
     * A tappable block and everything inside it dim while a finger is on it, and come back when it lets go.
     * Main thread.
     */
    fun pressed(tapId: String, down: Boolean) {
        val owners = owner ?: return
        for (i in 0 until childCount) {
            val child = getChildAt(i)
            val block = (child.layoutParams as Box?)!!.block
            if (owners[block.block.id] == tapId) child.alpha = if (down) block.opacity * PRESSED else block.opacity
        }
    }

    /**
     * True when a touch at ([x], [y]) of this view belongs to something of the frame that takes taps: a button, a
     * tappable block, the area around a small one, or the whole frame when a tap anywhere on it does something.
     */
    fun takesTap(x: Float, y: Float): Boolean {
        if (frame.tapAction != null || near(x, y) != null) return true
        for (i in 0 until childCount) {
            val c = getChildAt(i)
            if (c.isClickable && x >= c.left && x < c.right && y >= c.top && y < c.bottom) return true
        }
        return false
    }

    /**
     * A picture taken of the message for somebody else never shows what the app itself filled in: a text that
     * holds one of the app's values is covered ([MessagePictures.veiled]).
     */
    override fun drawChild(canvas: android.graphics.Canvas, child: View, drawingTime: Long): Boolean {
        if (com.clikgate.messages.internal.runtime.MessagePictures.veiled) {
            val own = (ctx?.texts as? com.clikgate.messages.internal.runtime.LocalTexts)?.fromApp
            val block = (child.layoutParams as? Box)?.block?.block
            if (own != null && block != null && (block.textId in own || block.labelId in own)) {
                val paint = android.graphics.Paint()
                paint.color = VEIL
                canvas.drawRect(child.left.toFloat(), child.top.toFloat(), child.right.toFloat(), child.bottom.toFloat(), paint)
                return false
            }
        }
        return super.drawChild(canvas, child, drawingTime)
    }

    /** Adds [view] as the view of [block]. Main thread. */
    fun addBlock(view: View, block: PlacedBlock, at: Int = -1) {
        // Painting order is the plan's order: nothing may lift a view above its neighbours
        view.elevation = 0f
        view.translationZ = 0f
        view.stateListAnimator = null
        view.alpha = block.opacity
        view.tag = block.block.id
        // What is inside a tappable block is that block for a screen reader, which reads its name
        owner?.get(block.block.id)?.let { if (it != block.block.id) view.importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }
        addView(view, at, Box(block))
    }

    /** The view of the block with [blockId], if it has one. */
    fun viewOf(blockId: String): View? {
        for (i in 0 until childCount) getChildAt(i).let { if (it.tag == blockId) return it }
        return null
    }

    override fun measureGuarded(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        for (i in 0 until childCount) {
            val child = getChildAt(i)
            val box = (child.layoutParams as Box?)!!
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
            val b = (child.layoutParams as Box?)!!.block
            child.layout(b.left, b.top, b.right, b.bottom)
        }
    }

    override fun checkLayoutParams(p: LayoutParams?): Boolean = p is Box

    /** The button or tappable block that a touch beside it was given to, for the rest of that touch. */
    private var given: View? = null

    /**
     * A button or a tappable block smaller than a finger still takes one. A touch beside its box, inside the hit
     * area the layout engine worked out for it (L83 to L85: at least 44 dp across, inside the frame, never over
     * another's), goes to it as if it had landed in its middle. Beyond that, a touch on nothing that takes taps but
     * within [MIN_TOUCH_DP] around one's middle goes to the nearest. No box moves for it, and what a finger is on
     * always wins over what it is near.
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

    /** The button or tappable block that takes a touch at ([x], [y]) beside its box; else null. */
    private fun near(x: Float, y: Float): View? {
        for (i in 0 until childCount) {
            val c = getChildAt(i)
            if (!c.isClickable || !tappable((c.layoutParams as Box?)!!.block)) continue
            // On a button or a tappable block itself: the touch is its own, as ever
            if (x >= c.left && x < c.right && y >= c.top && y < c.bottom) return null
        }
        // The hit areas of the plan, in frame units
        val unit = frame.pxPerUnit
        if (unit > 0.0) {
            val ux = x / unit
            val uy = y / unit
            for (area in frame.hitAreas) {
                if (ux < area.x || ux >= area.x + area.w || uy < area.y || uy >= area.y + area.h) continue
                val c = viewOf(area.id) ?: break
                if (c.isClickable && tappable((c.layoutParams as Box?)!!.block)) return c
                break
            }
        }
        val least = MIN_TOUCH_DP * resources.displayMetrics.density
        var best: View? = null
        var nearest = Float.MAX_VALUE
        for (i in 0 until childCount) {
            val c = getChildAt(i)
            if (!c.isClickable || !tappable((c.layoutParams as Box?)!!.block)) continue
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
        /** The least width and height of the area a finger can hit a button in, beyond its hit area. */
        const val MIN_TOUCH_DP = 48f
        /** How much of itself a tappable block shows while a finger is on it. */
        const val PRESSED = 0.6f
        const val VEIL = 0xFFB8B8B8.toInt()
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

    /** Builds the view of [block] and puts it [at] its place among the frame's views (-1: after them all). */
    fun add(context: Context, surface: MessageSurfaceView, block: PlacedBlock, ctx: MountContext, at: Int = -1): Boolean {
        val session = ctx.session
        if (!session.alive) return false
        val component = components.of(block.block) ?: return true
        var view = Guard.main(GuardSite.CREATE_VIEW, session, null) { component.createView(context, block, ctx) }
        if (!session.alive) return false
        val tap = if (block.block.kind != BlockKind.BUTTON) ctx.frame.actions[block.block.id] else null
        if (tap != null) {
            view = Guard.main(GuardSite.BIND_VIEW, session, null) { tappable(context, view, surface, block, tap, ctx) }
            if (!session.alive) return false
        }
        if (view != null) return Guard.mainDo(GuardSite.MOUNT, session) { surface.addBlock(view, block, at) }
        return true
    }

    /**
     * Makes [view] the control of a tappable block: a tap carries out its checked action, a screen reader reads it
     * as a button by its name, a keyboard reaches it, and it dims while pressed. A box that draws nothing gets a
     * view all the same, to take the tap.
     */
    private fun tappable(context: Context, view: View?, surface: MessageSurfaceView, block: PlacedBlock, tap: SafeAction, ctx: MountContext): View {
        val v = view ?: TapView(context).also { it.session = ctx.session }
        v.setOnClickListener { ctx.onAction(tap, block) }
        v.isFocusable = true
        v.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
        ctx.texts[block.block.tapLabelId]?.takeIf { it.isNotEmpty() }?.let { v.contentDescription = it }
        // L86: dims while pressed, unless the design turned that off
        if (block.block.pressEffect) (v as? MessageShapeView)?.onPress = { down -> surface.pressed(block.block.id, down) }
        return v
    }

    /** The view of a tappable box that draws nothing. */
    private class TapView(context: Context) : MessageShapeView(context) {
        override fun getAccessibilityClassName(): CharSequence = "android.widget.Button"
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
