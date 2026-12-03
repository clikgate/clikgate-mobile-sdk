package com.clikgate.messages.features

import android.graphics.Color
import android.graphics.drawable.ColorDrawable
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.TextView
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * A view is counted (and billed) only for a message somebody could see. A message that sits inside its window and
 * its scrolling parents can still be hidden: by something of the app's own drawn over it in the same window (a
 * cover, a sheet, another screen laid over this one), or by another window (a dialog, a lock screen of the app),
 * which takes the focus. Neither counts. What only looks like a cover (a see-through group, words over the
 * message, something drawn under it) hides nothing.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class CoveredViewsTest : FeatureTest() {
    private val card = message(container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")))

    /** Lets [ms] pass a quarter of a second at a time, as frames and timers would see it. */
    private fun watch(ms: Long) {
        var left = ms
        while (left > 0) {
            val step = minOf(left, 125L)
            pass(step)
            Thread.sleep(2)
            left -= step
        }
        settle(200)
    }

    private fun views() = eventsMade("inapp_view")

    private fun shown(): View {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        return awaitMessage()
    }

    /** Puts [cover] over the screen's content, from [top] (a share of the message's height) down. */
    private fun over(cover: View, top: Float = 0f, width: Int = ViewGroup.LayoutParams.MATCH_PARENT): View {
        val params = FrameLayout.LayoutParams(width, ViewGroup.LayoutParams.MATCH_PARENT)
        params.topMargin = (place.height * top).toInt()
        content().addView(cover, params)
        idle()
        return cover
    }

    private fun painted(color: Int = Color.WHITE): View = View(controller.get()).apply { setBackgroundColor(color) }

    private fun counted(what: String) {
        watch(1_400)
        await(what = what) { views().size == 1 }
    }

    private fun notCounted(what: String) {
        watch(2_200)
        assertTrue(what, views().isEmpty())
    }

    @Test
    fun aMessageUnderACoverOfTheAppsOwnIsNotAViewUntilTheCoverGoes() {
        shown()
        // The app lays a screen of its own over everything (a lock screen, a splash, a cover while it loads)
        val cover = over(painted())
        notCounted("covered: nobody saw it")
        content().removeView(cover)
        idle()
        watch(600)
        assertTrue("not yet a second in the open", views().isEmpty())
        counted("the view, a second after the cover went")
        assertEquals(100, views().single().getInt("visible_percent"))
    }

    @Test
    fun aDimmedScreenCountsAsCoveredToo() {
        shown()
        // What a sheet or a dialog of the app's own dims the screen with
        over(painted(Color.argb(153, 0, 0, 0)))
        notCounted("under a dim layer the person is looking at something else")
    }

    @Test
    fun aMessageMoreThanHalfCoveredIsNotAViewAndOneLessThanHalfCoveredIs() {
        shown()
        // A sheet of the app's own that came up over the lower part of the message
        val sheet = over(painted(), top = 0.4f)
        notCounted("more than half of it is under the sheet")
        content().removeView(sheet)
        over(painted(), top = 0.7f)
        counted("the view: two thirds of it are in the open")
        assertTrue("what is reported is what could be seen: ${views().single()}", views().single().getInt("visible_percent") in 50..70)
    }

    @Test
    fun whatHidesNothingTakesNoViewAway() {
        shown()
        val activity = controller.get()
        // A group with nothing to paint, holding something small that is somewhere else
        val group = FrameLayout(activity)
        group.addView(painted(), FrameLayout.LayoutParams(40, 40).apply { topMargin = place.height + 200 })
        over(group)
        // Words over the message
        over(TextView(activity).apply { text = "NEW" })
        // A background that is fully see-through, a view that isn't shown, one that has faded out
        over(View(activity).apply { background = ColorDrawable(Color.TRANSPARENT) })
        over(painted().apply { visibility = View.INVISIBLE })
        over(painted().apply { alpha = 0f })
        // A picture view with no picture in it
        over(ImageView(activity))
        counted("the view: nothing of all that hides the message")
    }

    @Test
    fun somethingPaintedInsideAGroupOverTheMessageCoversIt() {
        shown()
        val group = FrameLayout(controller.get())
        group.addView(painted(), FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        over(group)
        notCounted("the group paints nothing itself, what is in it does")
    }

    @Test
    fun whatIsDrawnUnderTheMessageOrBesideItCoversNothing() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        // Painted before the message's own part of the screen: under it
        val activity = screen()
        content().addView(View(activity).apply { setBackgroundColor(Color.WHITE) }, 0, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        start(screen = false)
        awaitMessage()
        // Drawn later, but far below the message
        over(painted(), top = 3f)
        counted("the view")
    }

    @Test
    fun aViewLiftedAboveTheMessageCoversItWhereverItStandsAmongItsParentsChildren() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        val activity = screen()
        // First among the content's children, so drawn first; lifted, so drawn last
        val lifted = View(activity).apply {
            setBackgroundColor(Color.WHITE)
            elevation = 24f
        }
        content().addView(lifted, 0, FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT))
        start(screen = false)
        awaitMessage()
        notCounted("it is drawn over the message")
    }

    @Test
    fun aMessageInAWindowThatLostTheFocusToADialogOrALockScreenIsNotAView() {
        shown()
        // Another window of the app is in front: a dialog, a PIN screen
        controller.windowFocusChanged(false)
        notCounted("its window isn't the one the person is looking at")
        controller.windowFocusChanged(true)
        counted("the view, a second after its window is in front again")
    }
}
