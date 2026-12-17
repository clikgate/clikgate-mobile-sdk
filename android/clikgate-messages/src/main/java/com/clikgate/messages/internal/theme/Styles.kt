package com.clikgate.messages.internal.theme

import com.clikgate.messages.internal.layout.Align
import com.clikgate.messages.internal.layout.Block
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.DesignMode
import com.clikgate.messages.internal.layout.Direction
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.layout.ResolvedStyle
import com.clikgate.messages.internal.layout.StyleResolver
import java.util.WeakHashMap
import kotlin.math.pow

/**
 * The app's palette for "Match my app": its colours on top of a neutral default, light and dark, its corner radius
 * and its light, dark or system appearance. Tokens: primary, secondary, surface, text, accent, on_primary,
 * muted.
 */
internal class AppTheme {
    @JvmField val light = intArrayOf(0xFF2563EB.toInt(), 0xFF0F766E.toInt(), -1, 0xFF111827.toInt(), 0xFFF59E0B.toInt(), -1, 0xFF6B7280.toInt())
    @JvmField val dark = intArrayOf(
        0xFF60A5FA.toInt(), 0xFF2DD4BF.toInt(), 0xFF1F2937.toInt(), 0xFFF9FAFB.toInt(), 0xFFFBBF24.toInt(), DARK_ON_PRIMARY, 0xFF9CA3AF.toInt(),
    )
    @JvmField var corner = 12f
    /** 0 light, 1 dark, 2 the phone's setting. */
    @JvmField var appearance = 2
    /** The app gave an on_primary for dark mode: it is used as given ([textOn]). */
    @JvmField var darkOnPrimary = false

    /**
     * The app's [colors] (and [darkColors]) by token. The brand colours stay in dark mode unless given there, and a
     * primary that serves dark mode takes the text on it along: the dark default on_primary is made for the dark
     * default primary, and on a brand colour it can be unreadable (3.6:1 on a brand green).
     */
    fun set(colors: Map<String, Int>, darkColors: Map<String, Int>) {
        dark[5] = DARK_ON_PRIMARY
        for ((token, argb) in colors) {
            val i = TOKENS.indexOf(token)
            if (i < 0) continue
            light[i] = argb
            if (i == 0 || i == 1 || i == 4) dark[i] = argb
        }
        for ((token, argb) in darkColors) TOKENS.indexOf(token).let { if (it >= 0) dark[it] = argb }
        darkOnPrimary = "on_primary" in darkColors
        if ("primary" in colors && "primary" !in darkColors && !darkOnPrimary) dark[5] = light[5]
    }

    /**
     * The text on a button or a badge filled with [fill]: the on_primary. In dark mode, unless the app gave one for
     * dark, it is decided by what it sits on (a badge is on the accent, not the primary; a primary may have a dark
     * version of its own): of the app's on_primary and the dark default, the one that reads better there.
     */
    fun textOn(fill: Int, isDark: Boolean): Int {
        val own = light[5]
        if (!isDark || darkOnPrimary) return if (isDark) dark[5] else own
        // By the contrast ratio of two opaque colours, as WCAG 2 has it: with a for the app's colour, 0.0561 for the
        // dark default and on for what they sit on, the lighter of the two reads at least as well as the darker
        // exactly when on * on <= a * 0.0561
        val on = glow(fill)
        val a = glow(own)
        return if ((on * on <= a * 0.0561) == (a >= 0.0561)) own else DARK_ON_PRIMARY
    }

    /** A colour's relative luminance, and the 0.05 a contrast ratio adds to it. */
    private fun glow(argb: Int): Double = 0.2126 * part(argb shr 16) + 0.7152 * part(argb shr 8) + 0.0722 * part(argb) + 0.05

    private fun part(value: Int): Double {
        val x = (value and 0xFF) / 255.0
        return if (x <= 0.04045) x / 12.92 else ((x + 0.055) / 1.055).pow(2.4)
    }

    fun color(token: String?, isDark: Boolean): Int {
        val i = TOKENS.indexOf(token)
        val palette = if (isDark) dark else light
        return palette[if (i < 0) 3 else i]
    }

    companion object {
        @JvmField val TOKENS = arrayOf("primary", "secondary", "surface", "text", "accent", "on_primary", "muted")
        /** The neutral dark on_primary, made for the neutral dark primary. */
        private const val DARK_ON_PRIMARY = 0xFF0B1220.toInt()
    }
}

/**
 * Every block's style, by design mode, exactly as the dashboard's own preview decides it:
 * - **Match my app:** sizes from small, medium and large, weights from emphasis, colours from the app's theme
 *   tokens, corners from its radius;
 * - **Custom design and Image banners:** the design's exact values over the published defaults.
 * Text lines up by its own alignment, else its container's.
 */
internal class Styles(private val theme: () -> AppTheme) : StyleResolver {
    /** L79: the theme's surface colour, drawn around a pop-up's frame that has no colour of its own. */
    fun surface(dark: Boolean): Int = theme().color("surface", dark)

    /** A child's container: its align, or [IN_ROW] for a child of a horizontal container. */
    private val parents = WeakHashMap<Block, Any>()

    override fun resolve(block: Block, mode: DesignMode, root: Boolean, env: RenderEnvironment): ResolvedStyle {
        val s = if (mode == DesignMode.MATCH_APP) match(block, root, env.dark) else custom(block)
        val raw = block.style
        val parent = synchronized(parents) { parents[block] }
        // L18: its own text_align; a badge's or button's centred; its own align, then its container's (neither in a
        // row, where align is the vertical alignment); else start
        val label = block.kind == BlockKind.BUTTON || block.kind == BlockKind.BADGE
        s.textAlign = raw.textAlign ?: if (label) Align.CENTER else if (parent === IN_ROW) Align.START else raw.align ?: parent as? Align ?: Align.START
        s.justify = raw.justify
        if (block.kind == BlockKind.CONTAINER) {
            val a: Any? = if (block.direction == Direction.HORIZONTAL) IN_ROW else s.align
            synchronized(parents) { for (c in block.children) if (a == null) parents.remove(c) else parents[c] = a }
        }
        return s
    }

    /** L11: Custom design defaults; L12: button variants; L13: the design's own values over them. */
    private fun custom(block: Block): ResolvedStyle {
        val s = ResolvedStyle()
        val raw = block.style
        when (block.kind) {
            BlockKind.HEADING -> text(s, 22.0, 700, 1.25, INK)
            BlockKind.TEXT -> text(s, 15.0, 400, 1.4, INK)
            BlockKind.BADGE -> {
                text(s, 12.0, 600, 1.25, INK)
                s.background = 0xFFF0F0F0.toInt()
                pad(s, 4.0, 8.0)
                s.pill = true
            }
            BlockKind.BUTTON -> {
                text(s, 15.0, 600, 1.25, 0)
                pad(s, 12.0, 20.0)
                s.minHeight = 44.0
                s.cornerRadius = 12f
                when (block.variant) {
                    0 -> {
                        s.background = INK
                        s.color = WHITE
                    }
                    1 -> {
                        s.borderWidth = 1f
                        s.borderColor = INK
                        s.color = INK
                    }
                    else -> {
                        s.color = INK
                        pad(s, 12.0, 8.0)
                    }
                }
            }
            BlockKind.ICON -> {
                s.color = INK
                if (raw.size >= 0) s.iconSize = ICONS[raw.size]
            }
            BlockKind.DIVIDER -> s.background = FAINT
            BlockKind.COUNTDOWN -> text(s, 28.0, 700, 1.2, INK)
            BlockKind.PROGRESS_BAR -> {
                s.color = INK
                s.track = FAINT
            }
            else -> Unit
        }
        when (raw.corner) {
            2 -> s.pill = true
            0, 1 -> {
                s.cornerRadius = if (raw.corner == 0) 0f else 12f
                s.pill = false
            }
        }
        raw.color?.let { s.color = it.argb }
        raw.background?.let { f ->
            when {
                f.gradientStops != null -> {
                    s.gradientStops = f.gradientStops
                    s.gradientAngle = f.gradientAngle
                }
                f.imageAssetId != null -> s.backgroundImage = f.imageAssetId
                else -> s.background = f.color?.argb ?: 0
            }
        }
        if (!raw.fontSize.isNaN()) s.fontSize = raw.fontSize
        if (raw.fontWeight != 0) s.fontWeight = raw.fontWeight
        if (!raw.lineHeight.isNaN()) s.lineHeight = raw.lineHeight
        if (!raw.letterSpacing.isNaN()) s.letterSpacing = raw.letterSpacing
        if (!raw.spacing.isNaN()) s.spacing = raw.spacing
        if (!raw.opacity.isNaN()) s.opacity = raw.opacity
        if (!raw.cornerRadius.isNaN()) {
            s.cornerRadius = raw.cornerRadius
            s.pill = false
        }
        s.width = raw.width
        s.height = raw.height
        raw.padding?.let { p ->
            s.padTop = p[0]
            s.padRight = p[1]
            s.padBottom = p[2]
            s.padLeft = p[3]
        }
        raw.border?.let { b ->
            s.borderWidth = b.width
            s.borderColor = b.color?.argb ?: 0
        }
        raw.shadow?.let { h ->
            s.shadowX = h.x
            s.shadowY = h.y
            s.shadowBlur = h.blur
            s.shadowSpread = h.spread
            s.shadowColor = h.color?.argb ?: 0x40000000
        }
        s.align = raw.align
        s.position = raw.position
        return s
    }

    /** L14: Match my app: sizes from small, medium and large, colours from the app's theme. */
    private fun match(block: Block, root: Boolean, dark: Boolean): ResolvedStyle {
        val t = theme()
        val s = ResolvedStyle()
        val raw = block.style
        val size = if (raw.size in 0..2) raw.size else 1
        val emphasis = if (raw.emphasis in 0..2) raw.emphasis else 1
        val corner = if (raw.corner >= 0) raw.corner else if (root || block.kind == BlockKind.BUTTON) 1 else 0
        s.cornerRadius = if (corner == 1) t.corner else 0f
        s.pill = corner == 2
        s.align = raw.align
        val token = raw.color?.token
        fun c(name: String?): Int = t.color(name, dark)
        fun fill(default: String?): Int {
            val name = raw.background?.color?.token ?: default ?: return 0
            return c(name)
        }
        when (block.kind) {
            BlockKind.CONTAINER -> {
                s.spacing = doubleArrayOf(6.0, 8.0, 12.0)[size]
                if (root) {
                    val p = doubleArrayOf(12.0, 16.0, 20.0)[size]
                    s.padTop = p
                    s.padRight = p
                    s.padBottom = p
                    s.padLeft = p
                }
                s.background = fill(if (root) "surface" else null)
            }
            BlockKind.HEADING, BlockKind.TEXT -> {
                val heading = block.kind == BlockKind.HEADING
                s.fontSize = (if (heading) doubleArrayOf(17.0, 20.0, 24.0) else doubleArrayOf(13.0, 15.0, 17.0))[size]
                s.fontWeight = (if (emphasis == 2) 700 else if (heading) 600 else 400) - (if (emphasis == 0) 100 else 0)
                s.lineHeight = if (heading) 1.25 else 1.4
                s.color = c(token ?: if (emphasis == 0) "muted" else "text")
            }
            BlockKind.BADGE -> {
                s.background = fill("accent")
                text(s, doubleArrayOf(11.0, 12.0, 13.0)[size], 600, 1.25, if (token != null) c(token) else t.textOn(s.background, dark))
                pad(s, 4.0, 8.0)
                s.pill = true
            }
            BlockKind.BUTTON -> {
                text(s, doubleArrayOf(13.0, 15.0, 17.0)[size], 600, 1.25, 0)
                s.minHeight = doubleArrayOf(36.0, 44.0, 52.0)[size]
                pad(s, 8.0, if (block.variant == 2) 8.0 else 20.0)
                when (block.variant) {
                    0 -> {
                        s.background = fill("primary")
                        s.color = if (token != null) c(token) else t.textOn(s.background, dark)
                    }
                    1 -> {
                        s.borderWidth = 1f
                        s.borderColor = c("primary")
                        s.color = c(token ?: "primary")
                    }
                    else -> s.color = c(token ?: "primary")
                }
            }
            BlockKind.ICON -> {
                s.iconSize = ICONS[size]
                s.color = c(token ?: "accent")
            }
            BlockKind.DIVIDER -> s.background = c("muted")
            BlockKind.COUNTDOWN -> text(s, 28.0, 700, 1.2, c(token ?: "text"))
            BlockKind.PROGRESS_BAR -> {
                s.color = c(token ?: "primary")
                s.track = c("muted")
            }
            else -> Unit
        }
        return s
    }

    private fun text(s: ResolvedStyle, size: Double, weight: Int, lh: Double, color: Int) {
        s.fontSize = size
        s.fontWeight = weight
        s.lineHeight = lh
        s.color = color
    }

    private fun pad(s: ResolvedStyle, v: Double, h: Double) {
        s.padTop = v
        s.padBottom = v
        s.padLeft = h
        s.padRight = h
    }

    companion object {
        private const val INK = 0xFF1A1A1A.toInt()
        private const val FAINT = 0xFFE0E0E0.toInt()
        private const val WHITE = -1
        private val ICONS = doubleArrayOf(16.0, 24.0, 32.0)
        private val IN_ROW = Any()
    }
}
