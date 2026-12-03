package com.clikgate.messages.gate

import com.clikgate.messages.internal.gate.MessageSeal
import com.clikgate.messages.internal.gate.SealFailure
import com.clikgate.messages.internal.gate.SealedMessage
import com.clikgate.messages.internal.gate.SigningKeys
import com.clikgate.messages.internal.gate.SigningState
import com.clikgate.messages.testkit.Canonical
import com.clikgate.messages.testkit.Signer
import com.clikgate.messages.testkit.TestKeys
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * The signature check of one message, step by step, and what the phone remembers for good: only a message the
 * organisation's own key signed, for this app, this mode and this time, and never an older version of one it has
 * seen.
 */
@RunWith(RobolectricTestRunner::class)
internal class MessageSealTest {
    @get:Rule
    val folder = TemporaryFolder()

    private val app = "com.payease.app"
    private val now = 1_797_000_000_000L
    private val example = String(javaClass.classLoader!!.getResourceAsStream("signing/example-message.txt")!!.readBytes(), Charsets.UTF_8)

    private fun state(name: String = "signing-live.json") = SigningState(File(folder.root, name))

    private fun seal(mode: String = "live", keys: List<String> = TestKeys.PUBLIC, id: String = app, state: SigningState = state("signing-$mode.json")) =
        MessageSeal(SigningKeys.read(keys), mode, id, state)

    /** A message document as an organisation's signer is asked to sign it. */
    private fun doc(
        id: String = "iam_01JE0000000000000000000003", version: Int = 4, mode: String = "live", variant: String? = null, preview: Any? = false,
        notAfter: Long? = 1_798_761_600L, apps: Any = "all", notBefore: Long? = 1_796_083_200L,
    ): JSONObject = JSONObject().put("v", 1).put("type", "inapp_message").put("org", TestKeys.ORG).put("mode", mode).put("apps", apps)
        .put("message_id", id).put("version", version).put("variant", variant ?: JSONObject.NULL).put("preview", preview ?: JSONObject.NULL)
        .put("not_before", notBefore ?: JSONObject.NULL).put("not_after", notAfter ?: JSONObject.NULL)
        .put("message", JSONObject().put("schema_version", 1).put("format", "inline_card"))

    /** The manifest's entry for [document], signed by [signers]. */
    private fun entry(document: JSONObject, vararg signers: Signer = arrayOf(TestKeys.LIVE)): JSONObject {
        val signed = Canonical.write(document)
        val list = JSONArray()
        for (s in signers) list.put(s.sign("inapp-message", signed))
        return JSONObject().put("id", document.get("message_id")).put("version", document.get("version")).put("variant", document.get("variant"))
            .put("signed", signed).put("signatures", list)
    }

    /** [phone]: this phone's preview ID when it is paired. [asked]: the dashboard asked this paired test phone to show the message now. */
    private fun open(seal: MessageSeal, entry: JSONObject, at: Long = now, phone: String? = null, asked: Boolean = false, known: ((String) -> String?)? = null) =
        seal.open(entry, at, phone, asked, known)

    @Test
    fun thePublishedMessageWithItsPublishedSignatureIsTaken() {
        val entry = JSONObject().put("id", "iam_01JE0000000000000000000003").put("version", 4).put("variant", JSONObject.NULL)
            .put("signed", example)
            .put("signatures", JSONArray().put(JSONObject().put("kid", "njqwrd5z7c3fhqdz").put("sig", "LciuR379noJ6x_9Z47T2cbvgcBBm0WhFSdhvCDbCKQd6E3LW6vjLMRpq3crj3aK7Jg3UeB2dbhqWtDHUwCc_AQ")))
        val opened = open(seal(), entry) as SealedMessage
        assertEquals("iam_01JE0000000000000000000003", opened.id)
        assertEquals(4, opened.version)
        assertEquals(null, opened.variant)
        assertFalse(opened.preview)
        assertEquals(1_796_083_200_000L, opened.notBeforeMs)
        assertEquals(1_798_761_600_000L, opened.notAfterMs)
        assertEquals("e1fc7494be2ea114a1828de36e06084cf280a0dd6e218ca2ba9851193433b3e6", opened.digest)
        assertEquals("njqwrd5z7c3fhqdz", opened.keyId)
        // What is drawn and done comes from the signed text
        assertEquals("inline_card", opened.message.getString("format"))
        assertEquals("Fund your wallet", opened.message.getJSONObject("translations").getJSONObject("en").getString("title"))
        assertEquals("https://payease.example/how-it-works", opened.message.getJSONObject("links").getJSONObject("lnk_01JE0000000000000000000005").getString("web_url"))
        // It is signed for the Android and iOS apps called com.payease.app: no other app takes it
        assertEquals(SealFailure.WRONG_APP, open(seal(id = "com.other.app"), entry))
        // One character of the signed text changed: the signature is for other bytes
        val changed = JSONObject(entry.toString()).put("signed", example.replace("Fund your wallet", "Send your wallet"))
        assertEquals(SealFailure.BAD_SIGNATURE, open(seal(), changed))
    }

    @Test
    fun onlyAKeyBuiltIntoTheAppCountsAndOnlyForItsMode() {
        val attacker = Signer.ed25519("live")
        assertEquals("a key the app doesn't have", SealFailure.UNKNOWN_KEY, open(seal(), entry(doc(), attacker)))
        // The attacker names the organisation's key but can't make its signature
        val forged = entry(doc(), attacker)
        forged.getJSONArray("signatures").getJSONObject(0).put("kid", TestKeys.LIVE.keyId)
        assertEquals(SealFailure.BAD_SIGNATURE, open(seal(), forged))
        assertEquals("no signature at all", SealFailure.UNKNOWN_KEY, open(seal(), JSONObject(entry(doc()).toString()).put("signatures", JSONArray())))
        assertEquals(SealFailure.MALFORMED, open(seal(), JSONObject(entry(doc()).toString()).also { it.remove("signatures") }))
        // The backup key signs Live messages at any time; the test key never
        assertTrue(open(seal(), entry(doc(), TestKeys.BACKUP)) is SealedMessage)
        assertEquals(SealFailure.WRONG_MODE, open(seal(), entry(doc(), TestKeys.TEST)))
        // A test-key app takes only the test key's signature, on a Test document
        assertTrue(open(seal("test"), entry(doc(mode = "test"), TestKeys.TEST)) is SealedMessage)
        assertEquals(SealFailure.WRONG_MODE, open(seal("test"), entry(doc(mode = "test"), TestKeys.LIVE)))
        assertEquals("a Live document, validly signed, on a test-key app", SealFailure.WRONG_MODE, open(seal("test"), entry(doc(mode = "live"), TestKeys.TEST)))
        assertEquals("a Test document signed by the live key, on a live-key app", SealFailure.WRONG_MODE, open(seal(), entry(doc(mode = "test"), TestKeys.LIVE)))
        // With several signatures, the first by a key that counts wins; only the first eight are looked at
        assertTrue(open(seal(), entry(doc(), attacker, TestKeys.TEST, TestKeys.BACKUP)) is SealedMessage)
        val crowd = (1..8).map { Signer.ed25519("live") }.toTypedArray()
        assertEquals(SealFailure.UNKNOWN_KEY, open(seal(), entry(doc(), *crowd, TestKeys.LIVE)))
        // A P-256 key the app has
        val p256 = seal(keys = listOf(TestKeys.LIVE_P256.publicText))
        assertTrue(open(p256, entry(doc(), TestKeys.LIVE_P256)) is SealedMessage)
        assertEquals(SealFailure.UNKNOWN_KEY, open(p256, entry(doc(), TestKeys.LIVE)))
        // An app that was given no key for its mode can show nothing
        assertFalse(seal(keys = listOf(TestKeys.TEST.publicText)).usable)
        assertTrue(seal("test", keys = listOf(TestKeys.TEST.publicText)).usable)
        assertEquals(listOf("2hiyfhg5v3ttnvud", "j4ifijqjvixs2b3h", "njqwrd5z7c3fhqdz"), seal().keyIds)
    }

    @Test
    fun aSignatureForAnotherPurposeOrAnotherDocumentDoesNotCount() {
        val document = doc()
        val signed = Canonical.write(document)
        val e = entry(document)
        // The key's signature of the same bytes, but made as a revocation notice
        e.put("signatures", JSONArray().put(TestKeys.LIVE.sign("revocation", signed)))
        assertEquals(SealFailure.BAD_SIGNATURE, open(seal(), e))
        // The signature of another message, moved onto this one
        val other = entry(doc(id = "iam_01JE0000000000000000000009"))
        e.put("signatures", other.getJSONArray("signatures"))
        assertEquals(SealFailure.BAD_SIGNATURE, open(seal(), e))
    }

    @Test
    fun theSignedTextMustBeAMessageDocumentForThisAppAndTheEntryMustSayWhatWasSigned() {
        fun signedAs(change: (JSONObject) -> Unit): JSONObject = entry(doc().also(change))
        assertEquals(SealFailure.MALFORMED, open(seal(), signedAs { it.put("v", 2) }))
        assertEquals(SealFailure.MALFORMED, open(seal(), signedAs { it.put("type", "revocation") }))
        assertEquals(SealFailure.MALFORMED, open(seal(), signedAs { it.put("extra", true) }))
        assertEquals(SealFailure.MALFORMED, open(seal(), signedAs { it.remove("preview") }))
        assertEquals(SealFailure.MALFORMED, open(seal(), signedAs { it.put("version", 0) }))
        assertEquals(SealFailure.MALFORMED, open(seal(), signedAs { it.put("apps", JSONArray()) }))
        assertEquals(SealFailure.MALFORMED, open(seal(), signedAs { it.put("not_after", "tomorrow") }))
        assertEquals(SealFailure.MALFORMED, open(seal(), signedAs { it.put("message", "text") }))
        // Validly signed text that isn't a document at all
        val text = "[1,2,3]"
        val odd = JSONObject().put("id", "iam_x").put("version", 1).put("signed", text).put("signatures", JSONArray().put(TestKeys.LIVE.sign("inapp-message", text)))
        assertEquals(SealFailure.MALFORMED, open(seal(), odd))
        assertEquals(SealFailure.MALFORMED, open(seal(), JSONObject().put("id", "iam_x").put("version", 1)))
        // More than 1 MB isn't even hashed
        val huge = entry(doc()).put("signed", "x".repeat(1_048_577))
        assertEquals(SealFailure.MALFORMED, open(seal(), huge))

        // This app: every app of the organisation, or its own platform and identifier in the list
        fun apps(vararg pairs: Pair<String, String>) = JSONArray(pairs.map { JSONObject().put("id", "app_1").put("platform", it.first).put("identifier", it.second) })
        assertTrue(open(seal(), entry(doc(apps = apps("ios" to "com.other", "android" to app)))) is SealedMessage)
        assertEquals(SealFailure.WRONG_APP, open(seal(), entry(doc(apps = apps("ios" to app)))))
        assertEquals(SealFailure.WRONG_APP, open(seal(), entry(doc(apps = apps("android" to "$app.debug")))))
        assertEquals(SealFailure.WRONG_APP, open(seal(), entry(doc(apps = apps("android" to app.uppercase())))))

        // The manifest lists the message under what was signed, or the entry is no good
        assertEquals(SealFailure.MALFORMED, open(seal(), entry(doc()).put("id", "iam_01JE0000000000000000000099")))
        assertEquals(SealFailure.MALFORMED, open(seal(), entry(doc()).put("version", 5)))
        assertEquals(SealFailure.MALFORMED, open(seal(), entry(doc()).put("variant", "b")))
        assertEquals(SealFailure.MALFORMED, open(seal(), entry(doc(variant = "a")).put("variant", JSONObject.NULL)))
        val variant = open(seal(), entry(doc(variant = "a"))) as SealedMessage
        assertEquals("a", variant.variant)
    }

    @Test
    fun aMessagePastItsSignedEndIsNeverShownAndAStartInTheFutureIsFine() {
        val end = 1_798_761_600L
        assertTrue(open(seal(), entry(doc(notAfter = end)), at = end * 1000 - 1) is SealedMessage)
        assertEquals(SealFailure.EXPIRED, open(seal(), entry(doc(notAfter = end)), at = end * 1000))
        assertTrue("no end date", (open(seal(), entry(doc(notAfter = null)), at = Long.MAX_VALUE / 2) as SealedMessage).notAfterMs == 0L)
        // Not started yet: it is taken (its pictures are fetched ahead) and not shown before its start
        val start = 1_796_083_200_000L
        val early = open(seal(), entry(doc()), at = 1_000L) as SealedMessage
        assertEquals(start, early.notBeforeMs)
        assertFalse(MessageSeal.mayShow(false, false, early.notBeforeMs, early.notAfterMs, start - 1, false))
        assertTrue(MessageSeal.mayShow(false, false, early.notBeforeMs, early.notAfterMs, start, false))
        assertTrue(MessageSeal.mayShow(false, false, early.notBeforeMs, early.notAfterMs, end * 1000 - 1, false))
        assertFalse(MessageSeal.mayShow(false, false, early.notBeforeMs, early.notAfterMs, end * 1000, false))
        assertTrue("no start and no end", MessageSeal.mayShow(false, false, 0L, 0L, 1L, false))
        // What the dashboard asked a paired test phone to show may be outside its window; nothing else may
        val test = doc(mode = "test", notAfter = end)
        assertEquals(SealFailure.EXPIRED, open(seal("test"), entry(test, TestKeys.TEST), at = end * 1000 + 1, phone = "pvw_AbCdEfGhIjKlMnOpQrStUvWx", asked = false))
        assertTrue(open(seal("test"), entry(test, TestKeys.TEST), at = end * 1000 + 1, asked = true) is SealedMessage)
        assertTrue(MessageSeal.mayShow(true, false, start, end * 1000, start - 1, true))
        assertTrue(MessageSeal.mayShow(true, false, start, end * 1000, end * 1000 + 1, true))
        assertFalse("a test phone that wasn't asked", MessageSeal.mayShow(true, false, start, end * 1000, start - 1, false))
        assertFalse("a preview follows its window", MessageSeal.mayShow(true, true, start, end * 1000, start - 1, true))
        assertEquals("Live never", SealFailure.EXPIRED, open(seal(), entry(doc(notAfter = end)), at = end * 1000 + 1, phone = "pvw_AbCdEfGhIjKlMnOpQrStUvWx", asked = true))
        assertFalse("Live never", MessageSeal.mayShow(false, false, start, end * 1000, start - 1, true))
    }

    @Test
    fun aPreviewIsTakenOnlyByThePhoneItWasSignedForUntilItsEndAndIsNeverRemembered() {
        val phone = "pvw_AbCdEfGhIjKlMnOpQrStUvWx"
        // Half an hour after the test's clock
        val end = now / 1000 + 1800
        // A preview is shown at once: it has no start
        fun preview(mode: String, device: Any? = phone, notAfter: Long? = end, notBefore: Long? = null) =
            doc(mode = mode, version = 1, notAfter = notAfter, notBefore = notBefore, preview = JSONObject().put("device", device))
        val id = doc().getString("message_id")
        // The same in a test build (the test key) and in the app from the store (the live key)
        for ((mode, signer) in listOf("test" to TestKeys.TEST, "live" to TestKeys.LIVE)) {
            val state = state("signing-$mode-preview.json")
            // The phone has seen version 20 of the message: a preview is of a draft, and is no version at all
            state.saw(id, 20)
            val app = seal(mode, state = state)
            val e = entry(preview(mode), signer)
            val opened = open(app, e, phone = phone) as SealedMessage
            assertTrue(mode, opened.preview)
            assertEquals(mode, end * 1000, opened.notAfterMs)
            assertEquals("$mode: a preview leaves no trace in the version memory", 20, state.newest(id))
            // No other phone takes it, and no phone that isn't paired
            assertEquals(mode, SealFailure.WRONG_DEVICE, open(app, e, phone = "pvw_another_phone_0123456789"))
            assertEquals(mode, SealFailure.WRONG_DEVICE, open(app, e, phone = phone.uppercase()))
            assertEquals(mode, SealFailure.WRONG_DEVICE, open(app, e, phone = phone + "x"))
            assertEquals(mode, SealFailure.WRONG_DEVICE, open(app, e, phone = phone.dropLast(1)))
            assertEquals(mode, SealFailure.WRONG_DEVICE, open(app, e, phone = ""))
            assertEquals(mode, SealFailure.WRONG_DEVICE, open(app, e, phone = null))
            // Until its end and not a moment longer, also on a paired test phone that was asked to show it
            assertTrue(mode, open(app, e, at = end * 1000 - 1, phone = phone) is SealedMessage)
            assertEquals(mode, SealFailure.EXPIRED, open(app, e, at = end * 1000, phone = phone))
            assertEquals(mode, SealFailure.EXPIRED, open(app, e, at = end * 1000, phone = phone, asked = true))
            assertEquals("$mode: nothing was remembered on the way", 20, state.newest(id))
            // A published message is no preview on any phone, paired or not
            assertFalse((open(app, entry(doc(mode = mode, version = 21), signer), phone = phone) as SealedMessage).preview)
        }
        // Live and Test never cross, for a preview as for anything else
        assertEquals(SealFailure.WRONG_MODE, open(seal(), entry(preview("live"), TestKeys.TEST), phone = phone))
        assertEquals(SealFailure.WRONG_MODE, open(seal(), entry(preview("test"), TestKeys.TEST), phone = phone))
        assertEquals(SealFailure.WRONG_MODE, open(seal("test"), entry(preview("live"), TestKeys.LIVE), phone = phone))
        assertEquals(SealFailure.WRONG_MODE, open(seal("test"), entry(preview("live"), TestKeys.TEST), phone = phone))
        // Signed for this phone but for another app: not this app's
        val elsewhere = doc(preview = JSONObject().put("device", phone), notAfter = end, notBefore = null,
            apps = JSONArray().put(JSONObject().put("id", "app_1").put("platform", "android").put("identifier", "com.other")))
        assertEquals(SealFailure.WRONG_APP, open(seal(), entry(elsewhere), phone = phone))
        // Its form: `false`, or exactly the one phone it is for; and a preview always ends
        val odd = listOf<Any?>(
            true, null, "yes", 1, JSONObject(), JSONArray().put(phone), JSONObject().put("device", phone).put("also", 1), JSONObject().put("phone", phone),
            JSONObject().put("device", "pvw_too_short_1"), JSONObject().put("device", "x".repeat(65)), JSONObject().put("device", "pvw_with a space_0123456789"),
            JSONObject().put("device", "pvw_AbCdEfGhIjKlMnOpQrStUvW\u00e9"), JSONObject().put("device", 7), JSONObject().put("device", JSONObject.NULL),
        )
        for (bad in odd) assertEquals("$bad", SealFailure.MALFORMED, open(seal(), entry(doc(preview = bad, notAfter = end, notBefore = null)), phone = phone))
        assertEquals("a preview without an end", SealFailure.MALFORMED, open(seal(), entry(preview("live", notAfter = null)), phone = phone))
        assertEquals("a preview with a start", SealFailure.MALFORMED, open(seal(), entry(preview("live", notBefore = now / 1000 - 60)), phone = phone))
        assertEquals("a preview with a start and no end", SealFailure.MALFORMED, open(seal(), entry(preview("live", notBefore = now / 1000 - 60, notAfter = null)), phone = phone))
        // The shortest and the longest ID a phone can have
        for (edge in listOf("a".repeat(16), "Z9_-".repeat(16))) {
            assertTrue(edge, open(seal(), entry(preview("live", device = edge)), phone = edge) is SealedMessage)
            assertTrue(MessageSeal.isPreviewId(edge))
        }
        for (notAnId in listOf(null, "", "a".repeat(15), "a".repeat(65), "pvw with spaces 0123456789", "pvw_AbCdEfGhIjKlMnOpQrStUvW\u00e9")) assertFalse("$notAnId", MessageSeal.isPreviewId(notAnId))
    }

    @Test
    fun anOlderVersionOfAMessageAlreadySeenIsRefusedAlsoAfterARestart() {
        val file = File(folder.root, "signing-live.json")
        val first = SigningState(file)
        val phone = seal(state = first)
        assertTrue(open(phone, entry(doc(version = 4))) is SealedMessage)
        assertTrue(first.save())
        assertTrue("the same version again", open(phone, entry(doc(version = 4))) is SealedMessage)
        assertEquals(SealFailure.OLDER_VERSION, open(phone, entry(doc(version = 3))))
        assertTrue(open(phone, entry(doc(version = 7))) is SealedMessage)
        assertEquals(SealFailure.OLDER_VERSION, open(phone, entry(doc(version = 6))))
        assertTrue("another message has its own versions", open(phone, entry(doc(id = "iam_01JE0000000000000000000008", version = 1))) is SealedMessage)
        assertTrue(first.save())
        // A new launch
        val later = seal(state = SigningState(file))
        assertEquals(SealFailure.OLDER_VERSION, open(later, entry(doc(version = 6))))
        assertTrue(open(later, entry(doc(version = 7))) is SealedMessage)
        // A message that failed its check is not remembered
        val untouched = SigningState(File(folder.root, "other.json"))
        assertEquals(SealFailure.UNKNOWN_KEY, open(seal(state = untouched), entry(doc(version = 9), Signer.ed25519("live"))))
        assertEquals(0, untouched.newest(doc().getString("message_id")))
    }

    @Test
    fun aSigningMemoryThatCannotBeReadBackIsLostNotEmptyUntilItIsWrittenAgain() {
        val file = File(folder.root, "signing-live.json")
        // Never written: whole (a phone that has seen nothing yet)
        assertTrue(SigningState(file).whole)
        // Empty, cut short, not JSON, or without one of the two things it always holds
        for (broken in listOf("", "{\"revoked\":[\"abc", "not json", "{}", "{\"revoked\":[]}", "{\"versions\":{}}", "[]")) {
            file.writeText(broken)
            val state = SigningState(file)
            assertFalse("\"$broken\"", state.whole)
            assertEquals(0, state.newest("iam_x"))
            // Written again, as after a manifest that came fresh, it is whole: in this launch and in the next
            state.saw("iam_x", 3)
            assertTrue(state.save())
            assertTrue(state.whole)
            val next = SigningState(file)
            assertTrue(next.whole)
            assertEquals(3, next.newest("iam_x"))
        }
        // One that reads back is whole, with what it held
        file.writeText("{\"revoked\":[\"k1\"],\"versions\":{\"iam_y\":2}}")
        val kept = SigningState(file)
        assertTrue(kept.whole)
        assertTrue(kept.isRevoked("k1"))
        assertEquals(2, kept.newest("iam_y"))
        // Lost, with nothing new to note: saving still writes a whole file
        file.writeText("garbage")
        val empty = SigningState(file)
        assertFalse(empty.whole)
        assertTrue(empty.save())
        assertTrue(SigningState(file).whole)
    }

    @Test
    fun theVersionMemoryKeepsTenThousandMessagesAndLetsTheOldestGo() {
        val file = File(folder.root, "signing-live.json")
        val state = SigningState(file)
        for (i in 0 until SigningState.MAX_VERSIONS) state.saw("iam_$i", 2)
        assertTrue(state.save())
        assertEquals(2, SigningState(file).newest("iam_0"))
        // Seen again: it is among the newest now
        state.saw("iam_0", 2)
        state.saw("iam_new", 1)
        assertEquals("the one seen longest ago went", 0, state.newest("iam_1"))
        assertEquals(2, state.newest("iam_0"))
        assertEquals(1, state.newest("iam_new"))
        assertEquals(2, state.newest("iam_${SigningState.MAX_VERSIONS - 1}"))
    }

    @Test
    fun aRevocationNoticeSignedByTheBackupKeyEndsTheMainKeyForGood() {
        val file = File(folder.root, "signing-live.json")
        val state = SigningState(file)
        val phone = seal(state = state)
        fun notice(revoked: String, by: Signer, purpose: String = "revocation", type: String = "revocation", v: Int = 1): JSONArray {
            val text = Canonical.write(JSONObject().put("issued_at", 1796083200).put("org", TestKeys.ORG).put("revoked_kid", revoked).put("type", type).put("v", v))
            return JSONArray().put(JSONObject().put("signed", text).put("signatures", JSONArray().put(by.sign(purpose, text))))
        }
        val both = entry(doc(), TestKeys.LIVE, TestKeys.BACKUP)
        val mainOnly = entry(doc(), TestKeys.LIVE)
        assertEquals(TestKeys.LIVE.keyId, (open(phone, both) as SealedMessage).keyId)

        // None of these is a notice: nobody but the holder of the backup key can revoke, and only a main key
        phone.revocations(notice(TestKeys.LIVE.keyId, TestKeys.LIVE))
        phone.revocations(notice(TestKeys.LIVE.keyId, TestKeys.TEST))
        phone.revocations(notice(TestKeys.LIVE.keyId, Signer.ed25519("backup")))
        phone.revocations(notice(TestKeys.BACKUP.keyId, TestKeys.BACKUP))
        phone.revocations(notice("aaaaaaaaaaaaaaaa", TestKeys.BACKUP))
        phone.revocations(notice(TestKeys.LIVE.keyId, TestKeys.BACKUP, purpose = "inapp-message"))
        phone.revocations(notice(TestKeys.LIVE.keyId, TestKeys.BACKUP, type = "inapp_message"))
        phone.revocations(notice(TestKeys.LIVE.keyId, TestKeys.BACKUP, v = 2))
        phone.revocations(JSONArray().put("nonsense").put(JSONObject().put("signed", 7)))
        phone.revocations(null)
        assertFalse(state.isRevoked(TestKeys.LIVE.keyId))
        assertTrue(open(phone, mainOnly) is SealedMessage)

        // The published notice with its published signature
        val published = JSONArray().put(
            JSONObject().put("signed", """{"issued_at":1796083200,"org":"org_01JE0000000000000000000000","revoked_kid":"njqwrd5z7c3fhqdz","type":"revocation","v":1}""")
                .put("signatures", JSONArray().put(JSONObject().put("kid", "j4ifijqjvixs2b3h").put("sig", "_aI4GUHqkmubhMWQ2aEiWo6dOAvH_DJyuw4LXYnvJWxKV668hnpTwdDRE-FZJBr_3CtTlyZtgJhsWEk6XS6yBw"))),
        )
        phone.revocations(published)
        assertTrue(state.isRevoked(TestKeys.LIVE.keyId))
        assertTrue(state.save())
        // From now on the main key's signature is ignored, also on what it signed before; the backup key's counts
        assertEquals(SealFailure.KEY_REVOKED, open(phone, mainOnly))
        assertEquals(TestKeys.BACKUP.keyId, (open(phone, both) as SealedMessage).keyId)
        // For good: a new launch, and nothing in a later manifest takes it back
        val later = seal(state = SigningState(file))
        later.revocations(JSONArray())
        assertEquals(SealFailure.KEY_REVOKED, open(later, mainOnly))
        // Bytes this phone checked with that key before it was revoked are no exception
        assertEquals(SealFailure.KEY_REVOKED, open(later, mainOnly, known = { TestKeys.LIVE.keyId }))
        assertNotNull(file.readText())
        // Which word says why, when several keys are named and none will do: a key that could have signed and
        // didn't comes first, then a revoked key, then a key of the other mode; a key the app doesn't have last
        val stranger = Signer.ed25519("live")
        assertEquals(SealFailure.KEY_REVOKED, open(later, entry(doc(), TestKeys.LIVE, TestKeys.TEST, stranger)))
        assertEquals(SealFailure.WRONG_MODE, open(later, entry(doc(), TestKeys.TEST, stranger)))
        assertEquals(SealFailure.UNKNOWN_KEY, open(later, entry(doc(), stranger)))
        val spoiled = entry(doc(), TestKeys.LIVE, TestKeys.TEST, TestKeys.BACKUP)
        val last = spoiled.getJSONArray("signatures").getJSONObject(2)
        last.put("sig", last.getString("sig").reversed())
        assertEquals(SealFailure.BAD_SIGNATURE, open(later, spoiled))
    }

    @Test
    fun bytesThisPhoneCheckedBeforeArentPutThroughTheSlowPartAgainButEverythingElseIs() {
        val phone = seal()
        val good = entry(doc())
        val opened = open(phone, good) as SealedMessage
        // Read back from the phone's own storage with the signature text damaged: the bytes are the ones checked before
        val stored = JSONObject(good.toString())
        stored.getJSONArray("signatures").getJSONObject(0).put("sig", "A".repeat(86))
        assertEquals(SealFailure.BAD_SIGNATURE, open(phone, stored))
        assertTrue(open(phone, stored, known = { digest -> if (digest == opened.digest) opened.keyId else null }) is SealedMessage)
        // Other bytes under the same claim are checked in full
        val other = entry(doc(version = 5))
        other.getJSONArray("signatures").getJSONObject(0).put("sig", "A".repeat(86))
        assertEquals(SealFailure.BAD_SIGNATURE, open(phone, other, known = { digest -> if (digest == opened.digest) opened.keyId else null }))
        // A key that is no longer built into the app, another mode, another app, the end date: looked at every time
        val known: (String) -> String? = { opened.keyId }
        assertEquals(SealFailure.UNKNOWN_KEY, open(seal(keys = listOf(TestKeys.BACKUP.publicText)), stored, known = known))
        assertEquals(SealFailure.WRONG_MODE, open(seal("test"), stored, known = known))
        assertEquals(SealFailure.EXPIRED, open(phone, stored, at = 1_798_761_600_000L, known = known))
        val elsewhere = entry(doc(apps = JSONArray().put(JSONObject().put("id", "app_1").put("platform", "android").put("identifier", "com.other"))))
        assertEquals(SealFailure.WRONG_APP, open(phone, elsewhere, known = known))
    }

    @Test
    fun aManifestFullOfSignaturesThatDoNotHoldCannotKeepThePhoneBusy() {
        val phone = seal()
        // The app's own key named, a signature in the right form, made for another text
        fun spoiled(n: Int): JSONObject =
            entry(doc(id = "iam_spoiled_$n")).put("signatures", JSONArray().put(TestKeys.LIVE.sign("inapp-message", "another text $n")))
        val good = entry(doc(id = "iam_good"))
        // One manifest: after a handful of signatures that name the app's key and don't hold, the rest aren't
        // worked through, so what follows in that manifest is refused too
        phone.revocations(null)
        for (n in 0 until MessageSeal.MAX_FAILURES) assertEquals(SealFailure.BAD_SIGNATURE, open(phone, spoiled(n)))
        assertEquals(SealFailure.BAD_SIGNATURE, open(phone, spoiled(99)))
        assertEquals("in the same manifest", SealFailure.BAD_SIGNATURE, open(phone, good))
        // The next manifest starts afresh
        phone.revocations(null)
        assertTrue(open(phone, good) is SealedMessage)
        // Signatures by keys the app doesn't have cost nothing and count for nothing
        phone.revocations(null)
        val stranger = Signer.ed25519("live")
        for (n in 0 until MessageSeal.MAX_FAILURES * 2) assertEquals(SealFailure.UNKNOWN_KEY, open(phone, entry(doc(id = "iam_other_$n"), stranger)))
        assertTrue(open(phone, entry(doc(id = "iam_good_2"))) is SealedMessage)
    }
}
