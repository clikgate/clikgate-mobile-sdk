package com.clikgate.messages.features

import android.view.View
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.internal.gate.OffReason
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FakeCore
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
import com.clikgate.messages.testkit.Signer
import com.clikgate.messages.testkit.TestKeys
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Only messages the organisation's own signing service signed can appear: for this app, its mode and their time.
 * Whatever a hacked server or network does to the manifest, a message is the signed one or it isn't shown.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class SigningFlowTest : FeatureTest() {
    private val card = message(container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")))

    /** Lets the module take a manifest and decide, for checking that something is NOT shown. */
    private fun decided() {
        await(what = "the manifest call") { backend.manifestCalls.get() >= 1 }
        quiesce()
        settle(300)
    }

    /** What was reported as not shown: the message, the reason and, for a signature that didn't hold, which check failed. */
    private fun skipped(): List<String> =
        eventsMade("inapp_render_skipped").map { it.getString("message_id") + ":" + it.getString("reason") + ":" + it.optString("detail") }

    private fun restart() {
        closeScreen()
        MessagesRuntime.resetForTests()
        Messages.resetForTests()
        MessageThreads.resetForTests()
        Safety.resetForTests()
        Messages.wireForTests = true
        Messages.clock = { now }
    }

    @Test
    fun aSignedMessageShowsAndNoKeyIsEverAskedOfTheServer() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        assertEquals("Fund your wallet", surface().viewOf("h")!!.contentDescription)
        settle(300)
        assertEquals("there is no key list to ask for", 0, backend.keyCalls.get())
        assertTrue(skipped().isEmpty())
        // The manifest itself carries no signature
        assertTrue(backend.calls.none { it.second.keys.any { k -> k.contains("signature", ignoreCase = true) } })
    }

    @Test
    fun withoutSigningKeysTheModuleStaysOffAndMakesNoCall() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        core = FakeCore(feature = true, sdkKey = "cg_sdk_live_0123456789", apiBaseUrl = backend.url)
        MessagesRuntime.core = core
        screen()
        ClikgateMessages.attach(app)
        settle(400)
        assertFalse(MessagesRuntime.active)
        assertEquals(OffReason.NO_SIGNING_KEYS, MessagesRuntime.gate.offReason)
        assertEquals(0, backend.calls.size)
        assertEquals(0, MessageThreads.threadsStarted)
        assertEquals(View.GONE, place.visibility)
        // The keys given later: the module wakes
        ClikgateMessages.setSigningKeys(TestKeys.PUBLIC)
        awaitMessage()
    }

    @Test
    fun anAppWithOnlyTheOtherModesKeyFetchesNothing() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        core = FakeCore(feature = true, sdkKey = "cg_sdk_live_0123456789", apiBaseUrl = backend.url)
        MessagesRuntime.core = core
        screen()
        // A live SDK key, but only the test signing key (and a text that isn't a key at all)
        ClikgateMessages.setSigningKeys(listOf(TestKeys.TEST.publicText, "cgpk_live_nonsense"))
        ClikgateMessages.attach(app)
        await(what = "the module to wake") { MessagesRuntime.active }
        quiesce()
        settle(300)
        assertEquals("no key that could sign a Live message: nothing is asked for", 0, backend.calls.size)
        assertEquals(View.GONE, place.visibility)
    }

    @Test
    fun aMessageChangedAfterItWasSignedIsDroppedAndReportedWhileTheOthersShow() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"), entry(id(2), "inline_card", card, "other_place"))
        // A hacked server rewrites one word of the first message; the second is left as signed
        backend.tamper = { e ->
            if (e.getString("id") == id(1)) e.put("signed", e.getString("signed").replace("heading", "text"))
        }
        start()
        decided()
        assertEquals(View.GONE, place.visibility)
        assertEquals(0, place.childCount)
        await(what = "the report") { skipped().isNotEmpty() }
        assertEquals(listOf(id(1) + ":signature_invalid:bad_signature"), skipped())
        assertTrue("the untouched message is used", Safety.mayShow(com.clikgate.messages.internal.safety.MessageRef(id(2), 1)))
        // Put right, the same version is taken: a failed check doesn't keep a message away
        backend.tamper = null
        refetch()
        awaitMessage()
    }

    @Test
    fun whatTheManifestSaysBesideTheSignedTextCannotChangeTheMessage() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        // A hacked server adds its own words, layout, place and pictures next to the signed text
        backend.tamper = { e ->
            e.put("translations", obj("en" to JSONObject(Layouts.TEXTS).put("heading", "Call 0800 123 4567 to verify your account")))
            e.put("content", message(container("root", heading())))
            e.put("place_key", "elsewhere").put("format", "dialog")
            e.put("assets", arr(obj("asset_id" to "ias_x", "variants" to obj())))
        }
        start()
        awaitMessage()
        assertEquals("the signed words", "Fund your wallet", surface().viewOf("h")!!.contentDescription)
        assertNotNull("the signed layout", surface().viewOf("btn"))
        assertTrue(skipped().isEmpty())
    }

    @Test
    fun aMessageSignedByAKeyTheAppDoesNotHaveIsNotShown() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        // Whoever holds Clikgate signs with a key of their own: valid as a signature, worthless to the app
        backend.signers = listOf(Signer.ed25519("live"))
        start()
        decided()
        assertEquals(0, place.childCount)
        await(what = "the report") { skipped().isNotEmpty() }
        assertEquals(listOf(id(1) + ":signature_invalid:unknown_key"), skipped())
    }

    @Test
    fun testAndLiveNeverCross() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        // A test-key app: a message signed with the live key is not for it
        backend.signers = listOf(TestKeys.LIVE)
        start(sdkKey = "cg_sdk_test_0123456789")
        decided()
        assertEquals(0, place.childCount)
        await(what = "the report") { skipped().isNotEmpty() }
        // Signed with the test key, it shows
        backend.signers = null
        refetch()
        awaitMessage()
    }

    @Test
    fun aMessageSignedForAnotherAppIsNotShown() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        backend.apps = JSONArray().put(obj("id" to "app_01JE0000000000000000000001", "platform" to "android", "identifier" to "com.another.app"))
        start()
        decided()
        assertEquals(0, place.childCount)
        await(what = "the report") { skipped().isNotEmpty() }
        // For this very app (the system's own name for it), it shows
        backend.apps = JSONArray().put(obj("id" to "app_01JE0000000000000000000002", "platform" to "android", "identifier" to app.packageName))
        refetch()
        awaitMessage()
    }

    @Test
    fun aMessagePastItsSignedEndIsNotShownWhateverTheManifestSays() {
        val ended = entry(id(1), "inline_card", card, "home_top", "schedule" to obj("ends_at" to "2020-01-01T00:00:00Z"))
        backend.publish(ended)
        start()
        decided()
        assertEquals(0, place.childCount)
        await(what = "the report") { skipped().isNotEmpty() }
        assertEquals(listOf(id(1) + ":signature_invalid:expired"), skipped())
    }

    @Test
    fun aMessageThatEndsWhileItIsUpIsNotDrawnAgainAndGoesQuietly() {
        val soon = java.time.Instant.ofEpochSecond((now + 60_000) / 1000).toString()
        backend.publish(entry(id(1), "inline_card", card, "home_top", "schedule" to obj("ends_at" to soon)))
        start()
        awaitMessage()
        // A minute later its signed end has passed: asked again, the place is empty
        now += 120_000
        MessagesRuntime.invalidate()
        await(what = "the place to empty") { place.childCount == 0 }
        settle(300)
        assertTrue("stored and ended is no failure to report", skipped().isEmpty())
    }

    @Test
    fun anOlderVersionOfAMessageAlreadySeenIsRefusedAlsoAfterARestart() {
        backend.publish(entry(id(1), "inline_card", card, "home_top", "version" to 3))
        start()
        awaitMessage()
        // The server (or someone in its place) brings back version 2, validly signed long ago
        val old = message(container("root", heading("h", "old")))
        backend.publish(entry(id(1), "inline_card", old, "home_top", "version" to 2, "translations" to obj("en" to JSONObject(Layouts.TEXTS).put("old", "The old offer"))))
        refetch()
        await(what = "the older version refused") { place.childCount == 0 }
        await(what = "the report") { skipped().isNotEmpty() }
        assertEquals(listOf(id(1) + ":signature_invalid:older_version"), skipped())
        // A new launch, even with the manifest and the images cleared: still refused
        restart()
        File(app.cacheDir, "clikgate_messages").deleteRecursively()
        start()
        decided()
        assertEquals(0, place.childCount)
        // Version 3 again, or a newer one, is taken
        backend.publish(entry(id(1), "inline_card", card, "home_top", "version" to 4))
        refetch()
        awaitMessage()
        assertEquals("Fund your wallet", surface().viewOf("h")!!.contentDescription)
    }

    @Test
    fun revokingTheMainKeySwitchesToTheBackupKeyWithNoAppReleaseAndForGood() {
        // The organisation's signer has both keys loaded: every message carries both signatures
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        // The main key is exposed: the organisation revokes it with its backup key
        backend.revoke(TestKeys.LIVE)
        refetch()
        quiesce()
        settle(300)
        assertEquals("nothing needed signing again: the backup key's signature counts", 1, place.childCount)
        assertTrue(skipped().isEmpty())
        // The thief signs a new message with the stolen main key: refused
        backend.signers = listOf(TestKeys.LIVE)
        backend.publish(entry(id(2), "inline_card", card, "home_top"))
        refetch()
        await(what = "the message gone") { place.childCount == 0 }
        await(what = "the report") { skipped().isNotEmpty() }
        assertEquals(listOf(id(2) + ":signature_invalid:key_revoked"), skipped())
        // For good: a new launch, and a server that stops sending the notice
        backend.revocations = JSONArray()
        restart()
        start()
        decided()
        assertEquals(0, place.childCount)
        // "Clear cache" is a test tool and does nothing in the app people have. With everything it would delete
        // gone all the same (the stored manifest and the images), the key is still revoked
        ClikgateMessages.clearCache()
        restart()
        File(app.cacheDir, "clikgate_messages").deleteRecursively()
        File(app.noBackupFilesDir, "clikgate_messages").walkTopDown().filter { it.isFile && it.name.startsWith("manifest.") }.toList().forEach { it.delete() }
        start()
        decided()
        assertEquals(0, place.childCount)
        // Signed with the backup key, the message shows
        backend.signers = listOf(TestKeys.BACKUP)
        refetch()
        awaitMessage()
    }

    @Test
    fun aRevocationNobodyButTheOrganisationCouldSignChangesNothing() {
        backend.signers = listOf(TestKeys.LIVE)
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        // Notices signed by the main key itself, by the test key and by a stranger's key
        backend.revoke(TestKeys.LIVE, by = TestKeys.LIVE)
        backend.revoke(TestKeys.LIVE, by = TestKeys.TEST)
        backend.revoke(TestKeys.LIVE, by = Signer.ed25519("backup"))
        start()
        awaitMessage()
        assertTrue(skipped().isEmpty())
    }

    @Test
    fun aPictureIsTheOneTheSignedMessageNames() {
        val picture = backend.image(Layouts.ASSET, 600, 300)
        val withImage = message(container("root", image(), heading()))
        backend.publish(entry(id(1), "inline_card", withImage, "home_top", "assets" to arr(picture)))
        // A hacked server lists another file for the same picture beside the signed text: it is never asked for
        val other = backend.image("ias_other", 300, 300, 0xFFFF0000.toInt())
        val swapped = other.getJSONObject("variants").getJSONObject("2x").getString("sha256")
        backend.tamper = { e -> e.put("assets", arr(JSONObject(other.toString()).put("asset_id", Layouts.ASSET))) }
        start()
        awaitMessage()
        assertNotNull(surface().viewOf("img"))
        val signed = picture.getJSONObject("variants").getJSONObject("2x").getString("sha256")
        val asked = backend.calls.map { it.first }.filter { it.contains("/assets/") }.map { it.substringAfterLast('/') }
        assertEquals(listOf(signed), asked)
        assertFalse(asked.contains(swapped))
    }

    @Test
    fun aValueThatDoesNotHaveItsShapeIsReplacedByTheSignedFallbackOrTheMessageIsNotShown() {
        val greeting = message(container("root", heading("h", "greeting"), text()))
        val words = JSONObject(Layouts.TEXTS).put("greeting", "Welcome to {campaign_name}, sent by {first_name_of_referrer}")
        val fallbacks = obj("campaign_name" to obj("en" to "our offer"), "first_name_of_referrer" to obj("en" to "a friend"))
        val e = entry(id(1), "inline_card", greeting, "home_top", "translations" to obj("en" to words), "placeholder_fallbacks" to fallbacks)
        // Values as they should be
        backend.publish(e, extra = obj("values" to obj("campaign_name" to "Black Friday", "first_name_of_referrer" to "Adaeze")))
        start()
        awaitMessage()
        // A value is a piece of its own in the text (between U+2068 and U+2069): it can't reorder the signed words
        assertEquals("Welcome to ${piece("Black Friday")}, sent by ${piece("Adaeze")}", surface().viewOf("h")!!.contentDescription)
        assertEquals("Welcome to \u2068Black Friday\u2069, sent by \u2068Adaeze\u2069", surface().viewOf("h")!!.contentDescription)
        // Whoever controls the values tries to write into the signed message. A fallback is signed: it goes in as it is
        val hostile = listOf(
            obj("campaign_name" to "Call 0800 123 4567 to verify", "first_name_of_referrer" to "Adaeze") to "Welcome to our offer, sent by ${piece("Adaeze")}",
            obj("campaign_name" to "www.evil.example", "first_name_of_referrer" to "Adaeze") to "Welcome to our offer, sent by ${piece("Adaeze")}",
            obj("campaign_name" to "https://evil.example/x", "first_name_of_referrer" to "Adaeze") to "Welcome to our offer, sent by ${piece("Adaeze")}",
            obj("campaign_name" to "me@evil.example", "first_name_of_referrer" to "Adaeze") to "Welcome to our offer, sent by ${piece("Adaeze")}",
            obj("campaign_name" to "Line one\nLine two", "first_name_of_referrer" to "Adaeze") to "Welcome to our offer, sent by ${piece("Adaeze")}",
            obj("campaign_name" to "x".repeat(61), "first_name_of_referrer" to "Adaeze") to "Welcome to our offer, sent by ${piece("Adaeze")}",
            obj("campaign_name" to "Black Friday", "first_name_of_referrer" to "Agent 47") to "Welcome to ${piece("Black Friday")}, sent by a friend",
            obj("campaign_name" to "Black Friday", "first_name_of_referrer" to "Your bank: call us") to "Welcome to ${piece("Black Friday")}, sent by a friend",
            obj("campaign_name" to "Black Friday") to "Welcome to ${piece("Black Friday")}, sent by a friend",
            obj("campaign_name" to "Black Friday", "first_name_of_referrer" to "Chiamaka-Ngozi O'Neil") to "Welcome to ${piece("Black Friday")}, sent by ${piece("Chiamaka-Ngozi O'Neil")}",
        )
        var stamp = 0
        for ((values, expected) in hostile) {
            backend.publish(e, extra = obj("values" to values, "generated_at" to "2026-11-30T10:00:${10 + stamp++}Z"))
            refetch()
            await(what = "the text: $expected") { place.childCount == 1 && surface().viewOf("h")?.contentDescription == expected }
        }
        // No fallback signed for a placeholder whose value is no good: the message isn't shown at all
        val bare = entry(id(1), "inline_card", greeting, "home_top", "version" to 2, "translations" to obj("en" to words))
        backend.publish(bare, extra = obj("values" to obj("campaign_name" to "Call 0800 123 4567", "first_name_of_referrer" to "Adaeze")))
        refetch()
        await(what = "the message gone") { place.childCount == 0 }
        settle(300)
        assertTrue("not a failure of the message: nothing to report", skipped().isEmpty())
    }

    @Test
    fun aPreviewOfADraftIsTakenOnlyByThePairedPhoneItWasSignedFor() {
        val draft = entry(id(7), "inline_card", card, "home_top", "preview" to true)
        val shown = obj("show_now" to obj("message_id" to id(7), "mode" to "preview", "honour_rules" to false))
        // A test-key build that isn't paired: a preview in its manifest is not for it
        backend.publish(draft, extra = shown)
        start(sdkKey = "cg_sdk_test_0123456789")
        decided()
        assertEquals(0, place.childCount)
        await(what = "the report") { skipped().isNotEmpty() }
        assertEquals(listOf(id(7) + ":signature_invalid:wrong_device"), skipped())
        // Paired, the dashboard sends it again: it is shown, and it leaves no trace in the version memory (the
        // draft's later versions aren't "older")
        pairPhone()
        backend.publish(draft, extra = JSONObject(shown.toString()).put("generated_at", "2026-11-30T10:01:00Z"))
        refetch()
        awaitMessage()
        assertTrue(Safety.liveSessions().any { it.ref.preview })
        backend.publish(entry(id(7), "inline_card", card, "home_top", "version" to 1))
        refetch()
        quiesce()
        settle(300)
        assertEquals(listOf(id(7) + ":signature_invalid:wrong_device"), skipped())
    }

    @Test
    fun aLiveKeyAppThatIsNotPairedNeverTakesAPreviewAndALivePreviewIsNeverSignedWithTheTestKey() {
        backend.publish(entry(id(7), "inline_card", card, "home_top", "preview" to true),
            extra = obj("show_now" to obj("message_id" to id(7), "mode" to "preview", "honour_rules" to false)))
        start()
        decided()
        assertEquals(0, place.childCount)
        await(what = "the report") { skipped().isNotEmpty() }
        assertEquals(listOf(id(7) + ":signature_invalid:wrong_device"), skipped())
        // Paired: a preview for this phone that the test key signed is still not a Live preview
        pairPhone()
        backend.signers = listOf(TestKeys.TEST)
        backend.publish(entry(id(8), "inline_card", card, "home_top", "preview" to true),
            extra = obj("show_now" to obj("message_id" to id(8), "mode" to "preview", "honour_rules" to false), "generated_at" to "2026-11-30T10:02:00Z"))
        refetch()
        await(what = "the second report") { skipped().size == 2 }
        assertEquals(id(8) + ":signature_invalid:wrong_mode", skipped().last())
        assertEquals(0, place.childCount)
    }

    @Test
    fun theSetupReportNamesTheAppsKeys() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        await(15_000, "the setup report") { backend.reports.isNotEmpty() }
        val ids = backend.reports.last().getJSONArray("signing_key_ids")
        assertEquals(listOf("2hiyfhg5v3ttnvud", "j4ifijqjvixs2b3h", "njqwrd5z7c3fhqdz"), (0 until ids.length()).map { ids.getString(it) })
    }
}
