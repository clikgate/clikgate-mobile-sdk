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
    /**
     * L63: the height (device units) a rotating place's messages share, NaN for none: a root that isn't an Image
     * banner takes it, an Image banner is centred in it.
     */
    @JvmField val sharedHeight: Double = Double.NaN,
    /**
     * The names in [texts] that the app itself gives values for, just before the message is drawn, with what stands
     * in for a value it doesn't give. Null when the message uses none (the app is then never asked).
     */
    @JvmField val local: com.clikgate.messages.internal.runtime.LocalNames? = null,
) {
    /** The same message with other words. */
    fun withTexts(words: Map<String, String>): RenderInput =
        RenderInput(format, content, words, images, policy, env, sharedHeight, null)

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
        h = 31 * h + sharedHeight.hashCode()
        // L40: a countdown that hides at its end changes the message when it ends
        h = 31 * h + ended(content, env.clockMs)
        return Integer.toHexString(h) + (if (env.rtl) "r" else "l") + (if (env.dark) "d" else "w")
    }
}

/** The countdowns in [node] that hide at their end and have ended at [now]. */
private fun ended(node: Any?, now: Long): Int {
    var n = 0
    when (node) {
        is JSONObject -> {
            if (node.opt("type") == "countdown" && node.optString("on_end", "hide") == "hide") {
                val to = IsoTime.stored(node.optString("to"))
                if (to != null && to <= now) n++
            }
            for (key in node.keys()) n += ended(node.opt(key), now)
        }
        is org.json.JSONArray -> for (i in 0 until node.length()) n += ended(node.opt(i), now)
    }
    return n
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
 * [Limits.MAX_FRAME_HEIGHT] units tall, and the shared limits of L9 on pictures, texts, lines and box edges.
 */
internal class LayoutEngine(@JvmField val components: BlockComponents, @JvmField val styles: StyleResolver) {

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
        // L88: a message with an optional block is planned in every state of it, in order, and must fit in each
        return BlockAddOn.installed?.plan(input, parsed) { plan(input, deadline, parsed, it) } ?: plan(input, deadline, parsed, null)
    }

    private fun plan(input: RenderInput, deadline: Deadline, parsed: ParsedMessage, state: String?): MessagePlan {
        val carousel = parsed.format == MessageFormat.INLINE_CAROUSEL
        // L5: a peeking carousel's slides are narrower than the place, so a neighbour shows at the side
        var env = if (carousel) input.env.withWidth(slideWidth(input.env.availableWidthPx, parsed.carousel, input.env.density)) else input.env
        // L57: every text as layout reads it, cleaned once (the texts themselves are never changed)
        val texts = HashMap<String, String>(input.texts.size)
        for ((id, words) in input.texts) texts[id] = TextRules.clean(words)
        // L9: every root of the message, shown or not, before anything is laid out
        for (frame in parsed.frames) {
            refuseInput(frame.root, texts, input.images)
            frame.darkRoot?.let { refuseInput(it, texts, input.images) }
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
            val untappable = HashMap<String, SkipReason>()
            val tap: SafeAction?
            try {
                Guard.at(GuardSite.ACTION_CHECK)
                collectActions(root, input.policy, actions, untappable)
                tap = frame.tapAction?.let { whole ->
                    try {
                        SafeAction.vet(whole, input.policy)
                    } catch (e: Refused) {
                        // Schema version 2 (L82): a kind of tap this version doesn't know leaves the frame without
                        // its tap; the message is shown all the same
                        if (parsed.version < 2 || e.reason != SkipReason.UNKNOWN_ACTION) throw e
                        untappable[WHOLE] = e.reason
                        null
                    }
                }
            } catch (e: Refused) {
                // A slide that only this app version can't open is left out; anything unsafe stops the message
                if (carousel && e.reason == SkipReason.ACTION_UNAVAILABLE) continue
                throw e
            }
            val ctx = MeasureContext(frame.mode, env, texts, input.images, parsed.shrinkText, deadline)
            ctx.state = state
            val work = FrameWork(frame, root, ctx, actions, tap)
            work.untappable = untappable
            work.lay(deadline)
            laid.add(work)
        }
        // L5: one slide shown is as wide as the place
        if (laid.size == 1 && env.availableWidthPx != input.env.availableWidthPx) {
            env = input.env
            val w = laid[0]
            laid[0] = FrameWork(w.frame, w.root, MeasureContext(w.frame.mode, env, texts, input.images, parsed.shrinkText, deadline).also { it.state = state }, w.actions, w.tap)
            laid[0].untappable = w.untappable
            laid[0].lay(deadline)
        }
        // L63: slides (and a rotating place's messages) share the tallest height, compared in device units; a root
        // that isn't an Image banner is laid out again at that height, an Image banner is centred in it
        val shared = carousel || !input.sharedHeight.isNaN()
        var tallest = if (input.sharedHeight.isNaN()) 0.0 else input.sharedHeight
        for (work in laid) tallest = maxOf(tallest, work.top.h * env.scale(work.frame.mode))
        val frames = ArrayList<FramePlan>(laid.size)
        for ((i, work) in laid.withIndex()) {
            var height = work.top.h
            if (shared) {
                height = tallest / env.scale(work.frame.mode)
                // L64: a difference below 1e-9 units is the same height
                if (Math.abs(height - work.top.h) <= 1e-9) height = work.top.h
                else if (work.frame.mode != DesignMode.IMAGE_BANNER) work.lay(deadline, height)
            }
            frames.add(work.finish(i, height).also { it.slidesWaiting = waiting })
        }
        return MessagePlan(parsed.format, frames, parsed.dismiss, parsed.carousel, input.env)
    }

    private fun imagesReady(block: Block, images: Map<String, ImageSource>): Boolean {
        block.assetId?.let { if (it !in images) return false }
        block.style.background?.imageAssetId?.let { if (it !in images) return false }
        for (child in block.children) if (!imagesReady(child, images)) return false
        return true
    }

    /**
     * The checked action of every button and tappable block. A button that may not be opened stops the message, as
     * ever. A tappable block whose action fails the same check is only drawn without its tap ([lost] says why): the
     * rest of the message is still worth showing.
     */
    private fun collectActions(block: Block, policy: ActionPolicy, out: HashMap<String, SafeAction>, lost: HashMap<String, SkipReason>) {
        block.action?.let { out[block.id] = SafeAction.vet(it, policy) }
        block.tapAction?.let {
            try {
                out[block.id] = SafeAction.vet(it, policy)
            } catch (e: Refused) {
                lost[block.id] = e.reason
            }
        }
        for (child in block.children) collectActions(child, policy, out, lost)
    }

    /**
     * A heading, text, badge or button must have its words in the language chosen (a caption without words is an
     * empty caption, L39; an image's description isn't drawn). L9: a picture with a side of 0 or less, and a block's
     * filled, cleaned text over 2,000 code points.
     */
    private fun refuseInput(block: Block, texts: Map<String, String>, images: Map<String, ImageSource>) {
        block.textId?.let { if (it !in texts) throw Refused(SkipReason.TEXT_MISSING) }
        images[block.assetId]?.let { if (!(it.width > 0f && it.height > 0f)) throw Refused(SkipReason.IMAGE_SIZE) }
        for (id in arrayOf(block.textId, block.labelId)) {
            val words = texts[id] ?: continue
            if (words.codePointCount(0, words.length) > MAX_BLOCK_TEXT) throw Refused(SkipReason.TEXT_TOO_LONG)
        }
        for (child in block.children) refuseInput(child, texts, images)
    }

    class Laid(@JvmField val block: Block, @JvmField val style: ResolvedStyle, @JvmField var w: Double, @JvmField var h: Double) {
        @JvmField var children: ArrayList<Child>? = null
        @JvmField var payload: Any? = null
        @JvmField var text: TextInfo? = null
        @JvmField var z = 0
    }

    class Child(@JvmField val laid: Laid, @JvmField val dx: Double, @JvmField val dy: Double)

    /** The layout of one frame. */
    inner class FrameWork(
        val frame: ParsedFrame,
        val root: Block,
        val ctx: MeasureContext,
        val actions: Map<String, SafeAction>,
        val tap: SafeAction?,
    ) {
        lateinit var top: Laid
        var untappable: Map<String, SkipReason> = emptyMap()
        @JvmField val mode = frame.mode
        private val env = ctx.env
        private val frameWidth = env.frameWidth(mode)

        fun lay(deadline: Deadline, fixedHeight: Double = Double.NaN) {
            if (!(frameWidth > 0.0) || frameWidth > MAX_UNITS) throw Refused(SkipReason.LAYOUT_FAILED)
            // Every format keeps the height its design gives it: a full-screen message isn't stretched to the
            // screen (what is left of the screen takes the message's colour, in the frame around it)
            top = lay(root, frameWidth, Direction.VERTICAL, Double.NaN, fixedHeight, true)
            deadline.check()
            if (!(top.h >= 0.0) || !(top.w > 0.0)) throw Refused(SkipReason.LIMIT_EXCEEDED)
            // L9: a frame is at most 4,000 units tall
            if (top.h > Limits.MAX_FRAME_HEIGHT) throw Refused(SkipReason.FRAME_TOO_TALL)
        }

        fun styleOf(block: Block, root: Boolean): ResolvedStyle {
            block.look?.let { return it }
            Guard.at(GuardSite.STYLE)
            return styles.resolve(block, mode, root, env)
        }

        fun lay(block: Block, maxW: Double, parent: Direction, fixedW: Double, fixedH: Double, root: Boolean): Laid {
            ctx.deadline.check()
            val style = styleOf(block, root)
            block.extra?.lay(this, block, style, maxW, fixedW, fixedH)?.let { return it }
            if (block.kind == BlockKind.CONTAINER) return container(block, style, maxW, fixedW, fixedH)
            val component = components.of(block) ?: throw Refused(SkipReason.UNKNOWN_BLOCK)
            Guard.at(GuardSite.MEASURE)
            val m = component.measure(block, style, Space(maxW, fixedW, fixedH, parent), ctx)
            if (!(m.width >= 0.0) || !(m.height >= 0.0) || m.width > MAX_UNITS || m.height > MAX_UNITS) {
                throw Refused(SkipReason.LAYOUT_FAILED)
            }
            val out = Laid(block, style, m.width, m.height)
            out.payload = m.payload
            out.text = m.text
            return out
        }

        /** L30: a `width` (never more than the space), else the whole space. */
        private fun ownWidth(style: ResolvedStyle, maxW: Double): Double =
            if (style.width.isNaN()) maxW else minOf(style.width, maxW)

        private fun visible(block: Block): Boolean {
            if (block.kind == BlockKind.CONTAINER) return true
            val component = components.of(block.kind) ?: throw Refused(SkipReason.UNKNOWN_BLOCK)
            return component.visible(block, ctx)
        }

        /** L21: a container's width, its children and its height (a minimum: content never overflows). */
        fun container(block: Block, style: ResolvedStyle, maxW: Double, fixedW: Double, fixedH: Double): Laid {
            val width = if (fixedW.isNaN()) ownWidth(style, maxW) else fixedW
            val inner = maxOf(0.0, width - style.padLeft - style.padRight)
            val kids = block.children.filter { visible(it) }
            val least = maxOf(if (style.height.isNaN()) 0.0 else style.height, if (fixedH.isNaN()) 0.0 else fixedH)
            val out = Laid(block, style, width, 0.0)
            val placed = ArrayList<Child>(kids.size)
            out.children = placed
            when (block.direction) {
                Direction.LAYERED -> out.h = maxOf(layers(kids, width, placed), least)
                Direction.HORIZONTAL -> {
                    val content = row(kids, style, inner, maxOf(0.0, least - style.padTop - style.padBottom), placed)
                    out.h = maxOf(content + style.padTop + style.padBottom, least)
                }
                Direction.VERTICAL -> out.h = maxOf(column(kids, style, inner, placed) + style.padTop + style.padBottom, least)
            }
            return out
        }

        /** L22: a vertical container's children, one under the other. */
        private fun column(kids: List<Block>, style: ResolvedStyle, inner: Double, placed: ArrayList<Child>): Double {
            var y = style.padTop
            for ((i, kid) in kids.withIndex()) {
                val item = lay(kid, inner, Direction.VERTICAL, Double.NaN, Double.NaN, false)
                val align = item.style.align ?: style.align ?: Align.START
                placed.add(Child(item, style.padLeft + offset(align, inner, item.w), y))
                y += item.h + if (i < kids.size - 1) style.spacing else 0.0
            }
            return y - style.padTop
        }

        /** L23: in a row, text, images, containers, countdowns and progress share the space; the rest keep their width. */
        private fun flexible(block: Block, style: ResolvedStyle): Boolean = block.kind.flexible && style.width.isNaN()

        /** L24: sharing a row's width; L25: its height and where each child sits across it. */
        private fun row(kids: List<Block>, style: ResolvedStyle, inner: Double, leastInnerH: Double, placed: ArrayList<Child>): Double {
            val count = kids.size
            val gaps = style.spacing * maxOf(0, count - 1)
            val items = arrayOfNulls<Laid>(count)
            val flex = BooleanArray(count) { flexible(kids[it], styleOf(kids[it], false)) }
            var fixedCount = 0
            var used = 0.0
            for (i in 0 until count) {
                if (flex[i]) continue
                fixedCount++
                val item = lay(kids[i], inner, Direction.HORIZONTAL, Double.NaN, Double.NaN, false)
                items[i] = item
                used += item.w
            }
            if (fixedCount > 0 && used + gaps > inner + EPSILON) {
                // The fixed children don't fit: each gets an equal share at most
                val cap = maxOf(0.0, (inner - gaps) / fixedCount)
                var narrow = 0.0
                var others = 0
                for (i in 0 until count) {
                    if (flex[i]) continue
                    val item = lay(kids[i], cap, Direction.HORIZONTAL, Double.NaN, Double.NaN, false)
                    items[i] = item
                    if (item.w < cap - EPSILON) narrow += item.w else others++
                }
                // L24: the slack of the children narrower than the cap goes to the others, once
                if (others in 1 until fixedCount) {
                    val cap2 = maxOf(0.0, (inner - gaps - narrow) / others)
                    for (i in 0 until count) {
                        if (!flex[i] && items[i]!!.w >= cap - EPSILON) items[i] = lay(kids[i], cap2, Direction.HORIZONTAL, Double.NaN, Double.NaN, false)
                    }
                }
                used = 0.0
                for (i in 0 until count) if (!flex[i]) used += items[i]!!.w
            }
            val flexCount = count - fixedCount
            val share = if (flexCount > 0) maxOf(0.0, inner - gaps - used) / flexCount else 0.0
            for (i in 0 until count) if (flex[i]) items[i] = lay(kids[i], share, Direction.HORIZONTAL, share, Double.NaN, false)
            var content = 0.0
            for (item in items) {
                val kind = item!!.block.kind
                if (kind != BlockKind.DIVIDER && kind != BlockKind.SPACER) content = maxOf(content, item.h)
            }
            val innerH = maxOf(content, leastInnerH)
            // L24: justify, only with no flexible child and space left
            val slack = if (flexCount == 0) inner - gaps - used else 0.0
            var x = style.padLeft
            var extra = 0.0
            if (slack > EPSILON) when (style.justify) {
                1 -> x += slack / 2
                2 -> x += slack
                3 -> if (count > 1) extra = slack / (count - 1)
            }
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
                x += item.w + if (i < count - 1) style.spacing + extra else 0.0
            }
            return innerH
        }

        /** L26: a layered container's children at their positions (its padding and spacing don't count). */
        private fun layers(kids: List<Block>, width: Double, placed: ArrayList<Child>): Double {
            var lowest = 0.0
            for (kid in kids) {
                val p = if (mode == DesignMode.MATCH_APP) null else styleOf(kid, false).position
                val x = p?.x ?: 0.0
                val y = p?.y ?: 0.0
                // L26: a layer without a width reaches the container's right edge
                val w = if (p == null) width else if (p.w.isNaN()) maxOf(0.0, width - x) else p.w
                val h = p?.h ?: Double.NaN
                val item = lay(kid, w, Direction.LAYERED, w, h, false)
                item.z = p?.z ?: 0
                placed.add(Child(item, x, y))
                lowest = maxOf(lowest, y + item.h)
            }
            return lowest
        }

        /** L22, L25: where a box of [size] sits in [space] for an alignment. */
        private fun offset(align: Align, space: Double, size: Double): Double = when (align) {
            Align.CENTER -> (space - size) / 2.0
            Align.END -> space - size
            Align.START -> 0.0
        }

        /** The frame's boxes in painting order, mirrored for right-to-left, in units and in pixels. */
        fun finish(index: Int, frameHeight: Double): FramePlan {
            val scale = env.pxPerUnit(mode)
            val out = ArrayList<PlacedBlock>()
            // L63: an Image banner slide shorter than the tallest slide is centred in the carousel's height
            val startY = if (mode == DesignMode.IMAGE_BANNER) (frameHeight - top.h) / 2.0 else 0.0
            flatten(top, 0.0, startY, 0, 1f, scale, out)
            // L82: of the boxes that take a tap, the ones that keep it; L83 to L85: where each answers to taps
            // L94: an add-on's block has taps of its own, and nothing else on its frame is a tap on the whole of it
            val own = BlockAddOn.installed?.taps(out, actions)
            var candidates = own?.candidates
            if (candidates == null) {
                candidates = ArrayList()
                for (b in out) if (actions.containsKey(b.block.id)) candidates.add(TapAreas.Area(b.block.id, b.x, b.y, b.w, b.h))
            }
            val kept = own?.kept ?: TapAreas.resolve(candidates)
            val keep = if (own == null && kept.size == candidates.size) actions else actions.filterKeys { id -> kept.any { it.id == id } }
            val whole = if (own == null) tap else null
            return FramePlan(
                index, frame.slideId, mode, root.id, frameWidth, frameHeight, scale,
                px(frameWidth * scale), px(frameHeight * scale),
                out, keep, whole, frame.background, frame.banner,
            ).also {
                it.untappable = untappable
                it.hitAreas = TapAreas.areas(own?.taking ?: kept, frameWidth, frameHeight, env.scale(mode))
                if (kept.size != candidates.size) it.tapDropped = candidates.filter { c -> kept.none { k -> k.id == c.id } }.map { c -> c.id }
                if (whole != null) it.tapLabel = frame.tapLabelId
                if (own != null) it.dimmed = own.dimmed
                it.state = ctx.state
            }
        }

        /**
         * L64: design units become device pixels only here, for the views: each edge is rounded from its own
         * position on the frame, so no rounding is carried from a box to the next.
         */
        private fun px(value: Double): Int = Math.round(value).toInt()

        private fun flatten(item: Laid, x: Double, y: Double, depth: Int, opacity: Float, scale: Double, out: ArrayList<PlacedBlock>) {
            // (an add-on's block makes parts of its own, which no limit counts)
            if (out.size > Limits.MAX_BLOCKS && BlockAddOn.installed == null) throw Refused(SkipReason.LIMIT_EXCEEDED)
            val alpha = opacity * item.style.opacity
            // L62: mirrored on the frame for right-to-left
            val boxX = if (env.rtl) frameWidth - x - item.w else x
            // L9: at most 200 lines a block, and every edge finite and within -360 to 4,360 units
            if ((item.text?.lines ?: 0) > MAX_LINES) throw Refused(SkipReason.TOO_MANY_LINES)
            if (!within(boxX) || !within(y) || !within(boxX + item.w) || !within(y + item.h)) throw Refused(SkipReason.BOX_OUT_OF_BOUNDS)
            out.add(
                PlacedBlock(
                    item.block, item.style, boxX, y, item.w, item.h, item.z, depth, alpha, item.payload, item.text,
                    px(boxX * scale), px(y * scale),
                    px((boxX + item.w) * scale), px((y + item.h) * scale),
                ),
            )
            val children = item.children ?: return
            val order = if (item.block.direction == Direction.LAYERED) children.sortedBy { it.laid.z } else children
            for (child in order) flatten(child.laid, x + child.dx, y + child.dy, depth + 1, alpha, scale, out)
        }
    }

    companion object {
        /**
         * L5, L78: the width of one slide in a place [placeWidthPx] wide ([density] pixels a dp): full is the place,
         * peek leaves the inset and a gap at the end, centered_peek on each side. Never narrower than half the place
         * (the side space is capped), and never wider than 600 dp, which comes last: on a wider place "full" sits at
         * the start like "peek". One slide is the place, at most 600 dp.
         */
        fun slideWidth(placeWidthPx: Int, settings: CarouselSettings?, density: Float, slides: Int = 2): Int {
            val column = maxOf(1, Math.round(RenderEnvironment.MAX_COLUMN_WIDTH * density).toInt())
            if (slides < 2) return minOf(placeWidthPx, column)
            val sides = settings?.slideSize ?: 0
            if (sides == 0) return minOf(placeWidthPx, column)
            val wanted = placeWidthPx - Math.round(sides * (settings!!.insetDp + settings.gapDp) * density)
            return minOf(maxOf(1, wanted, (placeWidthPx + 1) / 2), column)
        }

        /**
         * L5, L78: where the slides sit on a place [placeWidthPx] wide: the slide's width, the gap between two, how
         * much of a neighbour shows, the left edge of the slide in front and the step from slide to slide.
         */
        fun track(placeWidthPx: Int, settings: CarouselSettings, density: Float, slides: Int): IntArray {
            val slide = slideWidth(placeWidthPx, settings, density, slides)
            if (slides < 2) return intArrayOf(slide, 0, 0, (placeWidthPx - slide) / 2, slide)
            val gap = slideGap(placeWidthPx, slide, settings, density)
            if (slide >= placeWidthPx) return intArrayOf(slide, 0, 0, 0, slide)
            val sides = maxOf(1, settings.slideSize)
            val x = if (sides == 2) (placeWidthPx - slide) / 2 else 0
            return intArrayOf(slide, gap, (placeWidthPx - slide) / sides - gap, x, slide + gap)
        }

        /** The width of one slide of a full carousel, or of a peek one with the default spacing. */
        fun slideWidth(placeWidthPx: Int, peek: Boolean, density: Float): Int =
            slideWidth(placeWidthPx, CarouselSettings(peek, false, 5, false, "none", false), density)

        /** L5: the gap between two slides [slideWidthPx] wide in a place [placeWidthPx] wide: the inset shrinks first, then the gap. */
        fun slideGap(placeWidthPx: Int, slideWidthPx: Int, settings: CarouselSettings, density: Float): Int {
            if (slideWidthPx >= placeWidthPx) return 0
            // L78: "full" on a place wider than a slide may be is laid out as "peek"
            val sides = maxOf(1, settings.slideSize)
            return minOf(Math.round(settings.gapDp * density), (placeWidthPx - slideWidthPx) / sides)
        }

        /** The widest a message may be asked to be, and the limits of the other things a caller passes in. */
        const val MAX_WIDTH_PX = 16_384
        const val MAX_DENSITY = 10f
        const val MIN_TEXT_SCALE = 0.5
        const val MAX_TEXT_SCALE = 4.0

        /** The id in a report of a tap on the whole message that was left out. */
        const val WHOLE = "message"

        /** L24: the only tolerance of a row's fit. */
        const val EPSILON = 0.01
        /** No box may be wider or taller than this many design units. */
        const val MAX_UNITS = 10_000.0
        /** L9: the shared limits: code points a block's text may hold, lines a block may have, where a box may lie. */
        const val MAX_BLOCK_TEXT = 2000
        const val MAX_LINES = 200

        private fun within(edge: Double): Boolean = edge >= -360.0 && edge <= 4360.0
    }
}
