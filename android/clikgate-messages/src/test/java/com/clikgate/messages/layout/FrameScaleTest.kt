package com.clikgate.messages.layout

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.view.View
import com.clikgate.messages.internal.blocks.Blocks
import com.clikgate.messages.internal.image.ImageMemory
import com.clikgate.messages.internal.layout.BlockComponents
import com.clikgate.messages.internal.layout.DesignMode
import com.clikgate.messages.internal.layout.LayoutEngine
import com.clikgate.messages.internal.layout.RenderEnvironment
import com.clikgate.messages.internal.runtime.PreviewRenderer
import com.clikgate.messages.internal.theme.AppTheme
import com.clikgate.messages.internal.theme.Styles
import com.clikgate.messages.internal.view.Mounter
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.Rig
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * A design frame on screens of other widths (L2, L3): it is laid out once on its 360-unit frame and drawn as a
 * picture scaled to the width it gets, never past 540 dp (1.5 times); text is drawn at its frame size and scaled with the frame,
 * and lands where the plan puts it; a wider place centres the frame.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w600dp-h800dp-xhdpi")
internal class FrameScaleTest : FeatureTest() {
    private val card = message(container("root", heading(), text(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")))

    private fun env(widthPx: Int, density: Float) = Rig.env(widthPx = widthPx, density = density)

    @Test
    fun aDesignFrameIsScaledToItsWidthAndNeverPast540Dp() {
        // 320 dp: s = 320 / 360
        val narrow = env(640, 2f)
        assertEquals(320.0 / 360.0, narrow.scale(DesignMode.CUSTOM), 1e-12)
        assertEquals(640.0 / 360.0, narrow.pxPerUnit(DesignMode.CUSTOM), 1e-12)
        // 600 dp: the frame is drawn 540 dp wide (s = 540 / 360); Match my app takes the whole width at s = 1
        val wide = env(1200, 2f)
        assertEquals(540.0 / 360.0, wide.scale(DesignMode.CUSTOM), 1e-12)
        assertEquals(1080.0 / 360.0, wide.pxPerUnit(DesignMode.CUSTOM), 1e-12)
        assertEquals(1.0, wide.scale(DesignMode.MATCH_APP), 0.0)
        assertEquals(600.0, wide.frameWidth(DesignMode.MATCH_APP), 1e-12)
        val components = BlockComponents().also { Blocks.registerInto(it) }
        val plan = LayoutEngine(components, Styles { AppTheme() }).plan(Rig.input(card, env = wide), com.clikgate.messages.internal.safety.Deadline(10_000))
        assertEquals(1080, plan.frames[0].widthPx)
        assertEquals(360.0, plan.frames[0].widthUnits, 0.0)
    }

    @Test
    fun textIsDrawnAtFrameSizeAndLandsWhereThePlanPutsIt() {
        for ((widthPx, density) in listOf(640 to 2f, 1200 to 2f)) {
            val env: RenderEnvironment = env(widthPx, density)
            val components = BlockComponents().also { Blocks.registerInto(it) }
            val r = PreviewRenderer.render(app, Rig.input(card, env = env), LayoutEngine(components, Styles { AppTheme() }), Mounter(components), ImageMemory(64L * 1024 * 1024, false))
            val (frame, surface) = r.frames[0]
            surface.measure(View.MeasureSpec.makeMeasureSpec(frame.widthPx, View.MeasureSpec.EXACTLY), View.MeasureSpec.makeMeasureSpec(frame.heightPx, View.MeasureSpec.EXACTLY))
            surface.layout(0, 0, frame.widthPx, frame.heightPx)
            val bitmap = Bitmap.createBitmap(frame.widthPx, frame.heightPx, Bitmap.Config.ARGB_8888)
            surface.draw(Canvas(bitmap))
            for (id in listOf("h", "b")) {
                val box = frame.blocks.first { it.block.id == id }
                // The ink of the block's text: its darkest pixels
                var left = Int.MAX_VALUE
                var right = -1
                var top = Int.MAX_VALUE
                var bottom = -1
                for (y in 0 until bitmap.height) for (x in 0 until bitmap.width) {
                    val c = bitmap.getPixel(x, y)
                    if (Color.red(c) < 128 && y >= box.top - 2 && y < box.bottom + 2) {
                        left = minOf(left, x)
                        right = maxOf(right, x)
                        top = minOf(top, y)
                        bottom = maxOf(bottom, y)
                    }
                }
                val at = "$id at $widthPx px"
                assertTrue("$at: there is ink", right >= 0)
                // Inside the planned box, within a pixel, and starting at its left padding
                assertTrue("$at: ink $left..$right in ${box.left}..${box.right}", left >= box.left - 1 && right <= box.right + 1)
                assertTrue("$at: ink $top..$bottom in ${box.top}..${box.bottom}", top >= box.top - 1 && bottom <= box.bottom + 1)
                assertTrue("$at: the line starts where the box starts", left - box.left <= Math.round(2 * frame.pxPerUnit).toInt())
            }
            r.session.close()
        }
    }

    @Test
    fun aFrameInAPlaceWiderThan540DpIsCappedAndCentred() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        val shown = awaitMessage()
        // The place is the screen, 600 dp at 2 pixels a dp; the frame is drawn 540 dp wide in its middle
        assertEquals(1200, place.width)
        assertEquals(1080, shown.width)
        assertEquals(60, shown.left)
        assertEquals(1200 - 60, shown.right)
    }
}
