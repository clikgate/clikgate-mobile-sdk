package com.clikgate.messages.internal.layout

import android.content.Context
import android.graphics.Bitmap
import android.view.View
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.MessageSession

/**
 * A block's style with every value decided (design units; colours as ARGB, 0 = none). The design modes fill it
 * in: "Match my app" from the app's theme, "Custom design" and "Image banner" from the exact values in the layout.
 * What lays the block out is a double (L64); what is only drawn (corners, borders, shadows, opacity) is a float.
 */
internal class ResolvedStyle {
    @JvmField var padTop = 0.0
    @JvmField var padRight = 0.0
    @JvmField var padBottom = 0.0
    @JvmField var padLeft = 0.0
    @JvmField var spacing = 0.0
    @JvmField var background = 0
    @JvmField var gradientAngle = 0f
    @JvmField var gradientStops: List<GradientStop>? = null
    @JvmField var backgroundImage: String? = null
    @JvmField var cornerRadius = 0f
    @JvmField var pill = false
    @JvmField var borderWidth = 0f
    @JvmField var borderColor = 0
    @JvmField var shadowX = 0f
    @JvmField var shadowY = 0f
    @JvmField var shadowBlur = 0f
    /** The shadow's shape grows by this on every side before the blur (below zero: shrinks), as in CSS. */
    @JvmField var shadowSpread = 0f
    @JvmField var shadowColor = 0
    @JvmField var opacity = 1f
    /** NaN: not set. */
    @JvmField var width = Double.NaN
    @JvmField var height = Double.NaN
    @JvmField var align: Align? = null
    @JvmField var textAlign: Align? = null
    @JvmField var color = 0
    @JvmField var fontSize = 15.0
    @JvmField var fontWeight = 400
    @JvmField var lineHeight = 1.4
    @JvmField var letterSpacing = 0.0
    @JvmField var position: Position? = null
    @JvmField var minHeight = 0.0
    @JvmField var iconSize = 24.0
    @JvmField var track = 0
    /** L24: start, center, end, between (0, 1, 2, 3). */
    @JvmField var justify = 0
}

/** Everything about where and how a message is drawn that isn't in its layout. */
internal class RenderEnvironment(
    /** The width the message gets, in pixels (a place's width, the dialog's width, the screen's). */
    @JvmField val availableWidthPx: Int,
    /** Pixels per dp. */
    @JvmField val density: Float,
    /** How much text grows with the phone's text size, for Custom design and Image banners ([textScale]). */
    @JvmField val textScaleFixed: Double,
    /** The same for "Match my app" ([matchTextScale]). */
    @JvmField val textScaleMatch: Double,
    @JvmField val rtl: Boolean,
    @JvmField val dark: Boolean,
    /** "Now" for countdowns and slide dates (milliseconds since 1970). */
    @JvmField val clockMs: Long,
    /** The goals this person has reached (progress blocks, slides hidden when a goal is reached). */
    @JvmField val goalsDone: Set<String>,
) {
    /** Pixels per dp as the decimal the phone gives (2.625, not the float nearest to it). */
    private val dp = decimal(density)

    /** Design units across the frame: 360 for Custom design and Image banners (L1), the width in dp for "Match my app". */
    fun frameWidth(mode: DesignMode): Double =
        if (mode.fixedFrame) Limits.FRAME_WIDTH else availableWidthPx / dp

    /**
     * L2, L77: pixels per frame unit: a design frame is scaled evenly to the width it gets, never past 540 dp for
     * Custom design (1.5 times) or 600 dp for an Image banner (a wider space centres it); a Match my app frame is one
     * dp a unit.
     */
    fun pxPerUnit(mode: DesignMode): Double = if (mode.fixedFrame) {
        val top = if (mode == DesignMode.IMAGE_BANNER) MAX_IMAGE_BANNER_WIDTH else MAX_DESIGN_WIDTH
        minOf(availableWidthPx.toDouble(), top * dp) / Limits.FRAME_WIDTH
    } else {
        dp
    }

    /** L2: device units (dp) per frame unit, `s`. */
    fun scale(mode: DesignMode): Double = pxPerUnit(mode) / dp

    /** L15: what every font size of a frame in [mode] is multiplied by. */
    fun textScale(mode: DesignMode): Double = if (mode.fixedFrame) textScaleFixed else textScaleMatch

    companion object {
        /**
         * L15: how much Custom design and Image banner text grows on this phone: the phone's text size setting
         * ([fontScale], from `Configuration.fontScale`, used as a plain factor), from 1.0 up to the organisation's
         * [cap] (clamped to 1.15 to 1.3), so the fixed frame keeps its design. Every font size is multiplied by it,
         * evenly; padding, spacing and positions are not. A setting or a cap that isn't a number counts as 1.0 and
         * 1.3.
         */
        fun textScale(fontScale: Float, cap: Float): Double {
            val limit = if (cap.isFinite()) decimal(cap).coerceIn(MIN_CAP, MAX_TEXT_SCALE) else MAX_TEXT_SCALE
            return if (!fontScale.isFinite() || fontScale <= 0f) 1.0 else decimal(fontScale).coerceIn(MIN_TEXT_SCALE, limit)
        }

        /** [textScale] for the screen [context] belongs to. */
        fun textScale(context: Context, cap: Float): Double = textScale(fontScale(context), cap)

        /**
         * L15: how much "Match my app" text grows: as much as the app's own text, whatever the organisation's cap,
         * from 1.0 up to [MAX_MATCH_TEXT_SCALE] (the largest text size Android offers).
         */
        fun matchTextScale(fontScale: Float): Double =
            if (!fontScale.isFinite() || fontScale <= 0f) 1.0 else decimal(fontScale).coerceIn(MIN_TEXT_SCALE, MAX_MATCH_TEXT_SCALE)

        /** [matchTextScale] for the screen [context] belongs to. */
        fun matchTextScale(context: Context): Double = matchTextScale(fontScale(context))

        /** The only place the phone's text size setting is read. */
        private fun fontScale(context: Context): Float = context.resources.configuration.fontScale

        /**
         * A setting the system keeps as a float (1.3, 2.625) as the decimal it stands for, so that layout in doubles
         * (L64) starts from 1.3 and not from 1.2999999523.
         */
        fun decimal(value: Float): Double = value.toString().toDouble()

        const val MAX_TEXT_SCALE = 1.3
        const val MIN_CAP = 1.15
        /** L76: the width an inline banner or card is laid out at in a place [placePx] wide: at most 600 dp. */
        fun column(format: MessageFormat, placePx: Int, density: Float): Int =
            if (format == MessageFormat.INLINE_BANNER || format == MessageFormat.INLINE_CARD) {
                minOf(placePx, Math.round(MAX_COLUMN_WIDTH * density).toInt())
            } else {
                placePx
            }

        /** L77: the widest a Custom design frame is drawn, in dp (1.5 times its 360 units). */
        const val MAX_DESIGN_WIDTH = 540.0
        /** L77: the widest an Image banner is drawn, in dp. */
        const val MAX_IMAGE_BANNER_WIDTH = 600.0
        /** L76: the widest an inline banner or card, a carousel slide, a full-screen message or a story part is, in dp. */
        const val MAX_COLUMN_WIDTH = 600.0
        const val MAX_MATCH_TEXT_SCALE = 2.0
        /** L15: a setting below 1.0 lays out at 1.0. */
        const val MIN_TEXT_SCALE = 1.0
    }

    /** The same environment for a message [widthPx] wide. */
    fun withWidth(widthPx: Int): RenderEnvironment = RenderEnvironment(
        widthPx, density, textScaleFixed, textScaleMatch, rtl, dark, clockMs, goalsDone,
    )
}

/**
 * Which of a font's weights draws a wanted weight: the same rule on every platform and in the dashboard's preview.
 * The exact weight when the font has it; above 500 the next heavier one, else the heaviest lighter one; below 400
 * the next lighter one, else the lightest heavier one; from 400 to 500 the closest (the heavier of two equally
 * close). Text is drawn with exactly that weight's font: the platform's own matching and made-up bold are not used.
 */
internal object FontWeights {
    /** [available] must not be empty. */
    fun pick(wanted: Int, available: IntArray): Int {
        var exact = false
        var heavier = Int.MAX_VALUE
        var lighter = Int.MIN_VALUE
        var closest = available[0]
        for (w in available) {
            if (w == wanted) exact = true
            if (w > wanted && w < heavier) heavier = w
            if (w < wanted && w > lighter) lighter = w
            val gap = Math.abs(w - wanted)
            val best = Math.abs(closest - wanted)
            if (gap < best || (gap == best && w > closest)) closest = w
        }
        return when {
            exact -> wanted
            wanted > 500 -> if (heavier != Int.MAX_VALUE) heavier else lighter
            wanted < 400 -> if (lighter != Int.MIN_VALUE) lighter else heavier
            else -> closest
        }
    }
}

/** Decides every block's style. One implementation per design mode (and the app's theme behind "Match my app"). */
internal interface StyleResolver {
    /** Work thread. [root] is the frame's root container. */
    fun resolve(block: Block, mode: DesignMode, root: Boolean, env: RenderEnvironment): ResolvedStyle
}

/** The space a block is measured in (design units). */
internal class Space(
    @JvmField val maxWidth: Double,
    /** The exact width the block must take, or NaN. */
    @JvmField val fixedWidth: Double,
    /** The exact height the block's box has (a minimum: content never overflows), or NaN. */
    @JvmField val fixedHeight: Double,
    /** The direction of the container the block sits in. */
    @JvmField val parent: Direction,
)

/**
 * How a text block was laid out, as drawn: in design units, after the text scale and any shrinking; [fontWeight]
 * is the weight of the font it is drawn with ([FontWeights.pick]). Reported to the dashboard's preview
 * and the setup check, and used for accessibility.
 */
internal class TextInfo(
    @JvmField val lines: Int,
    @JvmField val widestLine: Double,
    @JvmField val fontSize: Double,
    @JvmField val fontWeight: Int,
    @JvmField val truncated: Boolean,
)

/** A block's size in design units, with whatever its view needs later ([payload]: a text layout, digits). */
internal class Measured(
    @JvmField val width: Double,
    @JvmField val height: Double,
    @JvmField val payload: Any? = null,
    @JvmField val text: TextInfo? = null,
)

/** One image a frame shows: the stored file and its size (its pixels: only their ratio is used, L35). */
internal class ImageSource(@JvmField val file: java.io.File, @JvmField val sha256: String, @JvmField val width: Float, @JvmField val height: Float)

/** What measuring a block may use. Work thread. */
internal class MeasureContext(
    @JvmField val mode: DesignMode,
    @JvmField val env: RenderEnvironment,
    /** The words of every text id in the chosen language, placeholders already filled in. */
    @JvmField val texts: Map<String, String>,
    @JvmField val images: Map<String, ImageSource>,
    /** Long text in a fixed box shrinks to fit (down to 85%). */
    @JvmField val shrinkText: Boolean,
    @JvmField val deadline: Deadline,
) {
    /** Text sizes are multiplied by this; padding, spacing and positions are not. */
    val textScale: Double get() = env.textScale(mode)

    /** L88: the state the message's optional block is laid out in; null for a message without one. */
    @JvmField
    var state: String? = null
}

/** What building a block's view may use. Main thread. */
internal class MountContext(
    @JvmField val session: MessageSession,
    @JvmField val frame: FramePlan,
    @JvmField val env: RenderEnvironment,
    @JvmField val texts: Map<String, String>,
    /** Decoded images by block id (and by "<block id>$bg" for image fills). */
    @JvmField val bitmaps: Map<String, Bitmap>,
    /** Tapped: carries out a checked action. */
    @JvmField val onAction: (SafeAction, PlacedBlock?) -> Unit,
) {
    /** L40: told once when a countdown that hides at its end ends while it is shown: the message is laid out again. */
    @JvmField
    var onCountdownEnd: Runnable? = null

    /**
     * L95: in a story, holds the part's time (true) from the first touch of a question, and starts it again from
     * the beginning (false) once the thank-you is up. Null anywhere else.
     */
    @JvmField
    var onHold: ((Boolean) -> Unit)? = null
}

/**
 * Draws one block type. The ten block types (heading, text, image, button, badge, icon, divider, spacer,
 * countdown, progress) and the container's own decoration are each one of these.
 *
 * - [measure] runs on a work thread and must not touch views. It follows the design-frame rules, so every
 *   platform lays a block out the same.
 * - [createView] runs on the main thread, inside the guard and within a time slice. It returns one of the
 *   module's guarded view classes (never a plain platform view), already showing its content, or null when the
 *   block has nothing to draw.
 */
internal interface BlockComponent {
    /** False when the block isn't shown at all now (a countdown that has ended and hides). */
    fun visible(block: Block, ctx: MeasureContext): Boolean = true

    fun measure(block: Block, style: ResolvedStyle, space: Space, ctx: MeasureContext): Measured

    fun createView(context: Context, placed: PlacedBlock, ctx: MountContext): View?

    /**
     * A picture the block's view needs that takes time or memory to make (not one of the message's images: those
     * are decoded for it). Runs on a work thread while the message is prepared, for every placed block. Returns
     * the picture and what follows the block's id in its name among [MountContext.bitmaps], or null for none. The
     * picture is counted in the message's image memory and given back with it; when there is no room for it, the
     * view is built without it.
     */
    fun prepare(placed: PlacedBlock, frame: FramePlan): Pair<String, Bitmap>? = null
}

/** The components by block type. The container's entry draws its decoration only (the engine places children). */
internal class BlockComponents {
    private val byKind = arrayOfNulls<BlockComponent>(BlockKind.values().size)

    fun register(kind: BlockKind, component: BlockComponent) {
        byKind[kind.ordinal] = component
    }

    fun of(kind: BlockKind): BlockComponent? = byKind[kind.ordinal]

    /** The component of [block]: an add-on's own for one of its blocks. */
    fun of(block: Block): BlockComponent? = block.extra ?: byKind[block.kind.ordinal]

    /** Tests only. */
    fun clear() = byKind.fill(null)
}
