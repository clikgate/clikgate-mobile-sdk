package com.clikgate.messages.blocks

import android.content.Context
import android.view.View
import com.clikgate.messages.internal.blocks.Gauge
import com.clikgate.messages.internal.blocks.Words
import com.clikgate.messages.internal.layout.Align
import com.clikgate.messages.internal.layout.Block
import com.clikgate.messages.internal.layout.BlockExtra
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.Border
import com.clikgate.messages.internal.layout.ColorValue
import com.clikgate.messages.internal.layout.DesignMode
import com.clikgate.messages.internal.layout.Direction
import com.clikgate.messages.internal.layout.Fill
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.LayoutParser
import com.clikgate.messages.internal.layout.LayoutParser.bad
import com.clikgate.messages.internal.layout.MeasureContext
import com.clikgate.messages.internal.layout.Measured
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.layout.ParsedMessage
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.layout.RawStyle
import com.clikgate.messages.internal.layout.ResolvedStyle
import com.clikgate.messages.internal.layout.Space
import org.json.JSONArray
import org.json.JSONObject

/** One question of a Question block. */
internal class Ask(
    @JvmField val id: String,
    /** single_choice, multiple_choice, rating, short_text (0 to 3). */
    @JvmField val kind: Int,
    @JvmField val textId: String,
    @JvmField val required: Boolean,
) {
    @JvmField var options: List<Choice> = emptyList()

    /** The most options that may be chosen (multiple choice), or the most code points of a short answer. */
    @JvmField var most = 0

    /** A rating of faces (else stars). */
    @JvmField var faces = false

    /** The text id of a short answer's placeholder. */
    @JvmField var hintId: String? = null

    /** What the dark design must repeat (L88). */
    fun same(): String = "$id $kind $required $most $faces " + options.joinToString(" ") { it.id }
}

/** One option of a choice. */
internal class Choice(
    @JvmField val id: String,
    @JvmField val textId: String,
    @JvmField val icon: String?,
    @JvmField val assetId: String?,
    @JvmField val altId: String?,
)

/**
 * What makes a block one of the add-on's: a Question, a Reveal, a code, or one of the parts a Question and a code
 * are made of. [type] is the box type of the layout rules.
 */
internal class Piece(override val type: String) : BlockExtra() {
    // A Question
    @JvmField var asks: List<Ask> = emptyList()
    @JvmField var submitId: String? = null
    @JvmField var nextId: String? = null
    @JvmField var skipId: String? = null

    /** A Question's thank-you. */
    @JvmField var thanks: Block? = null

    /** Custom design: the style of each part as written, over the defaults (L90). */
    @JvmField var styles: Map<String, RawStyle>? = null

    // A Reveal
    @JvmField var closed: Block? = null
    @JvmField var revealed: Block? = null

    /** flip, open, shine, burst (0 to 3). */
    @JvmField var animation = 0
    @JvmField var confetti = false
    @JvmField var haptic = false

    // A code
    @JvmField var copyId: String? = null
    @JvmField var copiedId: String? = null

    /** The code's own `text_align`: its words', not its box's (L93). */
    @JvmField var wordsAlign: Align? = null

    // A part
    /** The Question or the code it is a part of. */
    @JvmField var of: Block? = null

    /** It takes taps on its own account (L94): an option, a rating cell, the field, Submit, Skip. */
    @JvmField var tap = false

    /** A button as wide as its space (Submit). */
    @JvmField var fill = false

    /** The step bar's numbers. */
    @JvmField var gauge: Gauge? = null

    /** The question it answers ([at], from 0), and which of its options or rating cells it is (from 0; Submit -1, Skip -2). */
    @JvmField var ask: Ask? = null
    @JvmField var at = 0
    @JvmField var n = 0

    /** An option: how it differs when chosen (drawing only). */
    @JvmField var chosen: ResolvedStyle? = null

    /** A code's copy control: its other word, as it is drawn. */
    @JvmField var other: Words? = null

    /** A code's copy control: how wide its other word is by itself (the real-font report says so). */
    @JvmField var wide = 0.0

    override fun lay(work: LayoutEngine.FrameWork, block: Block, style: ResolvedStyle, maxW: Double, fixedW: Double, fixedH: Double): LayoutEngine.Laid? =
        Lay.lay(work, this, block, style, maxW, fixedW, fixedH)

    override fun measure(block: Block, style: ResolvedStyle, space: Space, ctx: MeasureContext): Measured = Lay.measure(this, block, style, space, ctx)

    override fun createView(context: Context, placed: PlacedBlock, ctx: MountContext): View? = Stage.view(context, placed, ctx, this)

    /** L88: the block's states, in order. */
    fun states(): List<String> =
        if (type == REVEAL) listOf(CLOSED, REVEALED) else asks.indices.map { "question_" + (it + 1) } + THANKS

    companion object {
        const val QUESTION = "question"
        const val REVEAL = "reveal"
        const val CODE = "code"
        const val CLOSED = "closed"
        const val REVEALED = "revealed"
        const val THANKS = "thanks"
    }
}

/** Reads the add-on's blocks as strictly as Engage reads its own, with the rules of the API that saved them. */
internal object Reader {
    // L13: the style keys each block and part reads
    private const val LOOK = " background corner corner_radius border shadow opacity "
    private const val TEXT_KEYS = "text_align color font_size font_weight line_height letter_spacing "
    private const val KINDS = " single_choice multiple_choice rating short_text "
    private val ASK_KEYS = arrayOf(" options ", " options max_choices ", " scale ", " placeholder max_length ")
    private val ANIMATIONS = arrayOf("flip", "open", "shine", "burst")
    private const val MAX_PICTURES = 8
    const val MAX_ANSWER = 280

    /** What is known of a tree while it is read. */
    private class Seen {
        var block = false
        var code = false

        /** The state being read: 0 none, 1 a cover, 2 a reward, 3 a thank-you. */
        var within = 0
        var pictures = 0
        val asks = HashSet<String>()
    }

    private fun own(style: RawStyle): RawStyle = if (style === RawStyle.EMPTY) RawStyle() else style

    /** A text id that must be there. */
    private fun text(node: JSONObject, key: String): String = LayoutParser.textId(node.opt(key))

    private fun whole(node: JSONObject, key: String, default: Int, most: Int): Int {
        if (!node.has(key)) return default
        val d = (node.opt(key) as? Number)?.toDouble() ?: bad()
        if (d != Math.floor(d) || d < 1 || d > most) bad()
        return d.toInt()
    }

    private fun flag(node: JSONObject, key: String, default: Boolean): Boolean =
        if (node.has(key)) node.opt(key) as? Boolean ?: bad() else default

    fun parse(node: JSONObject, depth: Int, mode: DesignMode, counts: LayoutParser.Counts, layered: Boolean): Block? {
        val type = node.opt("type") as? String
        val code = type == Piece.CODE
        val question = type == Piece.QUESTION
        if (!code && !question && type != Piece.REVEAL) return null
        val seen = counts.extra as? Seen ?: Seen().also { counts.extra = it }
        // Never in an Image banner. (Inside a block that takes a tap it is laid out all the same: that block loses
        // its tap on the frame, L94)
        if (mode == DesignMode.IMAGE_BANNER) bad()
        val id = LayoutParser.id(node.opt("id"))
        if (!counts.ids.add(id)) bad()
        val match = mode == DesignMode.MATCH_APP
        val piece = Piece(type!!)
        // (a `tap` on one of these is never read, and never refuses the message: L82)
        if (code) {
            // L93: only in a reward, once
            if (seen.within != 2 || seen.code) bad()
            seen.code = true
            LayoutParser.onlyKeys(node, " id type style tap text copy copied ")
            val reads = if (match) " align corner color background " else LOOK + "align width position " + TEXT_KEYS + "padding spacing "
            val style = own(LayoutParser.style(node.opt("style"), mode, layered, reads, Direction.VERTICAL, 17.0))
            piece.wordsAlign = style.textAlign
            style.textAlign = null
            if (!match) {
                // L93: the Custom design defaults
                if (style.fontSize.isNaN()) style.fontSize = 17.0
                if (style.fontWeight == 0) style.fontWeight = 700
                if (style.lineHeight.isNaN()) style.lineHeight = 1.25
                if (style.letterSpacing.isNaN()) style.letterSpacing = 1.0
                if (style.color == null) style.color = ColorValue(null, INK)
                if (style.background == null) style.background = Fill(ColorValue(null, 0xFFF0F0F0.toInt()), 0f, null, null)
                box(style, 16.0)
            }
            val block = Block(id, BlockKind.CONTAINER, style)
            block.direction = Direction.HORIZONTAL
            block.extra = piece
            block.textId = text(node, "text")
            piece.copyId = text(node, "copy")
            piece.copiedId = text(node, "copied")
            block.children = listOf(words(piece.copyId), words(piece.copiedId))
            return block
        }
        // L88: one in a message, and never inside a state of another
        if (seen.within != 0 || seen.block) bad()
        seen.block = true
        if (!question) {
            LayoutParser.onlyKeys(node, " id type style tap animation confetti haptic label closed revealed ")
            val block = Block(id, BlockKind.CONTAINER, LayoutParser.style(node.opt("style"), mode, layered, if (match) " align " else " align width position ", Direction.VERTICAL))
            block.extra = piece
            piece.animation = ANIMATIONS.indexOf(node.opt("animation"))
            if (piece.animation < 0) bad()
            piece.confetti = flag(node, "confetti", false)
            piece.haptic = flag(node, "haptic", false)
            // L99: what a screen reader calls the cover
            block.labelId = text(node, "label")
            val buttons = counts.buttons
            val taps = counts.taps
            val cover = state(node, Piece.CLOSED, 1, depth, mode, counts, seen)
            // L94: the whole cover is the one thing to tap: it holds no button, and a tap inside it is never used
            if (counts.buttons != buttons) bad()
            counts.taps = taps
            val reward = state(node, Piece.REVEALED, 2, depth, mode, counts, seen)
            piece.closed = cover
            piece.revealed = reward
            block.children = listOf(cover, reward)
            return block
        }
        LayoutParser.onlyKeys(node, " id type style tap questions submit next skip thanks styles ")
        val style = own(LayoutParser.style(node.opt("style"), mode, layered, if (match) " align size corner background " else LOOK + "align width position padding spacing ", Direction.VERTICAL))
        // L90: a Custom question's parts are 12 apart
        if (!match && style.spacing.isNaN()) style.spacing = 12.0
        val block = Block(id, BlockKind.CONTAINER, style)
        block.extra = piece
        // What the block's own parts say and show, for everything that reads a message's texts and pictures
        val holds = ArrayList<Block>()
        val list = node.opt("questions") as? JSONArray ?: bad()
        if (list.length() !in 1..3) bad()
        val asks = ArrayList<Ask>()
        var optional = false
        for (i in 0 until list.length()) {
            val q = list.opt(i) as? JSONObject ?: bad()
            val kind = KINDS.trim().split(' ').indexOf(q.opt("kind"))
            if (kind < 0) bad()
            LayoutParser.onlyKeys(q, " id kind text required" + ASK_KEYS[kind])
            val ask = Ask(LayoutParser.id(q.opt("id")), kind, text(q, "text"), flag(q, "required", true))
            if (!seen.asks.add(ask.id)) bad()
            holds.add(words(ask.textId))
            optional = optional || !ask.required
            when (kind) {
                0, 1 -> {
                    val options = q.opt("options") as? JSONArray ?: bad()
                    if (options.length() !in 2..8) bad()
                    ask.options = (0 until options.length()).map { k -> option(options.opt(k) as? JSONObject ?: bad(), seen, holds) }
                    if (ask.options.distinctBy { it.id }.size != ask.options.size) bad()
                    if (kind == 1) ask.most = whole(q, "max_choices", ask.options.size, ask.options.size)
                }
                2 -> ask.faces = when (if (q.has("scale")) q.opt("scale") else "stars") {
                    "stars" -> false
                    "faces" -> true
                    else -> bad()
                }
                else -> {
                    ask.most = whole(q, "max_length", MAX_ANSWER, MAX_ANSWER)
                    if (!q.isNull("placeholder")) {
                        ask.hintId = text(q, "placeholder")
                        // A placeholder without words is an empty one (like a caption, L39)
                        holds.add(Block("", BlockKind.TEXT, RawStyle.EMPTY).also { it.labelId = ask.hintId })
                    }
                }
            }
            asks.add(ask)
        }
        piece.asks = asks
        piece.submitId = text(node, "submit")
        holds.add(words(piece.submitId))
        if (asks.size > 1 || !node.isNull("next")) piece.nextId = text(node, "next").also { holds.add(words(it)) }
        if (optional || !node.isNull("skip")) piece.skipId = text(node, "skip").also { holds.add(words(it)) }
        val thanks = state(node, Piece.THANKS, 3, depth, mode, counts, seen)
        piece.thanks = thanks
        holds.add(thanks)
        if (!node.isNull("styles")) {
            // L90: Match my app styles a question by itself
            if (match) bad()
            val styles = node.opt("styles") as? JSONObject ?: bad()
            val read = HashMap<String, RawStyle>()
            for (part in styles.keys()) {
                val reads = when (part) {
                    "text" -> " $TEXT_KEYS"
                    "option" -> LOOK + TEXT_KEYS + "padding spacing "
                    "selected" -> " background border color "
                    "field", "submit", "skip" -> LOOK + TEXT_KEYS + "padding "
                    "rating", "progress" -> " color "
                    else -> bad()
                }
                val raw = LayoutParser.style(styles.opt(part), mode, false, reads, Direction.VERTICAL, if (part == "text") 18.0 else 15.0)
                read[part] = raw
                // A part's picture fill is one of the message's pictures
                if (raw.background?.imageAssetId != null) holds.add(Block("", BlockKind.CONTAINER, raw))
            }
            piece.styles = read
        }
        if (!match) piece.styles = defaults(piece.styles)
        block.children = holds
        return block
    }

    /** L88: a state's design: a container on its block's own nesting level. */
    private fun state(node: JSONObject, name: String, within: Int, depth: Int, mode: DesignMode, counts: LayoutParser.Counts, seen: Seen): Block {
        val root = node.opt(name) as? JSONObject ?: bad()
        if (root.opt("type") != "container") bad()
        seen.within = within
        val block = LayoutParser.block(root, depth, mode, counts, false, false)
        seen.within = 0
        return block
    }

    /** Words a part draws: a message without them isn't shown (L90). */
    private fun words(id: String?): Block = Block("", BlockKind.TEXT, RawStyle.EMPTY).also { it.textId = id }

    private fun option(o: JSONObject, seen: Seen, holds: ArrayList<Block>): Choice {
        LayoutParser.onlyKeys(o, " id text icon asset_id alt ")
        var icon: String? = null
        var asset: String? = null
        var alt: String? = null
        if (!o.isNull("icon")) {
            icon = o.opt("icon") as? String ?: bad()
            if (!LayoutParser.has(LayoutParser.ICON_NAMES, icon) || !o.isNull("asset_id")) bad()
        }
        if (!o.isNull("asset_id")) {
            asset = LayoutParser.assetId(o.opt("asset_id"))
            // Small pictures, not counted among the message's three: at most eight of them
            if (++seen.pictures > MAX_PICTURES) bad()
            alt = text(o, "alt")
            holds.add(Block("", BlockKind.IMAGE, RawStyle.EMPTY).also {
                it.assetId = asset
                it.altId = alt
            })
        } else if (!o.isNull("alt")) {
            bad()
        }
        val choice = Choice(LayoutParser.id(o.opt("id")), text(o, "text"), icon, asset, alt)
        holds.add(words(choice.textId))
        return choice
    }

    /** L90: a Custom design's part styles, each over its defaults. */
    private fun defaults(given: Map<String, RawStyle>?): Map<String, RawStyle> {
        val out = HashMap<String, RawStyle>()
        for (part in arrayOf("text", "option", "selected", "field", "submit", "skip", "rating", "progress")) {
            val raw = given?.get(part)
            if (part == "selected") {
                if (raw != null) out[part] = raw
                continue
            }
            val s = own(raw ?: RawStyle.EMPTY)
            when (part) {
                "text" -> {
                    if (s.fontSize.isNaN()) s.fontSize = 18.0
                    if (s.fontWeight == 0) s.fontWeight = 600
                    if (s.lineHeight.isNaN()) s.lineHeight = 1.3
                }
                "option" -> {
                    if (s.fontWeight == 0) s.fontWeight = 500
                    box(s, 16.0)
                    if (s.border == null) s.border = Border(1f, ColorValue(null, FAINT))
                }
                "field" -> {
                    box(s, 12.0)
                    if (s.border == null) s.border = Border(1f, ColorValue(null, FAINT))
                }
                "rating" -> if (s.color == null) s.color = ColorValue(null, 0xFFF5B700.toInt())
            }
            out[part] = s
        }
        return out
    }

    /** The box an option, a field and a code share: padding 12 and [side], 12 between its parts, corners of 12. */
    private fun box(s: RawStyle, side: Double) {
        if (s.padding == null) s.padding = doubleArrayOf(12.0, side, 12.0, side)
        if (s.spacing.isNaN()) s.spacing = 12.0
        if (s.cornerRadius.isNaN() && s.corner < 0) s.cornerRadius = 12f
    }

    /** The Question or Reveal block of a tree, if it has one. */
    fun find(block: Block?): Block? {
        if (block == null) return null
        val type = block.extra?.type
        if (type == Piece.QUESTION || type == Piece.REVEAL) return block
        for (child in block.children) find(child)?.let { return it }
        return null
    }

    /** L88: the rules of the whole message. */
    fun check(format: MessageFormat, parsed: ParsedMessage, story: Boolean) {
        var found: Block? = null
        for (frame in parsed.frames) {
            val light = find(frame.root)
            // A dark design repeats the block: the same type, and the same questions and options
            if (frame.darkRoot != null && same(light) != same(find(frame.darkRoot))) bad()
            if (light == null) continue
            if (found != null) bad()
            found = light
        }
        parsed.block = found
        if (found == null) {
            // L87: version 3 is written exactly for a layout with one of the blocks (in a story: in one of its parts)
            if (!story && parsed.version == 3) bad()
            return
        }
        // L87: the blocks came with schema version 3; L88: where each may be
        val reveal = found.extra!!.type == Piece.REVEAL
        if (parsed.version < 3 || format == MessageFormat.INLINE_CAROUSEL || reveal && (story || format == MessageFormat.INLINE_BANNER)) bad()
    }

    private fun same(block: Block?): String? = (block?.extra as? Piece)?.let { p -> p.type + p.asks.joinToString { it.same() } }

    const val INK = 0xFF1A1A1A.toInt()
    private const val FAINT = 0xFFE0E0E0.toInt()
}
