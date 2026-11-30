package com.clikgate.messages.internal.theme

import com.clikgate.messages.internal.layout.Align
import com.clikgate.messages.internal.layout.Block
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.DesignMode
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.layout.ResolvedStyle
import com.clikgate.messages.internal.layout.StyleResolver
import java.util.WeakHashMap

/**
 * The app's palette for "Match my app" (NB.3): its colours on top of a neutral default, light and dark, its corner
 * radius and its light, dark or system appearance. Tokens: primary, secondary, surface, text, accent, on_primary,
 * muted.
 */
internal class AppTheme {
    @JvmField val light = intArrayOf(0xFF2563EB.toInt(), 0xFF0F766E.toInt(), -1, 0xFF111827.toInt(), 0xFFF59E0B.toInt(), -1, 0xFF6B7280.toInt())
    @JvmField val dark = intArrayOf(
        0xFF60A5FA.toInt(), 0xFF2DD4BF.toInt(), 0xFF1F2937.toInt(), 0xFFF9FAFB.toInt(), 0xFFFBBF24.toInt(), 0xFF0B1220.toInt(), 0xFF9CA3AF.toInt(),
    )
    @JvmField var corner = 12f
    /** 0 light, 1 dark, 2 the phone's setting. */
    @JvmField var appearance = 2

    /** The app's [colors] (and [darkColors]) by token. The brand colours stay in dark mode unless given there. */
    fun set(colors: Map<String, Int>, darkColors: Map<String, Int>) {
        for ((token, argb) in colors) {
            val i = TOKENS.indexOf(token)
            if (i < 0) continue
            light[i] = argb
            if (i == 0 || i == 1 || i == 4) dark[i] = argb
        }
        for ((token, argb) in darkColors) TOKENS.indexOf(token).let { if (it >= 0) dark[it] = argb }
    }

    fun color(token: String?, isDark: Boolean): Int {
        val i = TOKENS.indexOf(token)
        val palette = if (isDark) dark else light
        return palette[if (i < 0) 3 else i]
    }

    companion object {
        @JvmField val TOKENS = arrayOf("primary", "secondary", "surface", "text", "accent", "on_primary", "muted")
    }
}

/**
 * Every block's style, by design mode, exactly as the preview service's reference renderer decides it:
 * - **Match my app:** sizes from small, medium and large, weights from emphasis, colours from the app's theme
 *   tokens, corners from its radius;
 * - **Custom design and Image banners:** the design's exact values over the published defaults.
 * Text lines up by its own alignment, else its container's.
 */
internal class Styles(private val theme: () -> AppTheme) : StyleResolver {
    private val parents = WeakHashMap<Block, Align>()

    override fun resolve(block: Block, mode: DesignMode, root: Boolean, env: RenderEnvironment): ResolvedStyle {
        val s = if (mode == DesignMode.MATCH_APP) match(block, root, env.dark) else custom(block)
        if (s.shadowColor != 0) (env.goalsDone as? RenderExtras)?.spreads?.get(block.id)?.let { spread -> synchronized(SPREADS) { SPREADS[s] = spread } }
        val raw = block.style
        val label = block.kind == BlockKind.BUTTON || block.kind == BlockKind.BADGE
        val parent = synchronized(parents) { parents[block] }
        s.textAlign = raw.textAlign ?: if (label) Align.CENTER else raw.align ?: parent ?: Align.START
        if (block.kind == BlockKind.CONTAINER) {
            val a = s.align
            synchronized(parents) { for (c in block.children) if (a == null) parents.remove(c) else parents[c] = a }
        }
        return s
    }

    private fun custom(block: Block): ResolvedStyle {
        val s = ResolvedStyle()
        val raw = block.style
        when (block.kind) {
            BlockKind.HEADING -> text(s, 22f, 700, 1.25f, INK)
            BlockKind.TEXT -> text(s, 15f, 400, 1.4f, INK)
            BlockKind.BADGE -> {
                text(s, 12f, 600, 1.25f, INK)
                s.background = 0xFFF0F0F0.toInt()
                pad(s, 4f, 8f)
                s.pill = true
            }
            BlockKind.BUTTON -> {
                text(s, 15f, 600, 1.25f, 0)
                pad(s, 12f, 20f)
                s.minHeight = 44f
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
                        pad(s, 12f, 8f)
                    }
                }
            }
            BlockKind.ICON -> {
                s.color = INK
                if (raw.size >= 0) s.iconSize = ICONS[raw.size]
            }
            BlockKind.DIVIDER -> s.background = FAINT
            BlockKind.COUNTDOWN -> text(s, 28f, 700, 1.2f, INK)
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
            s.shadowColor = h.color?.argb ?: 0x40000000
        }
        s.align = raw.align
        s.position = raw.position
        return s
    }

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
                s.spacing = floatArrayOf(6f, 8f, 12f)[size]
                if (root) {
                    val p = floatArrayOf(12f, 16f, 20f)[size]
                    s.padTop = p
                    s.padRight = p
                    s.padBottom = p
                    s.padLeft = p
                }
                s.background = fill(if (root) "surface" else null)
            }
            BlockKind.HEADING, BlockKind.TEXT -> {
                val heading = block.kind == BlockKind.HEADING
                s.fontSize = (if (heading) floatArrayOf(17f, 20f, 24f) else floatArrayOf(13f, 15f, 17f))[size]
                s.fontWeight = (if (emphasis == 2) 700 else if (heading) 600 else 400) - (if (emphasis == 0) 100 else 0)
                s.lineHeight = if (heading) 1.25f else 1.4f
                s.color = c(token ?: if (emphasis == 0) "muted" else "text")
            }
            BlockKind.BADGE -> {
                text(s, floatArrayOf(11f, 12f, 13f)[size], 600, 1.25f, c(token ?: "on_primary"))
                pad(s, 4f, 8f)
                s.pill = true
                s.background = fill("accent")
            }
            BlockKind.BUTTON -> {
                text(s, floatArrayOf(13f, 15f, 17f)[size], 600, 1.25f, 0)
                s.minHeight = floatArrayOf(36f, 44f, 52f)[size]
                pad(s, 8f, if (block.variant == 2) 8f else 20f)
                when (block.variant) {
                    0 -> {
                        s.background = fill("primary")
                        s.color = c(token ?: "on_primary")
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
            BlockKind.COUNTDOWN -> text(s, 28f, 700, 1.2f, c(token ?: "text"))
            BlockKind.PROGRESS_BAR -> {
                s.color = c(token ?: "primary")
                s.track = c("muted")
            }
            else -> Unit
        }
        return s
    }

    private fun text(s: ResolvedStyle, size: Float, weight: Int, lh: Float, color: Int) {
        s.fontSize = size
        s.fontWeight = weight
        s.lineHeight = lh
        s.color = color
    }

    private fun pad(s: ResolvedStyle, v: Float, h: Float) {
        s.padTop = v
        s.padBottom = v
        s.padLeft = h
        s.padRight = h
    }

    companion object {
        private val SPREADS = WeakHashMap<ResolvedStyle, Float>()

        /** A shadow's spread (design units; 0 for none): the shape grows by it on every side before the blur. */
        fun spread(style: ResolvedStyle): Float = synchronized(SPREADS) { SPREADS[style] } ?: 0f

        private const val INK = 0xFF1A1A1A.toInt()
        private const val FAINT = 0xFFE0E0E0.toInt()
        private const val WHITE = -1
        private val ICONS = floatArrayOf(16f, 24f, 32f)
    }
}

/**
 * What a render needs beyond the layout engine's environment, carried in place of its set of goals reached (it is
 * that set too): each block's shadow spread, by block id, read from the layout.
 */
internal class RenderExtras(goals: Set<String>, @JvmField val spreads: Map<String, Float>) : Set<String> by goals {
    companion object {
        /** The goals reached, and the spread of every shadow in [content] (any frame, light or dark). */
        fun of(content: org.json.JSONObject, goals: Set<String>): RenderExtras {
            val out = HashMap<String, Float>()
            fun walk(o: Any?) {
                when (o) {
                    is org.json.JSONObject -> {
                        val spread = o.optJSONObject("style")?.optJSONObject("shadow")?.opt("spread")
                        if (spread is Number && o.opt("id") is String) out[o.getString("id")] = spread.toFloat().coerceIn(-50f, 50f)
                        for (k in o.keys()) walk(o.opt(k))
                    }
                    is org.json.JSONArray -> for (i in 0 until o.length()) walk(o.opt(i))
                }
            }
            walk(content)
            return RenderExtras(goals, out)
        }
    }
}
