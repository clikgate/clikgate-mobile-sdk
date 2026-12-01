package com.clikgate.messages.host

import android.content.Context
import android.graphics.Insets
import android.graphics.Rect
import android.hardware.display.DisplayManager
import android.view.Display
import android.view.DisplayCutout
import android.view.View
import android.view.WindowInsets
import androidx.core.view.WindowInsetsCompat
import androidx.test.core.app.ApplicationProvider
import com.clikgate.messages.internal.host.WindowEdges
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Where the system bars, a cutout and the keyboard are, read from the platform in the way each Android version
 * offers. A window is played here by a view that answers what a real window's root answers: its insets, the part
 * of it a person can see, and where it is on the screen. 1080 x 2400 pixels at two pixels a dp: a status bar of
 * 48, a navigation bar of 96, a keyboard of 700.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class WindowEdgesTest {
    private val context: Context = ApplicationProvider.getApplicationContext()

    private class Window(
        context: Context, val insets: WindowInsets?, val seen: Rect, w: Int = W, h: Int = H,
        val at: IntArray = intArrayOf(0, 0), val attached: Boolean = true, val on: Display? = null,
    ) : View(context) {
        init {
            layout(0, 0, w, h)
        }

        override fun getDisplay(): Display? = on
        override fun isAttachedToWindow(): Boolean = attached
        override fun getRootWindowInsets(): WindowInsets? = insets
        override fun getRootView(): View = this
        override fun getWindowVisibleDisplayFrame(outRect: Rect) = outRect.set(seen)
        override fun getLocationOnScreen(outLocation: IntArray) {
            outLocation[0] = at[0]
            outLocation[1] = at[1]
        }
    }

    /** Insets as Android 6 to 10 hand them out: what is taken now, and what the bars take by themselves. */
    @Suppress("DEPRECATION")
    private fun older(system: Insets, stable: Insets, cutout: Insets? = null): WindowInsets {
        val b = WindowInsets.Builder().setSystemWindowInsets(system).setStableInsets(stable)
        if (cutout != null) b.setDisplayCutout(DisplayCutout(cutout, null, null, null, null))
        return b.build()
    }

    /** Insets as Android 11 and later hand them out: by kind. */
    private fun newer(status: Int, navigation: Insets, keyboard: Int, cutout: Insets? = null): WindowInsets {
        val b = WindowInsets.Builder()
            .setInsets(WindowInsets.Type.statusBars(), Insets.of(0, status, 0, 0))
            .setInsets(WindowInsets.Type.navigationBars(), navigation)
            .setInsets(WindowInsets.Type.ime(), Insets.of(0, 0, 0, keyboard))
            .setVisible(WindowInsets.Type.ime(), keyboard > 0)
        if (cutout != null) {
            b.setDisplayCutout(DisplayCutout(cutout, null, null, null, null)).setInsets(WindowInsets.Type.displayCutout(), cutout)
        }
        return b.build()
    }

    private fun read(window: Window, sdk: Int): Pair<List<Int>, Boolean> {
        val out = IntArray(4) { 7 }
        val keyboard = WindowEdges.read(window, out, sdk)
        return out.toList() to keyboard
    }

    private val whole = Rect(0, 0, W, H)
    private val bars = Rect(0, STATUS, W, H - NAV)
    private fun ins(l: Int, t: Int, r: Int, b: Int) = Insets.of(l, t, r, b)

    @Test
    fun onAndroid11AndLaterTheInsetsAreAskedForByKindAsTheSupportLibraryAskedForThem() {
        val cases = listOf(
            "bars only" to newer(STATUS, ins(0, 0, 0, NAV), 0),
            "the keyboard up" to newer(STATUS, ins(0, 0, 0, NAV), KEYBOARD),
            "on its side, the navigation bar at the right" to newer(STATUS, ins(0, 0, NAV, 0), 0),
            "a cutout deeper than the status bar" to newer(STATUS, ins(0, 0, 0, NAV), 0, cutout = ins(0, 80, 0, 0)),
            "nothing at all (a screen without bars)" to newer(0, ins(0, 0, 0, 0), 0),
        )
        val expected = listOf(
            listOf(0, STATUS, 0, NAV) to false,
            listOf(0, STATUS, 0, KEYBOARD) to true,
            listOf(0, STATUS, NAV, 0) to false,
            listOf(0, 80, 0, NAV) to false,
            listOf(0, 0, 0, 0) to false,
        )
        for ((i, case) in cases.withIndex()) {
            val (name, insets) = case
            for (sdk in intArrayOf(30, 31, 33, 34, 35)) {
                assertEquals("$name, Android API $sdk", expected[i], read(Window(context, insets, whole), sdk))
            }
            // What the support library answered for the same window: the module used to ask it
            val compat = WindowInsetsCompat.toWindowInsetsCompat(insets)
            val was = compat.getInsets(
                WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout() or WindowInsetsCompat.Type.ime(),
            )
            assertEquals(name, listOf(was.left, was.top, was.right, was.bottom), expected[i].first)
            assertEquals(name, compat.isVisible(WindowInsetsCompat.Type.ime()), expected[i].second)
        }
    }

    @Test
    fun onAndroid6To10TheBarsComeFromTheWindowsInsetsAndTheKeyboardFromWhateverShowsIt() {
        val normal = older(ins(0, STATUS, 0, NAV), ins(0, STATUS, 0, NAV))
        for (sdk in intArrayOf(23, 26, 28, 29)) {
            // The bars and nothing else
            assertEquals("API $sdk", listOf(0, STATUS, 0, NAV) to false, read(Window(context, normal, bars), sdk))
            // A window that makes room for the keyboard: it is in the window's own bottom inset
            val resized = older(ins(0, STATUS, 0, KEYBOARD), ins(0, STATUS, 0, NAV))
            assertEquals("API $sdk", listOf(0, STATUS, 0, KEYBOARD) to true, read(Window(context, resized, Rect(0, STATUS, W, H - KEYBOARD)), sdk))
            // A window that is moved up for the keyboard instead: its insets don't change, only what can be seen
            assertEquals("API $sdk", listOf(0, STATUS, 0, KEYBOARD) to true, read(Window(context, normal, Rect(0, STATUS, W, H - KEYBOARD)), sdk))
            // On its side: the navigation bar at the right
            val side = older(ins(0, STATUS, NAV, 0), ins(0, STATUS, NAV, 0))
            assertEquals("API $sdk", listOf(0, STATUS, NAV, 0) to false, read(Window(context, side, Rect(0, STATUS, W - NAV, H)), sdk))
            // A screen that hides its bars but is laid out as if they were there: nothing is covered now
            val hidden = older(ins(0, 0, 0, 0), ins(0, STATUS, 0, NAV))
            assertEquals("API $sdk", listOf(0, 0, 0, 0) to false, read(Window(context, hidden, whole), sdk))
            // The same screen with the keyboard up
            val typing = older(ins(0, 0, 0, KEYBOARD), ins(0, STATUS, 0, NAV))
            assertEquals("API $sdk", listOf(0, 0, 0, KEYBOARD) to true, read(Window(context, typing, Rect(0, 0, W, H - KEYBOARD)), sdk))
            // Half of a split screen, lower on the display: what is covered is counted from the window's own edge
            val half = Window(context, normal, Rect(0, 1200 + STATUS, W, 1200 + 1100 - KEYBOARD), h = 1100, at = intArrayOf(0, 1200))
            assertEquals("API $sdk", listOf(0, STATUS, 0, KEYBOARD) to true, read(half, sdk))
            // A window the system says nothing about, and a view that is in no window
            assertEquals("API $sdk", listOf(0, STATUS, 0, NAV) to false, read(Window(context, normal, Rect()), sdk))
            assertEquals("API $sdk", listOf(0, 0, 0, 0) to false, read(Window(context, null, bars), sdk))
            assertEquals("API $sdk", listOf(0, 0, 0, 0) to false, read(Window(context, normal, bars, attached = false), sdk))
        }
        // A cutout deeper than the status bar counts from Android 9 on (before it, phones had none to tell of)
        val notch = older(ins(0, STATUS, 0, NAV), ins(0, STATUS, 0, NAV), cutout = ins(0, 80, 0, 0))
        assertEquals(listOf(0, 80, 0, NAV) to false, read(Window(context, notch, bars), 28))
        assertEquals(listOf(0, 80, 0, NAV) to false, read(Window(context, notch, bars), 29))
        assertEquals(listOf(0, STATUS, 0, NAV) to false, read(Window(context, notch, bars), 27))
    }

    /** A display whose navigation bar, at the bottom, is [bar] pixels high (apps get the rest of its height). */
    private fun display(bar: Int): Display {
        val display = (context.getSystemService(Context.DISPLAY_SERVICE) as DisplayManager).getDisplay(Display.DEFAULT_DISPLAY)
        val shadow = org.robolectric.Shadows.shadowOf(display)
        shadow.setRealHeight(H)
        shadow.setHeight(H - bar)
        return display
    }

    @Test
    fun onAndroid5WhatCanBeSeenOfTheWindowSaysWhereTheBarsAndTheKeyboardAre() {
        for (sdk in intArrayOf(21, 22)) {
            // No insets can be asked for there: none are given. The navigation bar is what apps don't get of the display
            val phone = display(NAV)
            assertEquals("API $sdk", listOf(0, STATUS, 0, NAV) to false, read(Window(context, null, bars, on = phone), sdk))
            assertEquals("API $sdk", listOf(0, STATUS, 0, KEYBOARD) to true, read(Window(context, null, Rect(0, STATUS, W, H - KEYBOARD), on = phone), sdk))
            // Whatever covers more of the bottom than the bar does is the keyboard, however low it is
            assertEquals("API $sdk", listOf(0, STATUS, 0, NAV + 90) to true, read(Window(context, null, Rect(0, STATUS, W, H - NAV - 90), on = phone), sdk))
            // On its side, the navigation bar at the right: nothing at the bottom
            val sideways = display(0)
            assertEquals("API $sdk", listOf(0, STATUS, NAV, 0) to false, read(Window(context, null, Rect(0, STATUS, W - NAV, H), on = sideways), sdk))
            assertEquals("API $sdk", listOf(0, STATUS, NAV, 500) to true, read(Window(context, null, Rect(0, STATUS, W - NAV, H - 500), on = sideways), sdk))
            // A phone with keys of its own and no bar; a screen that hides its bars
            assertEquals("API $sdk", listOf(0, 0, 0, 0) to false, read(Window(context, null, whole, on = sideways), sdk))
            assertEquals("API $sdk", listOf(0, 0, 0, 0) to false, read(Window(context, null, whole, on = phone), sdk))
            // Nothing known, or no window: nothing covered
            assertEquals("API $sdk", listOf(0, 0, 0, 0) to false, read(Window(context, null, Rect(), on = phone), sdk))
            assertEquals("API $sdk", listOf(0, 0, 0, 0) to false, read(Window(context, null, bars, attached = false, on = phone), sdk))
            assertEquals("API $sdk", listOf(0, 0, 0, 0) to false, read(Window(context, null, bars, w = 0, h = 0, on = phone), sdk))
        }
    }

    @Test
    fun newInsetsAreToldFromTheOnesSeenLast() {
        val last = IntArray(5)
        val none = older(ins(0, 0, 0, 0), ins(0, 0, 0, 0))
        val normal = older(ins(0, STATUS, 0, NAV), ins(0, STATUS, 0, NAV))
        assertTrue("the first ones are new, also when they are all zero", WindowEdges.changed(none, last))
        assertFalse(WindowEdges.changed(none, last))
        assertTrue(WindowEdges.changed(normal, last))
        assertFalse(WindowEdges.changed(normal, last))
        assertFalse(WindowEdges.changed(older(ins(0, STATUS, 0, NAV), ins(0, 0, 0, 0)), last))
        assertTrue(WindowEdges.changed(older(ins(0, STATUS, 0, KEYBOARD), ins(0, STATUS, 0, NAV)), last))
        assertArrayEquals(intArrayOf(0, STATUS, 0, KEYBOARD, 1), last)
    }

    private companion object {
        const val W = 1080
        const val H = 2400
        const val STATUS = 48
        const val NAV = 96
        const val KEYBOARD = 700
    }
}
