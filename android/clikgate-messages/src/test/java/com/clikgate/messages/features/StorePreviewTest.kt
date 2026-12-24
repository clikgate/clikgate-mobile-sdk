package com.clikgate.messages.features

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.internal.gate.ActivationGate
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.runtime.MessagePictures
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.TestKeys
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * "Preview on my phone" in the app people have from the store (a live SDK key): the phone is paired with the
 * dashboard and gets its preview ID; a preview of a draft is signed with the organisation's live key for that one
 * phone and for half an hour; no other phone shows it, and it is never counted.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class StorePreviewTest : FeatureTest() {
    private val card = message(container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")))
    private val dialog = message(container("root", heading(), text(), button()), "match_app")
    private val fingerprint = "b".repeat(64)

    /** What the dashboard's "Preview on my phone" adds to the manifest of the phone it is for. */
    private fun asked(n: Int, mode: String = "preview", stamp: String = "2026-11-30T10:01:00Z"): JSONObject =
        obj("show_now" to obj("message_id" to id(n), "mode" to mode, "honour_rules" to false), "generated_at" to stamp)

    private fun draft(n: Int = 7, vararg extra: Pair<String, Any?>): JSONObject =
        entry(id(n), "inline_card", card, "home_top", "preview" to true, "fingerprint" to fingerprint, *extra)

    private fun decided() {
        await(what = "the manifest call") { backend.manifestCalls.get() >= 1 }
        quiesce()
        settle(300)
    }

    private fun skipped(): List<String> =
        eventsMade("inapp_render_skipped").map { it.getString("message_id") + ":" + it.getString("reason") + ":" + it.optString("detail") }

    private fun frame(): OverlayFrameView? {
        val c = content()
        return (0 until c.childCount).map { c.getChildAt(it) }.filterIsInstance<OverlayFrameView>().lastOrNull()
    }

    /** Lets [ms] pass a little at a time, as frames and timers would see it. */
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

    @Test
    fun aPairedStoreAppShowsAPreviewSignedForItWithTheLiveKeyMarksItAndNeverCountsIt() {
        start()
        assertEquals("the app from the store", ActivationGate.MODE_LIVE, MessagesRuntime.gate.current!!.mode)
        pairPhone()
        // The pairing call: the code and the phone's model, for whoever confirms the phone in the dashboard
        val pairing = backend.pairings.single()
        assertEquals("ABC123", pairing.getString("code"))
        assertTrue(pairing.getString("device_model").isNotBlank())
        // ...and the preview ID the phone made for itself, which it keeps
        val phone = pairing.getString("preview_id")
        assertTrue(phone, Regex("^pvw_[a-z2-7]{32}$").matches(phone))
        assertEquals(phone, MessagesRuntime.gate.previewId)
        assertEquals(setOf("code", "device_model", "preview_id"), pairing.keys().asSequence().toSet())

        backend.publish(draft(7, "limits" to obj("max_per_person" to 1)), extra = asked(7))
        refetch()
        val view = awaitMessage()
        // What the organisation's signer signed: a Live document, for this phone alone, with an end
        val sent = backend.wire("live").getJSONArray("messages").getJSONObject(0)
        val document = JSONObject(sent.getString("signed"))
        assertEquals("live", document.getString("mode"))
        assertEquals(phone, document.getJSONObject("preview").getString("device"))
        assertEquals(backend.previewEnds, document.getLong("not_after"))
        assertEquals(TestKeys.LIVE.keyId, sent.getJSONArray("signatures").getJSONObject(0).getString("kid"))
        // On the phone it is a preview, with no mark on it: its top corner is the message's own white, and nothing
        // was reported
        val session = Safety.liveSessions().single()
        assertTrue(session.ref.preview)
        val d = view.resources.displayMetrics.density
        val screen = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888).also { view.draw(Canvas(it)) }
        assertEquals("no \"Preview\" mark in the corner", 0xFFFFFFFF.toInt(), screen.getPixel(view.width - (12 * d).toInt(), (12 * d).toInt()))
        screen.recycle()
        assertTrue(skipped().toString(), skipped().isEmpty())

        // Seen for more than a second: the view says it is a preview's, and it uses up no limit
        watch(1_400)
        await(what = "the view") { eventsMade("inapp_view").isNotEmpty() }
        assertTrue(eventsMade("inapp_view").all { it.getBoolean("preview") })
        // The picture of the message alone goes back to the dashboard, as from a test build
        await(15_000, "the phone preview") { backend.previews.isNotEmpty() }
        val picture = backend.previews.single()
        assertEquals(id(7), picture.details.getString("message_id"))
        assertEquals(fingerprint, picture.details.getString("fingerprint"))
        assertNotNull(BitmapFactory.decodeByteArray(picture.picture, 0, picture.picture.size))

        // Published afterwards for one view per person: the preview used nothing up, so on its next screen this
        // phone gets its one view
        backend.publish(entry(id(7), "inline_card", card, "home_top", "limits" to obj("max_per_person" to 1)))
        refetch()
        await(what = "the published message in place of the preview") {
            place.childCount == 1 && Safety.liveSessions().let { it.size == 1 && !it[0].ref.preview }
        }
        closeScreen()
        screen()
        awaitMessage("the published message on a new screen")
        watch(1_400)
        await(what = "its view") { eventsMade("inapp_view").any { !it.getBoolean("preview") } }
        assertEquals(1, eventsMade("inapp_view").count { !it.getBoolean("preview") })
        assertEquals("no picture of a published message", 1, backend.previews.size)
    }

    @Test
    fun aPhoneThatWasJustPairedFindsItsFirstPreviewByItselfWithinSeconds() {
        // The code was scanned and the app is open in front. Nothing is published, nothing is waiting for this phone
        backend.retryAfter = 15
        start()
        pairPhone()
        quiesce()
        assertEquals(0, place.childCount)
        // In the dashboard the phone is confirmed, the preview panel is open and the draft is signed for it: nobody
        // touches the phone. It hears of it at its next look at the panel (the server says when: 15 seconds here)
        backend.previewSession = true
        backend.publish(draft(), extra = asked(7))
        val before = backend.manifestCalls.get()
        await(20_000, "the preview, without the app being opened again") { place.childCount == 1 }
        assertTrue(Safety.liveSessions().single().ref.preview)
        assertTrue("it was asked for again", backend.manifestCalls.get() > before)
        // Once its preview is there the phone is back to its usual pace
        val after = backend.manifestCalls.get()
        settle(6_500)
        assertEquals("no more calls every few seconds", after, backend.manifestCalls.get())
    }

    @Test
    fun aPhoneThatIsNotPairedKeepsItsUsualPace() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        quiesce()
        val calls = backend.manifestCalls.get()
        settle(6_500)
        assertEquals(calls, backend.manifestCalls.get())
    }

    @Test
    fun aTapOnAPreviewCountsForNothing() {
        ClikgateMessages.registerAction("open_kyc") { }
        val tappable = message(container("root", heading(), button(action = obj("type" to "custom", "key" to "open_kyc", "values" to obj("step" to "bvn")))))
        start()
        pairPhone()
        backend.publish(entry(id(7), "inline_card", tappable, "home_top", "preview" to true), extra = asked(7))
        refetch()
        awaitMessage()
        surface().viewOf("btn")!!.performClick()
        await(what = "the tap event") { eventsMade("inapp_tap").isNotEmpty() }
        assertTrue("the tap says it is a preview's", eventsMade("inapp_tap").single().getBoolean("preview"))
        quiesce()
        // Published to stop after a tap: on this phone nobody has tapped it yet
        backend.publish(entry(id(7), "inline_card", tappable, "home_top", "limits" to obj("stop_after_tap" to true)))
        refetch()
        quiesce()
        closeScreen()
        // A new launch of the app: only what the phone remembers of the message counts
        MessagesRuntime.resetForTests()
        com.clikgate.messages.internal.manifest.Messages.resetForTests()
        com.clikgate.messages.internal.manifest.Messages.wireForTests = true
        com.clikgate.messages.internal.manifest.Messages.clock = { now }
        ClikgateMessages.registerAction("open_kyc") { }
        start()
        awaitMessage("the published message, which nobody has tapped")
        assertFalse(Safety.liveSessions().single().ref.preview)
    }

    @Test
    fun aPreviewLeavesNoTraceInWhatThePhoneRemembersOfTheMessage() {
        // One message a day for a person, and today's was seen
        val day = obj("limits" to obj("per_day" to 1))
        backend.publish(entry(id(1), "inline_card", card, "home_top"), settings = day)
        start()
        awaitMessage()
        watch(1_400)
        await(what = "today's view") { eventsMade("inapp_view").size == 1 }
        pairPhone()
        backend.publish(draft(), settings = day, extra = asked(7))
        refetch()
        await(what = "the preview") { Safety.liveSessions().any { it.ref.preview } }
        watch(1_400)
        await(what = "the preview's view") { eventsMade("inapp_view").size == 2 }
        // A second place on the screen, where the message is published with no view left for today: having been
        // previewed in this session doesn't count as "already showing", so the limit holds
        val column = place.parent as android.view.ViewGroup
        val second = com.clikgate.messages.ClikgatePlaceView(controller.get())
        second.placeKey = "home_bottom"
        column.addView(second, android.widget.LinearLayout.LayoutParams(android.view.ViewGroup.LayoutParams.MATCH_PARENT, android.view.ViewGroup.LayoutParams.WRAP_CONTENT))
        backend.publish(entry(id(7), "inline_card", card, "home_bottom"), settings = day)
        refetch()
        await(what = "the published message read") { Safety.liveSessions().none { it.ref.preview } }
        quiesce()
        settle(400)
        assertEquals("its limit holds", 0, second.childCount)
        assertEquals("today's message and the preview were seen, and nothing else", 2, eventsMade("inapp_view").size)
        assertTrue(eventsMade("inapp_view").last().getBoolean("preview"))
    }

    @Test
    fun aPreviewSignedForAnotherPhoneOrSentToAPhoneThatIsNotPairedIsNeverShown() {
        // Not paired: a preview that reaches this phone all the same is not for it
        backend.publish(draft(), extra = asked(7))
        start()
        decided()
        assertEquals(0, place.childCount)
        await(what = "the report") { skipped().isNotEmpty() }
        assertEquals(listOf(id(7) + ":signature_invalid:wrong_device"), skipped())
        assertNull("no picture is ever taken on a phone that isn't paired", MessagePictures.take(place))

        // Paired, and the preview is one signed for another phone of the same organisation
        pairPhone()
        backend.previewFor = "pvw_another_phone_0123456789"
        backend.publish(draft(8), extra = asked(8, stamp = "2026-11-30T10:02:00Z"))
        refetch()
        await(what = "the second report") { skipped().size == 2 }
        assertEquals(id(8) + ":signature_invalid:wrong_device", skipped().last())
        assertEquals(0, place.childCount)

        // Signed for this phone: shown
        backend.previewFor = null
        backend.publish(draft(9), extra = asked(9, stamp = "2026-11-30T10:03:00Z"))
        refetch()
        awaitMessage()
        assertEquals(id(9), Safety.liveSessions().single().ref.messageId)
        settle(1_500)
        assertTrue("nothing was sent for the previews that were refused", backend.previews.none { it.details.getString("message_id") != id(9) })
        assertEquals(2, skipped().size)
    }

    @Test
    fun nothingClikgateSendsMakesAPhoneAPreviewPhone() {
        // A phone becomes a preview phone only by what its user does on it. Here Clikgate (or whoever sits between)
        // says in every way it can that the phone is paired: a preview ID, a draft signed for that ID, a request to
        // show it now, and fields that say "paired"
        val named = "pvw_" + "a".repeat(32)
        backend.previewFor = named
        backend.publish(
            draft(),
            extra = asked(7).put("paired", true).put("preview_id", named).put("pairing", obj("paired" to true, "preview_id" to named, "paired_until" to 4_102_444_800_000L)),
        )
        start()
        decided()
        assertFalse(MessagesRuntime.gate.isPaired)
        assertNull(MessagesRuntime.gate.previewId)
        assertEquals("the draft isn't shown", 0, place.childCount)
        // The answer about a link that opened the app can't do it either
        backend.arrival = obj("message_ids" to com.clikgate.messages.testkit.Layouts.arr(id(7)), "values" to obj(), "paired" to true, "preview_id" to named)
        controller.pause().stop()
        idle()
        controller.start().resume()
        controller.windowFocusChanged(true)
        refetch()
        decided()
        assertFalse(MessagesRuntime.gate.isPaired)
        assertNull(MessagesRuntime.gate.previewId)
        assertEquals(0, place.childCount)
        // And nothing of it was kept: the next launch isn't one either
        val kept = java.io.File(app.noBackupFilesDir, com.clikgate.messages.internal.safety.StateStore.FILE_NAME)
        val state = if (kept.exists()) JSONObject(kept.readText()) else JSONObject()
        assertFalse("$state", state.has(ActivationGate.K_PREVIEW_ID) || state.has(ActivationGate.K_PAIRED_UNTIL) || state.has(ActivationGate.K_PAIRED_KEY))
        assertTrue("no pairing call was made by the phone itself", backend.pairings.isEmpty() && backend.clickPairings.isEmpty())
    }

    @Test
    fun aPreviewInTheStoreAppIsGoneWhenItsHalfHourIsOver() {
        start()
        pairPhone()
        backend.publish(draft(), extra = asked(7))
        refetch()
        awaitMessage()
        // A minute before its end it is still there when the place is asked again
        pass(29 * 60_000L)
        MessagesRuntime.invalidate()
        quiesce()
        assertEquals(1, place.childCount)
        // Past its end: it goes, without a new manifest
        pass(61_000L)
        MessagesRuntime.invalidate()
        await(what = "the preview to go") { place.childCount == 0 }
        assertTrue("it ran out on the phone: nothing to report", skipped().isEmpty())
        // The same signed preview, sent again after its end, is not taken
        backend.publish(draft(), extra = asked(7, stamp = "2026-11-30T10:40:00Z"))
        refetch()
        await(what = "the report") { skipped().isNotEmpty() }
        assertEquals(listOf(id(7) + ":signature_invalid:expired"), skipped())
        quiesce()
        assertEquals(0, place.childCount)
    }

    @Test
    fun aPreviewOnScreenLeavesAtItsEndWithNoAnswerFromTheServerAndNothingAskingAgain() {
        start()
        pairPhone()
        // Signed to end some seconds from now
        backend.previewEnds = (Messages.clock() + 12_000L) / 1000
        backend.publish(draft(), extra = asked(7))
        refetch()
        awaitMessage()
        // The network goes: no answer says anything any more, and nothing asks the place again
        backend.online = false
        await(30_000, "the preview to leave at its end") { place.childCount == 0 }
        assertTrue("it ran out on the phone: nothing to report", skipped().isEmpty())
    }

    @Test
    fun aPreviewLeavesAPhoneThatIsNoLongerAPreviewPhone() {
        start()
        pairPhone()
        // A preview that, for the test's sake, was signed for longer than a pairing lasts
        backend.previewEnds = (Messages.clock() + 200 * 86_400_000L) / 1000
        backend.publish(draft(), extra = asked(7))
        refetch()
        awaitMessage()
        // Ninety-one days with no preview: the pairing has run out. The app comes to the front, with no network
        controller.pause().stop()
        idle()
        backend.online = false
        now += 91 * 86_400_000L
        assertFalse("paired for ninety days after its last preview", MessagesRuntime.gate.isPaired)
        controller.start().resume()
        controller.windowFocusChanged(true)
        await(30_000, "the preview to go from a phone that isn't a preview phone any more") { place.childCount == 0 }
        assertTrue("nothing failed: the phone's time as a preview phone was over", skipped().isEmpty())
    }

    @Test
    fun whatTheDashboardAsksToShowNowIsObeyedOnlyOnAPairedPhone() {
        // A published pop-up that comes up on a screen this app never shows
        fun popup(n: Int) = entry(id(n), "dialog", dialog, null, "trigger" to obj("type" to "screen_view", "screen" to "checkout"))
        // The app from the store, not paired: "show it now" in its manifest means nothing to it
        backend.publish(popup(3), extra = asked(3, mode = "show_now"))
        start()
        decided()
        assertNull("a phone that isn't paired obeys no instruction to show a message", frame())
        assertFalse(MessagesRuntime.overlayShowing)

        // Paired, with its live key: only a preview signed for this phone comes up at once; a published message
        // keeps to its own moment
        pairPhone()
        backend.publish(popup(3), extra = asked(3, mode = "show_now", stamp = "2026-11-30T10:02:00Z"))
        refetch()
        decided()
        assertNull("in the app from the store only a preview is shown on request", frame())
        backend.publish(entry(id(4), "dialog", dialog, null, "preview" to true), extra = asked(4, stamp = "2026-11-30T10:03:00Z"))
        refetch()
        await(15_000, "the previewed pop-up") { frame() != null && MessagesRuntime.overlayShowing }
        assertTrue(Safety.liveSessions().single { it.ref.placeKey == null }.ref.preview)
    }

    @Test
    fun whatTheDashboardAskedToShowNowIsNotShownAgainFromTheStoredManifestAtTheNextStart() {
        fun popup(n: Int) = entry(id(n), "dialog", dialog, null, "trigger" to obj("type" to "screen_view", "screen" to "checkout"))
        // A paired test phone is asked to show a published Test message now, and shows it
        start(sdkKey = "cg_sdk_test_0123456789")
        pairPhone()
        backend.publish(popup(3), extra = asked(3, mode = "show_now"))
        refetch()
        await(15_000, "the pop-up the dashboard asked for") { frame() != null && MessagesRuntime.overlayShowing }
        // The app is closed and started again with no network: the manifest it kept still says "show now"
        closeApp()
        backend.online = false
        start(sdkKey = "cg_sdk_test_0123456789")
        quiesce()
        settle(500)
        assertTrue("still a preview phone", MessagesRuntime.gate.isPaired)
        assertNull("a request to show now is for the moment it was made, not for every start after it", frame())
        assertFalse(MessagesRuntime.overlayShowing)
        // Asked again in a manifest that comes fresh: obeyed
        backend.online = true
        backend.publish(popup(3), extra = asked(3, mode = "show_now", stamp = "2026-11-30T10:09:00Z"))
        refetch()
        await(15_000, "the pop-up, asked for afresh") { frame() != null && MessagesRuntime.overlayShowing }
    }

    @Test
    fun aResetOfTheLimitsCountsOnAPairedTestPhoneAndNowhereElse() {
        val once = entry(id(1), "inline_card", card, "home_top", "limits" to obj("max_per_person" to 1))
        // The reset's time as a manifest writes it (whole seconds), just after everything counted so far
        fun reset(stamp: String) = obj("limits_reset_at" to java.time.Instant.ofEpochSecond(Messages.clock() / 1000 + 1).toString(), "generated_at" to stamp)
        /** The message is seen once, and at the next start it is not shown again: its limit is used up. */
        fun seenOnce(sdkKey: String) {
            val before = eventsMade("inapp_view").size
            backend.publish(once)
            start(sdkKey = sdkKey)
            awaitMessage()
            watch(1_600)
            await(what = "the view") { eventsMade("inapp_view").size == before + 1 }
            closeApp()
            start(sdkKey = sdkKey)
            quiesce()
            settle(400)
            assertEquals("seen once, as often as it may be", 0, place.childCount)
        }
        // The app from the store: a manifest that says "reset the limits" resets nothing
        seenOnce("cg_sdk_live_0123456789")
        backend.publish(once, extra = reset("2026-11-30T10:05:00Z"))
        refetch()
        decided()
        assertEquals("no reset in the app people have", 0, place.childCount)
        // A test build that isn't paired: nothing either
        closeApp()
        seenOnce("cg_sdk_test_0123456789")
        backend.publish(once, extra = reset("2026-11-30T10:06:00Z"))
        refetch()
        decided()
        assertEquals("no reset on a phone that isn't a paired test phone", 0, place.childCount)
        // Paired: the reset counts, and the message is shown again
        pairPhone()
        pass(2_000)
        backend.publish(once, extra = reset("2026-11-30T10:07:00Z"))
        refetch()
        awaitMessage("the message again, after the limits were reset for this paired test phone")
    }

    @Test
    fun aPairedTestPhoneIsShownAPublishedTestMessageOnRequestAndAnUnpairedOneIsNot() {
        fun popup(n: Int) = entry(id(n), "dialog", dialog, null, "trigger" to obj("type" to "screen_view", "screen" to "checkout"))
        backend.publish(popup(3), extra = asked(3, mode = "show_now"))
        start(sdkKey = "cg_sdk_test_0123456789")
        decided()
        assertNull("not paired", frame())
        pairPhone()
        backend.publish(popup(3), extra = asked(3, mode = "show_now", stamp = "2026-11-30T10:02:00Z"))
        refetch()
        await(15_000, "the pop-up the dashboard asked for") { frame() != null && MessagesRuntime.overlayShowing }
        assertFalse(Safety.liveSessions().single { it.ref.placeKey == null }.ref.preview)
    }
}
