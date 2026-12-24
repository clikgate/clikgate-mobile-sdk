package com.clikgate.messages.gate

import com.clikgate.messages.internal.gate.ActionPolicy
import com.clikgate.messages.internal.gate.MessageSeal
import com.clikgate.messages.internal.gate.SealFailure
import com.clikgate.messages.internal.gate.SealedMessage
import com.clikgate.messages.internal.gate.SigningKeys
import com.clikgate.messages.internal.gate.SigningState
import com.clikgate.messages.internal.manifest.Manifest
import com.clikgate.messages.testkit.Signer
import com.clikgate.messages.testkit.TestKeys
import java.io.File
import java.security.MessageDigest
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/**
 * The shared test vectors of signed settings and of withdrawal notices (`shared/signing`: `settings.json`,
 * `withdrawals.json`, and the manifests that carry either, `manifests.json`), which every implementation runs.
 * A case that fails is this module's bug, never the vector's.
 */
@RunWith(RobolectricTestRunner::class)
internal class SignedSettingsVectorsTest {
    @get:Rule
    val folder = TemporaryFolder()

    private fun vectors(name: String): JSONObject {
        val stream = javaClass.classLoader!!.getResourceAsStream("signing/$name.json")
        assertTrue("shared/signing/$name.json is on the test classpath", stream != null)
        return JSONObject(String(stream!!.readBytes(), Charsets.UTF_8))
    }

    private fun objects(list: JSONArray): List<JSONObject> = (0 until list.length()).map { list.getJSONObject(it) }
    private fun strings(list: JSONArray?): List<String> = (0 until (list?.length() ?: 0)).map { list!!.getString(it) }
    private fun sha256(text: String): String = SigningKeys.hex(MessageDigest.getInstance("SHA-256").digest(text.toByteArray(Charsets.UTF_8)))

    private var files = 0
    private fun file(): File = File(folder.root, "state-${files++}.json")

    /** What the phone holds when a case begins, as an earlier launch wrote it. */
    private fun stateFrom(given: JSONObject, file: File): SigningState {
        val state = SigningState(file)
        for (kid in strings(given.getJSONArray("revoked_key_ids"))) state.revoke(kid)
        val versions = given.getJSONObject("versions")
        for (id in versions.keys()) state.saw(id, versions.getInt(id))
        given.optJSONObject("held")?.let { state.hold(it) }
        assertTrue(state.save())
        return SigningState(file)
    }

    /** The signed settings a phone keeps: the text, and of its signatures the first eight, which are all it looks at. */
    private fun kept(carried: JSONObject?): String? {
        if (carried == null) return null
        val signatures = objects(carried.getJSONArray("signatures")).take(8).map { it.getString("kid") + " " + it.getString("sig") }
        return carried.getString("signed") + "\n" + signatures.joinToString("\n")
    }

    private fun signerFor(text: String): Signer = try {
        if (JSONObject(text).opt("mode") == "test") TestKeys.TEST else TestKeys.LIVE
    } catch (_: Throwable) {
        TestKeys.LIVE
    }

    private fun carried(text: String, purpose: String, signer: Signer = signerFor(text)) =
        JSONObject().put("signed", text).put("signatures", JSONArray().put(signer.sign(purpose, text)))

    private fun sealFor(app: JSONObject, state: SigningState) =
        MessageSeal(SigningKeys.read(strings(app.getJSONArray("signing_keys"))), app.getString("mode"), "com.payease.app", state)

    // ------------------------------------------------------------------------------------------- signed settings

    @Test
    fun aSignedTextIsTakenAsSettingsOnlyInTheExactShapeOfASettingsDocument() {
        val v = vectors("settings")
        val trusted = SigningKeys.read(TestKeys.PUBLIC)
        val good = objects(v.getJSONArray("documents"))
        assertTrue(good.size >= 12)
        for (d in good) {
            val name = d.getString("name")
            val text = d.getString("text")
            assertEquals(name, d.getString("sha256"), sha256(text))
            val doc = JSONObject(text)
            val state = SigningState(file())
            val seal = MessageSeal(trusted, doc.getString("mode"), "com.payease.app", state)
            // One second before its end. Settings that end at second 0 have always ended: a document all the same
            val end = doc.getLong("not_after")
            val inForce = seal.settings(carried(text, "inapp-settings"), maxOf(0L, end - 1) * 1000L)
            if (end == 0L) {
                assertEquals(name, SealFailure.EXPIRED, seal.settingsFailure)
                assertNull(name, inForce)
                continue
            }
            assertNull("$name is a settings document: ${seal.settingsFailure?.code}", seal.settingsFailure)
            assertEquals(name, text, inForce?.toString()?.let { state.held!!.getString("signed") })
            assertEquals(name, doc.getInt("version"), state.newest(SigningState.SETTINGS))
            // ... and at its end it is in force no longer
            assertNull(name, seal.settings(null, end * 1000L))
        }

        val bad = objects(v.getJSONArray("invalid_documents"))
        assertTrue(bad.size >= 54)
        var refused = 0
        for (d in bad) {
            // The app checks the bytes it was given, whatever their form: what isn't canonical is the signer's to refuse
            if (d.getJSONObject("problem").getString("code") == "not_canonical") continue
            val name = d.getString("name")
            val text = d.getString("text")
            // Signed by the organisation's own key all the same: it is the shape that is wrong
            for ((mode, signer) in listOf("live" to TestKeys.LIVE, "test" to TestKeys.TEST)) {
                val state = SigningState(file())
                val seal = MessageSeal(trusted, mode, "com.payease.app", state)
                assertNull("$name in a $mode app", seal.settings(carried(text, "inapp-settings", signer), 1_796_083_260_000L))
                assertEquals("$name in a $mode app", SealFailure.MALFORMED, seal.settingsFailure)
                assertNull(name, state.held)
                assertEquals(name, 0, state.newest(SigningState.SETTINGS))
            }
            refused++
        }
        assertTrue(refused >= 52)

        val input = v.getJSONObject("signing_input")
        assertEquals(MessageSeal.PURPOSE_SETTINGS, input.getString("purpose"))
        assertEquals(
            input.getString("input"),
            String(SigningKeys.signingInput(MessageSeal.PURPOSE_SETTINGS, input.getString("key_id"), sha256(input.getString("text"))), Charsets.US_ASCII),
        )
    }

    /** The manifest's own settings, which nobody signed, as a manifest carries them. */
    private fun unsigned(u: JSONObject): JSONObject {
        val settings = JSONObject()
        if (!u.isNull("limits")) settings.put("limits", u.getJSONObject("limits"))
        settings.put("quiet", JSONObject().put("screens", u.getJSONArray("quiet_screens")).put("words", u.getJSONArray("quiet_words")))
        if (!u.isNull("web_domains")) settings.put("action_policy", JSONObject().put("allowed_web_domains", u.getJSONArray("web_domains")))
        return JSONObject().put("schema_version", 1).put("active", true).put("settings", settings)
    }

    @Test
    fun everySettingsCaseGivesItsResultTheSettingsInForceAndWhatThePhoneKeeps() {
        val cases = objects(vectors("settings").getJSONArray("cases"))
        assertTrue("the cases", cases.size >= 38)
        val sources = HashMap<String, Int>()
        for (c in cases) {
            val name = c.getString("name")
            val file = file()
            val state = stateFrom(c.getJSONObject("state"), file)
            val seal = sealFor(c.getJSONObject("app"), state)
            val doc = seal.settings(c.optJSONObject("signed_settings"), c.getLong("now") * 1000L)

            // What taking them in gave
            if (c.isNull("result")) {
                assertNull("$name: nothing came", seal.settingsFailure)
            } else {
                val result = c.getJSONObject("result")
                if (result.getBoolean("ok")) {
                    assertNull("$name is taken in: ${seal.settingsFailure?.code}", seal.settingsFailure)
                    assertEquals(name, result.getString("key_id"), seal.settledBy)
                    assertEquals(name, result.getInt("version"), JSONObject(state.held!!.getString("signed")).getInt("version"))
                } else {
                    assertEquals(name, result.getString("failure"), seal.settingsFailure?.code)
                }
            }

            // The settings that count from here on
            val expected = c.getJSONObject("in_force")
            val m = Manifest(unsigned(c.getJSONObject("unsigned")))
            m.rule(doc, seal.last)
            val source = if (doc != null) "signed" else if (seal.last != null) "floor" else "unsigned"
            assertEquals("$name: where they come from", expected.getString("source"), source)
            sources[source] = (sources[source] ?: 0) + 1
            val limits = expected.getJSONObject("limits")
            assertEquals("$name: a day", limits.getInt("per_day"), m.perDay)
            assertEquals("$name: a week", limits.getInt("per_week"), m.perWeek)
            assertEquals("$name: a session", limits.getInt("overlays_per_session"), m.perSession)
            assertEquals("$name: quiet screens", strings(expected.getJSONArray("quiet_screens")).toSet(), m.quietScreens)
            val words = strings(expected.getJSONArray("quiet_words"))
            assertEquals("$name: quiet words", if (expected.getBoolean("quiet_defaults")) Manifest.DEFAULT_QUIET + words else words, m.quietWords)
            assertEquals("$name: the built-in quiet words", expected.getBoolean("quiet_defaults"), m.quiet("PaymentReview"))
            val web = ActionPolicy.read(m.policy, emptyMap(), null) { false }.webDomains
            assertEquals("$name: web domains", if (expected.isNull("web_domains")) null else strings(expected.getJSONArray("web_domains")).toSet(), web)
            assertEquals("$name: their end", if (doc == null) 0L else doc.getLong("not_after") * 1000L, m.until)

            // What the phone keeps, also after it was written and read back as a new launch does
            val after = c.getJSONObject("state_after")
            assertTrue("$name: written", state.save())
            for (s in listOf(state, SigningState(file))) {
                assertEquals("$name: the version remembered", after.getJSONObject("versions").optInt(SigningState.SETTINGS, 0), s.newest(SigningState.SETTINGS))
                assertEquals("$name: the settings held", kept(after.optJSONObject("held")), kept(s.held))
            }
        }
        assertTrue("signed, floor and unsigned: $sources", sources.getValue("signed") >= 12 && sources.getValue("floor") >= 8 && sources.getValue("unsigned") >= 18)
    }

    @Test
    fun aLimitAMessageCarriesForItselfOnlyNarrowsTheOrganisations() {
        val limits = objects(vectors("settings").getJSONArray("message_limits"))
        assertTrue(limits.size >= 7)
        for (l in limits) {
            val own = if (l.isNull("own")) 0 else l.getInt("own")
            assertEquals(l.toString(), l.getInt("limit"), Manifest.limit(own, l.getInt("organisation")))
        }
    }

    // ---------------------------------------------------------------------------------------- withdrawal notices

    @Test
    fun aSignedTextWithdrawsOnlyInTheExactShapeOfANotice() {
        val v = vectors("withdrawals")
        val trusted = SigningKeys.read(TestKeys.PUBLIC)
        val notices = objects(v.getJSONArray("notices"))
        assertTrue(notices.size >= 20)
        var read = 0
        var refused = 0
        for (n in notices) {
            if (!n.isNull("problem") && n.getJSONObject("problem").getString("code") == "not_canonical") continue
            val name = n.getString("name")
            val text = n.getString("text")
            val doc = JSONObject(text)
            for ((mode, signer) in listOf("live" to TestKeys.LIVE, "test" to TestKeys.TEST)) {
                val state = SigningState(file())
                MessageSeal(trusted, mode, "com.payease.app", state).withdrawals(JSONArray().put(carried(text, "withdrawal", signer)))
                val id = doc.optString("message_id")
                // A notice that reads counts in the app of its own mode, and nowhere else
                val counts = n.isNull("problem") && doc.getString("mode") == mode
                assertEquals("$name in a $mode app", if (counts) doc.getInt("through_version") + 1 else 0, state.newest(id))
                assertEquals("$name: nothing is remembered under the settings' name", 0, state.newest(SigningState.SETTINGS))
                if (counts) read++ else if (!n.isNull("problem")) refused++
            }
        }
        assertTrue("notices that read: $read, texts refused: $refused", read >= 3 && refused >= 30)

        val input = v.getJSONObject("signing_input")
        assertEquals(MessageSeal.PURPOSE_WITHDRAWAL, input.getString("purpose"))
        assertEquals(
            input.getString("input"),
            String(SigningKeys.signingInput(MessageSeal.PURPOSE_WITHDRAWAL, input.getString("key_id"), sha256(input.getString("text"))), Charsets.US_ASCII),
        )
    }

    @Test
    fun aNoticeCountsOnlyFromAKeyTheAppTrustsForItsModeAndOnlyAsAWithdrawal() {
        val cases = objects(vectors("withdrawals").getJSONArray("accept"))
        assertTrue(cases.size >= 28)
        var taken = 0
        for (c in cases) {
            val name = c.getString("name")
            val file = file()
            val given = c.getJSONObject("state")
            val state = stateFrom(given, file)
            sealFor(c.getJSONObject("app"), state).withdrawals(JSONArray().put(c.getJSONObject("notice")))
            assertTrue("$name: written", state.save())
            val after = c.getJSONObject("versions_after")
            val ids = after.keys().asSequence().toSet() + given.getJSONObject("versions").keys().asSequence().toSet() + "iam_01JE0000000000000000000010"
            for (s in listOf(state, SigningState(file))) {
                for (id in ids) assertEquals("$name: the lowest version of $id still taken", after.optInt(id, 0), s.newest(id))
            }
            if (c.isNull("withdrawn")) {
                // No effect at all: what the phone remembered is what it remembers
                assertEquals(name, given.getJSONObject("versions").length(), after.length())
                for (id in after.keys()) assertEquals(name, given.getJSONObject("versions").optInt(id, 0), after.getInt(id))
            } else {
                taken++
            }
        }
        assertTrue("notices taken in: $taken", taken >= 13)
    }

    @Test
    fun afterAWithdrawalEveryVersionItNamesIsRefusedInEveryVariantAndAPreviewIsNot() {
        val v = vectors("withdrawals")
        val cases = objects(v.getJSONArray("after"))
        assertTrue(cases.size >= 6)
        for (c in cases) {
            val name = c.getString("name")
            val state = SigningState(file())
            val seal = MessageSeal(SigningKeys.read(TestKeys.PUBLIC), "live", "com.payease.app", state)
            seal.revocations(null)
            seal.withdrawals(JSONArray().put(v.getJSONObject("example")))
            val now = (if (c.isNull("now")) v.getLong("now") else c.getLong("now")) * 1000L
            val phone = if (c.isNull("preview_id")) null else c.getString("preview_id")
            assertResult(name, c.getJSONObject("result"), seal.open(c.getJSONObject("entry"), now, phone, false, null))
        }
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

    // ------------------------------------------------------------------------------------------------- manifests

    @Test
    fun onePhoneTakesEveryManifestInOrderNoticesThenSettingsThenMessages() {
        // One app, with the first three vector keys: its main key, its backup key and its test key
        val trusted = objects(vectors("keys").getJSONArray("keys")).take(3).map { it.getString("public") }
        val file = file()
        val earlier = objects(vectors("verification").getJSONArray("manifests"))
        val later = objects(vectors("manifests").getJSONArray("manifests"))
        assertTrue(earlier.size >= 6 && later.size >= 11)
        var withdrawals = 0
        var settings = 0
        for (m in earlier + later) {
            val name = m.getString("name")
            // Each manifest arrives in a new launch: only what was written is still known
            val state = SigningState(file)
            val keys = SigningKeys.read(trusted)
            val seal = MessageSeal(keys, "live", "com.payease.app", state)
            val manifest = m.getJSONObject("manifest")
            val now = m.getLong("now") * 1000L
            seal.revocations(manifest.optJSONArray("revocations"))
            seal.withdrawals(manifest.optJSONArray("withdrawals"))
            seal.settings(manifest.optJSONObject("signed_settings"), now)
            if (manifest.has("withdrawals")) withdrawals++
            if (manifest.has("signed_settings")) settings++
            val messages = objects(manifest.getJSONArray("messages"))
            val results = objects(m.getJSONArray("results"))
            assertEquals(name, results.size, messages.size)
            for ((i, e) in messages.withIndex()) assertResult("$name, message ${i + 1}", results[i], seal.open(e, now, null, false, null))

            val after = m.getJSONObject("state_after")
            assertTrue("$name: written", state.save())
            val revoked = strings(after.getJSONArray("revoked_key_ids")).toSet()
            val versions = after.getJSONObject("versions")
            val ids = messages.map { it.getString("id") }.toSet() + versions.keys().asSequence().toSet() + SigningState.SETTINGS
            for (s in listOf(state, SigningState(file))) {
                for (kid in keys.map { it.keyId }.toSet() + revoked) assertEquals("$name: $kid revoked", kid in revoked, s.isRevoked(kid))
                for (id in ids) assertEquals("$name: newest version of $id", versions.optInt(id, 0), s.newest(id))
                if (after.has("signed_settings")) assertEquals("$name: the settings held", kept(after.optJSONObject("signed_settings")), kept(s.held))
            }
        }
        assertTrue("manifests with notices: $withdrawals, with signed settings: $settings", withdrawals >= 7 && settings >= 2)
    }
}
