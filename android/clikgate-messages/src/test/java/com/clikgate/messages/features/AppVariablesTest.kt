package com.clikgate.messages.features

import com.clikgate.messages.ClikgateLocalVariable
import com.clikgate.messages.ClikgateMessageValues
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import java.util.concurrent.CopyOnWriteArrayList
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowLog

/** The app's own variables: their names go to Clikgate, their values stay on the phone. */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class AppVariablesTest : FeatureTest() {
    private val asked = CopyOnWriteArrayList<List<String>>()

    private fun v2(root: org.json.JSONObject) = message(root).put("schema_version", 2)

    private fun greeting(vararg extra: Pair<String, Any?>): JSONObject {
        val texts = JSONObject(Layouts.TEXTS).put("heading", "Hi {{first_name|there}}").put("body", "You are {{ tier }} at {{campaign_name|our shop}}.")
        return entry(
            id(1), "inline_card", v2(container("root", heading(), text())), "home_top", "schema_version" to 2,
            "translations" to obj("en" to texts),
            "variables" to obj(
                "first_name" to obj("source" to "app", "fallback" to "friend"),
                "tier" to obj("source" to "app", "fallback" to "a member"),
                "campaign_name" to obj("source" to "clikgate", "fallback" to "us"),
            ),
            *extra,
        )
    }

    private fun texts(): String = (place.getChildAt(0) as MessageSurfaceView).let { s ->
        val out = StringBuilder()
        fun walk(v: android.view.View) {
            v.contentDescription?.let { out.append(it).append('|') }
            if (v is android.view.ViewGroup) for (i in 0 until v.childCount) walk(v.getChildAt(i))
        }
        walk(s)
        out.toString()
    }

    @Test
    fun theManifestIsAskedForWithTheLayoutVersionThisSdkReads() {
        start()
        await(what = "the manifest") { backend.manifestCalls.get() > 0 }
        val call = backend.calls.first { it.first.startsWith("/v1/sdk/inapp/manifest") }
        assertEquals("2", call.second.entries.firstOrNull { it.key.equals("Clikgate-Layout-Schema", true) }?.value)
    }

    @Test
    fun namesAndDescriptionsAreReportedOnceAndValuesNever() {
        start()
        ClikgateMessages.onMessageValues(ClikgateMessageValues { needed -> mapOf("first_name" to "Ada", "tier" to "Gold") })
        ClikgateMessages.setLocalVariables(listOf(
            ClikgateLocalVariable("first_name", "The person's first name"),
            ClikgateLocalVariable("tier"),
            ClikgateLocalVariable("not a name"),
            ClikgateLocalVariable("tier", "said twice"),
        ))
        await(what = "the names") { backend.variableReports.isNotEmpty() }
        val sent = backend.variableReports.single().getJSONArray("variables")
        assertEquals(2, sent.length())
        assertEquals("first_name", sent.getJSONObject(0).getString("name"))
        assertEquals("The person's first name", sent.getJSONObject(0).getString("description"))
        assertEquals("tier", sent.getJSONObject(1).getString("name"))
        assertFalse(sent.getJSONObject(1).has("description"))
        await(what = "the setup report") { backend.reports.any { it.has("variables") } }
        assertTrue(ShadowLog.getLogsForTag("ClikgateMessages").any { it.msg == "Local variables: names reported, values never sent" })
        // The same names again: nothing more is sent
        ClikgateMessages.setLocalVariables(listOf(ClikgateLocalVariable("first_name", "The person's first name"), ClikgateLocalVariable("tier")))
        settle(1_000)
        assertEquals(1, backend.variableReports.size)
        val everything = backend.variableReports.joinToString() + backend.reports.joinToString() + backend.events.joinToString()
        assertFalse("no value ever leaves the phone", "Ada" in everything || "Gold" in everything)
    }

    @Test
    fun theAppsValuesAndClikgatesFillDoubleBracesAndFallbacksCoverTheRest() {
        ClikgateMessages.onMessageValues(ClikgateMessageValues { needed ->
            asked.add(needed)
            mapOf("first_name" to "Ada")
        })
        backend.publish(greeting())
        start()
        ClikgateMessages.setLocalVariables(listOf(ClikgateLocalVariable("first_name"), ClikgateLocalVariable("tier")))
        awaitMessage()
        await(what = "the values") { "Ada" in texts() }
        val shown = texts()
        assertTrue(shown, "Hi ⁨Ada⁩" in shown)
        assertTrue("the message's fallback for a name without a value, the use's own for Clikgate's: $shown", "You are a member at our shop." in shown)
        assertTrue(asked.isNotEmpty() && asked.all { it.toSet() == setOf("first_name", "tier") })
        settle(500)
        val everything = backend.events.joinToString() + backend.reports.joinToString()
        assertFalse("Ada" in everything)
    }

    @Test
    fun aShorterMessageOfARotatingPlaceKeepsItsValuesAtTheSharedHeight() {
        ClikgateMessages.onMessageValues(ClikgateMessageValues { needed -> mapOf("first_name" to "Ada") })
        val tall = message(container("root", heading(), text(), text("b2"), Layouts.button(), style = obj("padding" to 16, "spacing" to 8)))
        backend.publish(greeting(), entry(id(2), "inline_card", tall, "home_top"), settings = obj("rotating_places" to Layouts.arr("home_top")))
        val gate = java.util.concurrent.CountDownLatch(1)
        backend.manifestGate = gate
        start()
        ClikgateMessages.setLocalVariables(listOf(ClikgateLocalVariable("first_name"), ClikgateLocalVariable("tier")))
        gate.countDown()
        await(what = "both messages") { (place.getChildAt(0) as? CarouselView)?.count == 2 }
        val carousel = place.getChildAt(0) as CarouselView
        val frames = (0 until 2).map { carousel.slideAt(it)!!.frame }
        assertEquals("the shorter message was prepared again at the height of the taller", 1, frames.map { it.heightPx }.toSet().size)
        val shown = (0 until 2).flatMap { carousel.slideAt(it)!!.ctx.texts.values }.joinToString("|") + "|" + drawn()
        assertTrue(shown, "Hi ⁨Ada⁩" in shown)
        assertFalse("no name is left as it was written: $shown", "{{" in shown || "first_name" in shown)
    }

    /** Every description in the place, whatever is in it. */
    private fun drawn(): String {
        val out = StringBuilder()
        fun walk(v: android.view.View) {
            v.contentDescription?.let { out.append(it).append('|') }
            if (v is android.view.ViewGroup) for (i in 0 until v.childCount) walk(v.getChildAt(i))
        }
        walk(place)
        return out.toString()
    }

    /** The picture the phone last sent for a preview, with every block that holds one of the app's values checked. */
    private fun assertCovered(picture: ByteArray) {
        val png = android.graphics.BitmapFactory.decodeByteArray(picture, 0, picture.size)
        val veil = 0xFFB8B8B8.toInt()
        val s = surface()
        assertEquals(s.width, png.width)
        // On the phone itself the values are there, for the person holding it
        assertEquals("Hi ⁨Ada⁩", s.ctx!!.texts["heading"])
        assertEquals("⁨Gold⁩ offers", s.ctx!!.texts["button"])
        for (id in listOf("h", "btn")) {
            val v = s.viewOf(id)!!
            for (x in intArrayOf(v.left, (v.left + v.right) / 2, v.right - 1)) {
                for (y in intArrayOf(v.top, (v.top + v.bottom) / 2, v.bottom - 1)) {
                    assertEquals("$id holds a value of the app's and is covered at $x,$y", veil, png.getPixel(x, y))
                }
            }
        }
        val body = s.viewOf("b")!!
        assertFalse("a text without one is drawn as ever", png.getPixel(body.left + 1, body.top + 1) == veil && png.getPixel(body.right - 2, body.bottom - 2) == veil)
    }

    @Test
    fun aPairedPhonesPreviewPictureNeverShowsTheAppsValuesInATextOrALabel() {
        ClikgateMessages.onMessageValues(ClikgateMessageValues { needed -> mapOf("first_name" to "Ada", "tier" to "Gold") })
        val key = "cg_sdk_test_0123456789"
        start(sdkKey = key)
        ClikgateMessages.setLocalVariables(listOf(ClikgateLocalVariable("first_name"), ClikgateLocalVariable("tier")))
        // The question before pairing has two answers, "Pair" and "Not now": there is no way to ask for the values
        var paired: Boolean? = null
        ClikgateMessages.pair("ABC123") { paired = it }
        await(what = "the pairing question") { pairingQuestion() != null }
        val question = pairingQuestion()!!
        val third = question.getButton(android.content.DialogInterface.BUTTON_NEUTRAL)
        assertTrue("only Pair and Not now", third == null || third.visibility != android.view.View.VISIBLE || third.text.isNullOrEmpty())
        question.getButton(android.content.DialogInterface.BUTTON_POSITIVE).performClick()
        await(what = "the pairing") { paired == true }
        quiesce()
        // A draft with the app's values in a text and in a button's label, previewed on this phone
        val texts = JSONObject(Layouts.TEXTS).put("heading", "Hi {{first_name|there}}").put("body", "Welcome back.").put("button", "{{tier|Member}} offers")
        val draft = entry(
            id(7), "inline_card", v2(container("root", heading(), text(), Layouts.button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF"))),
            "home_top", "schema_version" to 2, "preview" to true, "fingerprint" to "a".repeat(64), "translations" to obj("en" to texts),
            "variables" to obj("first_name" to obj("source" to "app", "fallback" to "friend"), "tier" to obj("source" to "app", "fallback" to "a member")),
        )
        val shown = obj("show_now" to obj("message_id" to id(7), "mode" to "preview", "honour_rules" to false))
        backend.publish(draft, extra = JSONObject(shown.toString()).put("generated_at", "2026-11-30T10:01:00Z"))
        refetch()
        awaitMessage()
        await(15_000, "the phone preview") { backend.previews.isNotEmpty() }
        assertCovered(backend.previews.last().picture)
        // An earlier version of the add-on could keep a choice to show the values with the pairing. A phone that
        // still has it from then: the choice counts for nothing, and is deleted
        closeApp()
        val state = java.io.File(app.noBackupFilesDir, "clikgate_messages/state.json")
        state.writeText(JSONObject(state.readText()).put("show_values", true).toString())
        val sent = backend.previews.size
        ClikgateMessages.onMessageValues(ClikgateMessageValues { needed -> mapOf("first_name" to "Ada", "tier" to "Gold") })
        start(sdkKey = key)
        ClikgateMessages.setLocalVariables(listOf(ClikgateLocalVariable("first_name"), ClikgateLocalVariable("tier")))
        awaitMessage()
        await(15_000, "the phone preview of this launch") { backend.previews.size > sent }
        assertCovered(backend.previews.last().picture)
        quiesce()
        assertFalse("nothing of the old choice is kept", JSONObject(state.readText()).has("show_values"))
        val everything = backend.events.joinToString() + backend.reports.joinToString() + backend.previews.joinToString { it.details.toString() }
        assertFalse("no value leaves the phone in words either", "Ada" in everything || "Gold" in everything)
    }

    /** The app's function as an app may write it: it takes a moment, so messages prepared together meet in it. */
    private fun slowValues() {
        ClikgateMessages.onMessageValues(ClikgateMessageValues { needed ->
            asked.add(needed)
            Thread.sleep(60)
            mapOf("first_name" to "Ada")
        })
    }

    private fun hello(n: Int, place: String, word: String): JSONObject = entry(
        id(n), "inline_card", v2(container("root", heading())), place, "schema_version" to 2,
        "translations" to obj("en" to JSONObject(Layouts.TEXTS).put("heading", "$word {{first_name|there}}")),
        "variables" to obj("first_name" to obj("source" to "app", "fallback" to "friend")),
    )

    @Test
    fun everyMessageOfARotatingPlaceGetsTheAppsValues() {
        slowValues()
        backend.publish(hello(1, "home_top", "Hi"), hello(2, "home_top", "Welcome"), hello(3, "home_top", "Hello"), settings = obj("rotating_places" to Layouts.arr("home_top")))
        val gate = java.util.concurrent.CountDownLatch(1)
        backend.manifestGate = gate
        start()
        ClikgateMessages.setLocalVariables(listOf(ClikgateLocalVariable("first_name")))
        gate.countDown()
        await(what = "the three messages") { (place.getChildAt(0) as? CarouselView)?.count == 3 }
        quiesce()
        // The words each slide is drawn with (a slide far from the one in front has no views yet)
        val carousel = place.getChildAt(0) as CarouselView
        val shown = (0 until 3).map { carousel.slideAt(it)!!.ctx.texts["heading"] }
        assertEquals("no message is left with its fallback", setOf("Hi ⁨Ada⁩", "Welcome ⁨Ada⁩", "Hello ⁨Ada⁩"), shown.toSet())
        assertTrue("asked for the name, and never for anything else", asked.isNotEmpty() && asked.all { it == listOf("first_name") })
    }

    @Test
    fun twoPlacesOnOneScreenBothGetTheAppsValues() {
        slowValues()
        backend.publish(hello(1, "home_top", "Hi"), hello(2, "home_mid", "Welcome"))
        val gate = java.util.concurrent.CountDownLatch(1)
        backend.manifestGate = gate
        start()
        val second = com.clikgate.messages.ClikgatePlaceView(controller.get())
        second.placeKey = "home_mid"
        (place.parent as android.widget.LinearLayout).addView(second, android.widget.LinearLayout.LayoutParams(-1, -2))
        idle()
        ClikgateMessages.setLocalVariables(listOf(ClikgateLocalVariable("first_name")))
        fun said(view: android.view.View): String {
            val out = StringBuilder()
            fun walk(v: android.view.View) {
                v.contentDescription?.let { out.append(it).append('|') }
                if (v is android.view.ViewGroup) for (i in 0 until v.childCount) walk(v.getChildAt(i))
            }
            walk(view)
            return out.toString()
        }
        // The manifest comes now: both places draw their message in the same moment
        gate.countDown()
        await(what = "both places with their messages") { place.childCount == 1 && second.childCount == 1 && said(place).isNotEmpty() && said(second).isNotEmpty() }
        quiesce()
        assertTrue(said(place), "Hi ⁨Ada⁩" in said(place))
        assertTrue("the second place is not left with the fallback: " + said(second), "Welcome ⁨Ada⁩" in said(second))
    }
}
