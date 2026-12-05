package com.clikgate.messages.internal.theme

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow

/** A primary given for light mode only serves dark mode too, and the text on it goes with it (WCAG AA, 4.5:1). */
class AppThemeDarkTextTest {
    private val green = 0xFF0A7D4F.toInt()
    private val white = 0xFFFFFFFF.toInt()
    private val darkDefault = 0xFF0B1220.toInt()

    /** The contrast ratio of two opaque colours (WCAG 2). */
    private fun ratio(a: Int, b: Int): Double {
        fun luminance(argb: Int): Double {
            fun channel(shift: Int): Double {
                val c = ((argb shr shift) and 0xFF) / 255.0
                return if (c <= 0.04045) c / 12.92 else ((c + 0.055) / 1.055).pow(2.4)
            }
            return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        }
        val la = luminance(a)
        val lb = luminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private fun theme(colors: Map<String, Int>, dark: Map<String, Int> = emptyMap()) = AppTheme().apply { set(colors, dark) }

    @Test
    fun lightOnlyPrimaryTakesTheLightTextIntoDark() {
        val t = theme(mapOf("primary" to green))
        assertEquals(green, t.color("primary", true))
        assertEquals(white, t.color("on_primary", true))
        assertTrue(ratio(t.color("primary", true), t.color("on_primary", true)) >= 4.5)
        assertTrue("what the dark default gave", ratio(green, darkDefault) < 4.5)
    }

    @Test
    fun theAppsOwnOnPrimaryCarriesTheSameWay() {
        val t = theme(mapOf("primary" to 0xFFFFD54F.toInt(), "on_primary" to 0xFF1A1A1A.toInt()))
        assertEquals(0xFF1A1A1A.toInt(), t.color("on_primary", true))
        assertTrue(ratio(t.color("primary", true), t.color("on_primary", true)) >= 4.5)
    }

    @Test
    fun aDarkPrimaryOrDarkOnPrimaryOfItsOwnIsKept() {
        var t = theme(mapOf("primary" to green), mapOf("primary" to 0xFF6EE7B7.toInt()))
        assertEquals(darkDefault, t.color("on_primary", true))
        assertTrue(ratio(t.color("primary", true), t.color("on_primary", true)) >= 4.5)
        t = theme(mapOf("primary" to green), mapOf("on_primary" to 0xFFF0FFF4.toInt()))
        assertEquals(green, t.color("primary", true))
        assertEquals(0xFFF0FFF4.toInt(), t.color("on_primary", true))
    }

    @Test
    fun noPrimaryKeepsTheNeutralDarkDefaults() {
        val t = theme(mapOf("text" to 0xFF222222.toInt()))
        assertEquals(darkDefault, t.color("on_primary", true))
        assertEquals(white, t.color("on_primary", false))
    }

    @Test
    fun aThemeGivenAgainWithADarkPrimaryDropsTheCarriedText() {
        val t = theme(mapOf("primary" to green))
        t.set(mapOf("primary" to green), mapOf("primary" to 0xFF6EE7B7.toInt()))
        assertEquals(darkDefault, t.color("on_primary", true))
    }
}
