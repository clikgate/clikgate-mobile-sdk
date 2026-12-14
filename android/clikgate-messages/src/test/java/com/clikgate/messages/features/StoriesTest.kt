package com.clikgate.messages.features

import android.view.View
import android.view.ViewGroup
import com.clikgate.messages.ClikgateMessagesHost
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.story.StoryCirclesView
import com.clikgate.messages.internal.story.StoryFrameView
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.arr
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Stories: a row of circles in a place, each opening its story over the app, and what is counted of them. */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class StoriesTest : FeatureTest() {
    private fun part(id: String, seconds: Int = 3, vararg children: JSONObject = arrayOf(heading(), text())) = obj(
        "id" to id, "design_mode" to "custom", "duration_seconds" to seconds,
        "root" to container("r_$id", *children, style = obj("padding" to 16, "spacing" to 8, "background" to "#102030")),
    )

    private fun story(vararg parts: JSONObject = arrayOf(part("a"), part("b"))): JSONObject =
        obj("schema_version" to 2, "story" to obj("label" to "heading"), "parts" to arr(*parts))

    private fun storyEntry(n: Int, vararg extra: Pair<String, Any?>, content: JSONObject = story(), label: String? = null): JSONObject {
        val e = entry(id(n), "story", content, "home_top", "schema_version" to 2, *extra)
        if (label != null) e.put("translations", obj("en" to JSONObject(Layouts.TEXTS).put("heading", label)))
        return e
    }

    private fun row(): StoryCirclesView {
        awaitMessage("the circles")
        return place.getChildAt(0) as StoryCirclesView
    }

    private fun circles(row: StoryCirclesView): List<View> = (0 until row.childCount).map { row.getChildAt(it) }

    private fun frame(): StoryFrameView? {
        val c = content()
        return (0 until c.childCount).map { c.getChildAt(it) }.filterIsInstance<StoryFrameView>().lastOrNull()
    }

    private fun awaitStory(): StoryFrameView {
        await(15_000, "the story") { frame()?.part != null && MessagesRuntime.storyShowing }
        idle()
        return frame()!!
    }

    private fun close(f: StoryFrameView) {
        f.findViewWithTag<View>("\$story_close").performClick()
        await(what = "the story to close") { frame() == null && !MessagesRuntime.storyShowing }
    }

    @Test
    fun aPlaceShowsItsStoriesAsCirclesNamedForScreenReadersAndShowingThemCountsNoView() {
        backend.publish(storyEntry(1))
        start()
        val row = row()
        val circle = circles(row).single()
        assertEquals("Story: Fund your wallet, not seen", circle.contentDescription)
        assertTrue("a button at least 44 dp across", circle.width >= 44 * 2 && circle.isClickable)
        settle(1_000)
        assertTrue("showing the circles is no view", eventsMade("inapp_view").isEmpty())
    }

    @Test
    fun unseenStoriesComeFirstThenTheMoreImportantAndEightAtMost() {
        val list = (1..9).map { n -> storyEntry(n, "priority" to if (n == 5) "high" else "normal", label = "Story $n") }
        backend.publish(*list.toTypedArray())
        start()
        val names = circles(row()).map { it.contentDescription.toString() }
        assertEquals(8, names.size)
        assertEquals("Story: Story 5, not seen", names[0])
        assertEquals("Story: Story 1, not seen", names[1])
    }

    @Test
    fun aTapOnACircleOpensTheStoryCountsItsPartsAndClosingSaysWhere() {
        backend.publish(storyEntry(1))
        start()
        circles(row()).single().performClick()
        val f = awaitStory()
        assertNotNull("a close button", f.findViewWithTag<View>("\$story_close"))
        // Animations are off on this phone: parts wait, with next and back buttons to move on
        assertFalse(MessagesRuntime.stories.running)
        assertEquals(View.VISIBLE, f.findViewWithTag<View>("\$story_next").visibility)
        assertEquals("Next", f.findViewWithTag<View>("\$story_next").contentDescription)
        await(what = "the view") { events("inapp_view").size == 1 }
        await(what = "the first part") { events("inapp_story_part_view").isNotEmpty() }
        assertEquals("a", events("inapp_story_part_view").single().getString("slide_id"))
        close(f)
        await(what = "where it was closed") { events("inapp_story_close").isNotEmpty() }
        assertEquals("a", events("inapp_story_close").single().getString("slide_id"))
        settle(500)
        assertTrue("a story says where it was closed in its own words", eventsMade("inapp_dismiss").isEmpty())
        assertTrue(eventsMade("inapp_story_complete").isEmpty())
        // Seen now: its ring is grey
        await(what = "the seen circle") { (place.getChildAt(0) as? ViewGroup)?.getChildAt(0)?.contentDescription == "Story: Fund your wallet, seen" }
    }

    @Test
    fun aStoryWatchedToTheEndIsComplete() {
        backend.publish(storyEntry(1))
        start()
        // Animations on: parts move on by themselves
        animations(true)
        circles(row()).single().performClick()
        awaitStory()
        assertTrue("parts move on by themselves", MessagesRuntime.stories.running)
        pass(3_200)
        await(what = "the second part") { events("inapp_story_part_view").size == 2 }
        assertEquals("b", events("inapp_story_part_view")[1].getString("slide_id"))
        pass(3_200)
        await(what = "the end") { events("inapp_story_complete").isNotEmpty() }
        await(what = "the story to close") { frame() == null }
        assertTrue(eventsMade("inapp_story_close").isEmpty())
    }

    @Test
    fun aTapOnAPartsButtonIsATapOfThatButtonOnThatPart() {
        backend.publish(storyEntry(1, content = story(part("a", 3, heading(), button(action = obj("type" to "deep_link", "path" to "/offers"))))))
        start()
        circles(row()).single().performClick()
        val f = awaitStory()
        val b = f.findViewWithTag<View>("btn")
        assertNotNull("the button", b)
        b!!.performClick()
        await(what = "the tap") { eventsMade("inapp_tap").isNotEmpty() }
        val p = eventsMade("inapp_tap").single()
        assertEquals("btn", p.getString("button_id"))
        assertEquals("a", p.getString("slide_id"))
    }

    @Test
    fun aStoryWithATriggerOpensByItselfAndNoPopUpsTakesItDown() {
        backend.publish(storyEntry(1, "trigger" to obj("type" to "app_open")).put("place_key", JSONObject.NULL))
        start()
        awaitStory()
        ClikgateMessagesHost.setPopUpsAllowed(false)
        await(what = "the story to go") { frame() == null && !MessagesRuntime.storyShowing }
        ClikgateMessagesHost.setPopUpsAllowed(true)
    }

    @Test
    fun aPlaceWithoutStoriesToShowTakesNoRoom() {
        backend.publish(storyEntry(1, "schedule" to obj("ends_at" to "2020-01-01T00:00:00Z")))
        start()
        settle(2_000)
        assertFalse(place.childCount == 1 && place.visibility == View.VISIBLE && place.height > 0)
    }

    @Test
    fun aStoryPreviewedOnAPairedPhoneSendsThePhonesKindAndEachPartsChecks() {
        val shown = obj("show_now" to obj("message_id" to id(7), "mode" to "preview", "honour_rules" to false))
        start(sdkKey = "cg_sdk_test_0123456789")
        pairPhone()
        backend.publish(
            storyEntry(7, "preview" to true, "fingerprint" to "a".repeat(64)),
            extra = JSONObject(shown.toString()).put("generated_at", "2026-11-30T10:01:00Z"),
        )
        refetch()
        val f = awaitStory()
        settle(1_500)
        f.findViewWithTag<View>("\$story_next").performClick()
        await(what = "the second part") { MessagesRuntime.stories.part == 1 }
        await(15_000, "the story's preview") { backend.previews.isNotEmpty() }
        val d = backend.previews.single().details
        val device = d.getJSONObject("device")
        assertEquals("phone", device.getString("device_type"))
        assertEquals("portrait", device.getString("orientation"))
        val parts = d.getJSONArray("parts")
        assertEquals(listOf("a", "b"), (0 until parts.length()).map { parts.getJSONObject(it).getString("part_id") })
        assertTrue(parts.getJSONObject(1).getJSONObject("checks").getBoolean("fits"))
        assertTrue(d.getJSONObject("checks").getBoolean("fits"))
    }

    private fun awaitGone(what: String) {
        await(15_000, what) { frame() == null && !MessagesRuntime.storyShowing }
        settle(300)
        assertTrue("the person closed nothing", eventsMade("inapp_dismiss").isEmpty())
    }

    @Test
    fun aStoryThatIsUpLeavesWhenItsMessageIsTakenOutOfWhatIsPublished() {
        backend.publish(storyEntry(1), storyEntry(2, label = "Another"))
        start()
        circles(row()).first().performClick()
        awaitStory()
        val up = MessagesRuntime.stories.shown!!.messageId
        // The team pauses or removes the story while somebody is watching it
        val other = if (up == id(1)) 2 else 1
        backend.publish(storyEntry(other, label = if (other == 2) "Another" else null), extra = obj("generated_at" to "2026-11-30T10:05:00Z"))
        refetch()
        awaitGone("the story to leave when it is no longer published")
        assertTrue("it was stopped, it didn't fail", eventsMade("inapp_render_skipped").isEmpty())
    }

    @Test
    fun aStoryThatIsUpLeavesWhenTheKeyThatSignedItIsRevoked() {
        backend.signers = listOf(com.clikgate.messages.testkit.TestKeys.LIVE)
        backend.publish(storyEntry(1))
        start()
        circles(row()).single().performClick()
        awaitStory()
        // The key is exposed and revoked: what it signed doesn't go on playing
        backend.revoke(com.clikgate.messages.testkit.TestKeys.LIVE)
        refetch()
        awaitGone("the story to leave when its key is revoked")
    }

    @Test
    fun aStoryThatIsUpLeavesAtTheEndItWasSignedFor() {
        backend.publish(storyEntry(1, "schedule" to obj("ends_at" to "2026-05-28T21:00:00Z")))
        start()
        circles(row()).single().performClick()
        awaitStory()
        // Its end passes while it is up, with no word from the server (the tests' clock starts at 20:26:40 that day)
        pass(40 * 60 * 1000L)
        // (looked for at every answer of the server, at a tap, and when the app comes to the front)
        refetch()
        awaitGone("the story to leave at its end")
    }

    @Test
    fun theStoryThatFollowsIsNotOpenedOnceItsMessageWasStopped() {
        backend.publish(storyEntry(1, "priority" to "high", content = story(part("a"))), storyEntry(2, label = "Another"))
        start()
        circles(row()).first().performClick()
        val f = awaitStory()
        assertEquals(id(1), MessagesRuntime.stories.shown!!.messageId)
        // The second story of the row is stopped while the first is watched; the first is still published. What the
        // phone held of the row when it was opened must not bring the stopped story up
        backend.publish(storyEntry(1, "priority" to "high", content = story(part("a"))), extra = obj("generated_at" to "2026-11-30T10:05:00Z"))
        val calls = backend.manifestCalls.get()
        refetch()
        await(what = "the manifest") { backend.manifestCalls.get() > calls }
        quiesce()
        assertNotNull("the story that is still published stays", frame())
        f.findViewWithTag<View>("\$story_next").performClick()
        await(what = "the row to end") { frame() == null && !MessagesRuntime.storyShowing }
        settle(500)
        assertTrue("the stopped story was never shown", eventsMade("inapp_story_part_view").none { it.optString("message_id") == id(2) })
        assertTrue(Safety.liveSessions().none { it.ref.messageId == id(2) })
    }
}
