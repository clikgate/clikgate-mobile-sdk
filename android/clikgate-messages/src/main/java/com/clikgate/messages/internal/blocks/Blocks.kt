package com.clikgate.messages.internal.blocks

import android.content.Context
import android.graphics.Bitmap
import android.view.View
import com.clikgate.messages.R
import com.clikgate.messages.internal.layout.Align
import com.clikgate.messages.internal.layout.Block
import com.clikgate.messages.internal.layout.BlockComponent
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.Direction
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.MeasureContext
import com.clikgate.messages.internal.layout.Measured
import com.clikgate.messages.internal.layout.MountContext
import com.clikgate.messages.internal.layout.PlacedBlock
import com.clikgate.messages.internal.layout.ResolvedStyle
import com.clikgate.messages.internal.layout.Space
import com.clikgate.messages.internal.layout.TextBreaker
import com.clikgate.messages.internal.layout.TextInfo
import com.clikgate.messages.internal.layout.TextRules
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.runtime.MessagePipeline
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.SkipReason

/**
 * Text as laid out: its lines, their widths, the size and weight it is drawn at, each line's height (units), and
 * which lines are set from the right (their paragraph's direction; none for a countdown's digits).
 */
internal class Words(
    @JvmField val lines: List<String>,
    @JvmField val widths: DoubleArray,
    @JvmField val size: Double,
    @JvmField val weight: Int,
    @JvmField val lineH: Double,
    @JvmField val rtl: BooleanArray? = null,
)

/** A countdown's or a progress bar's own numbers. */
internal class Gauge(@JvmField val caption: Words?, @JvmField val done: Int, @JvmField val total: Int, @JvmField val digits: Words?)

/**
 * The block components: one implementation for every block type, following the design-frame rules of the
 * dashboard's own preview (sizes, wrapping, shrinking, captions), so a message has the same boxes
 * and lines on every platform. Views are [BlockView]s, the guarded shape view.
 */
internal object Blocks : BlockComponent {
    const val EPS = 0.01
    const val CAPTION = 13.0
    const val CAPTION_LH = 1.4
    const val COUNTDOWN_GAP = 4.0
    const val PROGRESS_GAP = 6.0
    const val PROGRESS_BAR = 8.0
    private val SPACERS = doubleArrayOf(8.0, 16.0, 24.0)

    /** Registers this component for every block type that has none yet. */
    fun registerInto(into: BlockComponents) {
        for (kind in BlockKind.values()) if (into.of(kind) == null) into.register(kind, this)
    }

    override fun visible(block: Block, ctx: MeasureContext): Boolean =
        block.kind != BlockKind.COUNTDOWN || !(block.hideAtEnd && block.toMs <= ctx.env.clockMs)

    /** L30 */
    private fun own(style: ResolvedStyle, max: Double): Double = if (style.width.isNaN()) max else minOf(style.width, max)

    private fun or(value: Double, other: Double): Double = if (value.isNaN()) other else value

    /** L35 to L37: an image's, icon's or divider's own `width` or `height` of 0 counts as not set. */
    private fun nonZero(value: Double, other: Double): Double = if (value.isNaN() || value == 0.0) other else value

    private fun words(text: String, width: Double, size: Double, weight: Int, lh: Double, spacing: Double, ctx: MeasureContext): Words {
        val meter = Fonts.Meter(weight, size, spacing)
        val laid = TextBreaker.breakLines(text, width, ctx.deadline) { meter.width(it) }
        return Words(laid.lines, laid.widths, size, weight, size * lh, laid.rtl)
    }

    /** L33: a label's one-line width: its widest paragraph, each without break spaces at either end. */
    private fun natural(text: String, weight: Int, size: Double, spacing: Double): Double {
        val meter = Fonts.Meter(weight, size, spacing)
        var widest = 0.0
        for (p in text.split('\n')) widest = maxOf(widest, meter.width(TextRules.trim(p)))
        return widest
    }

    private fun info(w: Words): TextInfo {
        var widest = 0.0
        for (x in w.widths) if (x > widest) widest = x
        return TextInfo(w.lines.size, widest, w.size, w.weight, false)
    }

    /** L39: the caption of a countdown or a progress bar, at 13 units times the text scale, line height 1.4. */
    private fun caption(block: Block, width: Double, ctx: MeasureContext): Words? {
        val id = block.labelId ?: return null
        val cap = words(ctx.texts[id].orEmpty(), width, CAPTION * ctx.textScale, Fonts.picked(400), CAPTION_LH, 0.0, ctx)
        // L9: a caption has at most 200 lines too
        if (cap.lines.size > LayoutEngine.MAX_LINES) throw Refused(SkipReason.TOO_MANY_LINES)
        return cap
    }

    override fun measure(block: Block, style: ResolvedStyle, space: Space, ctx: MeasureContext): Measured {
        val maxW = space.maxWidth
        val fixedW = space.fixedWidth
        val kind = block.kind
        val textual = kind == BlockKind.HEADING || kind == BlockKind.TEXT || kind == BlockKind.BADGE || kind == BlockKind.BUTTON
        val fixedH = if (space.fixedHeight.isNaN() && textual) style.height else space.fixedHeight
        val least = or(fixedH, 0.0)
        when (kind) {
            // L31: headings and text; L32: shrunk to fit a fixed height
            BlockKind.HEADING, BlockKind.TEXT -> {
                val width = or(fixedW, own(style, maxW))
                val inner = maxOf(0.0, width - style.padLeft - style.padRight)
                val room = fixedH - style.padTop - style.padBottom
                val text = ctx.texts[block.textId].orEmpty()
                val weight = Fonts.picked(style.fontWeight)
                val base = style.fontSize * ctx.textScale
                var w = words(text, inner, base, weight, style.lineHeight, style.letterSpacing, ctx)
                if (!room.isNaN() && ctx.shrinkText && w.lines.size * w.lineH > room + EPS) {
                    for (step in SHRINK) {
                        w = words(text, inner, base * step, weight, style.lineHeight, style.letterSpacing, ctx)
                        if (w.lines.size * w.lineH <= room + EPS) break
                    }
                }
                val h = maxOf(w.lines.size * w.lineH + style.padTop + style.padBottom, least)
                return Measured(width, h, w, info(w))
            }
            // L33: badges and buttons; L34: shrunk to fit their width on one line
            BlockKind.BADGE, BlockKind.BUTTON -> {
                val text = ctx.texts[block.textId].orEmpty()
                val weight = Fonts.picked(style.fontWeight)
                val base = style.fontSize * ctx.textScale
                val given = if (!fixedW.isNaN()) fixedW else if (!style.width.isNaN()) minOf(style.width, maxW) else Double.NaN
                val room = maxOf(0.0, or(given, maxW) - style.padLeft - style.padRight)
                var size = base
                var natural = natural(text, weight, size, style.letterSpacing)
                if (natural > room + EPS && ctx.shrinkText) {
                    var factor = SHRINK[SHRINK.size - 1]
                    for (step in SHRINK) {
                        if (natural(text, weight, base * step, style.letterSpacing) <= room + EPS) {
                            factor = step
                            break
                        }
                    }
                    size = base * factor
                    natural = natural(text, weight, size, style.letterSpacing)
                }
                val w = words(text, room, size, weight, style.lineHeight, style.letterSpacing, ctx)
                val width = when {
                    !given.isNaN() -> given
                    w.lines.size <= 1 -> minOf(maxW, natural + style.padLeft + style.padRight)
                    else -> maxW
                }
                val h = maxOf(w.lines.size * w.lineH + style.padTop + style.padBottom, style.minHeight, least)
                return Measured(width, h, w, info(w))
            }
            // L35
            BlockKind.IMAGE -> {
                val width = or(fixedW, own(style, maxW))
                val src = ctx.images[block.assetId]
                var aspect = block.aspect
                // L35: a picture's own shape is clamped to 0.1 to 10
                if (aspect.isNaN() || aspect <= 0.0) aspect = if (src != null && src.height > 0f) (src.width.toDouble() / src.height).coerceIn(0.1, 10.0) else 16.0 / 9.0
                return Measured(width, or(fixedH, nonZero(style.height, width / aspect)))
            }
            // L36
            BlockKind.ICON -> {
                val w = or(fixedW, minOf(nonZero(style.width, style.iconSize), maxW))
                return Measured(w, or(fixedH, nonZero(style.height, style.iconSize)))
            }
            // L37
            BlockKind.DIVIDER -> {
                if (space.parent == Direction.HORIZONTAL) return Measured(minOf(nonZero(style.width, 1.0), maxW), 0.0)
                return Measured(or(fixedW, own(style, maxW)), or(fixedH, nonZero(style.height, 1.0)))
            }
            // L38
            BlockKind.SPACER -> {
                val size = SPACERS[block.size.coerceIn(0, 2)]
                if (space.parent == Direction.HORIZONTAL) return Measured(minOf(size, maxW), 0.0)
                return Measured(or(fixedW, maxW), or(fixedH, size))
            }
            // L40
            BlockKind.COUNTDOWN -> {
                val width = or(fixedW, own(style, maxW))
                val cap = caption(block, width, ctx)
                val size = style.fontSize * ctx.textScale
                val digits = Words(listOf(countdown(block.toMs, ctx.env.clockMs)), DoubleArray(1), size, Fonts.picked(style.fontWeight), size * style.lineHeight)
                val h = (cap?.let { it.lines.size * it.lineH + COUNTDOWN_GAP } ?: 0.0) + digits.lineH
                return Measured(width, maxOf(h, least), Gauge(cap, 0, 0, digits), TextInfo(1, 0.0, size, digits.weight, false))
            }
            // L41
            BlockKind.PROGRESS_BAR -> {
                val width = or(fixedW, own(style, maxW))
                val cap = caption(block, width, ctx)
                val done = block.goalKeys.count { it in ctx.env.goalsDone }
                val h = (cap?.let { it.lines.size * it.lineH + PROGRESS_GAP } ?: 0.0) + PROGRESS_BAR
                return Measured(width, maxOf(h, least), Gauge(cap, done, block.goalKeys.size, null))
            }
            // Containers are laid out by the engine; this draws their decoration only
            BlockKind.CONTAINER -> return Measured(0.0, 0.0)
        }
    }

    /** `1d 02:03:04`: days, then hours, minutes and seconds left (zero once it has ended). */
    fun countdown(toMs: Long, nowMs: Long): String {
        var left = maxOf(0L, (toMs - nowMs) / 1000L)
        val d = left / 86_400
        left %= 86_400
        val h = left / 3_600
        left %= 3_600
        return d.toString() + "d " + two(h) + ":" + two(left / 60) + ":" + two(left % 60)
    }

    private fun two(n: Long): String = if (n < 10) "0$n" else n.toString()

    override fun prepare(placed: PlacedBlock, frame: FramePlan): Pair<String, Bitmap>? {
        // Only where the canvas a phone draws on leaves the shadows of shapes out
        if (placed.style.shadowColor == 0 || !Shadows.needed(BlockView.sdk)) return null
        return Shadows.picture(placed.style, placed.widthPx.toFloat(), placed.heightPx.toFloat(), frame.pxPerUnit.toFloat())?.let { Shadows.KEY to it }
    }

    override fun createView(context: Context, placed: PlacedBlock, ctx: MountContext): View? {
        val block = placed.block
        val s = placed.style
        val root = block.id == ctx.frame.rootId
        when (block.kind) {
            BlockKind.SPACER -> return null
            BlockKind.CONTAINER -> {
                val decorated = s.background != 0 || s.gradientStops != null || s.backgroundImage != null ||
                    (s.borderWidth > 0f && s.borderColor != 0) || s.shadowColor != 0
                if (!decorated && !(root && ctx.frame.tapAction != null)) return null
            }
            else -> Unit
        }
        val view = BlockView(context, placed, ctx)
        view.contentDescription = said(block, ctx)
        // A message that opens with a tap anywhere on it is one control for a screen reader: its words are the
        // label of the whole surface, read as a button. Its own buttons stay controls of their own
        val tappable = ctx.frame.tapAction != null
        when {
            block.kind == BlockKind.ICON || block.kind == BlockKind.DIVIDER || block.kind == BlockKind.CONTAINER ||
                (tappable && block.kind != BlockKind.BUTTON) -> view.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            block.kind == BlockKind.HEADING -> view.markHeading()
        }
        val action = if (block.kind == BlockKind.BUTTON) ctx.frame.actions[block.id] else if (root) ctx.frame.tapAction else null
        if (action != null) {
            val source = if (block.kind == BlockKind.BUTTON) placed else null
            view.setOnClickListener { ctx.onAction(action, source) }
            // A keyboard or a switch reaches it on every Android version (before 8, a clickable view isn't focusable)
            view.isFocusable = true
            view.importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_YES
            if (root && tappable) view.contentDescription = whole(ctx, context, null)
        }
        return view
    }

    /** What a screen reader reads for [block]: its words, an image's description, a countdown's or a bar's label. */
    private fun said(block: Block, ctx: MountContext): String? = when (block.kind) {
        BlockKind.IMAGE -> ctx.texts[block.altId]
        BlockKind.HEADING, BlockKind.TEXT, BlockKind.BADGE, BlockKind.BUTTON -> ctx.texts[block.textId]
        BlockKind.COUNTDOWN, BlockKind.PROGRESS_BAR -> block.labelId?.let { ctx.texts[it] }
        else -> null
    }

    /**
     * What a screen reader hears for [placed] at [nowMs]: its words, and for a countdown the time left, for a
     * progress bar the goals reached ("2 of 5"). Worked out when it is read, never announced by itself.
     */
    fun spoken(placed: PlacedBlock, ctx: MountContext, context: Context, nowMs: Long): String? {
        val said = said(placed.block, ctx)?.trim()
        val more = when (placed.block.kind) {
            BlockKind.COUNTDOWN -> timeLeft(context, placed.block.toMs - nowMs)
            BlockKind.PROGRESS_BAR -> (placed.payload as? Gauge)?.let {
                context.getString(R.string.clikgate_msg_goal_progress, it.done.toString(), it.total.toString())
            }
            else -> null
        } ?: return said
        return if (said.isNullOrEmpty()) more else "$said, $more"
    }

    /**
     * A message that opens with a tap anywhere on it: everything it says but its buttons, as one label. With
     * [nowMs], as a screen reader hears it then (a countdown's time left, a bar's value). Without, its words
     * alone: the label the view itself keeps, with no time in it that would go stale.
     */
    fun whole(ctx: MountContext, context: Context, nowMs: Long?): String? = ctx.frame.tapLabel?.let { ctx.texts[it] }?.trim()?.ifEmpty { null } ?: ctx.frame.blocks.mapNotNull { p ->
        (if (nowMs == null) said(p.block, ctx)?.trim() else spoken(p, ctx, context, nowMs))
            ?.takeIf { it.isNotEmpty() && p.block.kind != BlockKind.BUTTON }
    }.joinToString(", ").ifEmpty { null }

    private val TIME_UNITS = longArrayOf(86_400, 3_600, 60, 1)

    /**
     * [leftMs] to go, as a screen reader hears it in the add-on's language: "2 hours, 13 minutes, 44 seconds left",
     * or "2:13:44" where the language has no unit words in the add-on's strings (and when nothing is left).
     */
    fun timeLeft(context: Context, leftMs: Long): String {
        var s = maxOf(0L, leftMs / 1000)
        val res = context.resources
        // One, then more, of each unit: day, hour, minute, second; "#" is the number
        val units = res.getString(R.string.clikgate_msg_time_units).split('|')
        val words = StringBuilder()
        if (units.size < 8 || s == 0L) {
            words.append(s / 3_600).append(':').append(two(s / 60 % 60)).append(':').append(two(s % 60))
        } else {
            for (i in 0 until 4) {
                val n = s / TIME_UNITS[i]
                s %= TIME_UNITS[i]
                if (n == 0L) continue
                if (words.isNotEmpty()) words.append(", ")
                words.append(units[i * 2 + if (n == 1L) 0 else 1].replace("#", n.toString()))
            }
        }
        return res.getString(R.string.clikgate_msg_time_left, words)
    }

    /** L32, L34: the shrink steps, 0.99 down to 0.85. */
    private val SHRINK = DoubleArray(15) { (99 - it) / 100.0 }

    /** L18 (see [Styles]), L43, L44: where the lines of [placed] sit across its box; L62: mirrored for right-to-left. */
    fun textAlign(placed: PlacedBlock, rtl: Boolean): Align {
        val a = placed.style.textAlign ?: Align.START
        return if (!rtl || a == Align.CENTER) a else if (a == Align.START) Align.END else Align.START
    }

    /** The image fill's bitmap key. */
    fun backgroundKey(id: String): String = id + MessagePipeline.BACKGROUND
}
