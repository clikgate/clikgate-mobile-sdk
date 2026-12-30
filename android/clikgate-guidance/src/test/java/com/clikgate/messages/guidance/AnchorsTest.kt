package com.clikgate.messages.guidance

import android.app.Activity
import android.graphics.Rect
import android.view.View
import android.widget.FrameLayout
import com.clikgate.messages.guidance.internal.Anchors
import com.clikgate.messages.guidance.internal.Overlay
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner

/** Elements the app marked: found only when they are really on this screen; nothing else of the screen is read. */
@RunWith(RobolectricTestRunner::class)
internal class AnchorsTest {
    private val activity: Activity = Robolectric.buildActivity(Activity::class.java).setup().get()
    private val frame = FrameLayout(activity).also { activity.setContentView(it) }

    @After
    fun tearDown() {
        Anchors.clearForTests()
        Anchors.finders.clear()
    }

    private fun button(name: String?, w: Int = 200, h: Int = 80): View {
        val v = View(activity)
        frame.addView(v, FrameLayout.LayoutParams(w, h))
        v.clikgateAnchor(name)
        layout()
        return v
    }

    private fun layout() {
        val root = activity.window.decorView
        root.measure(View.MeasureSpec.makeMeasureSpec(1080, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(1920, View.MeasureSpec.EXACTLY))
        root.layout(0, 0, 1080, 1920)
    }

    private val root get() = activity.window.decorView

    @Test
    fun aMarkedViewOnScreenIsFound() {
        button("deposit_button")
        val r = Anchors.find("deposit_button", root)
        assertNotNull(r)
        assertEquals(200, r!!.width())
        assertEquals(80, r.height())
    }

    @Test
    fun aNameNotOnScreenIsNotFound() {
        button("deposit_button")
        assertNull(Anchors.find("withdraw_button", root))
    }

    @Test
    fun aHiddenOrEmptyViewIsNotFound() {
        val v = button("deposit_button")
        v.visibility = View.GONE
        layout()
        assertNull(Anchors.find("deposit_button", root))
        v.visibility = View.INVISIBLE
        layout()
        assertNull(Anchors.find("deposit_button", root))
        button("empty", w = 0, h = 0)
        assertNull(Anchors.find("empty", root))
    }

    @Test
    fun aRemovedViewIsNotFound() {
        val v = button("deposit_button")
        frame.removeView(v)
        assertNull(Anchors.find("deposit_button", root))
    }

    @Test
    fun takingTheMarkOffForgetsIt() {
        val v = button("deposit_button")
        v.clikgateAnchor(null)
        assertNull(Anchors.find("deposit_button", root))
    }

    @Test
    fun namesOfTheWrongShapeAreIgnored() {
        for (bad in listOf("Deposit", "1st", "deposit-button", "a".repeat(61), "")) {
            button(bad)
            assertNull(bad, Anchors.find(bad, root))
        }
        assertTrue(Anchors.valid("deposit_button_2"))
    }

    @Test
    fun aComposeElementIsFoundOnlyInItsOwnWindow() {
        val key = Any()
        Anchors.place(key, "card", root.rootView, 10, 20, 110, 70)
        assertEquals(Rect(10, 20, 110, 70), Anchors.find("card", root))
        // The same name from a screen underneath (another window) isn't this screen's
        val other = Robolectric.buildActivity(Activity::class.java).setup().get()
        Anchors.clearForTests()
        Anchors.place(key, "card", other.window.decorView.rootView, 10, 20, 110, 70)
        assertNull(Anchors.find("card", root))
        // Off screen
        Anchors.place(key, "card", root.rootView, -200, -200, -100, -100)
        assertNull(Anchors.find("card", root))
        Anchors.remove(key)
        assertNull(Anchors.find("card", root))
    }

    @Test
    fun theTestReportListsTheNamesOfThisScreenOnly() {
        button("b_two")
        button("a_one")
        Anchors.place(Any(), "elsewhere", Robolectric.buildActivity(Activity::class.java).setup().get().window.decorView, 0, 0, 10, 10)
        assertEquals(listOf("a_one", "b_two"), Anchors.names(root))
    }

    @Test
    fun aFinderNamesElementsWithoutAMark() {
        val v = button(null)
        assertNull(Anchors.find("pay_button", root))
        ClikgateGuidance.addAnchorFinder { mapOf("pay_button" to v, "Bad-Name" to v) }
        assertEquals(200, Anchors.find("pay_button", root)!!.width())
        assertEquals(listOf("pay_button"), Anchors.names(root))
        // A view of another window isn't this screen's
        val other = View(Robolectric.buildActivity(Activity::class.java).setup().get())
        Anchors.finders.clear()
        ClikgateGuidance.addAnchorFinder { mapOf("pay_button" to other) }
        assertNull(Anchors.find("pay_button", root))
        // A finder that throws is passed over
        Anchors.finders.add(0) { throw IllegalStateException() }
        ClikgateGuidance.addAnchorFinder { mapOf("pay_button" to v) }
        assertNotNull(Anchors.find("pay_button", root))
    }

    @Test
    fun textOnABubbleReadsInBothThemes() {
        // Near-black or white, whichever reads better: at least 4.5:1 on each, mid-tones included
        for (fill in listOf(0xFFFFFFFF.toInt(), 0xFF2B2B2B.toInt(), 0xFF0F3D3E.toInt(), 0xFFF5B700.toInt(), 0xFF3366CC.toInt(), 0xFF7A7A7A.toInt(), 0xFF808080.toInt(), 0xFF00897B.toInt())) {
            val l = Overlay.luminance(fill)
            val ink = Overlay.luminance(Overlay.ink(fill))
            val ratio = (maxOf(l, ink) + 0.05) / (minOf(l, ink) + 0.05)
            assertTrue("fill ${Integer.toHexString(fill)}: $ratio", ratio >= 4.5)
        }
    }
}
