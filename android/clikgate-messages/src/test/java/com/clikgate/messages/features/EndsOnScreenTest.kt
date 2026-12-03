@file:OptIn(com.clikgate.ClikgateInternalApi::class)

package com.clikgate.messages.features

import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.ClikgateMessagesHost
import com.clikgate.messages.ClikgatePlaceView
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.FaultHook
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.TestKeys
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * A message that is on the screen when its time ends doesn't stay there. The end it was signed for and the end of
 * its schedule come by the clock, with no word from the server: the add-on waits for the next of them, and looks
 * again after every answer of the server (also "nothing new"), when the app comes back to the front (also with no
 * network), and at a tap. A message's own limits ("at most N times", "stop after a tap") are different: they
 * count when a showing starts, and never take a message away while it is being read.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class EndsOnScreenTest : FeatureTest() {
    private val ran = CopyOnWriteArrayList<String>()
    private val card = message(
        container("root", heading(), text(), button(action = obj("type" to "custom", "key" to "open_kyc")), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")),
    )
    private val dialog = message(container("root", heading(), text(), button(action = obj("type" to "custom", "key" to "open_kyc"))), "match_app")

    private fun frame(): OverlayFrameView? {
        val c = content()
        return (0 until c.childCount).map { c.getChildAt(it) }.filterIsInstance<OverlayFrameView>().lastOrNull()
    }

    private fun awaitPopUp(): OverlayFrameView {
        await(15_000, "the pop-up message") { frame() != null && MessagesRuntime.overlayShowing }
        idle()
        return frame()!!
    }

    private fun skipped(): List<String> = eventsMade("inapp_render_skipped").map { it.getString("message_id") + ":" + it.getString("reason") }

    /** A time [ms] from now, as a schedule writes it (whole seconds). */
    private fun at(ms: Long): String = java.time.Instant.ofEpochSecond((Messages.clock() + ms) / 1000).toString()

    /** Every message is signed to end [ms] from now, whatever its schedule says. */
    private fun signedToEndIn(ms: Long) {
        val end = (Messages.clock() + ms) / 1000
        backend.document = { it.put("not_after", end) }
    }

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

    private fun gone(what: String) {
        await(20_000, what) { place.childCount == 0 && place.visibility == View.GONE }
    }

    /** The app's own action that the messages' button runs. */
    @Before
    fun handler() {
        ClikgateMessages.registerAction("open_kyc") { ran.add("ran") }
    }

    // ------------------------------------------------------------------------------------------ the end by the clock

    @Test
    fun aMessageInAPlaceLeavesAtTheEndItWasSignedForWithNoWordFromTheServer() {
        signedToEndIn(7_000)
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        val asked = backend.manifestCalls.get()
        // Nothing is touched: the clock alone takes it away
        gone("the message to leave at the end it was signed for")
        assertEquals("the server wasn't asked again for it", asked, backend.manifestCalls.get())
        assertTrue("it ended, it didn't fail", skipped().isEmpty())
        assertTrue(Safety.liveSessions().isEmpty())
    }

    @Test
    fun aMessageLeavesWhenItsScheduleEndsThoughItsSignatureGoesOn() {
        backend.document = { it.put("not_after", JSONObject.NULL) }
        backend.publish(entry(id(1), "inline_card", card, "home_top", "schedule" to obj("ends_at" to at(7_000))))
        start()
        awaitMessage()
        gone("the message to leave at its schedule's end")
        assertTrue(skipped().isEmpty())
    }

    @Test
    fun aMessageWhoseStartComesWhileTheAppIsOpenAppearsThen() {
        backend.publish(entry(id(1), "inline_card", card, "home_top", "schedule" to obj("starts_at" to at(6_000))))
        start()
        await(what = "the manifest") { backend.manifestCalls.get() >= 1 }
        quiesce()
        assertEquals("not before its start", 0, place.childCount)
        val asked = backend.manifestCalls.get()
        awaitMessage("the message, at its start", 20_000)
        assertEquals(asked, backend.manifestCalls.get())
    }

    @Test
    fun anAnswerThatSaysNothingIsNewStillTakesAnEndedMessageOff() {
        signedToEndIn(10 * 60_000L)
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        // The phone's clock moves past the end with the add-on's own timer still far off (a phone that slept, a
        // clock that was set): the next answer of the server, which only says "nothing new", is a reason to look
        now += 11 * 60_000L
        val unchanged = backend.notModified.get()
        refetch()
        gone("the ended message to leave after the answer")
        assertTrue("the answer was \"nothing new\"", backend.notModified.get() > unchanged)
    }

    @Test
    fun whenTheAppComesBackToTheFrontWithNoNetworkAnEndedMessageIsTakenOff() {
        signedToEndIn(10 * 60_000L)
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        // Away over the end, and back with the network gone
        controller.pause().stop()
        idle()
        backend.online = false
        now += 11 * 60_000L
        controller.start().resume()
        controller.windowFocusChanged(true)
        gone("the ended message to be gone from the screen the app comes back to")
        assertTrue(skipped().isEmpty())
    }

    @Test
    fun aPopUpLeavesWhenItsTimeIsOverAndNobodyDismissedIt() {
        signedToEndIn(7_000)
        backend.publish(entry(id(3), "dialog", dialog, null, "trigger" to obj("type" to "app_open")))
        start()
        awaitPopUp()
        await(20_000, "the pop-up to leave at the end it was signed for") { frame() == null && !MessagesRuntime.overlayShowing }
        settle(300)
        assertTrue("the person closed nothing", eventsMade("inapp_dismiss").isEmpty())
        assertTrue(skipped().isEmpty())
    }

    @Test
    fun aPopUpLeavesWhenTheNextManifestNoLongerListsItsMessage() {
        backend.publish(entry(id(3), "dialog", dialog, null, "trigger" to obj("type" to "app_open")))
        start()
        awaitPopUp()
        // The team stopped the message: the next manifest lists another one, and not this
        backend.publish(entry(id(1), "inline_card", card, "home_top"), extra = obj("generated_at" to "2026-11-30T10:05:00Z"))
        refetch()
        await(15_000, "the pop-up to leave with its message") { frame() == null && !MessagesRuntime.overlayShowing }
        awaitMessage("the message that is published now")
        settle(300)
        assertTrue("the person closed nothing", eventsMade("inapp_dismiss").isEmpty())
        assertTrue("it was stopped, it didn't fail: ${skipped()}", skipped().isEmpty())
    }

    @Test
    fun aPopUpLeavesWhenTheKeyThatSignedItIsRevoked() {
        // Signed with the organisation's main key alone
        backend.signers = listOf(com.clikgate.messages.testkit.TestKeys.LIVE)
        backend.publish(entry(id(3), "dialog", dialog, null, "trigger" to obj("type" to "app_open")))
        start()
        awaitPopUp()
        // The key is exposed and revoked: the words it signed don't stay in front of anybody
        backend.revoke(com.clikgate.messages.testkit.TestKeys.LIVE)
        refetch()
        await(15_000, "the pop-up to leave when its key is revoked") { frame() == null && !MessagesRuntime.overlayShowing }
        settle(300)
        assertTrue("the person closed nothing", eventsMade("inapp_dismiss").isEmpty())
    }

    /**
     * A cold start. The phone holds the manifest of its last launch, with a dialog for the app's opening, and asks
     * for the fresh one. The dialog is being prepared from the stored manifest, and held there, when the fresh
     * manifest arrives with what the team did meanwhile ([meanwhile]). No dialog may come up.
     */
    private fun coldStartWithAPopUpOnItsWay(meanwhile: () -> Unit) {
        backend.publish(entry(id(3), "dialog", dialog, null, "trigger" to obj("type" to "app_open")))
        // The last launch had no screen in front: the manifest was stored, and nothing was shown or counted
        start(screen = false)
        await(what = "the manifest of the last launch") { backend.manifestCalls.get() >= 1 }
        quiesce()
        closeApp()
        // The app registers its action again, as it does at every start
        handler()
        meanwhile()
        val preparing = CountDownLatch(1)
        val goOn = CountDownLatch(1)
        val first = AtomicBoolean(true)
        // The dialog's preparation is held open
        Guard.faults = FaultHook { site ->
            if (site == GuardSite.PLAN && first.compareAndSet(true, false)) {
                preparing.countDown()
                goOn.await(20, TimeUnit.SECONDS)
            }
        }
        // ...and so is the answer to the call for the fresh manifest
        val answer = CountDownLatch(1)
        backend.manifestGate = answer
        try {
            start()
            await(what = "the dialog to be prepared from the stored manifest") { preparing.count == 0L }
            assertTrue("it is on its way", MessagesRuntime.overlayShowing)
            assertNull(frame())
            // The fresh manifest arrives
            answer.countDown()
            await(what = "the pop-up to be given up while it is still being prepared") { !MessagesRuntime.overlayShowing }
        } finally {
            answer.countDown()
            goOn.countDown()
            Guard.faults = null
        }
        quiesce()
        settle(500)
        assertNull("no dialog came up", frame())
        assertFalse(MessagesRuntime.overlayShowing)
        assertTrue("nothing of it was seen", eventsMade("inapp_view").none { it.optString("message_id") == id(3) })
        assertTrue(Safety.liveSessions().none { it.ref.messageId == id(3) })
    }

    @Test
    fun aPopUpOnItsWayAtAColdStartDoesNotComeUpWhenTheFreshManifestNoLongerListsItsMessage() {
        coldStartWithAPopUpOnItsWay {
            // The team stopped the message, and published another
            backend.publish(entry(id(1), "inline_card", card, "home_top"), extra = obj("generated_at" to "2026-11-30T10:05:00Z"))
        }
        awaitMessage("the message the fresh manifest lists")
        assertTrue("it was stopped, it didn't fail: ${skipped()}", skipped().isEmpty())
    }

    @Test
    fun aPopUpOnItsWayAtAColdStartDoesNotComeUpWhenTheFreshManifestRevokesItsKey() {
        // Signed with the organisation's main key alone
        backend.signers = listOf(TestKeys.LIVE)
        coldStartWithAPopUpOnItsWay { backend.revoke(TestKeys.LIVE) }
    }

    @Test
    fun aPopUpDoesNotComeBackOnARebuiltScreenWhenItsMessageWasStoppedMeanwhile() {
        backend.publish(entry(id(3), "dialog", dialog, null, "trigger" to obj("type" to "app_open")))
        start()
        awaitPopUp()
        // The system takes the screen down to build it again (a rotation): the pop-up is to come back on the new one
        org.robolectric.util.ReflectionHelpers.setField(controller.get(), "mChangingConfigurations", true)
        closeScreen()
        idle()
        assertFalse(MessagesRuntime.overlayShowing)
        // Meanwhile the team stopped the message. Nothing is up and nothing is on its way when the phone hears of it
        backend.publish(entry(id(1), "inline_card", card, "home_top"), extra = obj("generated_at" to "2026-11-30T10:05:00Z"))
        refetch()
        await(what = "the fresh manifest") { backend.manifestCalls.get() >= 2 }
        quiesce()
        // The rebuilt screen comes to the front: the pop-up is asked once more before its views go up
        screen()
        awaitMessage("the message that is published now")
        quiesce()
        settle(500)
        assertNull("the stopped pop-up didn't come back", frame())
        assertFalse(MessagesRuntime.overlayShowing)
        assertTrue(Safety.liveSessions().none { it.ref.messageId == id(3) })
    }

    /** The heading of the pop-up that is up, as it is drawn. */
    private fun popUpHeading(): String? {
        var level = listOf<View>(frame() ?: return null)
        while (level.isNotEmpty()) {
            level.filterIsInstance<MessageSurfaceView>().firstOrNull()?.let { return it.viewOf("h")?.contentDescription?.toString() }
            level = level.flatMap { v -> if (v is ViewGroup) (0 until v.childCount).map { v.getChildAt(it) } else emptyList() }
        }
        return null
    }

    /** The words of a message's next version: another heading. */
    private fun newWords(): JSONObject = obj("en" to JSONObject(Layouts.TEXTS).put("heading", "A new offer"))

    @Test
    fun aPopUpLeavesWhenTheKeyThatSignedItIsRevokedThoughANewerVersionOfItsMessageIsListed() {
        // Signed with the organisation's main key alone
        backend.signers = listOf(TestKeys.LIVE)
        backend.publish(entry(id(3), "dialog", dialog, null, "trigger" to obj("type" to "app_open")))
        start()
        awaitPopUp()
        // The key is exposed. The organisation revokes it and publishes the message again as a new version, signed
        // with its backup key
        backend.revoke(TestKeys.LIVE)
        backend.signers = listOf(TestKeys.BACKUP)
        backend.publish(entry(id(3), "dialog", dialog, null, "trigger" to obj("type" to "app_open"), "version" to 2, "translations" to newWords()))
        refetch()
        // What is up was signed with the revoked key: it leaves, though its message is listed
        await(15_000, "the pop-up signed with the revoked key to leave") { frame() == null && !MessagesRuntime.overlayShowing }
        settle(300)
        assertTrue("the person closed nothing", eventsMade("inapp_dismiss").isEmpty())
        assertTrue("the new version was taken: ${skipped()}", skipped().isEmpty())
    }

    @Test
    fun aPopUpSignedWithBothKeysStaysWhenTheMainKeyIsRevoked() {
        // The organisation's signer has both keys loaded: the message carries both signatures
        backend.publish(entry(id(3), "dialog", dialog, null, "trigger" to obj("type" to "app_open")))
        start()
        val up = awaitPopUp()
        backend.revoke(TestKeys.LIVE)
        refetch()
        val memory = java.io.File(app.noBackupFilesDir, "clikgate_messages/signing-live.json")
        await(what = "the revocation to be remembered") { memory.isFile && memory.readText().contains(TestKeys.LIVE.keyId) }
        quiesce()
        settle(300)
        // The same version is listed and the backup key's signature holds: nothing needed signing again
        assertTrue("the pop-up that was up is still up", frame() === up && MessagesRuntime.overlayShowing)
        assertTrue(skipped().isEmpty())
    }

    @Test
    fun aPopUpThatIsUpStaysAsItIsWhenItsMessageIsEdited() {
        backend.publish(
            entry(id(1), "inline_card", card, "home_top"),
            entry(id(3), "dialog", dialog, null, "trigger" to obj("type" to "app_open")),
        )
        start()
        awaitMessage()
        val up = awaitPopUp()
        assertEquals("Fund your wallet", popUpHeading())
        // The team edits both messages: new versions, with another heading
        backend.publish(
            entry(id(1), "inline_card", card, "home_top", "version" to 2, "translations" to newWords()),
            entry(id(3), "dialog", dialog, null, "trigger" to obj("type" to "app_open"), "version" to 2, "translations" to newWords()),
        )
        refetch()
        // The place draws its new version, so the phone has the new manifest
        await(15_000, "the place to show the new version") { place.childCount == 1 && surface().viewOf("h")?.contentDescription == "A new offer" }
        quiesce()
        settle(300)
        // The pop-up is not changed under the person: the same views, the same words, the version it came up as
        assertTrue("the pop-up that was up is still up", frame() === up && MessagesRuntime.overlayShowing)
        assertEquals("Fund your wallet", popUpHeading())
        assertEquals(1, Safety.liveSessions().single { it.ref.placeKey == null }.ref.version)
        assertTrue("nothing was closed", eventsMade("inapp_dismiss").isEmpty())
        assertTrue(skipped().isEmpty())
    }

    @Test
    fun aMessageInAPlaceIsDrawnAgainWhenANewVersionOfItComes() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        assertEquals("Fund your wallet", surface().viewOf("h")!!.contentDescription)
        // The team edits the message
        backend.publish(entry(id(1), "inline_card", card, "home_top", "version" to 2, "translations" to newWords()))
        refetch()
        await(15_000, "the place to show the new version") { place.childCount == 1 && surface().viewOf("h")?.contentDescription == "A new offer" }
        quiesce()
        assertEquals("what is in the place is the new version", listOf(2), Safety.liveSessions().map { it.ref.version })
        assertTrue(skipped().isEmpty())
    }

    @Test
    fun aTapOnAMessageWhoseTimeIsOverOpensNothingCountsForNothingAndTakesItOff() {
        signedToEndIn(10 * 60_000L)
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        surface().viewOf("btn")!!.performClick()
        idle()
        assertEquals("in its time the button works", listOf("ran"), ran.toList())
        await(what = "the tap") { eventsMade("inapp_tap").size == 1 }
        // The end passes unnoticed; then a finger lands on the button
        now += 11 * 60_000L
        surface().viewOf("btn")!!.performClick()
        idle()
        settle(300)
        assertEquals("after its time nothing is run", listOf("ran"), ran.toList())
        assertEquals("and no tap is counted", 1, eventsMade("inapp_tap").size)
        gone("the message to be taken off by the tap that found it over")
    }

    @Test
    fun whenTheSigningMemoryCantBeSavedNothingIsShownUntilItCan() {
        // A message in a place and a pop-up, signed with the organisation's main key alone
        backend.signers = listOf(TestKeys.LIVE)
        backend.publish(
            entry(id(1), "inline_card", card, "home_top"),
            entry(id(3), "dialog", dialog, null, "trigger" to obj("type" to "app_open")),
        )
        start()
        awaitMessage()
        awaitPopUp()
        quiesce()
        // The phone's storage is full: what it remembers of revoked keys and of versions can't be written
        val memory = java.io.File(app.noBackupFilesDir, "clikgate_messages/signing-live.json")
        assertTrue("the memory of the first manifest is there", memory.isFile)
        val full = java.io.File(memory.path + ".tmp")
        assertTrue(full.mkdirs())
        // The main key is revoked
        backend.revoke(TestKeys.LIVE)
        refetch()
        // The revocation couldn't be written, and still nothing the revoked key signed stays in front of anybody
        await(15_000, "the pop-up to leave") { frame() == null && !MessagesRuntime.overlayShowing }
        gone("the message in the place to leave")
        assertTrue("the person closed nothing", eventsMade("inapp_dismiss").isEmpty())
        assertFalse("nothing was written", memory.readText().contains(TestKeys.LIVE.keyId))
        // The same answer again changes nothing while the memory can't be written
        refetch()
        quiesce()
        settle(300)
        assertEquals(0, place.childCount)
        // There is room again. The server has nothing new to say, but the phone asks for the manifest whole, so
        // the revocation is written now
        assertTrue(full.delete())
        val unchanged = backend.notModified.get()
        refetch()
        await(what = "the revocation to be remembered") { memory.readText().contains(TestKeys.LIVE.keyId) }
        quiesce()
        assertEquals("asked for whole, not for what is new", unchanged, backend.notModified.get())
        assertEquals("what the revoked key signed stays away", 0, place.childCount)
        // Signed again with the backup key, the message is back in its place
        backend.signers = listOf(TestKeys.BACKUP)
        refetch()
        awaitMessage("the message signed with the backup key")
    }

    @Test
    fun aTapOnAPopUpWhoseTimeIsOverClosesItAndOpensNothing() {
        signedToEndIn(10 * 60_000L)
        backend.publish(entry(id(3), "dialog", dialog, null, "trigger" to obj("type" to "app_open")))
        start()
        val up = awaitPopUp()
        now += 11 * 60_000L
        (up.findViewWithTag<View>("btn") ?: error("the pop-up's button")).performClick()
        idle()
        await(what = "the pop-up to close") { frame() == null && !MessagesRuntime.overlayShowing }
        assertTrue("nothing was run", ran.isEmpty())
        assertTrue(eventsMade("inapp_tap").isEmpty())
    }

    // ------------------------------------------------------------------------------------------ a message's own limits

    private fun newScreen() {
        closeScreen()
        screen()
        quiesce()
        settle(400)
    }

    @Test
    fun aMessageShownAtMostOnceStaysWhileItIsBeingReadAndIsNotThereOnTheNextScreen() {
        val once = "limits" to obj("max_per_person" to 1, "per_day" to 50, "per_week" to 200)
        backend.publish(entry(id(1), "inline_card", card, "home_top", once))
        start()
        val shown = awaitMessage()
        watch(1_400)
        await(what = "its one view") { eventsMade("inapp_view").size == 1 }
        // Whatever asks the place again while it is on screen (an image that arrived, a new manifest, a new
        // language) finds the message it is showing: it isn't taken from under the person's eyes
        MessagesRuntime.invalidate()
        quiesce()
        backend.publish(entry(id(1), "inline_card", card, "home_top", once), entry(id(2), "inline_card", card, "elsewhere"))
        refetch()
        await(what = "the new manifest") { backend.manifestCalls.get() >= 2 }
        quiesce()
        settle(400)
        assertEquals(1, place.childCount)
        assertTrue("the very views it had", place.getChildAt(0) === shown)
        assertEquals(View.VISIBLE, place.visibility)
        assertEquals(1, eventsMade("inapp_view").size)
        // The next screen is a new showing: there is none left
        newScreen()
        assertEquals("shown once already", 0, place.childCount)
        assertEquals(View.GONE, place.visibility)
        assertEquals(1, eventsMade("inapp_view").size)
    }

    @Test
    fun aMessageThatStopsAfterATapStaysOnTheScreenItWasTappedOnAndIsGoneFromTheNext() {
        backend.publish(entry(id(1), "inline_card", card, "home_top", "limits" to obj("stop_after_tap" to true, "per_day" to 50, "per_week" to 200)))
        start()
        val shown = awaitMessage()
        surface().viewOf("btn")!!.performClick()
        idle()
        await(what = "the tap") { eventsMade("inapp_tap").size == 1 }
        quiesce()
        settle(400)
        assertEquals(listOf("ran"), ran.toList())
        assertTrue("it stays where the person tapped it", place.childCount == 1 && place.getChildAt(0) === shown)
        newScreen()
        assertEquals("tapped before", 0, place.childCount)
    }

    @Test
    fun aMessageShownOnceGoesOnInAPlaceItsHostTakesOutAndPutsBackAndNotInANewOne() {
        val once = "limits" to obj("max_per_person" to 1, "per_day" to 50, "per_week" to 200)
        backend.publish(entry(id(1), "inline_card", card, "home_top", once))
        start()
        ClikgateMessagesHost.keepShowing(place)
        awaitMessage()
        watch(1_400)
        await(what = "its one view") { eventsMade("inapp_view").size == 1 }
        // The host makes its view tree again: the same showing goes on, though the message has had its one view
        val column = place.parent as ViewGroup
        column.removeView(place)
        idle()
        val next = ClikgatePlaceView(controller.get())
        ClikgateMessagesHost.keepShowing(next)
        next.placeKey = "home_top"
        column.addView(next, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        place = next
        awaitMessage("the message in the place that came back")
        watch(1_600)
        assertEquals("the same showing: still one view", 1, eventsMade("inapp_view").size)
        // A place that comes after the few seconds a showing waits for its place would start a new showing, and
        // there is none left
        column.removeView(place)
        idle()
        watch(6_000)
        val late = ClikgatePlaceView(controller.get())
        late.placeKey = "home_top"
        column.addView(late, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        place = late
        quiesce()
        settle(400)
        assertEquals(0, place.childCount)
        assertFalse(place.visibility == View.VISIBLE)
        assertEquals(1, eventsMade("inapp_view").size)
    }
}
