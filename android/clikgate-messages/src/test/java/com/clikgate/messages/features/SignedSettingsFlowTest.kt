package com.clikgate.messages.features

import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.Canonical
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts.arr
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.Signer
import com.clikgate.messages.testkit.TestKeys
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * What the organisation's own signing service signed beside its messages: a notice that withdraws a message, and
 * the settings its messages are delivered under. Whoever controls what a phone is sent can leave either out, and
 * can change neither.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class SignedSettingsFlowTest : FeatureTest() {
    private val card = message(container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")))
    private val both = listOf(TestKeys.LIVE, TestKeys.BACKUP)

    private fun decided() {
        quiesce()
        settle(300)
    }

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

    private fun signed(text: String, purpose: String, by: List<Signer>) =
        JSONObject().put("signed", text).put("signatures", JSONArray(by.map { it.sign(purpose, text) }))

    /** A notice that withdraws every version of [messageId] up to [through]. */
    private fun withdrawal(messageId: String, through: Int, by: List<Signer> = both, purpose: String = "withdrawal"): JSONObject = signed(
        Canonical.write(
            JSONObject().put("issued_at", now / 1000).put("message_id", messageId).put("mode", "live").put("org", TestKeys.ORG)
                .put("through_version", through).put("type", "withdrawal").put("v", 1),
        ),
        purpose, by,
    )

    /** Signed settings that end [endsInMs] from now. */
    private fun settings(
        version: Int, perDay: Int, endsInMs: Long = 3_600_000, defaults: Boolean = true, web: Any = JSONObject.NULL, by: List<Signer> = both,
    ): JSONObject = signed(
        Canonical.write(
            JSONObject().put("mode", "live").put("not_after", (now + endsInMs) / 1000).put("org", TestKeys.ORG).put("type", "inapp_settings")
                .put("v", 1).put("version", version).put(
                    "settings",
                    obj(
                        "limits" to obj("overlays_per_session" to 1, "per_day" to perDay, "per_week" to 50),
                        "quiet" to obj("defaults" to defaults, "screens" to arr(), "words" to arr()),
                        "web_domains" to web,
                    ),
                ),
        ),
        "inapp-settings", by,
    )

    /** What the place "other" would be given now. */
    private fun other(): Any? {
        var answered: Any? = "unset"
        MessageThreads.onState { answered = Messages.forPlace("other", 720) }
        quiesce()
        return answered
    }

    private fun seen() {
        repeat(6) {
            pass(250)
            Thread.sleep(5)
        }
        await(what = "the view") { events("inapp_view").isNotEmpty() }
    }

    @Test
    fun aWithdrawnMessageLeavesAndStaysAwayAlsoWhenTheNoticeIsLeftOutLater() {
        val a = entry(id(1), "inline_card", card, "home_top", "version" to 3)
        backend.publish(a)
        start()
        awaitMessage()
        // The team ends the message: its signer signs the notice, and the manifest still lists the message
        backend.publish(a, extra = obj("withdrawals" to arr(withdrawal(id(1), 3))))
        refetch()
        await(what = "the withdrawn message to leave") { place.childCount == 0 }
        await(what = "the report") { skipped().isNotEmpty() }
        assertEquals(listOf(id(1) + ":signature_invalid:older_version"), skipped())
        // For good: a new launch, a server that leaves the notice out, and the stored manifest gone
        backend.publish(a)
        restart()
        File(app.cacheDir, "clikgate_messages").deleteRecursively()
        File(app.noBackupFilesDir, "clikgate_messages").walkTopDown().filter { it.isFile && it.name.startsWith("manifest.") }.toList().forEach { it.delete() }
        start()
        await(what = "the manifest call") { backend.manifestCalls.get() >= 3 }
        decided()
        assertEquals(0, place.childCount)
        // Published again as a new version, it shows: the message is not lost
        backend.publish(entry(id(1), "inline_card", card, "home_top", "version" to 4))
        refetch()
        awaitMessage()
    }

    @Test
    fun aManifestThatSaysOffStillBringsItsWithdrawalNotice() {
        val a = entry(id(1), "inline_card", card, "home_top", "version" to 3)
        backend.publish(a)
        start()
        awaitMessage()
        // The server says the messages are off, and the notice comes with that
        backend.publish(a, extra = obj("active" to false, "reason" to "paused", "withdrawals" to arr(withdrawal(id(1), 3))))
        refetch()
        await(what = "the message to leave") { place.childCount == 0 }
        // On again, without the notice: the message stays withdrawn
        backend.publish(a)
        refetch()
        await(what = "the report") { skipped().isNotEmpty() }
        assertEquals(listOf(id(1) + ":signature_invalid:older_version"), skipped())
        assertEquals(0, place.childCount)
    }

    @Test
    fun whatComesBesideTheSignedSettingsIsNotKeptAndTheyStillCountInANewLaunch() {
        val a = entry(id(1), "inline_card", card, "home_top")
        val b = entry(id(2), "inline_card", card, "other")
        val loose = obj("limits" to obj("per_day" to 1, "per_week" to 200))
        // The organisation's signed settings, with half a megabyte beside them that nobody signed
        val padded = settings(7, perDay = 2).put("x", "/".repeat(500_000))
        backend.publish(a, b, settings = loose, extra = obj("signed_settings" to padded))
        start()
        awaitMessage()
        seen()
        assertNotNull("two a day", other())
        val memory = File(File(app.noBackupFilesDir, "clikgate_messages"), "signing-live.json")
        assertTrue("the signing memory: ${memory.length()} bytes", memory.isFile && memory.length() < 4_000)
        assertEquals(setOf("signed", "signatures"), JSONObject(memory.readText()).getJSONObject("settings").keys().asSequence().toSet())
        // A new launch, the stored manifest gone and a server that sends unsigned settings only: the memory is
        // read back whole, and the signed settings the phone holds still count
        backend.publish(a, b, settings = loose)
        restart()
        File(app.cacheDir, "clikgate_messages").deleteRecursively()
        memory.parentFile!!.walkTopDown().filter { it.isFile && it.name.startsWith("manifest.") }.toList().forEach { it.delete() }
        start()
        await(what = "the manifest call") { backend.manifestCalls.get() >= 2 }
        decided()
        assertNotNull("two a day, as signed", other())
    }

    @Test
    fun thePhoneLooksAgainWhenTheSignedSettingsEndByWhicheverClockIsAhead() {
        val a = entry(id(1), "inline_card", card, "home_top")
        backend.publish(a, extra = obj("signed_settings" to settings(7, perDay = 2, endsInMs = 3_600_000)))
        start()
        awaitMessage()
        val end = (now + 3_600_000) / 1000 * 1000
        val next = Messages::class.java.getDeclaredMethod("nextMomentAfter", Long::class.javaPrimitiveType).apply { isAccessible = true }
        fun asked(): Long {
            var at = 0L
            MessageThreads.onState { at = next.invoke(Messages, now) as Long }
            quiesce()
            return at
        }
        assertEquals(end, asked())
        // The server's clock is a minute ahead of the phone's: the settings end a minute earlier by the phone's
        com.clikgate.messages.internal.manifest.Updates.skew = 60_000
        try {
            assertEquals(end - 60_000, asked())
            com.clikgate.messages.internal.manifest.Updates.skew = -60_000
            assertEquals(end, asked())
        } finally {
            com.clikgate.messages.internal.manifest.Updates.skew = 0
        }
    }

    @Test
    fun aNoticeNobodyButTheOrganisationCouldSignWithdrawsNothing() {
        val a = entry(id(1), "inline_card", card, "home_top", "version" to 3)
        backend.publish(a)
        start()
        awaitMessage()
        val notices = arr(
            // Signed by a stranger, by the test key in a Live app, as a message, and a notice changed after it was signed
            withdrawal(id(1), 3, by = listOf(Signer.ed25519("live"))),
            withdrawal(id(1), 3, by = listOf(TestKeys.TEST)),
            withdrawal(id(1), 3, purpose = "inapp-message"),
            withdrawal(id(1), 2).also { it.put("signed", it.getString("signed").replace("\"through_version\":2", "\"through_version\":3")) },
            "not a notice",
        )
        backend.publish(a, extra = obj("withdrawals" to notices))
        refetch()
        await(what = "the new manifest") { backend.manifestCalls.get() >= 2 }
        decided()
        assertEquals("the message stays", 1, place.childCount)
        assertTrue(skipped().isEmpty())
    }

    @Test
    fun signedSettingsCountInPlaceOfTheUnsignedOnesAndAfterTheirEndThePhoneFallsToTheLowestLimits() {
        val a = entry(id(1), "inline_card", card, "home_top")
        val b = entry(id(2), "inline_card", card, "other")
        // Unsigned, the manifest allows fifty a day. The organisation signed two
        val loose = obj("limits" to obj("per_day" to 50, "per_week" to 200))
        backend.publish(a, b, settings = loose, extra = obj("signed_settings" to settings(7, perDay = 2)))
        start()
        awaitMessage()
        seen()
        assertNotNull("two a day: the second place is given its message", other())
        // An older version of the settings, validly signed long ago, comes back: refused, version 7 stays
        backend.publish(a, b, settings = loose, extra = obj("signed_settings" to settings(6, perDay = 1)))
        refetch()
        await(what = "the new manifest") { backend.manifestCalls.get() >= 2 }
        decided()
        assertNotNull(other())
        // The signed settings end, and the server sends none: one a day, whatever the manifest says unsigned
        now += 2 * 3_600_000
        assertNull("the lowest limits, from the moment the signed settings ended", other())
        // For good, in a new launch too
        backend.publish(a, b, settings = loose)
        restart()
        start()
        await(what = "the manifest call") { backend.manifestCalls.get() >= 3 }
        decided()
        assertNull(other())
        // New signed settings bring the organisation's own limits back
        backend.publish(a, b, settings = loose, extra = obj("signed_settings" to settings(8, perDay = 2)))
        refetch()
        await(what = "the new manifest") { backend.manifestCalls.get() >= 4 }
        decided()
        assertNotNull(other())
    }

    @Test
    fun settingsNobodyButTheOrganisationCouldSignAreNotTakenInAndThePhoneNeverHeldAny() {
        val a = entry(id(1), "inline_card", card, "home_top")
        val b = entry(id(2), "inline_card", card, "other")
        // Signed by a stranger: the unsigned settings count, as on a phone that never saw signed ones
        val forged = settings(7, perDay = 1, by = listOf(Signer.ed25519("live")))
        backend.publish(a, b, settings = obj("limits" to obj("per_day" to 2, "per_week" to 50)), extra = obj("signed_settings" to forged))
        start()
        awaitMessage()
        seen()
        assertNotNull(other())
        // Changed after they were signed: the same
        val changed = settings(7, perDay = 1).also { it.put("signed", it.getString("signed").replace("\"per_week\":50", "\"per_week\":51")) }
        backend.publish(a, b, settings = obj("limits" to obj("per_day" to 2, "per_week" to 50)), extra = obj("signed_settings" to changed))
        refetch()
        await(what = "the new manifest") { backend.manifestCalls.get() >= 2 }
        decided()
        assertNotNull(other())
    }

    @Test
    fun aKeyRevokedAfterItSignedTheSettingsTakesThemOutOfForce() {
        val a = entry(id(1), "inline_card", card, "home_top")
        val b = entry(id(2), "inline_card", card, "other")
        // Signed with the main key alone
        backend.publish(a, b, extra = obj("signed_settings" to settings(7, perDay = 2, by = listOf(TestKeys.LIVE))))
        start()
        awaitMessage()
        seen()
        assertNotNull(other())
        // The main key is revoked: the settings it signed count no longer, and the messages still show by the backup key
        backend.revoke(TestKeys.LIVE)
        backend.publish(a, b, extra = obj("signed_settings" to settings(7, perDay = 2, by = listOf(TestKeys.LIVE))))
        refetch()
        await(what = "the new manifest") { backend.manifestCalls.get() >= 2 }
        decided()
        assertEquals(1, place.childCount)
        assertNull("the lowest limits", other())
    }
}
