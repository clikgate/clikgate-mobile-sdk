package com.clikgate.messages.features

import android.content.ComponentName
import android.content.Intent
import android.content.IntentFilter
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import com.clikgate.Clikgate
import com.clikgate.ClikgateDeepLink
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.gate.CoreBridge
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts.arr
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.slide
import com.clikgate.messages.testkit.Layouts.text
import java.util.concurrent.CopyOnWriteArrayList
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/**
 * Where a tap lands, and where what it opens can go. A finger on a button runs that button, also on a message
 * that opens as a whole with a tap; a finger beside it runs the message's own tap. A page of the app and a link on
 * the app's own scheme never leave the app: no other app on the phone can be handed them.
 *
 * The taps here are real touches given to the screen's content, not calls to a view's click.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class TapTargetsTest : FeatureTest() {
    private val ran = CopyOnWriteArrayList<String>()
    private val received = CopyOnWriteArrayList<ClikgateDeepLink>()
    private val whole = obj("type" to "custom", "key" to "open_offer")
    private val notNow = obj("type" to "custom", "key" to "not_now")

    @After
    fun noListener() {
        Clikgate.onDeepLink(null)
        CoreBridge.resetForTests()
    }

    private fun handlers() {
        ClikgateMessages.registerAction("open_offer") { ran.add("the message") }
        ClikgateMessages.registerAction("not_now") { ran.add("the button") }
    }

    /** The view of the block [tag], wherever it is under [root]. */
    private fun find(root: View, tag: String): View? {
        if (root.tag == tag) return root
        if (root is ViewGroup) for (i in 0 until root.childCount) find(root.getChildAt(i), tag)?.let { return it }
        return null
    }

    /** A finger down and up in the middle of [target], given to the screen's content as the phone gives it. */
    private fun touch(target: View) {
        val root = content()
        val at = IntArray(2)
        val base = IntArray(2)
        target.getLocationInWindow(at)
        root.getLocationInWindow(base)
        val x = (at[0] - base[0] + target.width / 2).toFloat()
        val y = (at[1] - base[1] + target.height / 2).toFloat()
        val t = SystemClock.uptimeMillis()
        for ((action, time) in listOf(MotionEvent.ACTION_DOWN to t, MotionEvent.ACTION_UP to t + 40)) {
            val event = MotionEvent.obtain(t, time, action, x, y, 0)
            root.dispatchTouchEvent(event)
            event.recycle()
        }
        idle()
        advance(400)
        idle()
        settle(200)
    }

    private fun taps(): List<JSONObject> = eventsMade("inapp_tap")
    private fun failedTaps() = eventsMade("inapp_render_skipped").filter { it.optString("reason") == "action_failed" }
    private fun started(): Intent? = shadowOf(controller.get()).nextStartedActivity

    private fun cardWith(action: JSONObject) {
        backend.publish(entry(id(1), "inline_card", message(container("root", heading(), button(action = action))), "home_top"))
        start()
        awaitMessage()
    }

    @Test
    fun aButtonOnAMessageThatOpensWithATapRunsItsOwnActionAndAFingerBesideItRunsTheMessages() {
        handlers()
        val card = message(container("root", heading(), text(), button(action = notNow), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")))
            .put("tap_action", whole)
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        // A finger on the button: the button, and only the button
        touch(find(place, "btn")!!)
        assertEquals(listOf("the button"), ran.toList())
        await(what = "the tap") { taps().size == 1 }
        assertEquals("btn", taps().single().getString("button_id"))
        // A finger on the words beside it: the message as a whole
        touch(find(place, "h")!!)
        assertEquals(listOf("the button", "the message"), ran.toList())
        await(what = "the second tap") { taps().size == 2 }
        assertEquals("only the button's tap names a button", 1, taps().count { it.has("button_id") })
        // And on its text
        touch(find(place, "b")!!)
        assertEquals(listOf("the button", "the message", "the message"), ran.toList())
    }

    @Test
    fun aButtonOnASlideThatOpensWithATapRunsItsOwnActionToo() {
        handlers()
        val slides = obj(
            "schema_version" to 1,
            "slides" to arr(slide("s0", heading("h0"), text("t0"), button("btn", action = notNow)).put("tap_action", whole), slide("s1", heading("h1"), text("t1"))),
            "carousel" to obj("movement" to "swipe"),
        )
        backend.publish(entry(id(1), "inline_carousel", slides, "home_top"))
        start()
        awaitMessage()
        assertTrue(place.getChildAt(0) is CarouselView)
        touch(find(place, "btn")!!)
        assertEquals(listOf("the button"), ran.toList())
        touch(find(place, "t0")!!)
        assertEquals(listOf("the button", "the message"), ran.toList())
        await(what = "both taps") { taps().size == 2 }
        assertEquals(1, taps().count { it.optString("button_id") == "btn" })
    }

    @Test
    fun aMessageWithNoTapOfItsOwnDoesNothingWhenItsWordsAreTouched() {
        handlers()
        backend.publish(entry(id(1), "inline_card", message(container("root", heading(), text(), button(action = notNow))), "home_top"))
        start()
        awaitMessage()
        touch(find(place, "h")!!)
        touch(find(place, "b")!!)
        assertTrue(ran.isEmpty())
        assertTrue(taps().isEmpty())
        touch(find(place, "btn")!!)
        assertEquals(listOf("the button"), ran.toList())
    }

    @Test
    fun aLinkOnTheAppsOwnSchemeIsOpenedInThisAppAndNowhereElse() {
        // This app takes payease:// links (so might a look-alike app on the same phone: it is never asked)
        val pm = shadowOf(app.packageManager)
        val mine = ComponentName(app.packageName, "com.example.Linked")
        pm.addActivityIfNotPresent(mine)
        pm.addIntentFilterForActivity(mine, IntentFilter(Intent.ACTION_VIEW).apply {
            addCategory(Intent.CATEGORY_DEFAULT)
            addCategory(Intent.CATEGORY_BROWSABLE)
            addDataScheme("payease")
        })
        cardWith(obj("type" to "deep_link", "path" to "payease://wallet/fund?amount=5000"))
        touch(find(place, "btn")!!)
        val opened = started()
        assertNotNull("the link was opened", opened)
        assertEquals(Intent.ACTION_VIEW, opened!!.action)
        assertEquals("payease://wallet/fund?amount=5000", opened.dataString)
        assertEquals("named for this app alone: the phone can't hand it to another", app.packageName, opened.`package`)
        assertNull("nobody is asked to choose an app", opened.selector)
        assertNull("only one screen was started", started())
        assertTrue(failedTaps().isEmpty())
    }

    @Test
    fun aPageOfTheAppGoesToTheAppsOwnListenerAndIsNeverGivenToThePhoneToOpen() {
        Clikgate.onDeepLink { received.add(it) }
        cardWith(obj("type" to "deep_link", "path" to "/wallet/fund?amount=5000"))
        touch(find(place, "btn")!!)
        await(what = "the page") { received.isNotEmpty() }
        assertEquals("/wallet/fund?amount=5000", received.single().path)
        assertNull("no screen, no browser and no other app was started for it", started())
    }

    @Test
    fun aPageOfTheAppThatNobodyInTheAppTakesOpensNothingAtAll() {
        // No listener and no fallback: there is no way out of the app for a path
        cardWith(obj("type" to "deep_link", "path" to "/wallet/fund"))
        touch(find(place, "btn")!!)
        assertNull("nothing was handed to the phone", started())
        await(what = "the tap that opened nothing") { failedTaps().isNotEmpty() }
    }
}
