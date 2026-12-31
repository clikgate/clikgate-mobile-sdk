package com.clikgate.messages.guidance

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import com.clikgate.ClikgateRequestContext
import com.clikgate.messages.guidance.internal.Guide
import com.clikgate.messages.guidance.internal.Overlay
import com.clikgate.messages.internal.runtime.MessagesRuntime
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * The guidance list exactly as the Clikgate API served it, signed by its own code: every message's signature holds
 * and it is read as the fixtures say. Ids change whenever the fixtures are made again: they are read from the files.
 */
@RunWith(RobolectricTestRunner::class)
internal class FixturesTest {
    private val index = JSONObject(File("../../shared/guidance-fixtures/index.json").readText())
    private val now = index.getLong("generated_at") * 1000
    private val app: Application = ApplicationProvider.getApplicationContext()
    private val live = ClikgateRequestContext(
        "11111111-2222-3333-4444-555555555555", "cg_sdk_live_0123456789", "production", "https://sdk.clikgate.com",
        "token-never-sent", "user-never-sent", "android/test", null,
    )

    @Before
    fun setUp() {
        app.noBackupFilesDir.listFiles()?.forEach { it.deleteRecursively() }
        val k = index.getJSONObject("public_keys")
        MessagesRuntime.signingKeys = k.keys().asSequence().map { k.getString(it) }.toList()
        Guide.prepare(app)
    }

    @After
    fun tearDown() {
        MessagesRuntime.signingKeys = emptyList()
        Guide.items = emptyList()
    }

    @Test
    fun everyMessageOfTheListIsReadAsServed() {
        Guide.take(JSONObject(index.getJSONObject("manifest").getString("body_text")), live, now)
        val expected = index.getJSONObject("messages")
        assertEquals(expected.length(), Guide.items.size)
        for (kind in expected.keys()) {
            val m = expected.getJSONObject(kind)
            val item = Guide.items.single { it.ref.messageId == m.getString("id") }
            assertEquals(kind, m.getInt("version"), item.ref.version)
            assertEquals(kind, m.getString("format"), item.format)
            assertEquals(kind, m.getString("screen"), item.screen)
            val anchors = m.getJSONArray("anchors").let { a -> (0 until a.length()).map { a.getString(it) } }
            assertEquals(kind, anchors, item.steps.map { it.anchor })
        }
    }

    @Test
    fun aListAKeyDidntSignIsNotUsed() {
        MessagesRuntime.signingKeys = emptyList()
        Guide.take(JSONObject(index.getJSONObject("manifest").getString("body_text")), live, now)
        assertTrue(Guide.items.isEmpty())
    }

    @Test
    fun guidanceSwitchedOffListsNothing() {
        Guide.take(JSONObject(index.getJSONObject("switch_off").getString("body_text")), live, now)
        assertTrue(Guide.items.isEmpty())
    }

    private fun reported(reason: String) {
        val f = Overlay.dismissal(reason, null)!!
        assertEquals(reason, f.getString("reason"))
        assertTrue(reason in Overlay.REASONS)
    }

    @Test
    fun theCloseButtonIsReportedAsCloseButton() = reported("close_button")

    @Test
    fun aTapOutsideIsReportedAsTapOutside() = reported("tap_outside")

    @Test
    fun theBackButtonIsReportedAsBack() = reported("back")

    @Test
    fun skipIsReportedAsSkip() = reported("skip")

    @Test
    fun doneIsReportedAsDone() = reported("done")

    @Test
    fun aGuideThatClosedByItselfIsReportedAsAuto() = reported("auto")

    @Test
    fun aTourStepGoesWithItsReasonAndClosingsThatWerentThePersonsSendNothing() {
        assertEquals("s2", Overlay.dismissal("skip", "s2")!!.getString("slide_id"))
        for (other in listOf(null, "background", "close", "outside", "swipe")) assertEquals(null, Overlay.dismissal(other, "s2"))
    }

    @Test
    fun dismissalsUseTheReasonsTheApiTakes() {
        assertEquals(setOf("close_button", "tap_outside", "back", "skip", "done", "auto"), Overlay.REASONS)
        val sent: JSONArray = index.getJSONObject("events").getJSONArray("sent")
        for (i in 0 until sent.length()) {
            val e = sent.getJSONObject(i)
            if (e.getString("type") == "inapp_dismiss") assertTrue(e.getString("reason") in Overlay.REASONS)
        }
    }
}
