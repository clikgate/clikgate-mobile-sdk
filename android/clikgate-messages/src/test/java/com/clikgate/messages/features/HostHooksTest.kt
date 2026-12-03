@file:OptIn(com.clikgate.ClikgateInternalApi::class)

package com.clikgate.messages.features

import android.app.Activity
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.ClikgateMessagesHost
import com.clikgate.messages.ClikgatePlaceView
import com.clikgate.messages.internal.blocks.Fonts
import com.clikgate.messages.internal.gate.Compatibility
import com.clikgate.messages.internal.host.OverlayFrameView
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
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
import java.util.concurrent.CopyOnWriteArrayList
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * What a package that puts the add-on into an app made with another framework (React Native, Flutter) asks of it
 * beyond an app's own calls: a start with a screen already in front, who wraps it, its version and why it is off,
 * a place or a tap failed from outside, a place's height, one showing across a remount, a pairing link, fonts as
 * files; and, for an app that is one window, whether pop-ups may come up and which screen a place sits on.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class HostHooksTest : FeatureTest() {
    private val card = message(container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")))
    private val dialog = message(container("root", heading(), text(), button()), "match_app")
    private val custom = message(container("root", heading(), button(action = obj("type" to "custom", "key" to "open_kyc", "values" to obj("step" to "bvn")))))

    private fun frame(): OverlayFrameView? {
        val c = content()
        return (0 until c.childCount).map { c.getChildAt(it) }.filterIsInstance<OverlayFrameView>().lastOrNull()
    }

    private fun skipped(): List<String> = eventsMade("inapp_render_skipped").map { it.getString("message_id") + ":" + it.getString("reason") }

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

    /** A screen with nothing of the add-on in it, already in front before the add-on is started. */
    private fun plainScreen(): Activity {
        controller = Robolectric.buildActivity(Activity::class.java)
        val activity = controller.get()
        activity.setContentView(LinearLayout(activity))
        controller.setup()
        controller.windowFocusChanged(true)
        idle()
        return activity
    }

    /** The app as its host sets it up, without starting the add-on. */
    private fun prepared(sdkKey: String = "cg_sdk_live_0123456789") {
        core = FakeCore(feature = true, sdkKey = sdkKey, apiBaseUrl = backend.url, sdkVersion = "android/" + Compatibility.SDK_MIN)
        MessagesRuntime.core = core
        animations(false)
        ClikgateMessages.setSigningKeys(TestKeys.PUBLIC)
    }

    @Test
    fun startedWithAScreenAlreadyInFrontTheAddOnLearnsOfItOnlyWhenItIsToldSo() {
        backend.publish(entry(id(3), "dialog", dialog, null, "trigger" to obj("type" to "app_open")))
        // The app's first screen is up; then its host starts the add-on, as an app does (the screen's own start
        // and its coming to the front were before that, and aren't seen)
        prepared()
        val activity = plainScreen()
        ClikgateMessages.attach(app)
        await(what = "the module to wake") { MessagesRuntime.active }
        await(what = "the manifest") { backend.manifestCalls.get() >= 1 }
        quiesce()
        settle(400)
        assertNull("no screen is known: a pop-up has nowhere to open", MessagesRuntime.tracker.current)
        assertNull(frame())
        // Started for that screen: it counts as started and in front, and the pop-up opens over it
        ClikgateMessagesHost.attach(activity)
        await(15_000, "the pop-up over the screen that was already there") { frame() != null && MessagesRuntime.overlayShowing }
        assertTrue(MessagesRuntime.tracker.current === activity)
        assertTrue(MessagesRuntime.tracker.foreground)
        // Told again, nothing happens twice; and the screen's own callbacks go on as ever
        ClikgateMessagesHost.attach(activity)
        idle()
        assertEquals(1, (0 until content().childCount).count { content().getChildAt(it) is OverlayFrameView })
        controller.pause().stop()
        idle()
        assertFalse(MessagesRuntime.tracker.foreground)
    }

    @Test
    fun theAddOnSaysItsVersionAndInOneWordWhyItIsOff() {
        assertEquals(Compatibility.ENGAGE, ClikgateMessagesHost.version)
        assertEquals(Compatibility.SDK_MIN, ClikgateMessagesHost.requiresSdk)
        assertEquals("not looked at yet", "unknown", ClikgateMessagesHost.offReason())
        assertNull(ClikgateMessagesHost.refusal())
        // Nothing published
        core = FakeCore(feature = false, apiBaseUrl = backend.url)
        MessagesRuntime.core = core
        ClikgateMessages.setSigningKeys(TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
        settle(300)
        assertEquals("not_published", ClikgateMessagesHost.offReason())
        // Switched off by the app
        ClikgateMessages.setEnabled(false)
        idle()
        assertEquals("disabled_in_code", ClikgateMessagesHost.offReason())
        ClikgateMessages.setEnabled(true)
        // On
        core.feature = true
        MessagesRuntime.gate.evaluate()
        await(what = "the module to wake") { MessagesRuntime.active }
        assertNull(ClikgateMessagesHost.offReason())
        assertNull(ClikgateMessagesHost.refusal())
    }

    @Test
    fun aClikgateSdkTheAddOnDoesNotWorkWithIsNamedInTheRefusal() {
        core = FakeCore(feature = true, apiBaseUrl = backend.url, sdkVersion = "android/1.9.0")
        MessagesRuntime.core = core
        ClikgateMessages.setSigningKeys(TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
        await(what = "the refusal") { ClikgateMessagesHost.refusal() != null }
        assertEquals("sdk_version", ClikgateMessagesHost.offReason())
        val line = ClikgateMessagesHost.refusal()!!
        assertTrue(line, line.startsWith("Clikgate Engage ${Compatibility.ENGAGE} needs Clikgate SDK ${Compatibility.SDK_MIN} or later; this app has 1.9.0."))
    }

    @Test
    fun aWrapperIsNamedInWhatClikgateIsToldAboutVersionsAndInAPhonePreview() {
        // Not a name, not versions: nothing changes
        assertFalse(ClikgateMessagesHost.setWrapper("React Native", "3.0.0", "2.1.8"))
        assertFalse(ClikgateMessagesHost.setWrapper("react-native", "three", "2.1.8"))
        assertFalse(ClikgateMessagesHost.setWrapper("react-native", "3.0.0", "2.1.8\r\nX-Evil: 1"))
        assertFalse(ClikgateMessagesHost.setWrapper("react-native", "3.0.0", ""))
        assertNull(Compatibility.wrapper)
        assertTrue(ClikgateMessagesHost.setWrapper("react-native", "3.0.0", "2.2.0"))

        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        // The app's Clikgate SDK is the React Native package (2.3.1), over the Android SDK
        core = FakeCore(feature = true, sdkKey = "cg_sdk_test_0123456789", apiBaseUrl = backend.url, sdkVersion = "react-native/2.3.1",
            nativeSdkVersion = "android/" + Compatibility.SDK_MIN)
        MessagesRuntime.core = core
        animations(false)
        screen()
        ClikgateMessages.setSigningKeys(TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
        await(what = "the module to wake") { MessagesRuntime.active }
        await(what = "the manifest call") { backend.headers.isNotEmpty() }
        val headers = backend.headers.first().mapKeys { it.key.lowercase() }
        // The add-on's own versions are what they are: it runs on the Clikgate SDK for Android, and that pair has to fit
        assertEquals(Compatibility.ENGAGE, headers["clikgate-engage-version"])
        assertEquals(Compatibility.SDK_MIN, headers["clikgate-engage-requires-sdk"])
        // Beside them, the package the app's developer installs and updates, and what it needs
        assertEquals("react-native/3.0.0", headers["clikgate-engage-wrapper"])
        assertEquals("2.2.0", headers["clikgate-engage-wrapper-requires-sdk"])
        await(15_000, "the setup report") { backend.reports.isNotEmpty() }
        val report = backend.reports.last()
        assertEquals(Compatibility.ENGAGE, report.getString("engage_version"))
        assertEquals(Compatibility.SDK_MIN, report.getString("requires_clikgate_sdk"))
        assertEquals("the Android SDK the add-on runs on", Compatibility.SDK_MIN, report.getString("clikgate_sdk_version"))
        assertFalse("the report takes no field it doesn't know", report.has("wrapper"))

        // A phone preview says which framework drew the message
        pairPhone()
        val fingerprint = "c".repeat(64)
        backend.publish(entry(id(7), "inline_card", card, "home_top", "preview" to true, "fingerprint" to fingerprint),
            extra = obj("show_now" to obj("message_id" to id(7), "mode" to "preview", "honour_rules" to false)))
        refetch()
        await(what = "the preview in the place") { place.childCount == 1 && Safety.liveSessions().any { it.ref.preview } }
        await(15_000, "the phone preview") { backend.previews.isNotEmpty() }
        assertEquals("react_native", backend.previews.single().details.getString("framework"))
    }

    @Test
    fun withoutAWrapperNothingAboutVersionsChanges() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        val headers = backend.headers.first().mapKeys { it.key.lowercase() }
        assertEquals(Compatibility.ENGAGE, headers["clikgate-engage-version"])
        assertEquals(Compatibility.SDK_MIN, headers["clikgate-engage-requires-sdk"])
        assertFalse(headers.containsKey("clikgate-engage-wrapper"))
        assertFalse(headers.containsKey("clikgate-engage-wrapper-requires-sdk"))
        assertEquals("android", Compatibility.framework)
    }

    @Test
    fun aPlaceFailedFromOutsideComesDownIsReportedOnceAndStaysAwayForTheLaunch() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        ClikgateMessagesHost.fail(place, "render_failed")
        await(what = "the place to empty") { place.childCount == 0 && place.visibility == View.GONE }
        await(what = "the report") { skipped().isNotEmpty() }
        assertEquals(listOf(id(1) + ":render_failed"), skipped())
        // It doesn't come back in this launch, and failing an empty place is nothing
        MessagesRuntime.invalidate()
        refetch()
        quiesce()
        settle(300)
        assertEquals(0, place.childCount)
        ClikgateMessagesHost.fail(place, "render_failed")
        settle(200)
        assertEquals(1, skipped().size)
    }

    @Test
    fun aPlaceThatRotatesSeveralMessagesFailsAsOneFailureOfItsHost() {
        // Three messages in a place that rotates them
        backend.publish(
            entry(id(1), "inline_card", card, "home_top"), entry(id(2), "inline_card", card, "home_top"), entry(id(3), "inline_card", card, "home_top"),
            settings = obj("rotating_places" to org.json.JSONArray().put("home_top")),
        )
        start()
        await(what = "the three messages") { place.childCount == 1 && Safety.liveSessions().size == 3 }
        ClikgateMessagesHost.fail(place, "render_failed")
        await(what = "the place to empty") { place.childCount == 0 }
        await(what = "the three reports") { skipped().size == 3 }
        assertEquals(setOf(id(1) + ":render_failed", id(2) + ":render_failed", id(3) + ":render_failed"), skipped().toSet())
        // One failure of the host's, not three: in-app messages go on in this launch
        assertFalse("the breaker stays closed", Safety.tripped)
        assertTrue(MessagesRuntime.active)
    }

    @Test
    fun aReasonThatIsNotOneOfTheSharedOnesIsReportedAsAFailedRender() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        ClikgateMessagesHost.fail(place, "the JavaScript threw: TypeError at line 3")
        await(what = "the report") { skipped().isNotEmpty() }
        assertEquals(listOf(id(1) + ":render_failed"), skipped())
    }

    @Test
    fun aCustomActionsHandlerThatFailsLaterIsReportedAsAFailedTap() {
        val got = CopyOnWriteArrayList<Map<String, String>>()
        ClikgateMessages.registerAction("open_kyc") { got.add(it) }
        backend.publish(entry(id(1), "inline_card", custom, "home_top"))
        start()
        awaitMessage()
        // A failure nobody tapped for means nothing
        ClikgateMessagesHost.actionFailed("open_kyc")
        settle(200)
        assertTrue(skipped().isEmpty())
        surface().viewOf("btn")!!.performClick()
        await(what = "the handler") { got.size == 1 }
        // The handler ran in its host's own time and failed there: another action's failure isn't this tap's
        ClikgateMessagesHost.actionFailed("another_action")
        settle(200)
        assertTrue(skipped().isEmpty())
        ClikgateMessagesHost.actionFailed("open_kyc")
        await(what = "the failed tap") { skipped().isNotEmpty() }
        assertEquals(listOf(id(1) + ":action_failed"), skipped())
        // Said twice, reported once; and the message stays
        ClikgateMessagesHost.actionFailed("open_kyc")
        settle(200)
        assertEquals(1, skipped().size)
        assertEquals(1, place.childCount)
    }

    @Test
    fun anActionRegisteredAfterTheMessagesWereReadMakesItsMessageShow() {
        backend.publish(entry(id(1), "inline_card", custom, "home_top"))
        start()
        await(what = "the report") { skipped().isNotEmpty() }
        assertEquals(listOf(id(1) + ":action_unavailable"), skipped())
        quiesce()
        assertEquals(0, place.childCount)
        // Its host registers the action now (a screen of its own came up): no new manifest is needed
        val calls = backend.manifestCalls.get()
        val got = CopyOnWriteArrayList<Map<String, String>>()
        ClikgateMessages.registerAction("open_kyc") { got.add(it) }
        awaitMessage("the message, now that its action is there")
        assertEquals(calls, backend.manifestCalls.get())
        surface().viewOf("btn")!!.performClick()
        await(what = "the handler") { got.size == 1 }
        assertEquals(mapOf("step" to "bvn"), got[0])
        // Registered again, or another action: nothing is drawn again for it
        val shown = place.getChildAt(0)
        ClikgateMessages.registerAction("open_kyc") { }
        ClikgateMessages.registerAction("something_else") { }
        quiesce()
        assertTrue(place.getChildAt(0) === shown)
    }

    /** Takes the place out of its screen and puts a new one with the same name in. */
    private fun remount(keep: Boolean): ClikgatePlaceView {
        val column = place.parent as ViewGroup
        column.removeView(place)
        idle()
        val next = ClikgatePlaceView(controller.get())
        if (keep) ClikgateMessagesHost.keepShowing(next)
        next.placeKey = "home_top"
        column.addView(next, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        place = next
        return next
    }

    @Test
    fun aPlaceItsHostTakesOutAndPutsBackGoesOnWithTheShowingItLeftAndIsCountedOnce() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        ClikgateMessagesHost.keepShowing(place)
        awaitMessage()
        watch(1_400)
        await(what = "the view") { eventsMade("inapp_view").size == 1 }
        // The host makes its view tree again (a fast refresh, a tab switched and switched back): the same place
        // with the same message, back at once
        remount(keep = true)
        awaitMessage("the message in the place that came back")
        watch(1_600)
        assertEquals("the same showing: one view", 1, eventsMade("inapp_view").size)
    }

    @Test
    fun aPlaceOfAnAppsOwnScreenThatIsTakenOutAndPutBackIsANewShowingAsBefore() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        watch(1_400)
        await(what = "the view") { eventsMade("inapp_view").size == 1 }
        remount(keep = false)
        awaitMessage("the message in the new place")
        watch(1_600)
        await(what = "the second view") { eventsMade("inapp_view").size == 2 }
    }

    @Test
    fun aPlaceTellsItsHostTheHeightItNeedsOnceForEachChange() {
        val heard = CopyOnWriteArrayList<String>()
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        ClikgateMessagesHost.onHeight(place) { height, moving -> heard.add("$height:$moving") }
        val view = awaitMessage()
        await(what = "the height") { heard.isNotEmpty() }
        assertEquals("the message's own height, at rest (animations are off)", listOf("${view.height}:false"), heard.toList())
        assertTrue(view.height > 0)
        // Asked again for the same message: nothing new to say
        MessagesRuntime.invalidate()
        quiesce()
        assertEquals(1, heard.size)
        // The message goes: no room is needed any more
        backend.publish()
        refetch()
        await(what = "the place to empty") { place.childCount == 0 }
        await(what = "the height gone") { heard.size == 2 }
        assertEquals("0:false", heard[1])
        // Nobody listens any more
        ClikgateMessagesHost.onHeight(place, null)
        backend.publish(entry(id(1), "inline_card", card, "home_top", "version" to 2))
        refetch()
        val again = awaitMessage()
        settle(200)
        assertEquals(2, heard.size)
        // A host that starts listening to a place that already holds a message hears its height at once
        val late = CopyOnWriteArrayList<String>()
        ClikgateMessagesHost.onHeight(place) { height, moving -> late.add("$height:$moving") }
        assertEquals(listOf("${again.height}:false"), late.toList())
    }

    @Test
    fun aPlaceThatMovesToItsHeightSaysSoAndSaysWhenItIsThere() {
        val heard = CopyOnWriteArrayList<String>()
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        animations(true)
        ClikgateMessagesHost.onHeight(place) { height, moving -> heard.add("$height:$moving") }
        val view = awaitMessage()
        await(what = "the place to be there") { heard.size == 2 }
        assertEquals(listOf("${view.height}:true", "${view.height}:false"), heard.toList())
    }

    @Test
    fun aPairingLinkAsksThePersonFirstAndAnyOtherLinkIsLeftToTheApp() {
        start(sdkKey = "cg_sdk_test_0123456789")
        val answers = CopyOnWriteArrayList<Boolean>()
        // Not pairing links: nothing is asked, nothing is sent, nothing is answered, and the link is the app's
        for (other in listOf("https://payease.example/wallet", "payease://wallet/fund", "settings", "AB12CD34", "clikgate-pair:", "clikgate-pair:not a code!", "")) {
            assertFalse(other, ClikgateMessagesHost.pairFromLink(other) { answers.add(it) })
        }
        settle(300)
        assertNull(pairingQuestion())
        assertTrue(backend.pairings.isEmpty())
        assertTrue(answers.isEmpty())
        // The text of the dashboard's QR code, as the link that opened the app. The link alone pairs nothing: the
        // person is asked first, on a screen that names the app and says what pairing does
        assertTrue(ClikgateMessagesHost.pairFromLink("clikgate-pair:ab12cd34") { answers.add(it) })
        await(what = "the question") { pairingQuestion() != null }
        settle(300)
        assertTrue("nothing is sent before the person has said yes", backend.pairings.isEmpty())
        assertTrue(answers.isEmpty())
        assertFalse(MessagesRuntime.gate.isPaired)
        val shown = org.robolectric.Shadows.shadowOf(pairingQuestion())
        assertEquals("Pair this phone to preview drafts?", shown.title.toString())
        val words = shown.message.toString()
        assertTrue(words, words.contains(" will show drafts of in-app messages on this phone") && words.substringBefore(" will show drafts").isNotBlank())
        // "Not now": the phone isn't paired, and the code isn't spent
        pairingQuestion()!!.getButton(android.content.DialogInterface.BUTTON_NEGATIVE).performClick()
        await(what = "the answer") { answers.isNotEmpty() }
        assertEquals(listOf(false), answers.toList())
        assertNull(pairingQuestion())
        assertTrue(backend.pairings.isEmpty())
        // The link again, and "Pair" this time
        assertTrue(ClikgateMessagesHost.pairFromLink("clikgate-pair:ab12cd34") { answers.add(it) })
        await(what = "the question again") { pairingQuestion() != null }
        // While one question is up, another link asks nothing more and is answered no
        assertTrue(ClikgateMessagesHost.pairFromLink("clikgate-pair:zz99yy88") { answers.add(it) })
        await(what = "the second link's answer") { answers.size == 2 }
        assertEquals(listOf(false, false), answers.toList())
        pairingQuestion()!!.getButton(android.content.DialogInterface.BUTTON_POSITIVE).performClick()
        await(what = "the pairing") { answers.size == 3 }
        assertEquals(listOf(false, false, true), answers.toList())
        assertEquals("AB12CD34", backend.pairings.single().getString("code"))
        assertTrue(MessagesRuntime.gate.isPaired)
    }

    @Test
    fun aPairingLinkPairsNothingWhenNoScreenOfTheAppIsInFrontOrTheQuestionGoesWithItsScreen() {
        start(sdkKey = "cg_sdk_test_0123456789")
        val answers = CopyOnWriteArrayList<Boolean>()
        // The question is up, and its screen closes under it: no answer was given, so nothing is paired
        assertTrue(ClikgateMessagesHost.pairFromLink("clikgate-pair:ab12cd34") { answers.add(it) })
        await(what = "the question") { pairingQuestion() != null }
        closeScreen()
        idle()
        await(what = "the answer") { answers.isNotEmpty() }
        assertEquals(listOf(false), answers.toList())
        assertNull("the question went with its screen", pairingQuestion())
        // With no screen of the app in front there is nobody to ask
        assertTrue(ClikgateMessagesHost.pairFromLink("clikgate-pair:ab12cd34") { answers.add(it) })
        await(what = "the second answer") { answers.size == 2 }
        assertEquals(listOf(false, false), answers.toList())
        settle(300)
        assertTrue(backend.pairings.isEmpty())
        assertFalse(MessagesRuntime.gate.isPaired)
    }

    @Test
    fun fontsGivenAsFilesAreUsedEachForItsWeightAndAFileThatIsNotThereIsLeftOut() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        assertNull("the phone's own font", Fonts.faces)
        // A font file stands in for the app's own (one of the fonts the test runtime brings along)
        val bytes = javaClass.classLoader!!.getResourceAsStream("fonts/Arvo-Bold.ttf")
        assertTrue("a font file to try with", bytes != null)
        val file = java.io.File(app.cacheDir, "Arvo-Bold.ttf")
        file.writeBytes(bytes!!.readBytes())
        // ...and a file that is there but is no font
        val notAFont = java.io.File(app.cacheDir, "not-a-font.ttf")
        notAFont.writeText("this is not a font")
        ClikgateMessagesHost.setFontFiles(
            mapOf(700 to file.absolutePath, 400 to "/no/such/font.ttf", 450 to file.absolutePath, 300 to "fonts/not-in-the-assets.ttf", 500 to notAFont.absolutePath),
            "Inter",
        )
        await(what = "the fonts to be read") { Fonts.faces != null }
        assertEquals("only the weight whose file is a font", setOf(700), Fonts.faces!!.keys)
        assertTrue(Fonts.faces!![700] !== android.graphics.Typeface.DEFAULT)
        // The message is drawn again with it, and Clikgate is told the font's name
        awaitMessage()
        com.clikgate.messages.internal.safety.MessageThreads.onState { com.clikgate.messages.internal.manifest.Messages.report(null) }
        await(15_000, "the setup report with the font") { backend.reports.any { it.optJSONObject("theme")?.optString("font_family") == "Inter" } }
        val theme = backend.reports.last { it.optJSONObject("theme")?.optString("font_family") == "Inter" }.getJSONObject("theme")
        assertFalse(theme.getBoolean("system_font"))
        assertEquals("[700]", theme.getJSONArray("weights").toString())
        // Taken away again: the phone's own font
        ClikgateMessagesHost.setFontFiles(emptyMap(), null)
        await(what = "the fonts to go") { Fonts.faces == null }
        assertTrue(Safety.liveSessions().isNotEmpty())
        assertTrue(skipped().isEmpty())
    }

    @Test
    fun aThemeFontThatIsNotAFontIsLeftOutOnEveryAndroidVersionAndNothingIsLeftBehind() {
        // The add-on reads font files with the platform's own calls: `Resources.getFont` from Android 8, and
        // before it a copy of the resource read as a file. A resource that isn't a font gives no typeface, and the
        // phone's own font is used
        val theme = com.clikgate.messages.ClikgateMessageTheme(font = com.clikgate.messages.R.string.clikgate_msg_close)
        for (sdk in listOf(21, 23, 25, 26, 28, 35)) assertNull("Android API $sdk", theme.load(app, com.clikgate.messages.R.string.clikgate_msg_close, sdk))
        assertNull(theme.faces(app))
        assertTrue("no copy is left in the cache folder", app.cacheDir.listFiles().orEmpty().none { it.name.startsWith(".clikgate_font") })
    }

    @Test
    fun beforeAndroid8AFontIsReadFromACopyThatIsRemovedAgain() {
        val theme = com.clikgate.messages.ClikgateMessageTheme()
        val copy = java.io.File(app.cacheDir, ".clikgate_font_test")
        // A real font (one the test runtime brings along), as the app's resource would give it
        val font = javaClass.classLoader!!.getResourceAsStream("fonts/Arvo-Bold.ttf")!!.readBytes()
        assertTrue(font.size > 30_000)
        val face = theme.copied(copy) { java.io.ByteArrayInputStream(font) }
        assertTrue("the font's own typeface", face != null && face !== android.graphics.Typeface.DEFAULT)
        assertFalse("the copy is gone", copy.exists())
        // Bytes that are no font: no typeface, and no copy left either
        val none = try {
            theme.copied(copy) { java.io.ByteArrayInputStream("this is not a font".toByteArray()) }
        } catch (_: Throwable) {
            null
        }
        assertNull(none)
        assertFalse(copy.exists())
        // A resource that can't be opened: whoever asked gets no typeface (and nothing is left behind)
        var failed = false
        try {
            theme.copied(copy) { throw java.io.IOException("no such resource") }
        } catch (_: java.io.IOException) {
            failed = true
        }
        assertTrue(failed)
        assertFalse(copy.exists())
    }

    // ------------------------------------------------------------------- pop-ups only while the host lets them through

    private fun steps(): Map<String, Boolean> {
        var steps: Map<String, Boolean>? = null
        ClikgateMessages.checkSetup { list -> steps = list.associate { it.name to it.passed } }
        await(what = "the steps of the setup check") { steps != null }
        return steps!!
    }

    private fun awaitPopUp(what: String = "the pop-up message"): OverlayFrameView {
        await(15_000, what) { frame() != null && MessagesRuntime.overlayShowing }
        idle()
        return frame()!!
    }

    private fun noPopUp(what: String) {
        quiesce()
        settle(500)
        assertNull(what, frame())
        assertFalse(what, MessagesRuntime.overlayShowing)
    }

    private fun back(f: OverlayFrameView) {
        f.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, KeyEvent.KEYCODE_BACK))
        f.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, KeyEvent.KEYCODE_BACK))
        await(what = "the pop-up to go") { frame() == null && !MessagesRuntime.overlayShowing }
    }

    /** No limit of the organisation's stands in the way of a second pop-up: only its moment decides. */
    private fun manyPopUps() {
        backend.manifest.getJSONObject("settings").put("limits", obj("overlays_per_session" to 9, "per_day" to 9, "per_week" to 9))
    }

    private fun onOpen(n: Int) = entry(id(n), "dialog", dialog, null, "trigger" to obj("type" to "app_open"))
    private fun onScreen(n: Int, screen: String) = entry(id(n), "dialog", dialog, null, "trigger" to obj("type" to "screen_view", "screen" to screen))

    @Test
    fun inAnAppThatNeverSaysOtherwisePopUpsAreLetThrough() {
        assertTrue(ClikgateMessagesHost.popUpsAllowed)
        backend.publish(onOpen(3))
        start()
        awaitPopUp()
        assertTrue(steps()["overlay_host"]!!)
    }

    @Test
    fun whileItsHostLetsNoPopUpThroughNoneComesUpAndWhatWasDueComesWhenItDoes() {
        backend.publish(onOpen(3))
        // The host starts with its own overlay host not on the screen yet
        ClikgateMessagesHost.setPopUpsAllowed(false)
        assertFalse(ClikgateMessagesHost.popUpsAllowed)
        start()
        await(what = "the manifest") { backend.manifestCalls.get() >= 1 }
        noPopUp("nothing is presented over the app")
        assertFalse("Check my setup says the overlay host is missing", steps()["overlay_host"]!!)
        assertTrue("the message didn't fail: it waits", skipped().isEmpty())
        assertTrue(eventsMade("inapp_view").isEmpty())
        // The host's overlay host is on the screen now: what was due when the app opened comes up
        ClikgateMessagesHost.setPopUpsAllowed(true)
        assertTrue(ClikgateMessagesHost.popUpsAllowed)
        awaitPopUp("the pop-up, now that it is let through")
        assertTrue(steps()["overlay_host"]!!)
        watch(1_400)
        await(what = "its view") { eventsMade("inapp_view").size == 1 }
    }

    @Test
    fun aPopUpThatIsUpLeavesWhenItsHostTakesPopUpsBackAndNobodyDismissedIt() {
        backend.publish(onOpen(3))
        manyPopUps()
        start()
        awaitPopUp()
        watch(1_400)
        await(what = "its view") { eventsMade("inapp_view").size == 1 }
        // The host's overlay host leaves the screen (the app signs out, a checkout begins)
        ClikgateMessagesHost.setPopUpsAllowed(false)
        await(what = "the pop-up to leave") { frame() == null && !MessagesRuntime.overlayShowing }
        settle(400)
        assertTrue("the person closed nothing", eventsMade("inapp_dismiss").isEmpty())
        assertTrue("and nothing failed", skipped().isEmpty())
        assertTrue(Safety.liveSessions().none { it.ref.messageId == id(3) })
        // Told the same again, nothing more happens; and back on, the message that was seen isn't due again
        ClikgateMessagesHost.setPopUpsAllowed(false)
        ClikgateMessagesHost.setPopUpsAllowed(true)
        noPopUp("the app's opening was used when the message came up")
        assertEquals(1, eventsMade("inapp_view").size)
    }

    @Test
    fun aScreenNamedWhileNoPopUpIsLetThroughBringsItsMessageWhenTheHostIsBack() {
        backend.publish(onScreen(4, "wallet"))
        ClikgateMessagesHost.setPopUpsAllowed(false)
        start()
        await(what = "the manifest") { backend.manifestCalls.get() >= 1 }
        quiesce()
        // The app's first screen names itself before the host's overlay host is on the screen
        ClikgateMessages.setScreen("wallet")
        noPopUp("not while the host lets none through")
        ClikgateMessagesHost.setPopUpsAllowed(true)
        awaitPopUp("the message of the screen the app is on")
    }

    @Test
    fun aScreenTheAppHasLeftBringsNothingWhenTheHostIsBack() {
        backend.publish(onScreen(4, "wallet"))
        ClikgateMessagesHost.setPopUpsAllowed(false)
        start()
        await(what = "the manifest") { backend.manifestCalls.get() >= 1 }
        quiesce()
        ClikgateMessages.setScreen("wallet")
        quiesce()
        ClikgateMessages.setScreen("home")
        quiesce()
        ClikgateMessagesHost.setPopUpsAllowed(true)
        noPopUp("the app is on another screen now")
    }

    @Test
    fun aHostThatGoesAndComesBackOnOneScreenDoesNotBringThatScreensMessageTwice() {
        backend.publish(onScreen(4, "wallet"))
        manyPopUps()
        start()
        await(what = "the manifest") { backend.manifestCalls.get() >= 1 }
        quiesce()
        ClikgateMessages.setScreen("wallet")
        back(awaitPopUp("the screen's message"))
        // The host's view tree is made again: its overlay host leaves and is back at once, on the same screen
        ClikgateMessagesHost.setPopUpsAllowed(false)
        ClikgateMessagesHost.setPopUpsAllowed(true)
        noPopUp("the screen's moment was used when its message came up")
        // The next time the screen is named, it is due again as ever
        ClikgateMessages.setScreen("home")
        quiesce()
        ClikgateMessages.setScreen("wallet")
        awaitPopUp("the message on the next visit of its screen")
    }

    @Test
    fun aPopUpChosenJustBeforeItsHostTookPopUpsBackComesUpWhenTheHostIsBack() {
        backend.publish(onScreen(4, "wallet"))
        start()
        await(what = "the manifest") { backend.manifestCalls.get() >= 1 }
        quiesce()
        ClikgateMessages.setScreen("wallet")
        // The module has chosen the screen's message (its own thread); the screen hasn't been given it yet
        val chosen = java.util.concurrent.CountDownLatch(1)
        MessageThreads.onState { chosen.countDown() }
        assertTrue(chosen.await(5, java.util.concurrent.TimeUnit.SECONDS))
        ClikgateMessagesHost.setPopUpsAllowed(false)
        noPopUp("the host said no before it came up")
        assertTrue(skipped().isEmpty())
        ClikgateMessagesHost.setPopUpsAllowed(true)
        awaitPopUp("the screen's message, which never came up, now that the host is back")
    }

    // ------------------------------------------------------------------- the screen a place sits on

    private fun placeScreen(report: JSONObject, key: String): String? {
        val list = report.optJSONArray("places") ?: return null
        for (i in 0 until list.length()) {
            val p = list.getJSONObject(i)
            if (p.getString("key") == key) return p.optString("screen")
        }
        return null
    }

    @Test
    fun aPlaceOnAScreenTheAppIsNotOnCountsNoViewUntilTheAppIsOnItsScreen() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        ClikgateMessages.setScreen("wallet")
        // The host's screens share one window: this place is on "home", which is under "wallet" now, and is
        // attached, shown and in a window with the focus all the same
        ClikgateMessagesHost.setScreen(place, "home")
        awaitMessage()
        watch(2_000)
        assertTrue("nobody can see it: no view", eventsMade("inapp_view").isEmpty())
        // The app is back on the place's screen: the second starts now
        ClikgateMessages.setScreen("home")
        watch(400)
        assertTrue("not yet a second on its screen", eventsMade("inapp_view").isEmpty())
        watch(1_000)
        await(what = "the view") { eventsMade("inapp_view").size == 1 }
        // Away and back: the same showing, counted once
        ClikgateMessages.setScreen("wallet")
        watch(600)
        ClikgateMessages.setScreen("home")
        watch(1_600)
        assertEquals(1, eventsMade("inapp_view").size)
    }

    @Test
    fun aSecondOnItsScreenThatIsBrokenByAnotherScreenStartsAgain() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        ClikgateMessages.setScreen("home")
        ClikgateMessagesHost.setScreen(place, "home")
        awaitMessage()
        // Half a second on its screen, then another screen over it, then back for half a second: no full second
        watch(300)
        ClikgateMessages.setScreen("wallet")
        watch(600)
        ClikgateMessages.setScreen("home")
        watch(300)
        assertTrue("never a whole second in front", eventsMade("inapp_view").isEmpty())
        watch(1_200)
        await(what = "the view, after a whole second") { eventsMade("inapp_view").size == 1 }
    }

    @Test
    fun aPlaceWithAScreenInAnAppThatNamesNoScreenIsCountedAsBefore() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        // Where the app is can't be known: the place's own screen takes nothing away
        ClikgateMessagesHost.setScreen(place, "home")
        awaitMessage()
        watch(1_400)
        await(what = "the view") { eventsMade("inapp_view").size == 1 }
    }

    @Test
    fun aPlaceToldItHasNoScreenOfItsOwnIsOnTheScreenInFrontAgain() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        ClikgateMessages.setScreen("wallet")
        ClikgateMessagesHost.setScreen(place, "home")
        awaitMessage()
        watch(1_600)
        assertTrue(eventsMade("inapp_view").isEmpty())
        // A name that isn't one counts as none
        ClikgateMessagesHost.setScreen(place, "   ")
        watch(1_400)
        await(what = "the view") { eventsMade("inapp_view").size == 1 }
    }

    @Test
    fun theDashboardListsAPlaceUnderTheScreenItsHostSaysItSitsOn() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        ClikgateMessages.setScreen("wallet")
        start()
        awaitMessage()
        // First seen while the app was on "wallet", as in an app with a window for each screen
        await(15_000, "the setup report") { backend.reports.any { placeScreen(it, "home_top") == "wallet" } }
        val shown = place.getChildAt(0)
        ClikgateMessagesHost.setScreen(place, "home")
        await(15_000, "the report with the place's own screen") { backend.reports.any { placeScreen(it, "home_top") == "home" } }
        assertTrue("the message in the place wasn't touched", place.getChildAt(0) === shown)
        // A place that names its screen before it has its name, or before it is in a screen, is listed the same
        val column = place.parent as ViewGroup
        val next = ClikgatePlaceView(controller.get())
        ClikgateMessagesHost.setScreen(next, "offers")
        next.placeKey = "offers_top"
        column.addView(next, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        await(15_000, "the report with the new place") { backend.reports.any { placeScreen(it, "offers_top") == "offers" } }
        assertEquals("home", placeScreen(backend.reports.last(), "home_top"))
    }
}
