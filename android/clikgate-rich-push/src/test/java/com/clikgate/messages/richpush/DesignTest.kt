package com.clikgate.messages.richpush

import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.gate.SigningState
import com.clikgate.messages.richpush.internal.Design
import com.clikgate.messages.richpush.internal.DesignSeal
import com.clikgate.messages.richpush.internal.Fallback
import com.clikgate.messages.richpush.internal.Push
import com.clikgate.messages.richpush.internal.Template
import com.clikgate.messages.richpush.testkit.Designs
import com.clikgate.messages.richpush.testkit.Signer
import com.clikgate.messages.richpush.testkit.TestKeys
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** The signature check of a design, and reading it: a design is drawn whole, with its signature holding, or not at all. */
@RunWith(RobolectricTestRunner::class)
internal class DesignTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val now = Designs.NOW
    private val engage by lazy { File(folder.root, "engage") }
    private val own by lazy { File(folder.root, "own") }

    private fun push(vararg extra: Pair<String, String>, version: Int = 3) = Push.read(Designs.push(*extra, version = version), now)!!

    private fun seal(keys: List<String> = TestKeys.PUBLIC, mode: String = "live", app: String = Designs.APP) = DesignSeal(keys, mode, app, engage, own)

    private fun read(message: JSONObject, p: Push = push(), language: String = "en") = Design.read(message, p, language, null) { false }

    // ------------------------------------------------------------------------------------------------ signature

    @Test
    fun aDesignSignedByTheOrganisationsKeyOpens() {
        val out = seal().open(Designs.envelope(Designs.document(Designs.bigImage())), push(), now)
        assertTrue(out is JSONObject)
        assertEquals("rich_push", (out as JSONObject).getString("format"))
    }

    @Test
    fun aDesignSignedByAnyOtherKeyIsRefused() {
        val stranger = Signer.ed25519("live")
        assertEquals(Fallback.SIGNATURE, seal().open(Designs.envelope(Designs.document(Designs.bigImage()), stranger), push(), now))
    }

    @Test
    fun aDesignChangedAfterSigningIsRefused() {
        val e = Designs.envelope(Designs.document(Designs.bigImage()))
        e.put("signed", e.getString("signed").replace("Claim", "Steal"))
        assertEquals(Fallback.SIGNATURE, seal().open(e, push(), now))
    }

    @Test
    fun theDesignMustBeTheOneThePushNamed() {
        val e = Designs.envelope(Designs.document(Designs.bigImage(), version = 2))
        assertTrue(seal().open(e, push(), now) is String)
    }

    @Test
    fun anOlderVersionIsStillDrawnAfterANewerOne() {
        val s = seal()
        assertTrue(s.open(Designs.envelope(Designs.document(Designs.bigImage(), version = 4)), push(version = 4), now) is JSONObject)
        assertTrue(s.open(Designs.envelope(Designs.document(Designs.bigImage(), version = 3)), push(version = 3), now) is JSONObject)
    }

    @Test
    fun anExpiredDesignFallsBack() {
        val e = Designs.envelope(Designs.document(Designs.bigImage(), notAfter = now / 1000 - 60))
        assertEquals(Fallback.EXPIRED, seal().open(e, push(), now))
    }

    @Test
    fun aDesignForAnotherAppFallsBack() {
        val e = Designs.envelope(Designs.document(Designs.bigImage(), apps = JSONArray().put(JSONObject().put("id", "app_1").put("platform", "android").put("identifier", "com.other.app"))))
        assertEquals(Fallback.WRONG_APP, seal().open(e, push(), now))
    }

    @Test
    fun aKeyRevokedInClikgateEngageIsNotTrusted() {
        // What Clikgate Engage keeps once the organisation revoked its live key
        val state = SigningState(SigningState.fileFor(engage.also { it.mkdirs() }, "live"))
        state.revoke(TestKeys.LIVE.keyId)
        assertTrue(state.save())
        assertEquals(Fallback.SIGNATURE, seal().open(Designs.envelope(Designs.document(Designs.bigImage())), push(), now))
        // The backup key still signs
        assertTrue(seal().open(Designs.envelope(Designs.document(Designs.bigImage()), TestKeys.BACKUP), push(), now) is JSONObject)
    }

    @Test
    fun anAppWithoutKeysDrawsNoDesign() {
        assertEquals(Fallback.SIGNATURE, seal(keys = emptyList()).open(Designs.envelope(Designs.document(Designs.bigImage())), push(), now))
    }

    @Test
    fun aLiveAppDoesntTakeATestDesign() {
        val e = Designs.envelope(Designs.document(Designs.bigImage(), mode = "test"), TestKeys.TEST)
        assertTrue(seal().open(e, push(), now) is String)
    }

    // ------------------------------------------------------------------------------------------------ reading

    @Test
    fun aBigImageDesignIsReadInThePhonesLanguageWithItsValues() {
        val d = read(Designs.bigImage(), push("cg_x" to """{"reward_amount":"₦5,000"}"""))!!
        assertEquals(Template.BIG_IMAGE, d.template)
        // A value sent with the push is set apart from the signed words around it (bidirectional isolates)
        assertEquals("Your reward of \u2068₦5,000\u2069 is ready", d.title)
        assertEquals("Tap to claim it", d.text)
        assertEquals(Designs.PNG_SHA, d.image!!.sha)
        assertEquals(1, d.buttons.size)
        assertEquals(SafeAction.Kind.APP_PATH, d.buttons[0].action!!.kind)
        assertEquals("All done", d.doneTitle)
        val fr = read(Designs.bigImage(), push(), "fr")!!
        assertEquals("Votre prime de votre prime est prête", fr.title)
    }

    @Test
    fun aMissingValueTakesItsSignedFallback() {
        assertEquals("Your reward of your reward is ready", read(Designs.bigImage())!!.title)
    }

    @Test
    fun anInAppMessageIsNeverDrawnAsAPush() {
        assertNull(read(Designs.bigImage().put("format", "inline_card")))
    }

    @Test
    fun anUnsafeActionRefusesTheWholeDesign() {
        val m = Designs.bigImage()
        m.getJSONObject("content").getJSONArray("buttons").getJSONObject(0).put("action", JSONObject().put("type", "web").put("url", "http://payease.example"))
        assertNull(read(m))
    }

    @Test
    fun moreThanThreeButtonsAreRefused() {
        val m = Designs.bigImage()
        val buttons = m.getJSONObject("content").getJSONArray("buttons")
        for (i in 1..3) buttons.put(JSONObject().put("id", "b$i").put("kind", "answer").put("text", "t_pay").put("answer", "yes"))
        assertNull(read(m))
    }

    @Test
    fun aBigImageDesignWithoutItsImageIsRefused() {
        val m = Designs.bigImage()
        m.getJSONObject("content").remove("image")
        assertNull(read(m))
        val big = Designs.bigImage()
        big.getJSONObject("assets").getJSONObject("img_1").getJSONObject("variants").getJSONObject("1x").put("bytes", 400 * 1024)
        assertNull(read(big))
    }

    @Test
    fun aCountdownTakesItsValueElseItsFixedEnd() {
        val m = Designs.bigImage()
        val c = m.getJSONObject("content").put("template", "countdown").put("ends_at", JSONObject().put("value", "ends_at"))
        val ends = now / 1000 + 3_600
        assertEquals(ends * 1000, read(m, push("cg_x" to """{"ends_at":$ends}"""))!!.endsAtMs)
        // Needed, not sent, no fixed end: the plain version
        assertNull(read(m))
        c.put("ends_at", JSONObject().put("value", "ends_at").put("fixed", 1_798_000_000L))
        assertEquals(1_798_000_000_000L, read(m)!!.endsAtMs)
    }

    @Test
    fun aProgressBarTakesItsValueElseItsFixedOne() {
        val m = Designs.bigImage()
        m.getJSONObject("content").put("template", "progress").put("progress", JSONObject().put("value", "progress").put("fixed", 25))
        assertEquals(70, read(m, push("cg_x" to """{"progress":70}"""))!!.progress)
        assertEquals(25, read(m)!!.progress)
    }

    @Test
    fun aCarouselHasTwoToFiveSlides() {
        val m = Designs.bigImage()
        val c = m.getJSONObject("content").put("template", "carousel")
        c.remove("image")
        val slide = { id: String -> JSONObject().put("id", id).put("image", "img_1").put("action", JSONObject().put("type", "deep_link").put("path", "/offers/$id")) }
        c.put("slides", JSONArray().put(slide("s1")))
        assertNull(read(m))
        c.put("slides", JSONArray().put(slide("s1")).put(slide("s2")).put(slide("s3")))
        val d = read(m)!!
        assertEquals(listOf("s1", "s2", "s3"), d.slides.map { it.id })
        assertEquals(3, d.pictures.size)
        c.put("slides", JSONArray().also { a -> (1..6).forEach { a.put(slide("s$it")) } })
        assertNull(read(m))
    }

    @Test
    fun aCleanUpReadsTheDoneStateWithoutValues() {
        val m = Designs.bigImage()
        m.getJSONObject("content").put("template", "countdown").put("ends_at", JSONObject().put("value", "ends_at"))
        val cleanUp = Push.read(mapOf("cg_t" to "rpc", "cg_g" to Designs.GROUP, "cg_m" to Designs.ID, "cg_v" to "3", "cg_c" to "done"), now)!!
        val d = read(m, cleanUp)
        assertNotNull(d)
        assertEquals("All done", d!!.doneTitle)
    }

    @Test
    fun theAddOnSaysWhatItDraws() {
        val old = Design.capabilities(21).let { a -> (0 until a.length()).map { a.getString(it) } }
        val new = Design.capabilities(34).let { a -> (0 until a.length()).map { a.getString(it) } }
        assertEquals(listOf("big_image", "countdown", "progress", "carousel", "buttons", "cleanup"), old)
        assertTrue("live_countdown" in new)
        assertFalse("live_countdown" in old)
    }
}
