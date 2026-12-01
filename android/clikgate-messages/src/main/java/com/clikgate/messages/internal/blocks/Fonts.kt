package com.clikgate.messages.internal.blocks

import android.graphics.Paint
import android.graphics.Typeface
import android.os.Build
import com.clikgate.messages.internal.layout.FontWeights

/**
 * The app's font, one typeface per weight the app includes: every message is drawn with it. Text of a weight is
 * drawn with exactly the face [FontWeights.pick] chooses among [weights], never with a made-up bold.
 *
 * Null faces mean the phone's own font, whose real weights are known per Android version.
 */
internal object Fonts {
    /** Weight to the typeface of exactly that weight's file; null for the system font. */
    @Volatile
    @JvmField
    var faces: Map<Int, Typeface>? = null

    /** The size text is measured at: widths are then scaled, so they grow exactly with the size. */
    private const val MEASURE = 100f

    fun weights(): IntArray {
        val own = faces
        if (!own.isNullOrEmpty()) return own.keys.sorted().toIntArray()
        return when {
            Build.VERSION.SDK_INT >= 31 -> IntArray(9) { (it + 1) * 100 }
            Build.VERSION.SDK_INT >= 28 -> intArrayOf(100, 300, 400, 500, 700, 900)
            else -> intArrayOf(400, 700)
        }
    }

    /** The weight text of [wanted] is drawn with. */
    fun picked(wanted: Int): Int = FontWeights.pick(wanted, weights())

    /** The face of exactly [weight] (one of [weights]). */
    fun face(weight: Int): Typeface {
        faces?.get(weight)?.let { return it }
        return if (Build.VERSION.SDK_INT >= 28) Typeface.create(Typeface.DEFAULT, weight, false)
        else if (weight >= 600) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
    }

    /** A paint drawing [weight] (already picked) at [sizePx], with [spacingUnits] letter spacing at [sizeUnits]. */
    fun paint(weight: Int, sizePx: Float, sizeUnits: Float, spacingUnits: Float): Paint {
        val p = Paint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG or Paint.LINEAR_TEXT_FLAG)
        p.typeface = face(weight)
        p.textSize = sizePx
        if (spacingUnits != 0f && sizeUnits > 0f) p.letterSpacing = spacingUnits / sizeUnits
        return p
    }

    /**
     * Measures text in design units: the line's advance at [size] units plus the letter spacing once for every
     * letter (combining marks don't count), as the reference renderer does.
     */
    class Meter(weight: Int, private val size: Double, private val spacing: Double) {
        private val p = Paint(Paint.ANTI_ALIAS_FLAG or Paint.SUBPIXEL_TEXT_FLAG or Paint.LINEAR_TEXT_FLAG).also {
            it.typeface = face(weight)
            it.textSize = MEASURE
        }

        /** L51: the whole line's advance at [size] plus the letter spacing after every letter, as a double (L64). */
        fun width(text: String): Double {
            if (text.isEmpty()) return 0.0
            var w = p.measureText(text) * size / MEASURE
            if (spacing != 0.0) w += spacing * letters(text)
            return w
        }
    }

    fun letters(text: String): Int {
        var n = 0
        var i = 0
        while (i < text.length) {
            val cp = text.codePointAt(i)
            val type = Character.getType(cp)
            if (type != Character.NON_SPACING_MARK.toInt() && type != Character.ENCLOSING_MARK.toInt() &&
                type != Character.COMBINING_SPACING_MARK.toInt()
            ) n++
            i += Character.charCount(cp)
        }
        return n
    }
}
