package com.clikgate.messages.internal.theme

import com.clikgate.messages.internal.layout.Block
import com.clikgate.messages.internal.layout.BlockKind
import com.clikgate.messages.internal.layout.ColorValue
import com.clikgate.messages.internal.layout.DesignMode
import com.clikgate.messages.internal.layout.Fill
import com.clikgate.messages.internal.layout.RawStyle
import com.clikgate.messages.internal.layout.RenderEnvironment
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

    /** The fill and the text of a block of [kind], as "Match my app" draws it. */
    private fun drawn(t: AppTheme, kind: BlockKind, dark: Boolean, style: RawStyle = RawStyle()): Pair<Int, Int> {
        val env = RenderEnvironment(360, 1f, 1.0, 1.0, false, dark, 0L, emptySet())
        val s = Styles { t }.resolve(Block("b", kind, style), DesignMode.MATCH_APP, false, env)
        return s.background to s.color
    }

    @Test
    fun theTextOnABadgeOrAButtonInDarkModeIsTheOneThatReadsOnWhatItSitsOn() {
        // An app that gives its primary alone: a badge sits on the accent, which keeps its dark default
        var t = theme(mapOf("primary" to green))
        var badge = drawn(t, BlockKind.BADGE, true)
        assertEquals(0xFFFBBF24.toInt(), badge.first)
        assertEquals("not the white that reads on the primary", darkDefault, badge.second)
        assertTrue(ratio(badge.first, badge.second) >= 4.5)
        var button = drawn(t, BlockKind.BUTTON, true)
        assertEquals(green to white, button)
        assertTrue(ratio(button.first, button.second) >= 4.5)
        // A primary with a dark version that is still a dark colour, and the app's plain white on it
        val blue = 0xFF1E40AF.toInt()
        t = theme(mapOf("primary" to 0xFF1E3A8A.toInt(), "on_primary" to white), mapOf("primary" to blue))
        button = drawn(t, BlockKind.BUTTON, true)
        assertEquals("not the dark default, which can't be read on it", blue to white, button)
        assertTrue(ratio(button.first, button.second) >= 4.5)
        // A pale dark primary takes the dark default
        t = theme(mapOf("primary" to green), mapOf("primary" to 0xFF6EE7B7.toInt()))
        assertEquals(darkDefault, drawn(t, BlockKind.BUTTON, true).second)
        // The app's own on_primary for dark mode is used as given, on a badge too
        val pale = 0xFFF0FFF4.toInt()
        t = theme(mapOf("primary" to green), mapOf("primary" to 0xFF6EE7B7.toInt(), "on_primary" to pale))
        assertEquals(pale, drawn(t, BlockKind.BUTTON, true).second)
        assertEquals(pale, drawn(t, BlockKind.BADGE, true).second)
        // Light mode is the app's on_primary, whatever it sits on
        t = theme(mapOf("primary" to green))
        assertEquals(white, drawn(t, BlockKind.BADGE, false).second)
        assertEquals(white, drawn(t, BlockKind.BUTTON, false).second)
        // Untouched: the neutral defaults in dark mode
        assertEquals(darkDefault, drawn(AppTheme(), BlockKind.BADGE, true).second)
        assertEquals(darkDefault, drawn(AppTheme(), BlockKind.BUTTON, true).second)
        // A colour the layout names is the layout's
        val named = RawStyle().apply {
            color = ColorValue("text", 0)
            background = Fill(ColorValue("surface", 0), 0f, null, null)
        }
        assertEquals(0xFF1F2937.toInt() to 0xFFF9FAFB.toInt(), drawn(theme(mapOf("primary" to green)), BlockKind.BADGE, true, named))
    }
}
