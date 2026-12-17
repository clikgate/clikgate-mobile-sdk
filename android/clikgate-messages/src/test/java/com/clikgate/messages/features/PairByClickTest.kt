package com.clikgate.messages.features

import android.app.AlertDialog
import android.content.DialogInterface
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.internal.gate.ActivationGate
import com.clikgate.messages.internal.gate.Compatibility
import com.clikgate.messages.internal.gate.OpenedLink
import com.clikgate.messages.internal.gate.PairByClick
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.StateStore
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FakeCore
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.TestKeys
import java.io.File
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowDialog
import org.robolectric.shadows.ShadowToast

/**
 * Pairing by the dashboard's pairing link. The QR code of "Preview on my phone" is a Clikgate link; it opens the
 * app, the Clikgate SDK takes it like any link, and the add-on finds it in what the SDK says of the last link (its
 * attribution metadata). A link alone pairs nothing: the person is asked on the phone first, and only "Pair" sends
 * the click to Clikgate. Any other link causes nothing at all, also while nothing is published.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class PairByClickTest : FeatureTest() {
    // What the SDK names after the pairing link opened the app: a link ID and a click ID no other link has
    private val pairing = OpenedLink("clk_0000000000ABCDEFGHJKMNPQRS", "lnk_PAIR0123456789ABCDEFGHJKMN")
    private val second = OpenedLink("clk_0000000000TVWXYZ0123456789", "lnk_PAIRZYXWVTSRQPNMKJHGFEDCBA")
    // ...and after any other Clikgate link
    private val ordinary = OpenedLink("clk_01JD3X9K4Q8ZV5T2N6R7W0YBCE", "lnk_01JD3X9K4Q8ZV5T2N6R7W0YBCF")
    private val card = message(container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")))
    private val stateFile: File get() = File(app.noBackupFilesDir, StateStore.FILE_NAME)

    /** The app as people have it from the store, with nothing published: the add-on is asleep. */
    private fun startAsleep(keys: Boolean = true, opened: OpenedLink? = null): FakeCore {
        core = FakeCore(feature = false, sdkKey = "cg_sdk_live_0123456789", apiBaseUrl = backend.url, sdkVersion = "android/" + Compatibility.SDK_MIN)
        core.opened = opened
        MessagesRuntime.core = core
        animations(false)
        if (keys) ClikgateMessages.setSigningKeys(TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
        idle()
        return core
    }

    /** The app's first screen comes to the front, named as the phone names the app. */
    private fun open() {
        app.applicationInfo.nonLocalizedLabel = "PayEase"
        screen()
        controller.get().applicationInfo.nonLocalizedLabel = "PayEase"
    }

    /** The app goes to the background and comes back. */
    private fun awayAndBack() {
        controller.pause().stop()
        idle()
        controller.start().resume()
        controller.windowFocusChanged(true)
        idle()
    }

    /** The app is closed and started again: what the phone saved is all that is left. */
    private fun relaunch(opened: OpenedLink?): FakeCore {
        quiesce()
        closeScreen()
        idle()
        MessagesRuntime.resetForTests()
        MessageThreads.resetForTests()
        MessagesRuntime.clock = { Messages.clock() }
        return startAsleep(opened = opened)
    }

    private fun awaitQuestion(what: String = "the question"): AlertDialog {
        await(what = what) { pairingQuestion() != null }
        return pairingQuestion()!!
    }

    /** Every look the add-on takes after the app came to the front has been taken, and nothing is asked. */
    private fun notAsked(what: String) {
        advance(26_000)
        settle(300)
        assertNull(what, pairingQuestion())
    }

    private fun saved(): JSONObject = if (stateFile.exists()) JSONObject(stateFile.readText()) else JSONObject()

    /** The add-on says nothing more on the phone than its one question: no second window, no passing line. */
    private fun nothingMoreSaid() {
        assertNull("no passing line on screen", ShadowToast.getTextOfLatestToast())
        assertEquals("one question, and no other dialog", 1, ShadowDialog.getShownDialogs().size)
    }

    @Test
    fun aPairingLinkIsToldFromEveryOtherLinkByItsIds() {
        assertTrue(PairByClick.isPairingLink(pairing.linkId))
        assertTrue(PairByClick.isPairingClick(pairing.clickId))
        assertTrue(PairByClick.isPairingLink(second.linkId))
        assertTrue(PairByClick.isPairingClick(second.clickId))
        // An ordinary link's ID never holds an I, so none begins with lnk_PAIR
        for (other in listOf(
            ordinary.linkId, "", "lnk_PAIR", "lnk_PAIR0123456789ABCDEFGHJKM", "lnk_PAIR0123456789ABCDEFGHJKMNP", "lnk_pair0123456789ABCDEFGHJKMN",
            "lnk_PAIR0123456789ABCDEFGHJKMI", "lnk_PAIR0123456789ABCDEFGHJKML", "lnk_PAIR0123456789ABCDEFGHJKMO", "lnk_PAIR0123456789ABCDEFGHJKMU",
            "lnk_PAIR0123456789abcdefghjkmn", "LNK_PAIR0123456789ABCDEFGHJKMN", " lnk_PAIR0123456789ABCDEFGHJKM", "lnk_PAIR0123456789ABCDEFGHJK-N",
            "clk_PAIR0123456789ABCDEFGHJKMN", "lnk_PAIR0123456789ABCDEFGHJKM١",
        )) assertFalse(other, PairByClick.isPairingLink(other))
        // A pairing link's click is one of time zero, which no click of a person is
        for (other in listOf(
            ordinary.clickId, "", "clk_0000000000", "clk_0000000000ABCDEFGHJKMNPQR", "clk_0000000000ABCDEFGHJKMNPQRST", "clk_0000000001ABCDEFGHJKMNPQRS",
            "clk_0000000000ABCDEFGHIKMNPQRS", "clk_0000000000abcdefghjkmnpqrs", "lnk_0000000000ABCDEFGHJKMNPQRS", "CLK_0000000000ABCDEFGHJKMNPQRS",
        )) assertFalse(other, PairByClick.isPairingClick(other))
    }

    @Test
    fun noLinkAndAnyOtherLinkCauseNothingAtAllWhileNothingIsPublished() {
        startAsleep()
        open()
        notAsked("no link brought the person")
        for (other in listOf(
            ordinary,
            // A pairing link's ID with a person's click, and a click of time zero under an ordinary link: neither is one
            OpenedLink(ordinary.clickId, pairing.linkId), OpenedLink(pairing.clickId, ordinary.linkId),
            OpenedLink(pairing.clickId, "lnk_PAIR0123456789ABCDEFGHJKMI"), OpenedLink("", ""),
        )) {
            core.opened = other
            awayAndBack()
            notAsked("${other.linkId} is no pairing link")
        }
        assertTrue("the SDK was asked which link it was", core.linkLooks.get() > 0)
        assertTrue("no call was made: ${backend.calls.map { it.first }}", backend.calls.isEmpty())
        assertFalse("no file was made", stateFile.exists())
        assertFalse(File(app.noBackupFilesDir, "clikgate_messages").exists())
        assertTrue("no thread but the one look for a saved pairing: ${MessageThreads.threadsStarted}", MessageThreads.threadsStarted <= 1)
        assertFalse(MessagesRuntime.active)
        assertNull("nothing was said on screen", ShadowToast.getTextOfLatestToast())
        assertTrue("and nothing was asked", ShadowDialog.getShownDialogs().isEmpty())
    }

    @Test
    fun aPairingLinkAsksThePersonFirstAndOnlyPairMakesThePhoneAPreviewPhone() {
        startAsleep(opened = pairing)
        open()
        val question = awaitQuestion()
        // The question names the app and says what pairing does; the link alone has sent and changed nothing
        val shown = shadowOf(question)
        assertEquals("Pair this phone to preview drafts?", shown.title.toString())
        assertEquals(
            "PayEase will show drafts of in-app messages on this phone when its team sends them here from Clikgate. Nothing else changes. Pair only if you asked for this.",
            shown.message.toString(),
        )
        assertEquals("Pair", question.getButton(DialogInterface.BUTTON_POSITIVE).text.toString())
        assertEquals("Not now", question.getButton(DialogInterface.BUTTON_NEGATIVE).text.toString())
        settle(300)
        assertTrue("nothing is sent before the person has said yes", backend.calls.isEmpty())
        assertFalse(MessagesRuntime.gate.isPaired)
        assertFalse(MessagesRuntime.active)
        // "Pair"
        question.getButton(DialogInterface.BUTTON_POSITIVE).performClick()
        await(what = "the pairing call") { backend.clickPairings.size == 1 }
        val sent = backend.clickPairings.single()
        assertEquals(pairing.clickId, sent.getString("click_id"))
        assertEquals(pairing.linkId, sent.getString("link_id"))
        assertTrue("a preview ID the phone made itself: $sent", Regex("^pvw_[a-z2-7]{32}$").matches(sent.getString("preview_id")))
        assertTrue("the phone's model, for whoever confirms it in the dashboard", sent.getString("device_model").isNotBlank())
        assertEquals("nothing else goes with it", setOf("click_id", "device_model", "link_id", "preview_id"), sent.keys().asSequence().toSet())
        await(what = "the phone to be a preview phone") { MessagesRuntime.gate.isPaired }
        assertEquals(sent.getString("preview_id"), MessagesRuntime.gate.previewId)
        // It is awake for previews, though nothing is published
        await(what = "the add-on to wake for previews") { MessagesRuntime.active }
        quiesce()
        nothingMoreSaid()
        assertEquals("the pairing is kept", sent.getString("preview_id"), saved().getString(ActivationGate.K_PREVIEW_ID))
        assertEquals("and so is the click that was answered", pairing.clickId, saved().getString(ActivationGate.K_PAIR_CLICK))
        // The SDK goes on naming that click: it is never asked about again, nor sent again
        awayAndBack()
        notAsked("the click has had its answer")
        assertEquals(1, backend.clickPairings.size)
    }

    @Test
    fun aPairingLinksClickIsNeverAskedAboutAsAnArrival() {
        // Messages are switched on, so the add-on asks Clikgate what the link that opened the app brings
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        var click = pairing.clickId
        var reads = 0
        Messages.clickId = {
            reads++
            click
        }
        start()
        awaitMessage()
        val seen = reads
        core.opened = pairing
        awayAndBack()
        advance(700)
        val question = awaitQuestion()
        // The link that opened the app has been looked at, and the question is still unanswered
        await(what = "the look at the link that opened the app") { reads > seen }
        settle(400)
        assertTrue("nothing is sent for a pairing click before the person has answered", backend.arrivals.isEmpty())
        question.getButton(DialogInterface.BUTTON_POSITIVE).performClick()
        await(what = "the phone to be a preview phone") { MessagesRuntime.gate.isPaired }
        // ...nor after: the click brings a pairing, and no message
        val before = reads
        awayAndBack()
        await(what = "the next look") { reads > before }
        settle(400)
        assertTrue("a pairing click is never asked about", backend.arrivals.isEmpty())
        // The click of any other link is asked about as before
        click = ordinary.clickId
        awayAndBack()
        await(what = "the arrival call for an ordinary link") { backend.arrivals.toList() == listOf(ordinary.clickId) }
    }

    @Test
    fun aPreviewSentToAPhonePairedByLinkIsShown() {
        // The app has messages switched on; the pairing link brings the person back to it
        start()
        core.opened = pairing
        awayAndBack()
        advance(700)
        awaitQuestion().getButton(DialogInterface.BUTTON_POSITIVE).performClick()
        await(what = "the phone to be a preview phone") { MessagesRuntime.gate.isPaired }
        quiesce()
        // The dashboard sends a draft, signed for the preview ID this phone made
        assertEquals(MessagesRuntime.gate.previewId, backend.previewId)
        val draft = entry(id(7), "inline_card", card, "home_top", "preview" to true, "fingerprint" to "b".repeat(64))
        backend.publish(draft, extra = obj("show_now" to obj("message_id" to id(7), "mode" to "preview", "honour_rules" to false), "generated_at" to "2026-11-30T10:01:00Z"))
        refetch()
        awaitMessage("the preview")
        assertEquals(id(7), Safety.liveSessions().single().ref.messageId)
        // Unpairing takes it off the screen at once
        ClikgateMessages.unpair()
        await(what = "the preview to leave an unpaired phone") { place.childCount == 0 }
        await(what = "the call that says so") { backend.unpairings.size == 1 }
    }

    @Test
    fun notNowSendsNothingAndTheSameClickIsNeverAskedAboutAgain() {
        startAsleep(opened = pairing)
        open()
        awaitQuestion().getButton(DialogInterface.BUTTON_NEGATIVE).performClick()
        settle(300)
        assertNull(pairingQuestion())
        assertTrue("nothing was sent", backend.calls.isEmpty())
        assertFalse(MessagesRuntime.gate.isPaired)
        nothingMoreSaid()
        // Back in front, with the SDK still naming that click: not asked
        awayAndBack()
        notAsked("the person said no to this click")
        // Nor after the app was closed and started again
        relaunch(opened = pairing)
        open()
        notAsked("the answer is remembered from one launch to the next")
        assertTrue(backend.calls.isEmpty())
        // The pairing link opened again is a new click, and a new question
        core.opened = second
        awayAndBack()
        advance(700)
        awaitQuestion("the question for the new click")
    }

    @Test
    fun aQuestionThePersonClosesCountsAsNo() {
        startAsleep(opened = pairing)
        open()
        // Back, or a tap beside the question
        awaitQuestion().cancel()
        settle(300)
        assertNull(pairingQuestion())
        assertTrue(backend.calls.isEmpty())
        awayAndBack()
        notAsked("closing the question was an answer")
        quiesce()
        assertEquals(pairing.clickId, saved().getString(ActivationGate.K_PAIR_CLICK))
    }

    @Test
    fun aClickThatClikgateRefusesIsNotAskedAboutAgain() {
        // Used before, older than its ten minutes, or never a pairing click: one answer for all of them
        backend.clickPairingStatus = 404
        startAsleep(opened = pairing)
        open()
        awaitQuestion().getButton(DialogInterface.BUTTON_POSITIVE).performClick()
        await(what = "the pairing call") { backend.clickPairings.size == 1 }
        quiesce()
        assertFalse(MessagesRuntime.gate.isPaired)
        assertFalse(MessagesRuntime.active)
        nothingMoreSaid()
        assertFalse("no preview ID is kept for a pairing that didn't happen", saved().has(ActivationGate.K_PREVIEW_ID))
        awayAndBack()
        notAsked("the click is spent")
        relaunch(opened = pairing)
        open()
        notAsked("also in the next launch")
        assertEquals("it was sent once", 1, backend.clickPairings.size)
    }

    @Test
    fun whenNoAnswerComesTheClickIsAskedAboutAgainTheNextTimeTheAppIsStarted() {
        backend.online = false
        startAsleep(opened = pairing)
        open()
        awaitQuestion().getButton(DialogInterface.BUTTON_POSITIVE).performClick()
        await(what = "the call that gets no answer") { backend.refused.get() >= 1 }
        quiesce()
        assertFalse(MessagesRuntime.gate.isPaired)
        // Not again and again while the app runs
        awayAndBack()
        notAsked("asked once in a launch")
        quiesce()
        assertFalse("nothing is known about the click, so nothing is kept of it", saved().has(ActivationGate.K_PAIR_CLICK))
        // The next launch, with the network back: asked again, and this time it pairs
        backend.online = true
        relaunch(opened = pairing)
        open()
        awaitQuestion("the question again").getButton(DialogInterface.BUTTON_POSITIVE).performClick()
        await(what = "the phone to be a preview phone") { MessagesRuntime.gate.isPaired }
        assertEquals(pairing.clickId, backend.clickPairings.single().getString("click_id"))
        val first = backend.clickPairings.single().getString("preview_id")
        assertEquals(first, MessagesRuntime.gate.previewId)
    }

    @Test
    fun aPhoneThatCouldNotShowAPreviewIsNotAsked() {
        // No signing keys: no preview could ever be shown, so the click isn't spent on this phone
        startAsleep(keys = false, opened = pairing)
        open()
        notAsked("without signing keys there is nothing to pair for")
        assertTrue(backend.calls.isEmpty())
        // The app gives its keys later: the same click is asked about then
        ClikgateMessages.setSigningKeys(TestKeys.PUBLIC)
        awayAndBack()
        advance(700)
        awaitQuestion("the question once the app has its keys").getButton(DialogInterface.BUTTON_NEGATIVE).performClick()
        settle(200)
        // An app that switched in-app messages off isn't asked either
        ClikgateMessages.setEnabled(false)
        core.opened = second
        awayAndBack()
        notAsked("in-app messages are switched off in the app")
        assertTrue(backend.calls.isEmpty())
    }

    @Test
    fun aQuestionGoesWithItsScreenAndIsAskedAgainOnTheNext() {
        startAsleep(opened = pairing)
        open()
        awaitQuestion()
        // The screen closes under the question (the app moved on, the phone was turned)
        closeScreen()
        idle()
        assertNull("the question went with its screen", pairingQuestion())
        settle(200)
        assertTrue("no answer was given: nothing is sent and nothing is kept", backend.calls.isEmpty())
        assertFalse(saved().has(ActivationGate.K_PAIR_CLICK))
        // The next screen: asked again, and the answer counts
        open()
        advance(700)
        awaitQuestion("the question on the next screen").getButton(DialogInterface.BUTTON_POSITIVE).performClick()
        await(what = "the phone to be a preview phone") { MessagesRuntime.gate.isPaired }
        assertEquals(1, backend.clickPairings.size)
    }

    @Test
    fun aPairingLinkThatComesWhileTheAppIsOpenIsFoundAfterTheSdkHasAskedAboutIt() {
        startAsleep()
        open()
        // The SDK is still asking Clikgate about the link when the add-on first looks
        advance(700)
        settle(100)
        assertNull(pairingQuestion())
        core.opened = pairing
        // The next look finds it
        advance(1_500)
        awaitQuestion()
    }

    @Test
    fun anSdkThatCannotSayWhichLinkItWasPairsNothingAndBreaksNothing() {
        startAsleep(opened = pairing)
        core.noLinkCall = true
        open()
        notAsked("the SDK has no such call")
        assertTrue("it was asked, and that broke nothing", core.linkLooks.get() > 0)
        assertTrue(backend.calls.isEmpty())
        // An SDK the add-on doesn't start with at all isn't even asked
        relaunch(opened = pairing)
        core.tooOldToAsk = true
        open()
        notAsked("the add-on doesn't run with this SDK")
        assertEquals(0, core.linkLooks.get())
    }

    @Test
    fun unpairingTellsClikgateEvenOnceRepeatedErrorsHaveStoppedTheAddOn() {
        startAsleep(opened = pairing)
        open()
        awaitQuestion().getButton(DialogInterface.BUTTON_POSITIVE).performClick()
        await(what = "the phone to be a preview phone") { MessagesRuntime.gate.isPaired }
        await(what = "the add-on to wake for previews") { MessagesRuntime.active }
        quiesce()
        val had = MessagesRuntime.gate.previewId!!
        // The add-on stops for this launch: no call of its own goes out any more
        repeat(Safety.BREAKER_FAILURES) { Safety.onFailure(null, com.clikgate.messages.internal.safety.SkipReason.INTERNAL_ERROR, expected = false) }
        assertTrue(Safety.tripped)
        quiesce()
        val before = backend.calls.size
        // But the person has the phone forgotten: that is theirs to ask, and Clikgate hears of it
        ClikgateMessages.unpair()
        await(what = "the phone to forget its pairing") { !MessagesRuntime.gate.isPaired }
        await(what = "the call that says so") { backend.unpairings.size == 1 }
        assertEquals(had, backend.unpairings.single().getString("preview_id"))
        quiesce()
        settle(2_500)
        quiesce()
        assertEquals("and it is the only call made", before + 1, backend.calls.size)
    }

    @Test
    fun unpairingForgetsThePhoneAndTellsClikgate() {
        startAsleep(opened = pairing)
        open()
        awaitQuestion().getButton(DialogInterface.BUTTON_POSITIVE).performClick()
        await(what = "the phone to be a preview phone") { MessagesRuntime.gate.isPaired }
        await(what = "the add-on to wake for previews") { MessagesRuntime.active }
        quiesce()
        val had = MessagesRuntime.gate.previewId!!
        ClikgateMessages.unpair()
        await(what = "the phone to forget its pairing") { !MessagesRuntime.gate.isPaired }
        assertNull(MessagesRuntime.gate.previewId)
        // Clikgate is told which phone it was
        await(what = "the call that says so") { backend.unpairings.size == 1 }
        assertEquals(had, backend.unpairings.single().getString("preview_id"))
        assertEquals(setOf("preview_id"), backend.unpairings.single().keys().asSequence().toSet())
        // Awake only for previews, the add-on is asleep again
        await(what = "the add-on to sleep again") { !MessagesRuntime.active }
        quiesce()
        assertFalse("nothing of the pairing is kept", saved().has(ActivationGate.K_PREVIEW_ID) || saved().has(ActivationGate.K_PAIRED_UNTIL) || saved().has(ActivationGate.K_PAIRED_KEY))
        // In the next launch it is no preview phone, and the old click doesn't pair it again by itself
        relaunch(opened = pairing)
        open()
        notAsked("the click was answered before")
        assertFalse(MessagesRuntime.gate.isPaired)
        // Unpairing a phone that isn't paired says nothing to anybody
        ClikgateMessages.unpair()
        settle(300)
        assertEquals(1, backend.unpairings.size)
        assertNotEquals("", had)
    }

    @Test
    fun aPhoneIsUnpairedAlsoWhenClikgateCannotBeTold() {
        startAsleep(opened = pairing)
        open()
        awaitQuestion().getButton(DialogInterface.BUTTON_POSITIVE).performClick()
        await(what = "the phone to be a preview phone") { MessagesRuntime.gate.isPaired }
        quiesce()
        backend.online = false
        ClikgateMessages.unpair()
        await(what = "the phone to forget its pairing") { !MessagesRuntime.gate.isPaired }
        quiesce()
        assertFalse(saved().has(ActivationGate.K_PREVIEW_ID))
        assertTrue(backend.unpairings.isEmpty())
    }
}
