package com.clikgate.messages.gate

import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.gate.Ed25519
import com.clikgate.messages.internal.gate.KeyRole
import com.clikgate.messages.internal.gate.MessageSeal
import com.clikgate.messages.internal.gate.Placeholders
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.gate.SealFailure
import com.clikgate.messages.internal.gate.SealedMessage
import com.clikgate.messages.internal.gate.SigningKeys
import com.clikgate.messages.internal.gate.SigningState
import com.clikgate.messages.internal.gate.TrustedKey
import com.clikgate.messages.internal.safety.Refused
import com.clikgate.messages.testkit.Signer
import com.clikgate.messages.testkit.TestKeys
import java.io.File
import java.security.MessageDigest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * The shared test vectors of message signing (`shared/signing`), which every implementation of it runs: the server
 * SDKs that sign, and the phones that check. Here: key texts, signatures, the check of one message, revocation
 * notices, values filled in on the phone, and what a deep link opens. A case that fails is this module's bug,
 * never the vector's.
 */
@RunWith(RobolectricTestRunner::class)
internal class SigningVectorsTest {
    @get:Rule
    val folder = TemporaryFolder()

    private fun vectors(name: String): JSONObject {
        val stream = javaClass.classLoader!!.getResourceAsStream("signing/$name.json")
        assertTrue("shared/signing/$name.json is on the test classpath", stream != null)
        return JSONObject(String(stream!!.readBytes(), Charsets.UTF_8))
    }

    private fun objects(list: JSONArray): List<JSONObject> = (0 until list.length()).map { list.getJSONObject(it) }
    private fun strings(list: JSONArray): List<String> = (0 until list.length()).map { list.getString(it) }
    private fun joined(parts: JSONArray): String = strings(parts).joinToString("")
    private fun hex(text: String): ByteArray = Signer.hex(text)
    private fun sha256(text: String): String = SigningKeys.hex(MessageDigest.getInstance("SHA-256").digest(text.toByteArray(Charsets.UTF_8)))

    /** What the phone does with one signature of [document]: is it [key]'s, for [purpose]? */
    private fun verifies(key: TrustedKey, purpose: String, document: String, signature: JSONObject): Boolean {
        val kid = signature.getString("kid")
        if (kid != key.keyId) return false
        val raw = SigningKeys.signatureBytes(signature.getString("sig")) ?: return false
        return key.verify(SigningKeys.signingInput(purpose, kid, sha256(document)), raw)
    }

    @Test
    fun everyKeyIsReadAsWhatItIsAndEveryBadOneIsRefusedForItsReason() {
        val v = vectors("keys")
        val keys = objects(v.getJSONArray("keys"))
        assertTrue("the vector keys", keys.size >= 9)
        for (k in keys) {
            val name = k.getString("name")
            val text = k.getString("public")
            assertNull(name, SigningKeys.problem(text))
            val key = SigningKeys.parse(text)!!
            assertEquals(name, k.getString("role"), key.role.text)
            assertEquals(name, if (k.getString("algorithm") == "ed25519") SigningKeys.ED25519 else SigningKeys.P256, key.algorithm)
            assertEquals(name, k.getString("public_hex"), SigningKeys.hex(key.bytes))
            assertEquals(name, k.getString("key_id"), key.keyId)
            // The secret half of a key has no place in an app: it is refused, whatever is asked of it
            val secret = joined(k.getJSONArray("secret_parts"))
            assertEquals(name, "public_key_expected", SigningKeys.problem(secret))
            assertNull(name, SigningKeys.parse(secret))
            assertTrue(name, SigningKeys.read(listOf(secret)).isEmpty())
        }
        val bad = objects(v.getJSONArray("invalid_public"))
        assertTrue("the bad public keys", bad.size >= 10)
        for (b in bad) {
            val text = joined(b.getJSONArray("text_parts"))
            assertEquals(b.getString("name"), b.getString("error"), SigningKeys.problem(text))
            assertNull(b.getString("name"), SigningKeys.parse(text))
            assertTrue(b.getString("name"), SigningKeys.read(listOf(text)).isEmpty())
        }
        // Whatever is wrong with a secret key's text, an app never takes it for a key it trusts
        for (b in objects(v.getJSONArray("invalid_secret"))) {
            if (b.getString("error") == "secret_key_expected") continue
            assertNull(b.getString("name"), SigningKeys.parse(joined(b.getJSONArray("text_parts"))))
        }
    }

    @Test
    fun signaturesVerifyOnlyForTheirKeyTheirPurposeAndTheirDocument() {
        val v = vectors("signatures")
        val byName = objects(vectors("keys").getJSONArray("keys")).associate { it.getString("name") to it.getString("public") }

        // The platform's own primitives first: a known answer for each
        val ed = v.getJSONObject("raw_ed25519")
        assertTrue(Ed25519.verify(hex(ed.getString("public_hex")), hex(ed.getString("message_hex")), hex(ed.getString("signature_hex"))))
        val p = v.getJSONObject("raw_p256")
        val curveKey = TrustedKey(KeyRole.LIVE, SigningKeys.P256, hex(p.getString("public_hex")), "raw")
        assertTrue(curveKey.verify(p.getString("message").toByteArray(Charsets.US_ASCII), hex(p.getString("signature_hex"))))

        val inputs = objects(v.getJSONArray("signing_inputs"))
        assertTrue(inputs.size >= 5)
        for (i in inputs) {
            val digest = sha256(i.getString("document"))
            assertEquals(i.getString("document_sha256"), digest)
            assertEquals(i.getString("signing_input"), String(SigningKeys.signingInput(i.getString("purpose"), i.getString("key_id"), digest), Charsets.US_ASCII))
        }

        val signed = objects(v.getJSONArray("signed"))
        assertTrue(signed.size >= 18)
        for (s in signed) {
            val key = SigningKeys.parse(byName.getValue(s.getString("key")))!!
            val what = s.getString("key") + " " + s.getString("purpose")
            assertEquals(what, key.keyId, s.getJSONObject("signature").getString("kid"))
            assertTrue(what, verifies(key, s.getString("purpose"), s.getString("document"), s.getJSONObject("signature")))
            // And for nothing else: not for another purpose, not for a document one character longer
            assertFalse(what, verifies(key, "setup-check", s.getString("document"), s.getJSONObject("signature")))
            assertFalse(what, verifies(key, s.getString("purpose"), s.getString("document") + " ", s.getJSONObject("signature")))
        }

        val cases = objects(v.getJSONArray("verify"))
        assertTrue(cases.size >= 17)
        for (c in cases) {
            val key = SigningKeys.parse(c.getString("public_key"))!!
            assertEquals(c.getString("name"), c.getBoolean("valid"), verifies(key, c.getString("purpose"), c.getString("document"), c.getJSONObject("signature")))
        }

        // R then S, as a signature travels, into the form the platform's ECDSA check reads
        var converted = 0
        for (d in objects(v.getJSONArray("ecdsa_der"))) {
            if (d.isNull("raw_hex")) continue
            assertEquals(d.getString("name"), d.getString("der_hex"), SigningKeys.hex(SigningKeys.rawToDer(hex(d.getString("raw_hex")))))
            converted++
        }
        assertTrue(converted >= 5)
    }

    private fun assertResult(name: String, expected: JSONObject, result: Any) {
        if (expected.getBoolean("ok")) {
            assertTrue("$name is taken, got ${(result as? SealFailure)?.code}", result is SealedMessage)
            assertEquals(name, expected.getString("key_id"), (result as SealedMessage).keyId)
        } else {
            assertTrue("$name is dropped", result is SealFailure)
            assertEquals(name, expected.getString("failure"), (result as SealFailure).code)
        }
    }

    /** What the phone remembers is exactly [expected], also after it was written and read back as a new launch does. */
    private fun assertRemembered(name: String, expected: JSONObject, state: SigningState, file: File, ids: Set<String>, keyIds: Set<String>) {
        assertTrue("$name: written", state.save())
        val revoked = strings(expected.getJSONArray("revoked_key_ids")).toSet()
        val versions = expected.getJSONObject("versions")
        for (s in listOf(state, SigningState(file))) {
            for (kid in keyIds + revoked) assertEquals("$name: $kid revoked", kid in revoked, s.isRevoked(kid))
            for (id in ids + versions.keys().asSequence().toSet()) assertEquals("$name: newest version of $id", versions.optInt(id, 0), s.newest(id))
        }
    }

    private fun stateFrom(given: JSONObject, file: File): SigningState {
        val state = SigningState(file)
        for (kid in strings(given.getJSONArray("revoked_key_ids"))) state.revoke(kid)
        val versions = given.getJSONObject("versions")
        for (id in versions.keys()) state.saw(id, versions.getInt(id))
        assertTrue(state.save())
        // What the phone holds when the case begins is what an earlier launch wrote
        return SigningState(file)
    }

    @Test
    fun everyMessageCheckGivesItsResultAndLeavesWhatThePhoneRemembersAsItShould() {
        val v = vectors("verification")
        val cases = objects(v.getJSONArray("cases"))
        assertTrue("the cases", cases.size >= 66)
        var previews = 0
        var notYet = 0
        for ((n, c) in cases.withIndex()) {
            val name = c.getString("name")
            val app = c.getJSONObject("app")
            val file = File(folder.root, "case-$n.json")
            val state = stateFrom(c.getJSONObject("state"), file)
            val keys = SigningKeys.read(strings(app.getJSONArray("signing_keys")))
            val mode = app.getString("mode")
            val seal = MessageSeal(keys, mode, app.getString("identifier"), state, app.getString("platform"))
            // "paired": a paired test phone that the dashboard asked to show this very message. "preview_id": the
            // phone's own preview ID when it is paired as a preview phone
            val asked = c.getBoolean("paired")
            val phone = if (c.isNull("preview_id")) null else c.getString("preview_id")
            val entry = c.getJSONObject("entry")
            val now = c.getLong("now") * 1000L
            val result = seal.open(entry, now, phone, asked, null)
            assertResult(name, c.getJSONObject("result"), result)
            // May it be on the screen at this moment? Never before its start by the phone's own clock, except what
            // the dashboard asked a paired test phone to show
            val shown = result is SealedMessage && MessageSeal.mayShow(mode == "test", result.preview, result.notBeforeMs, result.notAfterMs, now, asked)
            assertEquals("$name: may it show now", c.getBoolean("may_show"), shown)
            if (result is SealedMessage && result.preview) previews++
            if (result is SealedMessage && !shown) notYet++
            val ids = setOfNotNull(entry.opt("id") as? String)
            assertRemembered(name, c.getJSONObject("state_after"), state, file, ids, keys.map { it.keyId }.toSet())
        }
        assertTrue("previews that were taken: $previews", previews >= 3)
        assertTrue("messages taken and not shown yet: $notYet", notYet >= 2)
    }

    @Test
    fun manifestsOneAfterAnotherRevokeAKeyForGoodAndNeverGoBackAVersion() {
        val v = vectors("verification")
        // One app, with the first three vector keys: its main key, its backup key and its test key
        val trusted = objects(vectors("keys").getJSONArray("keys")).take(3).map { it.getString("public") }
        val file = File(folder.root, "app.json")
        val manifests = objects(v.getJSONArray("manifests"))
        assertTrue(manifests.size >= 6)
        for (m in manifests) {
            val name = m.getString("name")
            // Each manifest arrives in a new launch: only what was written is still known
            val state = SigningState(file)
            val keys = SigningKeys.read(trusted)
            val seal = MessageSeal(keys, "live", "com.payease.app", state)
            val manifest = m.getJSONObject("manifest")
            seal.revocations(manifest.optJSONArray("revocations"))
            val messages = objects(manifest.getJSONArray("messages"))
            val results = objects(m.getJSONArray("results"))
            assertEquals(name, results.size, messages.size)
            // Each manifest arrives at its own time
            val now = m.getLong("now") * 1000L
            // This app's phone is not a preview phone
            for ((i, e) in messages.withIndex()) assertResult("$name, message ${i + 1}", results[i], seal.open(e, now, null, false, null))
            assertRemembered(name, m.getJSONObject("state_after"), state, file, messages.map { it.getString("id") }.toSet(), keys.map { it.keyId }.toSet())
        }
    }

    @Test
    fun aRevocationNoticeCountsOnlyFromTheAppsOwnBackupKeyAndOnlyAgainstItsMainKey() {
        val notices = objects(vectors("revocations").getJSONArray("notices"))
        assertTrue(notices.size >= 17)
        for ((n, c) in notices.withIndex()) {
            val name = c.getString("name")
            val file = File(folder.root, "notice-$n.json")
            val state = SigningState(file)
            val keys = SigningKeys.read(strings(c.getJSONArray("signing_keys")))
            val notice = c.getJSONObject("notice")
            MessageSeal(keys, "live", "com.payease.app", state).revocations(JSONArray().put(notice))
            val expected = if (c.isNull("revoked_key_id")) null else c.getString("revoked_key_id")
            val named = JSONObject(notice.getString("signed")).optString("revoked_kid")
            assertTrue(state.save())
            for (s in listOf(state, SigningState(file))) {
                for (kid in keys.map { it.keyId } + named) assertEquals("$name: $kid", kid == expected, s.isRevoked(kid))
            }
        }
    }

    @Test
    fun aValueSentAtDeliveryIsUsedOnlyInTheShapeItsPlaceholderAllows() {
        // Such values aren't signed: a campaign's name or a referrer's first name comes with the delivery
        val values = objects(vectors("verification").getJSONArray("placeholder_values"))
        assertTrue("the values", values.size >= 226)
        for (v in values) {
            val name = v.getString("name")
            val value = v.getString("value")
            val taken = Placeholders.accept(name, value)
            assertEquals("$name: \"$value\"", v.getBoolean("accepted"), taken != null)
            if (taken != null) assertEquals("as it came, nothing changed in it", value, taken)
        }
    }

    @Test
    fun aDeepLinkOpensThePageItNamesAndAnAddressThatFailsOpensNothing() {
        val cases = objects(vectors("verification").getJSONArray("deep_links"))
        assertTrue("the deep links", cases.size >= 43)
        var pages = 0
        var links = 0
        var nothing = 0
        for (c in cases) {
            val path = c.getString("path")
            val schemes = strings(c.getJSONArray("app_schemes")).toSet()
            assertTrue("$path: the case says what opens", c.has("open"))
            val open = c.optJSONObject("open")
            // A phone knows its own schemes by what its own activities take; a tool may be told them. Both ways
            val policies = listOf(
                ActionPolicy(ownsUri = { uri -> uri.substringBefore("://", "") in schemes }),
                ActionPolicy(appSchemes = schemes, ownsUri = { true }),
            )
            for (policy in policies) {
                val action = try {
                    SafeAction.vet(JSONObject().put("type", "deep_link").put("path", path), policy)
                } catch (_: Refused) {
                    null
                }
                when (open?.getString("kind")) {
                    null -> {
                        assertNull("\"$path\" opens nothing", action)
                        // ...and the fallback is next
                        val next = SafeAction.vet(JSONObject().put("type", "deep_link").put("path", path).put("fallback", JSONObject().put("path", "/home")), policy)
                        assertEquals(path, SafeAction.Kind.APP_PATH, next.kind)
                        assertEquals(path, "/home", next.target)
                        nothing++
                    }
                    "page" -> {
                        // A page of the app, handed to the app's own path handler: never a link, whatever its host
                        assertEquals(path, SafeAction.Kind.APP_PATH, action?.kind)
                        assertEquals(path, open.getString("path"), action?.target)
                        pages++
                    }
                    "app_link" -> {
                        assertEquals(path, SafeAction.Kind.APP_LINK, action?.kind)
                        assertEquals(path, open.getString("address"), action?.target)
                        links++
                    }
                    else -> fail("$path: a kind of target these tests don't know (${open.getString("kind")})")
                }
            }
        }
        assertTrue("pages by path and by https address, links on the app's scheme, and addresses that open nothing", pages >= 20 && links >= 4 && nothing >= 50)
    }

    /** The manifest's entry for the signed [text], as [signer] signs it. What the entry says of itself is the document's own. */
    private fun entryFor(text: String, signer: Signer): JSONObject {
        val entry = JSONObject().put("signed", text).put("signatures", JSONArray().put(signer.sign("inapp-message", text)))
        val doc = try {
            JSONObject(text)
        } catch (_: Throwable) {
            null
        }
        return entry.put("id", doc?.opt("message_id") ?: "x").put("version", doc?.opt("version") ?: 1).put("variant", doc?.opt("variant") ?: JSONObject.NULL)
    }

    @Test
    fun aSignedTextIsTakenAsAMessageOnlyInTheExactShapeOfADocument() {
        val v = vectors("documents")
        // The keys the tests sign with are the vector keys themselves
        val published = objects(vectors("keys").getJSONArray("keys")).take(3).map { it.getString("public") }
        assertEquals(published, listOf(TestKeys.LIVE.publicText, TestKeys.BACKUP.publicText, TestKeys.TEST.publicText))
        val trusted = SigningKeys.read(published)
        var n = 0
        fun state() = SigningState(File(folder.root, "document-${n++}.json"))

        val good = objects(v.getJSONArray("messages"))
        assertTrue(good.size >= 8)
        var previews = 0
        for (m in good) {
            val name = m.getString("name")
            val text = m.getString("text")
            assertEquals(name, m.getString("sha256"), sha256(text))
            val doc = JSONObject(text)
            val mode = doc.getString("mode")
            val apps = doc.opt("apps") as? JSONArray
            val seal = MessageSeal(
                trusted, mode, apps?.getJSONObject(0)?.getString("identifier") ?: "com.payease.app", state(),
                apps?.getJSONObject(0)?.getString("platform") ?: "android",
            )
            // A moment inside its window; a preview is for the one phone it names
            val now = (if (doc.isNull("not_after")) 1_796_083_260L else doc.getLong("not_after") - 1) * 1000L
            val phone = doc.optJSONObject("preview")?.getString("device")
            val entry = entryFor(text, if (mode == "test") TestKeys.TEST else TestKeys.LIVE)
            val opened = seal.open(entry, now, phone, false, null)
            assertTrue("$name is a document: ${(opened as? SealFailure)?.code}", opened is SealedMessage)
            assertEquals(name, doc.getInt("version"), (opened as SealedMessage).version)
            assertEquals(name, if (doc.isNull("variant")) null else doc.getString("variant"), opened.variant)
            assertEquals(name, phone != null, opened.preview)
            if (phone != null) {
                previews++
                // ... and for no other phone, and not for a phone that isn't paired
                assertEquals(name, SealFailure.WRONG_DEVICE, seal.open(entry, now, phone + "x", false, null))
                assertEquals(name, SealFailure.WRONG_DEVICE, seal.open(entry, now, null, false, null))
            }
        }
        assertTrue("a preview in Test and one in Live", previews >= 2)

        val bad = objects(v.getJSONArray("invalid_messages"))
        assertTrue(bad.size >= 41)
        var refused = 0
        for (m in bad) {
            // The app checks the bytes it was given, whatever their form: what isn't canonical is the signer's to refuse
            if (m.getJSONObject("problem").getString("code") == "not_canonical") continue
            val name = m.getString("name")
            val text = m.getString("text")
            // Signed by the organisation's own key all the same: it is the shape that is wrong
            for ((mode, signer) in listOf("live" to TestKeys.LIVE, "test" to TestKeys.TEST)) {
                val seal = MessageSeal(trusted, mode, "com.payease.app", state())
                // Whatever the phone is: paired or not, asked or not
                val phone = try {
                    JSONObject(text).optJSONObject("preview")?.optString("device")
                } catch (_: Throwable) {
                    null
                } ?: "pvd_01JE0000000000000000000060"
                assertEquals("$name in a $mode app", SealFailure.MALFORMED, seal.open(entryFor(text, signer), 1_796_083_260_000L, phone, true, null))
                assertEquals("$name in a $mode app", SealFailure.MALFORMED, seal.open(entryFor(text, signer), 1_796_083_260_000L, null, false, null))
            }
            refused++
        }
        assertTrue(refused >= 39)

        // A revocation notice, the same: only a text in the exact shape of one revokes
        for (c in objects(v.getJSONArray("revocations"))) {
            if (!c.isNull("problem") && c.getJSONObject("problem").getString("code") == "not_canonical") continue
            val text = c.getString("text")
            val remembered = state()
            val notice = JSONObject().put("signed", text).put("signatures", JSONArray().put(TestKeys.BACKUP.sign("revocation", text)))
            MessageSeal(trusted, "live", "com.payease.app", remembered).revocations(JSONArray().put(notice))
            assertEquals(c.getString("name"), c.isNull("problem"), remembered.isRevoked(TestKeys.LIVE.keyId))
        }
    }
}
