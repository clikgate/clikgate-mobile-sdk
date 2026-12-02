package com.clikgate.messages.features

import android.view.View
import com.clikgate.messages.ClikgateMessageTheme
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.internal.blocks.BlockView
import com.clikgate.messages.internal.carousel.CarouselView
import com.clikgate.messages.internal.gate.Compatibility
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.arr
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.image
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import java.io.File
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** From a signed manifest to a message in its place, with the real components, styles, rules and events. */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class MessagesFlowTest : FeatureTest() {
    private val card = message(container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")))

    @Test
    fun aPublishedCardShowsInItsPlaceDrawnWithTheBlocksAndItsViewIsCountedOnce() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        val s = surface()
        assertTrue(s.viewOf("h") is BlockView)
        assertEquals("Fund your wallet", s.viewOf("h")!!.contentDescription)
        assertEquals("android.widget.Button", s.viewOf("btn")!!.accessibilityClassName)
        // Custom design: 360 units scaled to 720 px; heading 22 x 1.25, text 15 x 1.4, button 44, padding 16, spacing 8
        assertEquals(Math.round((16 + 27.5f + 8 + 21 + 8 + 44 + 16) * 2), place.height)
        // On screen for a second, at least half of it: one view
        repeat(6) { pass(250); Thread.sleep(5) }
        await(what = "the view event") { events("inapp_view").isNotEmpty() }
        val view = events("inapp_view").single()
        assertEquals(id(1), view.getString("message_id"))
        assertEquals("home_top", view.getString("place_key"))
        assertTrue("the time measured, a second or a little more: ${view.getInt("visible_ms")}", view.getInt("visible_ms") in 1000..1499)
        assertEquals("en", view.getString("language"))
    }

    @Test
    fun theManifestIsAskedWithTheLanguagesAndAnUnchangedOneAnswersNotModified() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        ClikgateMessages.configure(listOf("en-NG", "yo", "fr"), "yo")
        start()
        awaitMessage()
        val first = backend.headers.first()
        assertEquals("yo", first["clikgate-app-language"])
        assertEquals("en-NG,yo,fr", first["clikgate-app-languages"])
        assertTrue(first.containsKey("clikgate-phone-language"))
        // Which Clikgate Engage asks, and the oldest Clikgate SDK it works with
        assertEquals(Compatibility.ENGAGE, first["clikgate-engage-version"])
        assertEquals(Compatibility.SDK_MIN, first["clikgate-engage-requires-sdk"])
        refetch()
        await(what = "a 304") { backend.notModified.get() == 1 }
    }

    @Test
    fun aMessageWithANewerLayoutIsSkippedAndReportedWhileTheRestIsUsed() {
        val newer = message(container("root", heading()), "custom").put("schema_version", 2)
        backend.publish(
            entry(id(1), "inline_card", newer, "home_top", "schema_version" to 2),
            entry(id(2), "inline_banner", card, "home_top", "priority" to "low"),
        )
        start()
        awaitMessage()
        assertTrue(Safety.liveSessions().any { it.ref.messageId == id(2) })
        await(what = "the skipped report") { events("inapp_render_skipped").isNotEmpty() }
        val skipped = events("inapp_render_skipped").single()
        assertEquals(id(1), skipped.getString("message_id"))
        assertEquals("schema_version_unsupported", skipped.getString("reason"))
    }

    @Test
    fun anUnsafeActionKeepsItsMessageOffTheScreen() {
        val unsafe = message(container("root", heading(), button(action = obj("type" to "web", "url" to "http://example.com/x"))))
        backend.publish(entry(id(1), "inline_card", unsafe, "home_top"))
        start()
        await(what = "the skipped report") { events("inapp_render_skipped").isNotEmpty() }
        assertEquals("action_unsafe", events("inapp_render_skipped").single().getString("reason"))
        assertEquals(View.GONE, place.visibility)
    }

    @Test
    fun aMessageWaitsForItsImageThenShowsWholeWithItDownloadedOnce() {
        val picture = backend.image(Layouts.ASSET, 600, 300)
        val withImage = message(container("root", image(), heading()))
        backend.publish(entry(id(1), "inline_card", withImage, "home_top", "assets" to arr(picture)))
        start()
        awaitMessage()
        assertNotNull(surface().viewOf("img"))
        assertEquals("A wallet", surface().viewOf("img")!!.contentDescription)
        assertEquals(1, backend.assetCalls.get())
        // Nothing is reported for an image that was still downloading
        settle(300)
        assertTrue(events("inapp_render_skipped").isEmpty())
    }

    @Test
    fun theStoredManifestAndImagesShowTheMessageAgainOfflineAfterARestart() {
        val picture = backend.image(Layouts.ASSET, 200, 100)
        backend.publish(entry(id(1), "inline_card", message(container("root", image(), heading())), "home_top", "assets" to arr(picture)))
        start()
        awaitMessage()
        quiesce()
        // The app is closed and opened again with no network: nothing is deleted
        controller.pause().stop().destroy()
        MessagesRuntime.resetForTests()
        Messages.resetForTests()
        Messages.wireForTests = true
        Safety.resetForTests()
        MessageThreads.resetForTests()
        backend.online = false
        val calls = backend.assetCalls.get()
        start()
        awaitMessage("the message from the stored manifest")
        assertEquals(calls, backend.assetCalls.get())
    }

    @Test
    fun thePlaceShowsTheHighestPriorityThenTheOneShownLeast() {
        val low = entry(id(1), "inline_card", card, "home_top", "priority" to "low")
        val high = entry(id(2), "inline_card", card, "home_top", "priority" to "high")
        backend.publish(low, high)
        start()
        awaitMessage()
        assertTrue(Safety.liveSessions().any { it.ref.messageId == id(2) })
    }

    @Test
    fun aPlaceSetToRotateShowsUpToFiveMessagesAsACarousel() {
        val list = (1..6).map { entry(id(it), "inline_card", card, "home_top") }
        backend.publish(*list.toTypedArray(), settings = obj("rotating_places" to arr("home_top")))
        start()
        val shown = awaitMessage()
        assertTrue(shown is CarouselView)
        assertEquals(5, (shown as CarouselView).count)
    }

    @Test
    fun aManifestWithMoreMessagesThanItMayHoldIsRefusedWholeAndNoPartOfItIsUsed() {
        // Two hundred messages, the most a manifest may hold: taken (the first is the one for this screen's place)
        val full = (1..200).map { entry(id(it), "inline_card", card, if (it == 1) "home_top" else "place_$it") }
        backend.publish(*full.toTypedArray())
        start()
        awaitMessage()
        assertTrue(Safety.liveSessions().any { it.ref.messageId == id(1) })
        // One more than that: the whole manifest is refused. Its first messages aren't used either, and what the
        // phone had stays as it was
        val over = (1..201).map { entry(id(1000 + it), "inline_card", card, if (it == 1) "home_top" else "place_$it") }
        backend.publish(*over.toTypedArray(), extra = obj("generated_at" to "2026-11-30T10:05:00Z"))
        val calls = backend.manifestCalls.get()
        refetch()
        await(what = "the manifest call") { backend.manifestCalls.get() > calls }
        quiesce()
        settle(300)
        assertTrue("no message of the refused manifest is used", Safety.liveSessions().none { it.ref.messageId == id(1001) })
        assertTrue("what the phone had is still shown", Safety.liveSessions().any { it.ref.messageId == id(1) })
        assertEquals(1, place.childCount)
        assertTrue("no message failed: the manifest did", eventsMade("inapp_render_skipped").isEmpty())
    }

    @Test
    fun theMessagesOfARotatingPlaceShareTheHeightOfTheTallest() {
        val kit = com.clikgate.messages.testkit.Layouts
        val low = kit.message(kit.container("root", kit.heading(), style = obj("padding" to 16, "background" to "#FFFFFF")))
        val tall = kit.message(kit.container("root", kit.heading(), kit.text(), kit.button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")))
        backend.publish(
            entry(id(1), "inline_card", low, "home_top"), entry(id(2), "inline_card", tall, "home_top"),
            settings = obj("rotating_places" to arr("home_top")),
        )
        start()
        val carousel = awaitMessage() as CarouselView
        assertEquals(2, carousel.count)
        val frames = (0 until 2).map { carousel.slideAt(it)!!.frame }
        val heights = frames.map { it.heightPx }
        assertEquals("every slide is as tall as the tallest: $heights", 1, heights.toSet().size)
        for (frame in frames) {
            // A card fills its slide, and what is in it stays at the top
            val root = frame.blocks.first { it.block.id == "root" }
            assertEquals(frame.heightPx, root.bottom - root.top)
            val heading = frame.blocks.first { it.block.id == "h" }
            assertEquals("the heading under the card's padding", 32, heading.top)
        }
        // The short card alone is shorter than that: its height in the rotation is the tall one's
        val alone = frames.first { f -> f.blocks.none { it.block.id == "btn" } }
        assertTrue(alone.blocks.first { it.block.id == "h" }.bottom + 32 < alone.heightPx)
        assertEquals("each message is one showing", 2, Safety.liveSessions().size)
    }

    @Test
    fun everySlideOfACarouselIsSeenOnceTheFirstIncluded() {
        backend.publish(entry(id(1), "inline_carousel", Layouts.carousel(3, "movement" to "swipe"), "home_top"))
        start()
        val carousel = awaitMessage() as CarouselView
        // The carousel and its first slide, on screen for a second
        repeat(6) { pass(250); Thread.sleep(5) }
        await(what = "the first slide's view") { events("inapp_slide_view").isNotEmpty() && events("inapp_view").isNotEmpty() }
        assertEquals(listOf("s0"), events("inapp_slide_view").map { it.getString("slide_id") })
        assertEquals(1, events("inapp_view").size)
        // The next slide, then back to the first: the first isn't seen a second time
        carousel.next()
        idle()
        repeat(6) { pass(250); Thread.sleep(5) }
        await(what = "the second slide's view") { events("inapp_slide_view").size == 2 }
        carousel.previous()
        idle()
        repeat(8) { pass(250); Thread.sleep(5) }
        settle(300)
        assertEquals(listOf("s0", "s1"), eventsMade("inapp_slide_view").map { it.getString("slide_id") })
        assertEquals("still one view of the message", 1, eventsMade("inapp_view").size)
    }

    @Test
    fun aDraftChangedUnderItsVersionIsDrawnAgainWhenItIsPreviewedAgain() {
        val draft = entry(id(7), "inline_card", card, "home_top", "preview" to true)
        // "Preview on my phone": a test-key build paired with the dashboard
        start(sdkKey = "cg_sdk_test_0123456789")
        pairPhone()
        backend.publish(draft, extra = obj("show_now" to obj("message_id" to id(7), "mode" to "preview", "honour_rules" to false)))
        refetch()
        awaitMessage()
        assertEquals("Fund your wallet", surface().viewOf("h")!!.contentDescription)
        // Its author changes the words; the draft keeps its id and its version
        val edited = entry(id(7), "inline_card", card, "home_top", "preview" to true,
            "translations" to obj("en" to JSONObject(Layouts.TEXTS).put("heading", "Top up in a minute")))
        backend.publish(edited, extra = obj("show_now" to obj("message_id" to id(7), "mode" to "preview", "honour_rules" to false)))
        refetch()
        await(timeoutMs = 5_000, what = "the edited draft") {
            place.childCount == 1 && (place.getChildAt(0) as? com.clikgate.messages.internal.view.MessageSurfaceView)?.viewOf("h")?.contentDescription == "Top up in a minute"
        }
        // A draft that was broken for a moment comes back once it is put right, in the same launch
        val broken = entry(id(7), "inline_card", JSONObject(card.toString()).put("surprise", true), "home_top", "preview" to true)
        backend.publish(broken, extra = obj("show_now" to obj("message_id" to id(7), "mode" to "preview", "honour_rules" to false)))
        refetch()
        await(what = "the broken draft to leave") { place.childCount == 0 }
        backend.publish(draft, extra = obj("show_now" to obj("message_id" to id(7), "mode" to "preview", "honour_rules" to false)))
        refetch()
        awaitMessage("the draft put right")
        assertEquals("Fund your wallet", surface().viewOf("h")!!.contentDescription)
    }

    @Test
    fun theDailyLimitKeepsASecondMessageAwayAfterTheFirstWasSeen() {
        val a = entry(id(1), "inline_card", card, "home_top", "limits" to obj("per_day" to 1, "per_week" to 3))
        backend.publish(a)
        start()
        awaitMessage()
        repeat(6) { pass(250); Thread.sleep(5) }
        await(what = "the view") { events("inapp_view").isNotEmpty() }
        // A second message for another place: the limit of one a day is reached
        backend.publish(a, entry(id(2), "inline_card", card, "other", "limits" to obj("per_day" to 1, "per_week" to 3)))
        refetch()
        await(what = "the new manifest") { backend.manifestCalls.get() >= 2 }
        quiesce()
        var answered: Any? = "unset"
        MessageThreads.onState { answered = Messages.forPlace("other", 720) }
        quiesce()
        assertEquals(null, answered)
    }

    @Test
    fun customActionsReachTheAppWithTheirValues() {
        var got: Map<String, String>? = null
        ClikgateMessages.registerAction("open_kyc") { got = it }
        val withCustom = message(container("root", heading(), button(action = obj("type" to "custom", "key" to "open_kyc", "values" to obj("step" to "bvn")))))
        backend.publish(entry(id(1), "inline_card", withCustom, "home_top"))
        start()
        awaitMessage()
        surface().viewOf("btn")!!.performClick()
        idle()
        assertEquals(mapOf("step" to "bvn"), got)
        await(what = "the tap event") { events("inapp_tap").isNotEmpty() }
        val tap = events("inapp_tap").single()
        assertEquals("btn", tap.getString("button_id"))
        assertEquals("custom", tap.getString("action_type"))
    }

    @Test
    fun aWebButtonOpensABrowserAndTheInlineMessageStays() {
        val web = message(container("root", heading(), button(action = obj("type" to "web", "url" to "https://example.com/offer?c={campaign_name}", "open_in" to "browser"))))
        backend.publish(entry(id(1), "inline_card", web, "home_top"), extra = obj("values" to obj("campaign_name" to "Black Friday")))
        start()
        awaitMessage()
        surface().viewOf("btn")!!.performClick()
        idle()
        val started = org.robolectric.Shadows.shadowOf(controller.get()).nextStartedActivity
        assertNotNull(started)
        assertEquals("https://example.com/offer?c=Black%20Friday", started.dataString)
        assertNotNull(started.selector)
        assertEquals(1, place.childCount)
    }

    @Test
    fun aSwitchOfLanguageRedrawsThePlaceInTheNewLanguageWithinASecond() {
        val translations = obj("en" to JSONObject(Layouts.TEXTS), "fr" to JSONObject(Layouts.TEXTS).put("heading", "Rechargez votre portefeuille"))
        backend.publish(entry(id(1), "inline_card", card, "home_top", "translations" to translations))
        start()
        awaitMessage()
        assertEquals("Fund your wallet", surface().viewOf("h")!!.contentDescription)
        // Seen for a second: one view
        repeat(6) { pass(250); Thread.sleep(5) }
        await(what = "the view event") { events("inapp_view").isNotEmpty() }
        // From here on the place must never close or stand empty in a frame: the message is swapped where it is
        val height = place.height
        var collapsed = false
        place.viewTreeObserver.addOnPreDrawListener {
            if (place.visibility != View.VISIBLE || place.childCount != 1 || place.height != height) collapsed = true
            true
        }
        val at = System.nanoTime()
        ClikgateMessages.setLanguage("fr")
        await(timeoutMs = 3_000, what = "the French version") {
            place.childCount == 1 && (place.getChildAt(0) as? com.clikgate.messages.internal.view.MessageSurfaceView)?.viewOf("h")?.contentDescription == "Rechargez votre portefeuille"
        }
        assertTrue("redrawn in ${(System.nanoTime() - at) / 1_000_000} ms", (System.nanoTime() - at) / 1_000_000 < 1_000)
        idle()
        assertFalse("the place never closed on the way", collapsed)
        // The same showing in other words: watched for another second, it is still one view
        repeat(8) { pass(250); Thread.sleep(5) }
        settle(300)
        assertEquals("one showing, one view", 1, eventsMade("inapp_view").size)
        // A new theme redraws it in place too
        val before = place.getChildAt(0)
        ClikgateMessages.setTheme(ClikgateMessageTheme(cornerRadius = 20f))
        await(timeoutMs = 3_000, what = "the message in the new theme") { place.childCount == 1 && place.getChildAt(0) !== before }
        idle()
        assertFalse(collapsed)
        // The same theme given again (an app sets it on every screen) changes nothing: nothing is drawn again
        val themed = place.getChildAt(0)
        ClikgateMessages.setTheme(ClikgateMessageTheme(cornerRadius = 20f))
        settle(400)
        assertTrue(place.getChildAt(0) === themed)
        repeat(6) { pass(250); Thread.sleep(5) }
        settle(200)
        assertEquals(1, eventsMade("inapp_view").size)
    }

    @Test
    fun pidginNeverFallsBackToEnglishUnlessTheMessageSaysSo() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        ClikgateMessages.configure(listOf("pcm", "en"), "pcm")
        start()
        await(what = "the manifest") { backend.manifestCalls.get() >= 1 }
        settle(800)
        assertEquals(View.GONE, place.visibility)
        backend.publish(entry(id(1), "inline_card", card, "home_top", "pcm_falls_back_to_english" to true))
        refetch()
        awaitMessage("the English version for a Pidgin app")
    }

    @Test
    fun checkMySetupReportsEveryStepAndATestKeySendsIt() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        ClikgateMessages.setScreen("home")
        start(sdkKey = "cg_sdk_test_0123456789")
        awaitMessage()
        var steps: Map<String, Boolean>? = null
        ClikgateMessages.checkSetup { list -> steps = list.associate { it.name to it.passed } }
        await(what = "the steps") { steps != null }
        val s = steps!!
        for (name in listOf("sdk_version", "theme", "overlay_host", "places", "screens", "paths", "custom_actions", "languages", "language_switch", "font_coverage")) {
            assertTrue("$name is checked", name in s)
        }
        assertTrue(s["places"]!!)
        assertTrue(s["screens"]!!)
        assertFalse("no theme was given", s["theme"]!!)
        await(what = "the report with the check") { backend.reports.any { it.has("setup_check") } }
        val report = backend.reports.first { it.has("setup_check") }
        // Which Clikgate Engage this is, the Clikgate SDK it runs with, and the oldest one it works with
        assertEquals(Compatibility.ENGAGE, report.getString("engage_version"))
        assertEquals(Compatibility.SDK_MIN, report.getString("clikgate_sdk_version"))
        assertEquals(Compatibility.SDK_MIN, report.getString("requires_clikgate_sdk"))
        assertEquals("home_top", report.getJSONArray("places").getJSONObject(0).getString("key"))
    }

    @Test
    fun skippedMessagesAreReportedAsEvents() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        Safety.refuse(MessageRef(id(9), 3), SkipReason.RENDER_FAILED)
        await(what = "the skipped event") { events("inapp_render_skipped").isNotEmpty() }
        val e = events("inapp_render_skipped").single()
        assertEquals(3, e.getInt("version"))
        assertEquals("render_failed", e.getString("reason"))
    }

    @Test
    fun eventsWaitWhileOfflineAndAreSentOnce() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        backend.eventsStatus = 503
        repeat(6) { pass(250); Thread.sleep(5) }
        settle(2_500)
        assertTrue(backend.events.isEmpty())
        val file = File(app.noBackupFilesDir, "clikgate_messages").walk().first { it.name == "events.json" }
        assertTrue("kept on the phone", file.readText().contains("inapp_view"))
        backend.eventsStatus = 200
        com.clikgate.messages.internal.safety.MessageThreads.onState { MessagesRuntime.invalidate() }
        await(timeoutMs = 20_000, what = "the events sent") { events("inapp_view").isNotEmpty() }
        settle(300)
        assertEquals(1, events("inapp_view").size)
        assertEquals(1, backend.events.map { it.getString("event_id") }.toSet().size)
    }

    @Test
    fun theAppsLanguagesAreReadOffTheMainThreadAndItsLocaleConfigOnceALaunch() {
        val reads = java.util.concurrent.CopyOnWriteArrayList<Boolean>()
        Messages.localeConfig = { reads.add(MessageThreads.isMain()); listOf("en", "fr") }
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        // The person leaves the screen and comes back, three times
        repeat(3) {
            controller.pause()
            settle(50)
            controller.resume()
            settle(100)
        }
        quiesce()
        assertEquals("read once, on the module's own thread", listOf(false), reads.toList())
        await(timeoutMs = 15_000, what = "the report") { backend.reports.isNotEmpty() }
        assertEquals(listOf("en", "fr"), (0 until backend.reports.last().getJSONArray("languages").length()).map { backend.reports.last().getJSONArray("languages").getString(it) })
    }

    /** A card whose heading is "You're at {goal_progress}", with a progress block over [goals]. */
    private fun progressCard(vararg goals: String, extra: Array<Pair<String, Any?>> = emptyArray()): JSONObject {
        val blocks = if (goals.isEmpty()) arrayOf(heading("h", "welcome")) else arrayOf(heading("h", "welcome"), Layouts.block("progress", "pg", "goal_keys" to arr(*goals)))
        val texts = JSONObject(Layouts.TEXTS).put("welcome", "You're at {goal_progress}")
        return entry(id(1), "inline_card", message(container("root", *blocks)), "home_top", "translations" to obj("en" to texts, "fr" to JSONObject(texts.toString()).put("welcome", "Vous en êtes à {goal_progress}")), *extra)
    }

    @Test
    fun goalProgressIsCountedOnThePhoneFromTheMessagesGoalsAndNeverTakenFromTheServer() {
        backend.publish(progressCard("kyc", "fund", "invite"), extra = obj(
            "goals_done" to obj("kyc" to "2026-11-30T09:00:00Z", "fund" to "2026-11-30T09:30:00Z", "other" to "2026-11-30T09:40:00Z"),
            // What the server says the progress is counts for nothing
            "values" to obj("goal_progress" to "99 of 99"),
        ))
        start()
        awaitMessage()
        assertEquals("You're at ${piece("2 of 3")}", surface().viewOf("h")!!.contentDescription)
    }

    @Test
    fun goalProgressIsInTheAppsLanguage() {
        ClikgateMessages.configure(listOf("en", "fr"), "fr")
        backend.publish(progressCard("kyc", "fund", "invite"), extra = obj("goals_done" to obj("kyc" to "2026-11-30T09:00:00Z")))
        start()
        awaitMessage()
        assertEquals("Vous en êtes à ${piece("1 sur 3")}", surface().viewOf("h")!!.contentDescription)
    }

    @Test
    fun withoutGoalsGoalProgressShowsTheSignedFallbackOrNothing() {
        val fallback = "placeholder_fallbacks" to obj("goal_progress" to obj("en" to "a few steps"))
        backend.publish(progressCard(extra = arrayOf(fallback)), extra = obj("values" to obj("goal_progress" to "2 of 3")))
        start()
        awaitMessage()
        assertEquals("You're at a few steps", surface().viewOf("h")!!.contentDescription)
        // Without a fallback the message isn't shown at all
        backend.publish(progressCard(), extra = obj("values" to obj("goal_progress" to "2 of 3"), "generated_at" to "2026-11-30T10:05:00Z"))
        refetch()
        await(what = "the message gone") { place.childCount == 0 }
    }
}
