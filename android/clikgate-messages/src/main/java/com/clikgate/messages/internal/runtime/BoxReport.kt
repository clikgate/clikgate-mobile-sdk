package com.clikgate.messages.internal.runtime

import android.graphics.RectF
import android.view.View
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.FramePlan
import com.clikgate.messages.internal.layout.GradientStop
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.layout.PlacedBlock
import org.json.JSONArray
import org.json.JSONObject

/**
 * One block as it was drawn: its rectangle on screen after every transform (the design-frame scaling, the
 * right-to-left mirroring, where its surface sits), in device units (dp) from the top-left corner of the picture,
 * and the values it was drawn with. The screenshot tests compare these with the design, and the setup check
 * shows them to developers.
 */
internal class ReportedBox(
    @JvmField val id: String,
    @JvmField val type: String,
    @JvmField val x: Float,
    @JvmField val y: Float,
    @JvmField val w: Float,
    @JvmField val h: Float,
    private val placed: PlacedBlock?,
    /** Device units per design unit. */
    private val scale: Float,
) {
    /** The box as JSON, in the field names the dashboard's own preview uses. */
    fun json(): JSONObject {
        val o = JSONObject()
        o.put("id", id).put("type", type)
        o.put("x", round(x)).put("y", round(y)).put("w", round(w)).put("h", round(h))
        val p = placed ?: return o
        val s = p.style
        o.put("z", p.z)
        val stops = s.gradientStops
        when {
            stops != null -> {
                o.put("background", "gradient")
                o.put("gradient", JSONObject().put("type", "linear").put("angle", round(s.gradientAngle)).put("stops", stops(stops)))
            }
            s.backgroundImage != null -> o.put("background", "image")
            s.background != 0 -> o.put("background", hex(s.background))
        }
        if (s.shadowColor != 0) {
            o.put(
                "shadow",
                JSONObject().put("color", hex(s.shadowColor)).put("x", round(s.shadowX * scale)).put("y", round(s.shadowY * scale))
                    .put("blur", round(s.shadowBlur * scale)).put("spread", round(s.shadowSpread * scale)),
            )
        }
        if (s.borderWidth > 0f && s.borderColor != 0) {
            o.put("border_color", hex(s.borderColor)).put("border_width", round(s.borderWidth * scale))
        }
        val radius = if (s.pill) p.h.toFloat() / 2f else minOf(s.cornerRadius, p.w.toFloat() / 2f, p.h.toFloat() / 2f)
        o.put("corner_radius", round(maxOf(0f, radius) * scale))
        // The block's own opacity, not multiplied by its containers'
        o.put("opacity", round(s.opacity))
        val text = p.text
        if ((text != null || p.block.kind == BlockKind.ICON || p.block.kind == BlockKind.COUNTDOWN) && s.color != 0) {
            o.put("text_color", hex(s.color))
        }
        if (text != null) {
            o.put("font_size", round((text.fontSize * scale).toFloat())).put("font_weight", text.fontWeight)
            if (p.block.kind != BlockKind.COUNTDOWN) {
                o.put("lines", text.lines).put("text_width", round((text.widestLine * scale).toFloat()))
                if (text.truncated) o.put("truncated", true)
            }
        }
        return o
    }

    private fun stops(list: List<GradientStop>): JSONArray {
        val out = JSONArray()
        for (stop in list) out.put(JSONObject().put("color", hex(stop.argb)).put("offset", round(stop.at)))
        return out
    }

    private companion object {
        fun round(v: Float): Double = Math.round(v * 1000.0) / 1000.0

        /** `#RRGGBB`, or `#RRGGBBAA` when it isn't opaque. */
        fun hex(argb: Int): String {
            val alpha = argb ushr 24
            val rgb = String.format("#%06X", argb and 0xFFFFFF)
            return if (alpha == 0xFF) rgb else rgb + String.format("%02X", alpha)
        }
    }
}

/** Reads back what was drawn: every block of a frame, and the module's own controls around it. Main thread. */
internal object BoxReport {
    /**
     * The only ids a control around a message (not a block of it) may be reported with, and only for its own
     * kind of message: a pop-up's close button and handle, a carousel's indicator, arrows and the visible edges of
     * the next and the previous slide. Banners and cards have no controls of their own.
     */
    private val OVERLAY_CHROME: Set<String> = setOf("\$close", "\$handle")
    private val CAROUSEL_CHROME: Set<String> = setOf("\$indicator", "\$previous", "\$next", "\$peek", "\$peek_previous")

    /**
     * A control is at most this large (device units), a neighbouring slide's edge at most [PEEK_MAX_WIDTH] wide (the
     * widest side inset, 64, and a unit for rounding, L5).
     */
    const val CHROME_MAX_LONG_SIDE = 160f
    const val CHROME_MAX_SHORT_SIDE = 64f
    const val PEEK_MAX_WIDTH = 65f

    /** All controls together cover at most this share of the message (a neighbouring slide's edge isn't counted). */
    const val CHROME_MAX_SHARE = 0.25f

    fun chromeOf(format: MessageFormat): Set<String> = when (format) {
        MessageFormat.BOTTOM_SHEET, MessageFormat.DIALOG, MessageFormat.FULL_SCREEN -> OVERLAY_CHROME
        MessageFormat.INLINE_CAROUSEL -> CAROUSEL_CHROME
        else -> emptySet()
    }

    /**
     * Every block [surface] shows of [frame], in painting order. [root] is the view whose top-left corner is the
     * picture's (the screen's content, or a test's own root); [surface] must be inside it and laid out.
     * [density] is pixels per dp.
     */
    fun of(frame: FramePlan, surface: View, root: View, density: Float): List<ReportedBox> {
        val out = ArrayList<ReportedBox>(frame.blocks.size)
        if (density <= 0f) return out
        val scale = (frame.pxPerUnit / density).toFloat()
        val r = RectF()
        for (p in frame.blocks) {
            r.set(p.left.toFloat(), p.top.toFloat(), p.right.toFloat(), p.bottom.toFloat())
            if (!toRoot(surface, root, r)) return ArrayList()
            out.add(ReportedBox(p.block.id, p.block.extra?.type ?: p.block.kind.wire, r.left / density, r.top / density, r.width() / density, r.height() / density, p, scale))
        }
        return out
    }

    /**
     * One of the module's own controls around a message of [format]. Null for an id that isn't one of
     * [chromeOf] that format, and for a view outside [root]: what sits under a message (a scrim, a sheet, a dialog
     * card) is never a control.
     */
    fun chrome(id: String, format: MessageFormat, view: View, root: View, density: Float): ReportedBox? {
        if (id !in chromeOf(format) || density <= 0f) return null
        val r = RectF(0f, 0f, view.width.toFloat(), view.height.toFloat())
        if (!toRoot(view, root, r)) return null
        return ReportedBox(id, "chrome", r.left / density, r.top / density, r.width() / density, r.height() / density, null, 1f)
    }

    /**
     * What is wrong with the controls reported around a message [messageWidth] x [messageHeight] units large, or
     * null when they keep to the rules: each at most [CHROME_MAX_LONG_SIDE] x [CHROME_MAX_SHORT_SIDE] (the next
     * slide's edge at most [PEEK_MAX_WIDTH] wide), and all together at most [CHROME_MAX_SHARE] of the message.
     */
    fun chromeProblem(chrome: List<ReportedBox>, messageWidth: Float, messageHeight: Float): String? {
        var area = 0f
        for (box in chrome) {
            if (box.id.startsWith("\$peek")) {
                // A neighbouring slide's edge: as high as the slides, at most the widest inset wide
                if (box.w > PEEK_MAX_WIDTH) return box.id + " is too wide"
                continue
            }
            val long = maxOf(box.w, box.h)
            val short = minOf(box.w, box.h)
            if (long > CHROME_MAX_LONG_SIDE || short > CHROME_MAX_SHORT_SIDE) return box.id + " is too large"
            area += box.w * box.h
        }
        if (area > CHROME_MAX_SHARE * messageWidth * messageHeight) return "the controls cover too much of the message"
        return null
    }

    /** Maps [r] from [view]'s own coordinates to [root]'s, through every position, scroll and transform between. */
    private fun toRoot(view: View, root: View, r: RectF): Boolean {
        var v = view
        var steps = 0
        while (v !== root) {
            if (++steps > MAX_DEPTH) return false
            val m = v.matrix
            if (!m.isIdentity) m.mapRect(r)
            r.offset(v.left.toFloat(), v.top.toFloat())
            val parent = v.parent as? View ?: return false
            r.offset(-parent.scrollX.toFloat(), -parent.scrollY.toFloat())
            v = parent
        }
        return true
    }

    private const val MAX_DEPTH = 100
}
