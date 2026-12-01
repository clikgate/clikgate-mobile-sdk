package com.clikgate.messages.features

import android.graphics.BitmapFactory
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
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

/** "Preview on my phone": a paired phone sends the dashboard a picture of the message alone, with its checks. */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class PhonePreviewTest : FeatureTest() {
    private val card = message(container("root", heading(), text(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")))
    private val fingerprint = "a".repeat(64)
    private val testKey = "cg_sdk_test_0123456789"

    /** A draft previewed from the dashboard ("Preview on my phone") on this phone, paired. */
    private fun previewed(entry: JSONObject = entry(id(7), "inline_card", card, "home_top", "preview" to true, "fingerprint" to fingerprint)) {
        val shown = obj("show_now" to obj("message_id" to id(7), "mode" to "preview", "honour_rules" to false))
        start(sdkKey = testKey)
        pairPhone()
        backend.publish(entry, extra = JSONObject(shown.toString()).put("generated_at", "2026-11-30T10:01:00Z"))
        refetch()
        awaitMessage()
    }

    @Test
    fun aPreviewOnAPairedTestPhoneSendsAPictureOfTheMessageAloneWithItsChecksOnce() {
        previewed()
        await(15_000, "the phone preview") { backend.previews.isNotEmpty() }
        val sent = backend.previews.single()
        // A form with a picture says so itself: the API reads the parts by the boundary this names
        assertTrue(sent.contentType, sent.contentType.startsWith("multipart/form-data; boundary="))
        assertEquals("every call was one the API could read", 0, backend.unreadablePreviews.get())
        val d = sent.details
        assertEquals(id(7), d.getString("message_id"))
        assertEquals(fingerprint, d.getString("fingerprint"))
        assertEquals("android", d.getString("framework"))
        val device = d.getJSONObject("device")
        assertEquals(360, device.getInt("screen_width"))
        assertEquals("light", device.getString("appearance"))
        assertEquals(1.0, device.getDouble("text_scale"), 0.001)
        assertEquals("en", device.getString("language"))
        assertTrue(device.getString("model").isNotBlank())
        val checks = d.getJSONObject("checks")
        assertTrue(checks.getBoolean("fits") && checks.getBoolean("text_not_cut_off") && checks.getBoolean("images_loaded"))
        // Only what the API reads, nothing else
        assertEquals(setOf("message_id", "fingerprint", "framework", "device", "checks"), d.keys().asSequence().toSet())
        // A PNG of the message itself: its width and height in pixels
        val png = BitmapFactory.decodeByteArray(sent.picture, 0, sent.picture.size)
        assertNotNull("a PNG", png)
        val shown = place.getChildAt(0)
        assertEquals(shown.width, png.width)
        assertEquals(shown.height, png.height)
        // The same look isn't sent twice
        settle(1_500)
        assertEquals(1, backend.previews.size)
    }

    @Test
    fun aNewLookOfThePreviewIsSentToo() {
        val translations = obj("en" to JSONObject(Layouts.TEXTS), "fr" to JSONObject(Layouts.TEXTS).put("heading", "Rechargez votre portefeuille"))
        previewed(entry(id(7), "inline_card", card, "home_top", "preview" to true, "fingerprint" to fingerprint, "translations" to translations))
        await(15_000, "the first phone preview") { backend.previews.isNotEmpty() }
        ClikgateMessages.setLanguage("fr")
        await(15_000, "the preview in French") { backend.previews.size == 2 }
        assertEquals("fr", backend.previews[1].details.getJSONObject("device").getString("language"))
    }

    @Test
    fun aPreviewOfAMessageChangedSinceIsOutOfDateAndTheManifestIsAskedAgain() {
        backend.previewStatus = 409
        previewed()
        await(15_000, "the phone preview") { backend.previews.isNotEmpty() }
        val calls = backend.manifestCalls.get()
        await(what = "the manifest asked again") { backend.manifestCalls.get() > calls }
        // Drawn again in another look: nothing more is sent with the fingerprint the server called out of date
        ClikgateMessages.setTheme(com.clikgate.messages.ClikgateMessageTheme(cornerRadius = 20f))
        settle(2_500)
        assertEquals(1, backend.previews.size)
    }

    @Test
    fun noPictureIsSentForAMessageThatIsntAPreview() {
        backend.publish(entry(id(1), "inline_card", card, "home_top", "fingerprint" to fingerprint))
        start(sdkKey = testKey)
        pairPhone()
        awaitMessage()
        settle(2_000)
        assertTrue("a published message on a paired test phone", backend.previews.isEmpty())
    }

    /** A phone that isn't paired with the dashboard, showing a message: no picture is taken, and none is sent. */
    private fun notPaired(sdkKey: String) {
        backend.publish(entry(id(1), "inline_card", card, "home_top", "fingerprint" to fingerprint))
        start(sdkKey = sdkKey)
        awaitMessage()
        settle(2_000)
        assertNull("no picture is taken at all", com.clikgate.messages.internal.runtime.MessagePictures.take(place.getChildAt(0)))
        assertFalse(backend.calls.any { it.first.startsWith("/v1/sdk/inapp/previews") })
    }

    @Test
    fun noPictureIsSentFromAnAppFromTheStoreThatIsNotPaired() = notPaired("cg_sdk_live_0123456789")

    @Test
    fun noPictureIsSentFromATestBuildThatIsNotPaired() = notPaired(testKey)

    @Test
    fun aPhoneWhosePairingWasRemovedSendsNoMorePicturesInThisLaunch() {
        // The dashboard removed the phone: the API answers 403, and the phone stops trying
        backend.previewStatus = 403
        previewed()
        await(15_000, "the phone preview") { backend.previews.isNotEmpty() }
        ClikgateMessages.setTheme(com.clikgate.messages.ClikgateMessageTheme(cornerRadius = 20f))
        settle(2_500)
        assertEquals(1, backend.previews.size)
    }
}
