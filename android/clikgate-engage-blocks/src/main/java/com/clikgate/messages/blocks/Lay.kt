package com.clikgate.messages.blocks

import com.clikgate.messages.internal.blocks.Blocks
import com.clikgate.messages.internal.blocks.Fonts
import com.clikgate.messages.internal.blocks.Gauge
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.layout.Align
import com.clikgate.messages.internal.layout.Block
import com.clikgate.messages.internal.layout.BlockAddOn
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.BlockTaps
import com.clikgate.messages.internal.layout.DesignMode
import com.clikgate.messages.internal.layout.Direction
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.LayoutParser
import com.clikgate.messages.internal.layout.MeasureContext
import com.clikgate.messages.internal.layout.Measured
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MessagePlan
import com.clikgate.messages.internal.layout.ParsedMessage
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.layout.RawStyle
import com.clikgate.messages.internal.layout.RenderInput
import com.clikgate.messages.internal.layout.ResolvedStyle
import com.clikgate.messages.internal.layout.Space
import com.clikgate.messages.internal.layout.TapAreas
import com.clikgate.messages.internal.manifest.Entry
import com.clikgate.messages.internal.manifest.Ledger
import org.json.JSONObject
import java.util.Collections
import java.util.WeakHashMap

/**
 * What a message's block is doing while the message is on screen: the state it shows and the answers so far. It
 * lives with the message's layout description, so a message laid out again (the screen turned, a countdown ended)
 * carries on where it was; nothing of it is ever stored.
 */
internal class Live {
    /** The state shown; null: the block's first. */
    @Volatile
    @JvmField
    var state: String? = null

    /** By question: the options chosen (one bit each) or the rating; the words typed; skipped. Main thread. */
    @JvmField val chosen = IntArray(3)
    @JvmField val typed = arrayOfNulls<String>(3)
    @JvmField val skipped = BooleanArray(3)

    /** The showings of the message that are on screen now. Main thread. */
    @JvmField var shown = 0

    /** L95: question [i] has an answer. */
    fun has(ask: Ask, i: Int): Boolean = if (ask.kind == 3) typed[i]?.isNotBlank() == true else chosen[i] != 0
}

/** The add-on as Clikgate Engage sees it. */
internal object AddOn : BlockAddOn() {
    override val names: String get() = "question,reveal"

    private val lives = WeakHashMap<JSONObject, Live>()

    /** The [Live] of each planned frame (in every state of it). */
    @JvmField
    val byFrame: MutableMap<FramePlan, Live> = Collections.synchronizedMap(WeakHashMap<FramePlan, Live>())

    fun live(content: JSONObject): Live = synchronized(lives) { lives.getOrPut(content) { Live() } }

    override fun parse(node: JSONObject, depth: Int, mode: DesignMode, counts: LayoutParser.Counts, layered: Boolean, inTap: Boolean): Block? =
        Reader.parse(node, depth, mode, counts, layered)

    override fun check(format: MessageFormat, parsed: ParsedMessage, story: Boolean) = Reader.check(format, parsed, story)

    override fun plan(input: RenderInput, parsed: ParsedMessage, one: (String) -> MessagePlan): MessagePlan? {
        val piece = parsed.block?.extra as? Piece ?: return null
        val live = live(input.content)
        val names = piece.states()
        // L88: every state in order, so the first one that can't be shown says why; each must fit
        val plans = names.map(one)
        val shown = plans[maxOf(0, names.indexOf(live.state))]
        for (i in shown.frames.indices) {
            val states = HashMap<String, FramePlan>()
            for ((k, plan) in plans.withIndex()) plan.frames.getOrNull(i)?.let { states[names[k]] = it }
            for (frame in states.values) {
                frame.states = states
                byFrame[frame] = live
            }
        }
        return shown
    }

    override fun opens(e: Entry, content: JSONObject, ledger: Ledger) {
        // L95, reveal once: a message revealed before opens revealed
        if (ledger.seen(REVEALED_KEY + e.id)) live(content).let { if (it.state == null) it.state = Piece.REVEALED }
    }

    override fun answered(e: Entry, ledger: Ledger): Boolean = ledger.seen(ANSWERED_KEY + e.ref.counted)

    private fun area(b: PlacedBlock) = TapAreas.Area(b.block.id, b.x, b.y, b.w, b.h)

    /** L82: two boxes share more than 0.01 on both axes. */
    private fun overlap(a: TapAreas.Area, b: PlacedBlock): Boolean =
        minOf(a.x + a.w, b.x + b.w) - maxOf(a.x, b.x) > 0.01 && minOf(a.y + a.h, b.y + b.h) - maxOf(a.y, b.y) > 0.01

    override fun taps(blocks: List<PlacedBlock>, actions: Map<String, SafeAction>): BlockTaps? {
        var found = false
        var closed = false
        var asking: String? = null
        // Everything inside a closed cover: no tap of its own
        var cover = -1
        val parts = ArrayList<PlacedBlock>()
        val candidates = ArrayList<TapAreas.Area>()
        for (b in blocks) {
            if (b.depth <= cover) cover = -1
            val piece = b.block.extra as? Piece
            if (piece != null && piece.tap) {
                parts.add(b)
                continue
            }
            when (if (piece?.of == null) piece?.type else null) {
                Piece.REVEAL -> {
                    found = true
                    if (b.payload == Piece.CLOSED) {
                        closed = true
                        cover = b.depth
                        candidates.add(area(b))
                    }
                }
                Piece.CODE -> candidates.add(area(b))
                Piece.QUESTION -> {
                    found = true
                    if (b.payload != Piece.THANKS) asking = b.block.id + "\$submit"
                }
                else -> if (cover < 0 && actions.containsKey(b.block.id)) candidates.add(area(b))
            }
        }
        if (!found) return null
        // L94: a Question's parts are never dropped and never counted, and a box over one of them loses its tap
        val kept = TapAreas.resolve(candidates.filter { c -> parts.none { overlap(c, it) } })
        val taking = ArrayList<TapAreas.Area>()
        val dimmed = ArrayList<String>()
        for (b in blocks) {
            val id = b.block.id
            if ((b.block.extra as? Piece)?.tap == true || kept.any { it.id == id }) taking.add(area(b))
            if (b.block.kind == BlockKind.BUTTON && (closed || id == asking)) dimmed.add(id)
        }
        return BlockTaps(candidates, kept, taking, dimmed)
    }

    const val REVEALED_KEY = "r:"
    const val ANSWERED_KEY = "q:"
}

/** L89 to L93: the boxes of a Question, a Reveal and a code, by the rules every renderer shares. */
internal object Lay {
    private val NAN = Double.NaN

    private fun own(style: ResolvedStyle, maxW: Double, fixedW: Double): Double =
        if (!fixedW.isNaN()) fixedW else if (style.width.isNaN()) maxW else minOf(style.width, maxW)

    fun lay(work: LayoutEngine.FrameWork, piece: Piece, block: Block, style: ResolvedStyle, maxW: Double, fixedW: Double, fixedH: Double): LayoutEngine.Laid? {
        if (piece.of != null) return null
        val width = own(style, maxW, fixedW)
        val least = if (fixedH.isNaN()) 0.0 else fixedH
        return when (piece.type) {
            Piece.QUESTION -> question(work, piece, block, style, width, least)
            Piece.REVEAL -> reveal(work, piece, block, style, width, least)
            Piece.CODE -> code(work, piece, block, style, maxW, fixedW, fixedH)
            else -> null
        }
    }

    fun measure(piece: Piece, block: Block, style: ResolvedStyle, space: Space, ctx: MeasureContext): Measured {
        if (block.kind == BlockKind.BUTTON || block.kind == BlockKind.BADGE) {
            // L91: Submit is as wide as its space
            val given = if (piece.fill && space.fixedWidth.isNaN()) Space(space.maxWidth, space.maxWidth, space.fixedHeight, space.parent) else space
            return Blocks.measure(block, style, given, ctx)
        }
        // A box of a fixed size, or across its space
        return Measured(own(style, space.maxWidth, space.fixedWidth), if (style.height.isNaN()) 0.0 else style.height, piece.gauge)
    }

    /** L89: a state root in its block's box: it takes the box's height, and what it holds moves to the middle. */
    private fun centre(item: LayoutEngine.Laid, height: Double) {
        val slack = height - item.h
        if (slack <= 0) return
        item.children = item.children?.mapTo(ArrayList()) { LayoutEngine.Child(it.laid, it.dx, it.dy + slack / 2) }
        item.h = height
    }

    /** L89: as tall as the taller of its two states, in both. */
    private fun reveal(work: LayoutEngine.FrameWork, piece: Piece, block: Block, style: ResolvedStyle, width: Double, least: Double): LayoutEngine.Laid {
        val cover = work.lay(piece.closed!!, width, Direction.VERTICAL, width, NAN, true)
        val reward = work.lay(piece.revealed!!, width, Direction.VERTICAL, width, NAN, true)
        val out = LayoutEngine.Laid(block, style, width, maxOf(cover.h, reward.h, least))
        val revealed = work.ctx.state == Piece.REVEALED
        val shown = if (revealed) reward else cover
        centre(shown, out.h)
        out.payload = if (revealed) Piece.REVEALED else Piece.CLOSED
        out.children = ArrayList<LayoutEngine.Child>(1).also { it.add(LayoutEngine.Child(shown, 0.0, 0.0)) }
        return out
    }

    /** L89: as tall as its tallest state; the buttons at the bottom of that, the thank-you in the middle. */
    private fun question(work: LayoutEngine.FrameWork, piece: Piece, block: Block, style: ResolvedStyle, width: Double, least: Double): LayoutEngine.Laid {
        val at = piece.states().indexOf(work.ctx.state).coerceAtLeast(0)
        var height = least
        var shown: LayoutEngine.Laid? = null
        for (i in piece.asks.indices) {
            val step = step(work, piece, block, style, width, i)
            height = maxOf(height, step.h)
            if (i == at) shown = step
        }
        val inner = maxOf(width - style.padLeft - style.padRight, 0.0)
        val thanks = work.lay(piece.thanks!!, inner, Direction.VERTICAL, inner, NAN, false)
        val pads = style.padTop + style.padBottom
        height = maxOf(height, thanks.h + pads)
        val out = LayoutEngine.Laid(block, style, width, height)
        val kids = ArrayList<LayoutEngine.Child>()
        if (shown == null) {
            centre(thanks, height - pads)
            kids.add(LayoutEngine.Child(thanks, style.padLeft, style.padTop))
            out.payload = Piece.THANKS
        } else {
            val parts = shown.children!!
            val kept = parts.size - if (piece.asks[at].required) 1 else 2
            for ((n, c) in parts.withIndex()) kids.add(LayoutEngine.Child(c.laid, c.dx, c.dy + if (n >= kept) height - shown.h else 0.0))
            out.payload = at
        }
        out.children = kids
        return out
    }

    private fun probe(work: LayoutEngine.FrameWork, kind: BlockKind, raw: RawStyle, variant: Int = 0): ResolvedStyle =
        work.styleOf(Block("", kind, raw).also { it.variant = variant }, false)

    /** L90: the style of one part of a Question (a new one each time). */
    private fun look(work: LayoutEngine.FrameWork, piece: Piece, block: Block, part: String): ResolvedStyle {
        val button = if (part == "submit") 0 else if (part == "skip") 2 else -1
        val styles = piece.styles
        if (styles != null) {
            // Custom design: the part's defaults (already under what the design wrote), on the block they are closest to
            val raw = styles[part] ?: RawStyle.EMPTY
            val s = when {
                button >= 0 -> probe(work, BlockKind.BUTTON, raw, button)
                part == "progress" -> probe(work, BlockKind.PROGRESS_BAR, raw)
                else -> probe(work, BlockKind.TEXT, raw)
            }
            if (part == "option") s.minHeight = 44.0
            return s
        }
        // Match my app: by the block's size and the theme
        val size = block.style.size.let { if (it in 0..2) it else 1 }
        if (button >= 0) return probe(work, BlockKind.BUTTON, RawStyle().also { it.size = size }, button)
        if (part == "progress") return probe(work, BlockKind.PROGRESS_BAR, RawStyle.EMPTY)
        val s = ResolvedStyle()
        when (part) {
            "rating" -> s.color = probe(work, BlockKind.ICON, RawStyle.EMPTY).color
            "text" -> {
                s.fontSize = 15.0 + 2 * size
                s.fontWeight = 600
                s.lineHeight = 1.3
            }
            else -> {
                s.fontSize = 13.0 + 2 * size
                s.cornerRadius = probe(work, BlockKind.BUTTON, RawStyle.EMPTY).cornerRadius
                s.borderWidth = 1f
                s.borderColor = probe(work, BlockKind.DIVIDER, RawStyle.EMPTY).background
                var v = 12.0
                var h = 12.0
                if (part == "option") {
                    v = doubleArrayOf(8.0, 12.0, 14.0)[size]
                    h = 12.0 + 4 * size
                    s.spacing = 12.0
                    s.minHeight = 36.0 + 8 * size
                }
                s.padTop = v
                s.padBottom = v
                s.padLeft = h
                s.padRight = h
            }
        }
        if (part != "rating") s.color = probe(work, BlockKind.TEXT, RawStyle.EMPTY).color
        return s
    }

    private fun part(id: String, kind: BlockKind, look: ResolvedStyle, type: String?, of: Block): Block {
        val b = Block(id, kind, RawStyle.EMPTY)
        b.look = look
        if (type != null) b.extra = Piece(type).also { it.of = of }
        return b
    }

    /** A box [side] by [side] that keeps its size (a mark, a rating cell, an option's picture). */
    private fun square(side: Double): ResolvedStyle = ResolvedStyle().also {
        it.width = side
        it.height = side
        it.textAlign = Align.START
    }

    /** L90 to L92: question [index] as a column: the step bar, the question, its answer, the buttons. */
    private fun step(work: LayoutEngine.FrameWork, piece: Piece, block: Block, style: ResolvedStyle, width: Double, index: Int): LayoutEngine.Laid {
        val id = block.id
        val ask = piece.asks[index]
        // L18: a part's lines follow the block's own alignment unless the part says otherwise
        val across = style.align ?: Align.START
        val custom = piece.styles
        val parts = ArrayList<Block>()
        if (piece.asks.size > 1) {
            val bar = look(work, piece, block, "progress")
            bar.height = 8.0
            bar.textAlign = across
            parts.add(part("$id\$progress", BlockKind.PROGRESS_BAR, bar, "progress", block).also {
                (it.extra as Piece).gauge = Gauge(null, index + 1, piece.asks.size, null)
            })
        }
        val text = look(work, piece, block, "text")
        text.textAlign = custom?.get("text")?.textAlign ?: across
        parts.add(part("$id\$text", BlockKind.HEADING, text, null, block).also { it.textId = ask.textId })
        when (ask.kind) {
            0, 1 -> for ((n, option) in ask.options.withIndex()) {
                val row = look(work, piece, block, "option")
                row.height = row.minHeight
                row.textAlign = across
                val oid = "$id\$o\$${option.id}"
                val inside = ArrayList<Block>()
                inside.add(part("$oid\$mark", BlockKind.ICON, square(20.0).also { it.color = row.color }, "mark", block).also { mark(it, ask, n, index) })
                if (option.icon != null) {
                    val icon = ResolvedStyle()
                    icon.color = row.color
                    icon.textAlign = Align.START
                    inside.add(part("$oid\$media", BlockKind.ICON, icon, null, block).also { it.icon = option.icon })
                } else if (option.assetId != null) {
                    inside.add(part("$oid\$media", BlockKind.IMAGE, square(40.0).also { it.cornerRadius = 8f }, null, block).also {
                        it.assetId = option.assetId
                        it.altId = option.altId
                    })
                }
                val words = ResolvedStyle()
                words.fontSize = row.fontSize
                words.fontWeight = row.fontWeight
                words.lineHeight = row.lineHeight
                words.letterSpacing = row.letterSpacing
                words.color = row.color
                words.textAlign = custom?.get("option")?.textAlign ?: Align.START
                inside.add(part("$oid\$label", BlockKind.TEXT, words, null, block).also { it.textId = option.textId })
                parts.add(part(oid, BlockKind.CONTAINER, row, "option", block).also {
                    it.direction = Direction.HORIZONTAL
                    it.children = inside
                    val p = mark(it, ask, n, index)
                    p.tap = true
                    // How the row differs when chosen: the `selected` style over its own, or its words' colour around it
                    val chosen = look(work, piece, block, "option")
                    val selected = custom?.get("selected")
                    selected?.color?.let { c -> chosen.color = c.argb }
                    selected?.background?.let { f ->
                        chosen.background = f.color?.argb ?: 0
                        chosen.gradientStops = f.gradientStops
                        chosen.gradientAngle = f.gradientAngle
                    }
                    val edge = selected?.border
                    if (edge != null) {
                        chosen.borderWidth = edge.width
                        chosen.borderColor = edge.color?.argb ?: 0
                    } else if (selected == null) {
                        chosen.borderWidth = maxOf(chosen.borderWidth, 2f)
                        chosen.borderColor = chosen.color
                    }
                    p.chosen = chosen
                })
            }
            2 -> {
                val row = ResolvedStyle()
                row.spacing = 4.0
                row.justify = 1
                row.textAlign = across
                val colour = look(work, piece, block, "rating").color
                parts.add(part("$id\$rating", BlockKind.CONTAINER, row, "rating", block).also { r ->
                    r.direction = Direction.HORIZONTAL
                    mark(r, ask, 0, index)
                    r.children = (0 until 5).map { n ->
                        part("$id\$r\$${n + 1}", BlockKind.ICON, square(44.0).also { it.color = colour }, if (ask.faces) "face" else "star", block).also {
                            mark(it, ask, n, index).tap = true
                        }
                    }
                })
            }
            else -> {
                val field = look(work, piece, block, "field")
                field.textAlign = custom?.get("field")?.textAlign ?: across
                // L92: three lines tall
                field.height = 3 * field.fontSize * work.ctx.textScale * field.lineHeight + field.padTop + field.padBottom
                parts.add(part("$id\$field", BlockKind.TEXT, field, "field", block).also { mark(it, ask, 0, index).tap = true })
            }
        }
        val last = index == piece.asks.size - 1
        parts.add(part("$id\$submit", BlockKind.BUTTON, look(work, piece, block, "submit"), "button", block).also {
            it.textId = if (last) piece.submitId else piece.nextId
            val p = mark(it, ask, -1, index)
            p.tap = true
            p.fill = true
        })
        if (!ask.required) {
            val skip = look(work, piece, block, "skip")
            skip.align = Align.CENTER
            parts.add(part("$id\$skip", BlockKind.BUTTON, skip, "button", block).also {
                it.textId = piece.skipId
                mark(it, ask, -2, index).tap = true
            })
        }
        val column = Block(id, BlockKind.CONTAINER, RawStyle.EMPTY)
        column.children = parts
        return work.container(column, style, width, width, NAN)
    }

    /** Says which question, and which option or cell of it, a part is. */
    private fun mark(part: Block, ask: Ask, n: Int, index: Int): Piece = (part.extra as Piece).also {
        it.ask = ask
        it.n = n
        it.at = index
    }

    /** L93: the code's words and, at the end of the same row, the word that copies them. */
    private fun code(work: LayoutEngine.FrameWork, piece: Piece, block: Block, style: ResolvedStyle, maxW: Double, fixedW: Double, fixedH: Double): LayoutEngine.Laid {
        val ctx = work.ctx
        if (work.mode == DesignMode.MATCH_APP) {
            style.fontSize = 17.0
            style.fontWeight = 700
            style.lineHeight = 1.25
            style.letterSpacing = 1.0
            style.padTop = 12.0
            style.padBottom = 12.0
            style.padLeft = 16.0
            style.padRight = 16.0
            style.spacing = 12.0
            if (block.style.corner < 0) style.cornerRadius = probe(work, BlockKind.BUTTON, RawStyle.EMPTY).cornerRadius
            style.color = probe(work, BlockKind.TEXT, RawStyle().also { it.color = block.style.color }).color
            if (style.background == 0) {
                style.borderWidth = 1f
                style.borderColor = probe(work, BlockKind.DIVIDER, RawStyle.EMPTY).background
            }
        }
        style.height = 44.0
        val words = ResolvedStyle()
        words.fontSize = style.fontSize
        words.fontWeight = style.fontWeight
        words.lineHeight = style.lineHeight
        words.letterSpacing = style.letterSpacing
        words.color = style.color
        words.textAlign = piece.wordsAlign ?: Align.START
        val label = ResolvedStyle()
        label.fontSize = 13.0
        label.fontWeight = 600
        label.lineHeight = 1.25
        label.color = style.color
        label.textAlign = Align.CENTER
        // As wide as the wider of its two words, so "Copied" never moves a box
        val size = 13.0 * ctx.textScale
        val weight = Fonts.picked(600)
        val copied = ctx.texts[piece.copiedId].orEmpty()
        val wide = Blocks.natural(copied, weight, size, 0.0)
        label.width = maxOf(Blocks.natural(ctx.texts[piece.copyId].orEmpty(), weight, size, 0.0), wide)
        val id = block.id
        val row = Block(id, BlockKind.CONTAINER, RawStyle.EMPTY)
        row.direction = Direction.HORIZONTAL
        row.children = listOf(
            part("$id\$text", BlockKind.TEXT, words, null, block).also { it.textId = block.textId },
            part("$id\$copy", BlockKind.BADGE, label, "copy", block).also {
                it.textId = piece.copyId
                val p = it.extra as Piece
                p.other = Blocks.words(copied, label.width, size, weight, 1.25, 0.0, ctx)
                p.wide = wide
            },
        )
        val laid = work.container(row, style, maxW, fixedW, fixedH)
        val out = LayoutEngine.Laid(block, style, laid.w, laid.h)
        out.children = laid.children
        return out
    }
}
