package com.clikgate.messages.internal.layout

import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.SkipReason
import org.json.JSONObject

/** Everything needed to plan one message. */
internal class RenderInput(
    @JvmField val format: MessageFormat,
    /** The layout description (schema version 1). */
    @JvmField val content: JSONObject,
    /** Text id to words, in the language picked for this person, with the placeholders filled in. */
    @JvmField val texts: Map<String, String>,
    /** Asset id to the stored, checksum-verified image. An asset that isn't here isn't on the phone yet. */
    @JvmField val images: Map<String, ImageSource>,
    @JvmField val policy: ActionPolicy,
    @JvmField val env: RenderEnvironment,
) {
    /**
     * What decides how this is drawn besides the layout itself: its words, its pictures, the direction, light or
     * dark, the text size and the goals reached. Two inputs of one message with the same look are drawn the same.
     * (The clock isn't part of it: a countdown moves by itself. Nor is the width.)
     */
    fun look(): String {
        var h = texts.hashCode()
        for ((id, image) in images) h = 31 * h + (id.hashCode() xor image.sha256.hashCode())
        h = 31 * h + env.textScaleFixed.hashCode()
        h = 31 * h + env.textScaleMatch.hashCode()
        h = 31 * h + env.goalsDone.hashCode()
        return Integer.toHexString(h) + (if (env.rtl) "r" else "l") + (if (env.dark) "d" else "w")
    }
}

/**
 * The layout engine: from a layout description to every block's exact box, off the main thread and within a time
 * limit. The main thread then only builds views at those boxes ([MessageSurfaceView]); it never measures a
 * message, so a layout can't hold up a frame however it is written.
 *
 * The rules are the design-frame rules every platform's renderer follows:
 * - a vertical container stacks its children with `spacing` between and `padding` around; a horizontal one gives
 *   fixed children their own width and shares the rest equally among the flexible ones; a layered one puts each
 *   child at its `position` and is as tall as its lowest child;
 * - Custom design and Image banners are laid out on a frame 360 units wide and scaled evenly to the width the
 *   message gets, so positions, proportions and line breaks are the same on every screen; "Match my app" is laid
 *   out at the width itself;
 * - text sizes grow with the phone's text size (within the cap); padding, spacing and positions don't;
 * - a carousel's slides are all as tall as the tallest, and an Image banner slide is centred in that height;
 * - right-to-left languages mirror every box.
 *
 * Hard limits on top of the parser's: every size must be a real number, a frame is at most
 * [Limits.MAX_FRAME_HEIGHT] units tall, and the text of a frame at most [MAX_TEXT_FILLED] characters.
 */
internal class LayoutEngine(@JvmField val components: BlockComponents, private val styles: StyleResolver) {

    /**
     * Plans [input]. Work thread, inside the guard. Throws [Refused] (the message isn't shown, with the reason)
     * or [com.clikgate.messages.internal.safety.BudgetExceeded] when [deadline] runs out. A carousel whose slides
     * are all hidden for now (dates, goals reached, images still downloading) gives a plan with no frames.
     */
    fun plan(input: RenderInput, deadline: Deadline): MessagePlan {
        val given = input.env
        if (given.availableWidthPx !in 1..MAX_WIDTH_PX || !(given.density > 0f) || given.density > MAX_DENSITY) {
            throw Refused(SkipReason.LAYOUT_FAILED)
        }
        if (!(given.textScaleFixed in MIN_TEXT_SCALE..MAX_TEXT_SCALE) || !(given.textScaleMatch in MIN_TEXT_SCALE..MAX_TEXT_SCALE)) {
            throw Refused(SkipReason.LAYOUT_FAILED)
        }
        Guard.at(GuardSite.PARSE)
        val parsed = LayoutParser.parse(input.format, input.content)
        val carousel = parsed.format == MessageFormat.INLINE_CAROUSEL
        // A "peek" carousel's slides are narrower than the place, so the next slide shows at the edge
        val env = if (carousel && parsed.carousel?.peek == true) {
            input.env.withWidth(slideWidth(input.env.availableWidthPx, true, input.env.density))
        } else {
            input.env
        }
        val laid = ArrayList<FrameWork>()
        var waiting = false
        for (frame in parsed.frames) {
            deadline.check()
            if (carousel) {
                if (frame.startsAtMs > 0 && env.clockMs < frame.startsAtMs) continue
                if (frame.endsAtMs > 0 && env.clockMs >= frame.endsAtMs) continue
                if (frame.hideWhenGoal != null && frame.hideWhenGoal in env.goalsDone) continue
            }
            val root = if (env.dark && frame.darkRoot != null) frame.darkRoot else frame.root
            if (!imagesReady(root, input.images)) {
                // A slide whose image isn't on the phone yet is left out; a single message waits whole
                if (!carousel) throw Refused(SkipReason.ASSET_MISSING)
                waiting = true
                continue
            }
            val actions = HashMap<String, SafeAction>()
            val tap: SafeAction?
            try {
                Guard.at(GuardSite.ACTION_CHECK)
                collectActions(root, input.policy, actions)
                tap = frame.tapAction?.let { SafeAction.vet(it, input.policy) }
            } catch (e: Refused) {
                // A slide that only this app version can't open is left out; anything unsafe stops the message
                if (carousel && e.reason == SkipReason.ACTION_UNAVAILABLE) continue
                throw e
            }
            checkTexts(root, input.texts)
            val ctx = MeasureContext(frame.mode, env, input.texts, input.images, parsed.shrinkText, deadline)
            val work = FrameWork(frame, root, ctx, actions, tap)
            work.lay(deadline)
            laid.add(work)
        }
        val tallest = laid.maxOfOrNull { it.top.h } ?: 0f
        val frames = ArrayList<FramePlan>(laid.size)
        for ((i, work) in laid.withIndex()) frames.add(work.finish(i, if (carousel) tallest else work.top.h).also { it.slidesWaiting = waiting })
        return MessagePlan(parsed.format, frames, parsed.dismiss, parsed.carousel, input.env)
    }

    private fun imagesReady(block: Block, images: Map<String, ImageSource>): Boolean {
        block.assetId?.let { if (it !in images) return false }
        block.style.background?.imageAssetId?.let { if (it !in images) return false }
        for (child in block.children) if (!imagesReady(child, images)) return false
        return true
    }

    private fun collectActions(block: Block, policy: ActionPolicy, out: HashMap<String, SafeAction>) {
        block.action?.let { out[block.id] = SafeAction.vet(it, policy) }
        for (child in block.children) collectActions(child, policy, out)
    }

    private fun checkTexts(root: Block, texts: Map<String, String>) {
        var total = 0
        fun count(words: String) {
            total += words.length
            if (total > MAX_TEXT_FILLED) throw Refused(SkipReason.LIMIT_EXCEEDED)
        }
        fun visit(block: Block) {
            // What is drawn must have its words in the language chosen
            block.textId?.let { count(texts[it] ?: throw Refused(SkipReason.TEXT_MISSING)) }
            block.labelId?.let { count(texts[it] ?: throw Refused(SkipReason.TEXT_MISSING)) }
            // An image's description isn't drawn: without one the image is shown and a screen reader passes it by
            block.altId?.let { id -> texts[id]?.let { count(it) } }
            for (child in block.children) visit(child)
        }
        visit(root)
    }

    private class Laid(@JvmField val block: Block, @JvmField val style: ResolvedStyle, @JvmField var w: Float, @JvmField var h: Float) {
        @JvmField var children: ArrayList<Child>? = null
        @JvmField var payload: Any? = null
        @JvmField var text: TextInfo? = null
        @JvmField var z = 0
    }

    private class Child(@JvmField val laid: Laid, @JvmField val dx: Float, @JvmField val dy: Float)

    /** The layout of one frame. */
    private inner class FrameWork(
        val frame: ParsedFrame,
        val root: Block,
        val ctx: MeasureContext,
        val actions: Map<String, SafeAction>,
        val tap: SafeAction?,
    ) {
        lateinit var top: Laid
        private val mode = frame.mode
        private val env = ctx.env
        private val frameWidth = env.frameWidth(mode)

        fun lay(deadline: Deadline) {
            if (!(frameWidth > 0f) || frameWidth > MAX_UNITS) throw Refused(SkipReason.LAYOUT_FAILED)
            // Every format keeps the height its design gives it: a full-screen message isn't stretched to the
            // screen (what is left of the screen takes the message's colour, in the frame around it)
            top = lay(root, frameWidth, Direction.VERTICAL, Float.NaN, Float.NaN, true)
            deadline.check()
            if (!(top.h >= 0f) || top.h > Limits.MAX_FRAME_HEIGHT || !(top.w > 0f)) throw Refused(SkipReason.LIMIT_EXCEEDED)
        }

        private fun styleOf(block: Block, root: Boolean): ResolvedStyle {
            Guard.at(GuardSite.STYLE)
            return styles.resolve(block, mode, root, env)
        }

        private fun lay(block: Block, maxW: Float, parent: Direction, fixedW: Float, fixedH: Float, root: Boolean): Laid {
            ctx.deadline.check()
            val style = styleOf(block, root)
            if (block.kind == BlockKind.CONTAINER) return container(block, style, maxW, fixedW, fixedH)
            val component = components.of(block.kind) ?: throw Refused(SkipReason.UNKNOWN_BLOCK)
            Guard.at(GuardSite.MEASURE)
            val m = component.measure(block, style, Space(maxW, fixedW, fixedH, parent), ctx)
            if (!(m.width >= 0f) || !(m.height >= 0f) || m.width > MAX_UNITS || m.height > MAX_UNITS) {
                throw Refused(SkipReason.LAYOUT_FAILED)
            }
            val out = Laid(block, style, m.width, m.height)
            out.payload = m.payload
            out.text = m.text
            return out
        }

        private fun ownWidth(style: ResolvedStyle, maxW: Float): Float =
            if (style.width.isNaN()) maxW else minOf(style.width, maxW)

        private fun visible(block: Block): Boolean {
            if (block.kind == BlockKind.CONTAINER) return true
            val component = components.of(block.kind) ?: throw Refused(SkipReason.UNKNOWN_BLOCK)
            return component.visible(block, ctx)
        }

        private fun container(block: Block, style: ResolvedStyle, maxW: Float, fixedW: Float, fixedH: Float): Laid {
            val width = if (fixedW.isNaN()) ownWidth(style, maxW) else fixedW
            val inner = maxOf(0f, width - style.padLeft - style.padRight)
            val kids = block.children.filter { visible(it) }
            val least = maxOf(if (style.height.isNaN()) 0f else style.height, if (fixedH.isNaN()) 0f else fixedH)
            val out = Laid(block, style, width, 0f)
            val placed = ArrayList<Child>(kids.size)
            out.children = placed
            when (block.direction) {
                Direction.LAYERED -> out.h = maxOf(layers(kids, width, placed), least)
                Direction.HORIZONTAL -> {
                    val content = row(kids, style, inner, maxOf(0f, least - style.padTop - style.padBottom), placed)
                    out.h = maxOf(content + style.padTop + style.padBottom, least)
                }
                Direction.VERTICAL -> out.h = maxOf(column(kids, style, inner, placed) + style.padTop + style.padBottom, least)
            }
            return out
        }

        private fun column(kids: List<Block>, style: ResolvedStyle, inner: Float, placed: ArrayList<Child>): Float {
            var y = style.padTop
            for ((i, kid) in kids.withIndex()) {
                val item = lay(kid, inner, Direction.VERTICAL, Float.NaN, Float.NaN, false)
                val align = item.style.align ?: style.align ?: Align.START
                placed.add(Child(item, style.padLeft + offset(align, inner, item.w), y))
                y += item.h + if (i < kids.size - 1) style.spacing else 0f
            }
            return y - style.padTop
        }

        /** In a row, text, images, containers, countdowns and progress share the space; the rest keep their width. */
        private fun flexible(block: Block, style: ResolvedStyle): Boolean = block.kind.flexible && style.width.isNaN()

        private fun row(kids: List<Block>, style: ResolvedStyle, inner: Float, leastInnerH: Float, placed: ArrayList<Child>): Float {
            val count = kids.size
            val gaps = style.spacing * maxOf(0, count - 1)
            val items = arrayOfNulls<Laid>(count)
            val flex = BooleanArray(count) { flexible(kids[it], styleOf(kids[it], false)) }
            var fixedCount = 0
            var used = 0f
            for (i in 0 until count) {
                if (flex[i]) continue
                fixedCount++
                val item = lay(kids[i], inner, Direction.HORIZONTAL, Float.NaN, Float.NaN, false)
                items[i] = item
                used += item.w
            }
            if (fixedCount > 0 && used + gaps > inner + EPSILON) {
                // The fixed children don't fit: each gets an equal share at most
                val cap = maxOf(0f, (inner - gaps) / fixedCount)
                used = 0f
                for (i in 0 until count) {
                    if (flex[i]) continue
                    val item = lay(kids[i], cap, Direction.HORIZONTAL, Float.NaN, Float.NaN, false)
                    items[i] = item
                    used += item.w
                }
            }
            val flexCount = count - fixedCount
            val share = if (flexCount > 0) maxOf(0f, inner - gaps - used) / flexCount else 0f
            for (i in 0 until count) if (flex[i]) items[i] = lay(kids[i], share, Direction.HORIZONTAL, share, Float.NaN, false)
            var content = 0f
            for (item in items) {
                val kind = item!!.block.kind
                if (kind != BlockKind.DIVIDER && kind != BlockKind.SPACER) content = maxOf(content, item.h)
            }
            val innerH = maxOf(content, leastInnerH)
            var x = style.padLeft
            for (i in 0 until count) {
                val item = items[i]!!
                val kind = item.block.kind
                val dy = if (kind == BlockKind.DIVIDER || kind == BlockKind.SPACER) {
                    // Dividers and spacers stretch to the row's height
                    item.h = innerH
                    style.padTop
                } else {
                    style.padTop + offset(item.style.align ?: style.align ?: Align.CENTER, innerH, item.h)
                }
                placed.add(Child(item, x, dy))
                x += item.w + if (i < count - 1) style.spacing else 0f
            }
            return innerH
        }

        private fun layers(kids: List<Block>, width: Float, placed: ArrayList<Child>): Float {
            var lowest = 0f
            for (kid in kids) {
                val p = if (mode == DesignMode.MATCH_APP) null else styleOf(kid, false).position
                val x = p?.x ?: 0f
                val y = p?.y ?: 0f
                val w = if (p == null || p.w.isNaN()) width else p.w
                val h = p?.h ?: Float.NaN
                val item = lay(kid, w, Direction.LAYERED, w, h, false)
                item.z = p?.z ?: 0
                placed.add(Child(item, x, y))
                lowest = maxOf(lowest, y + item.h)
            }
            return lowest
        }

        private fun offset(align: Align, space: Float, size: Float): Float = when (align) {
            Align.CENTER -> (space - size) / 2f
            Align.END -> space - size
            Align.START -> 0f
        }

        /** The frame's boxes in painting order, mirrored for right-to-left, in units and in pixels. */
        fun finish(index: Int, frameHeight: Float): FramePlan {
            val scale = env.pxPerUnit(mode)
            val out = ArrayList<PlacedBlock>()
            // An Image banner slide shorter than the tallest slide is centred in the carousel's height
            val startY = if (mode == DesignMode.IMAGE_BANNER) (frameHeight - top.h) / 2f else 0f
            flatten(top, 0f, startY, 0, 1f, scale, out)
            return FramePlan(
                index, frame.slideId, mode, root.id, frameWidth, frameHeight, scale,
                Math.round(frameWidth * scale), Math.round(frameHeight * scale),
                out, actions, tap, frame.background, frame.banner,
            )
        }

        private fun flatten(item: Laid, x: Float, y: Float, depth: Int, opacity: Float, scale: Float, out: ArrayList<PlacedBlock>) {
            if (out.size > Limits.MAX_BLOCKS) throw Refused(SkipReason.LIMIT_EXCEEDED)
            val alpha = opacity * item.style.opacity
            val boxX = if (env.rtl) frameWidth - x - item.w else x
            out.add(
                PlacedBlock(
                    item.block, item.style, boxX, y, item.w, item.h, item.z, depth, alpha, item.payload, item.text,
                    Math.round(boxX * scale), Math.round(y * scale),
                    Math.round((boxX + item.w) * scale), Math.round((y + item.h) * scale),
                ),
            )
            val children = item.children ?: return
            val order = if (item.block.direction == Direction.LAYERED) children.sortedBy { it.laid.z } else children
            for (child in order) flatten(child.laid, x + child.dx, y + child.dy, depth + 1, alpha, scale, out)
        }
    }

    companion object {
        /** How much of the next slide shows at the edge of a "peek" carousel, and the gap before it (dp). */
        const val PEEK_DP = 32f
        const val SLIDE_GAP_DP = 8f

        /** The width of one slide in a place [placeWidthPx] wide. */
        fun slideWidth(placeWidthPx: Int, peek: Boolean, density: Float): Int =
            if (peek) maxOf(1, placeWidthPx - Math.round((PEEK_DP + SLIDE_GAP_DP) * density)) else placeWidthPx

        /** The widest a message may be asked to be, and the limits of the other things a caller passes in. */
        const val MAX_WIDTH_PX = 16_384
        const val MAX_DENSITY = 10f
        const val MIN_TEXT_SCALE = 0.5f
        const val MAX_TEXT_SCALE = 4f

        const val EPSILON = 0.01f
        /** No box may be wider or taller than this many design units. */
        const val MAX_UNITS = 10_000f
        /** The most text one frame may hold once the placeholders are filled in. */
        const val MAX_TEXT_FILLED = 2 * Limits.MAX_TEXT_CHARACTERS
    }
}
