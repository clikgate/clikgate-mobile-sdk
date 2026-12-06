package com.clikgate.messages.story

import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.story.StoryParser
import com.clikgate.messages.testkit.Layouts.arr
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.fail
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** A story as the manifest carries it: read whole and strictly, or not shown at all. */
@RunWith(RobolectricTestRunner::class)
internal class StoryParserTest {
    private fun part(id: String, vararg extra: Pair<String, Any?>, root: JSONObject = container("r_$id", heading(), text())) =
        obj("id" to id, "design_mode" to "custom", "root" to root, *extra)

    private fun story(vararg parts: JSONObject, about: JSONObject = obj("label" to "heading")): JSONObject =
        obj("schema_version" to 2, "story" to about, "parts" to arr(*parts))

    private fun refused(content: JSONObject): SkipReason {
        try {
            StoryParser.read(content)
        } catch (r: Refused) {
            return r.reason
        }
        fail("the story was read")
        throw AssertionError()
    }

    @Test
    fun aStoryIsReadWithItsLabelPartsTimesAndColours() {
        val s = StoryParser.read(story(part("a", "duration_seconds" to 7, "background" to "#102030"), part("b")))
        assertEquals("heading", s.labelId)
        assertEquals(listOf("a", "b"), s.parts.map { it.id })
        assertEquals(7_000L, s.parts[0].durationMs)
        assertEquals("no time set: the player's own", 0L, s.parts[1].durationMs)
        assertEquals(0xFF102030.toInt(), s.parts[0].background)
        assertEquals("a frame for each part, named by it", listOf("a", "b"), s.parsed.frames.map { it.slideId })
        assertEquals(2, s.parsed.version)
        assertNull(s.thumbnailAsset)
    }

    @Test
    fun aThumbnailIsAPictureOrOneOfTheStorysOwnParts() {
        val asset = "ias_01ARZ3NDEKTSV4RRFFQ69G5FAV"
        assertEquals(asset, StoryParser.read(story(part("a"), about = obj("label" to "heading", "thumbnail" to obj("asset_id" to asset)))).thumbnailAsset)
        assertEquals("b", StoryParser.read(story(part("a"), part("b"), about = obj("label" to "heading", "thumbnail" to obj("part" to "b")))).thumbnailPart)
        assertEquals(SkipReason.INVALID_LAYOUT, refused(story(part("a"), about = obj("label" to "heading", "thumbnail" to obj("part" to "z")))))
    }

    @Test
    fun anythingUnknownOrOutsideTheLimitsRefusesTheWholeStory() {
        assertEquals(SkipReason.UNKNOWN_FIELD, refused(story(part("a")).put("extra", 1)))
        assertEquals(SkipReason.UNKNOWN_FIELD, refused(story(part("a"), about = obj("label" to "heading", "colour" to "#000000"))))
        assertEquals(SkipReason.UNKNOWN_FIELD, refused(story(part("a", "sound" to true))))
        assertEquals(SkipReason.SCHEMA_VERSION_UNSUPPORTED, refused(story(part("a")).put("schema_version", 1)))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(story()))
        assertEquals(SkipReason.LIMIT_EXCEEDED, refused(story(*Array(11) { part("p$it") })))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(story(part("a"), part("a"))))
        for (seconds in listOf(2, 16, 4.5)) assertEquals("$seconds s", SkipReason.INVALID_LAYOUT, refused(story(part("a", "duration_seconds" to seconds))))
        assertEquals(SkipReason.INVALID_LAYOUT, refused(story(part("a", "background" to "blue"))))
    }

    @Test
    fun aPartHasOneButtonAtMost() {
        StoryParser.read(story(part("a", root = container("r", heading(), button()))))
        val two = part("a", root = container("r", button("b1"), button("b2")))
        assertEquals(SkipReason.LIMIT_EXCEEDED, refused(story(two)))
    }

    @Test
    fun tenPartsAreAllowed() {
        assertEquals(10, StoryParser.read(story(*Array(10) { part("p$it") })).parts.size)
    }
}
