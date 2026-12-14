package com.clikgate.messages.features

import android.view.View
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.internal.gate.ActivationGate
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.Layouts.arr
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.image
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.text
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** What the module keeps on the phone: files left damaged, folders of an earlier key, limits on what it reads. */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class StoredStateTest : FeatureTest() {
    private val card = message(container("root", heading(), text()))
    private val key = "cg_sdk_live_0123456789"

    /** The folder the module keeps the manifest, limits and events of [key] in. */
    private fun folder(sdkKey: String = key): File =
        File(app.noBackupFilesDir, "clikgate_messages/" + (if (ActivationGate.isTestKey(sdkKey)) "test" else "live") + "-" + ActivationGate.fingerprint(sdkKey))

    /** Starts the module with [name] left in its folder as [content], and expects it to work as if it weren't there. */
    private fun startsWith(name: String, content: String) {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        val f = File(folder(), name)
        f.parentFile!!.mkdirs()
        f.writeText(content)
        start()
        awaitMessage("the message, as if the file had never been written")
        assertTrue("nothing was switched off", MessagesRuntime.mayShow)
    }

    @Test
    fun anEmptyLedgerIsAsIfThereWereNone() {
        startsWith("ledger.json", "")
        // ...and is written whole again once something is counted
        repeat(6) { pass(250); Thread.sleep(5) }
        await(what = "the ledger written again") { File(folder(), "ledger.json").let { it.isFile && it.readText().startsWith("{") } }
    }

    @Test
    fun aTruncatedLedgerIsAsIfThereWereNone() = startsWith("ledger.json", "{\"views\":{\"iam_0")

    @Test
    fun anEmptyManifestNoteIsAsIfThereWereNone() {
        File(folder(), "manifest.body").also { it.parentFile!!.mkdirs() }.writeText("{\"schema_version\":1}")
        startsWith("manifest.meta", "")
    }

    @Test
    fun aTruncatedManifestNoteIsAsIfThereWereNone() {
        File(folder(), "manifest.body").also { it.parentFile!!.mkdirs() }.writeText("{\"schema_version\":1}")
        startsWith("manifest.meta", "{\"etag\":\"W/")
    }

    @Test
    fun anEmptyOrTruncatedStoredManifestIsAsIfThereWereNone() {
        File(folder(), "manifest.meta").also { it.parentFile!!.mkdirs() }.writeText("{\"etag\":\"W/\\\"x\\\"\",\"sig\":\"keyid=\\\"test1\\\", sig=\\\"AA\\\"\"}")
        startsWith("manifest.body", "{\"schema_version\":1,\"active\":tr")
    }

    @Test
    fun anEmptyStoredManifestIsAsIfThereWereNone() {
        File(folder(), "manifest.meta").also { it.parentFile!!.mkdirs() }.writeText("{\"etag\":\"\",\"sig\":\"\"}")
        startsWith("manifest.body", "")
    }

    @Test
    fun aDamagedSigningMemoryMeansNothingStoredIsShownUntilAManifestComesFresh() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        // The app is closed, and the file with the revoked keys and the versions seen is cut short
        closeApp()
        val memory = File(app.noBackupFilesDir, "clikgate_messages/signing-live.json")
        assertTrue("it was written when the message was taken", memory.isFile)
        memory.writeText(memory.readText().take(12))
        // Started again with no network: the manifest the phone kept isn't used, so nothing is shown
        backend.online = false
        start()
        quiesce()
        settle(500)
        assertEquals("nothing from storage while the memory is lost", 0, place.childCount)
        assertTrue("that is no failure of a message", eventsMade("inapp_render_skipped").isEmpty())
        // The network is back: the manifest is asked for whole (not "anything new?"), checked and shown
        val unchanged = backend.notModified.get()
        backend.online = true
        refetch()
        awaitMessage("the message, from a manifest that came fresh")
        assertEquals("the phone wasn't told \"nothing new\"", unchanged, backend.notModified.get())
        quiesce()
        val again = org.json.JSONObject(memory.readText())
        assertTrue("the memory is whole again: $again", again.has("revoked") && again.has("versions"))
    }

    @Test
    fun withItsSigningMemoryWholeWhatThePhoneStoredIsShownWithNoNetwork() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        closeApp()
        backend.online = false
        start()
        awaitMessage("the stored message, with no network")
    }

    @Test
    fun theFoldersOfAnEarlierKeyOrModeAreDeleted() {
        val before = folder("cg_sdk_test_0123456789")
        File(before, "events.json").also { it.parentFile!!.mkdirs() }.writeText("{\"events\":[]}")
        val other = folder("cg_sdk_live_another_key")
        File(other, "ledger.json").also { it.parentFile!!.mkdirs() }.writeText("{}")
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start(sdkKey = key)
        awaitMessage()
        assertFalse("the test key's folder", before.exists())
        assertFalse("another live key's folder", other.exists())
        assertTrue("the current key's folder stays", folder().isDirectory)
        assertTrue("and the module's own state with it", File(app.noBackupFilesDir, "clikgate_messages").isDirectory)
    }

    @Test
    fun aManifestOverOneMegabyteIsNotTaken() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        backend.manifest.put("padding", "x".repeat(1_100_000))
        start()
        await(what = "the manifest call") { backend.manifestCalls.get() >= 1 }
        settle(800)
        assertEquals(View.GONE, place.visibility)
        // The same manifest without the padding is taken
        backend.manifest.remove("padding")
        refetch()
        awaitMessage()
    }

    @Test
    fun anImageThatWentMissingIsDownloadedAgainWithoutWaitingForANewManifest() {
        val picture = backend.image(Layouts.ASSET, 200, 100)
        backend.publish(entry(id(1), "inline_card", message(container("root", image(), heading())), "home_top", "assets" to arr(picture)))
        start()
        awaitMessage()
        quiesce()
        assertEquals(1, backend.assetCalls.get())
        // The system cleared the app's cache folder
        File(app.cacheDir, "clikgate_messages/assets").listFiles()!!.filter { it.isFile }.forEach { it.delete() }
        MessageThreads.onState { MessagesRuntime.invalidate() }
        await(timeoutMs = 15_000, what = "the image asked for again") { backend.assetCalls.get() >= 2 }
        awaitMessage("the message back with its image")
        assertEquals("the manifest wasn't asked again for it", 1, backend.manifestCalls.get())
    }

    @Test
    fun clearCacheDeletesWhatIsStoredAndAsksForItAgainWithATestKey() {
        val test = "cg_sdk_test_0123456789"
        val picture = backend.image(Layouts.ASSET, 200, 100)
        fun published(version: Int) =
            entry(id(1), "inline_card", message(container("root", image(), heading())), "home_top", "assets" to arr(picture), "version" to version)
        backend.publish(published(3))
        start(sdkKey = test)
        awaitMessage()
        quiesce()
        assertTrue(File(folder(test), "manifest.body").isFile)
        val asked = backend.manifestCalls.get()
        val downloads = backend.assetCalls.get()
        val unchanged = backend.notModified.get()
        ClikgateMessages.clearCache()
        await(what = "the manifest, asked for again") { backend.manifestCalls.get() > asked }
        await(timeoutMs = 15_000, what = "the image, downloaded again") { backend.assetCalls.get() > downloads }
        awaitMessage("the message, from its first download again")
        assertEquals("asked for whole: the phone had nothing left to compare with", unchanged, backend.notModified.get())
        // What the phone remembers for good isn't the tool's to delete: after it, an older version of a message
        // the phone has seen is still refused
        backend.publish(published(2))
        ClikgateMessages.clearCache()
        await(what = "the older version refused") { place.childCount == 0 }
        await(what = "the report") { eventsMade("inapp_render_skipped").any { it.optString("detail") == "older_version" } }
    }

    @Test
    fun clearCacheDoesNothingInTheAppPeopleHave() {
        val picture = backend.image(Layouts.ASSET, 200, 100)
        backend.publish(entry(id(1), "inline_card", message(container("root", image(), heading())), "home_top", "assets" to arr(picture)))
        // A live SDK key
        start()
        awaitMessage()
        quiesce()
        val stored = File(folder(), "manifest.body")
        val images = File(app.cacheDir, "clikgate_messages/assets").listFiles()!!.filter { it.isFile }
        assertTrue(stored.isFile && images.isNotEmpty())
        val asked = backend.manifestCalls.get()
        ClikgateMessages.clearCache()
        settle(500)
        quiesce()
        assertEquals("nothing is asked for again", asked, backend.manifestCalls.get())
        assertEquals(1, backend.assetCalls.get())
        assertTrue("nothing stored is deleted", stored.isFile && images.all { it.isFile })
        assertEquals("the message stays where it is", 1, place.childCount)
    }

    @Test
    fun theReportCarriesAtMostAHundredLanguages() {
        val many = ('a'..'f').flatMap { a -> ('a'..'z').map { b -> "$a$b" } }.take(150)
        ClikgateMessages.configure(many, "en")
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        await(timeoutMs = 15_000, what = "the report") { backend.reports.isNotEmpty() }
        assertEquals(100, backend.reports.last().getJSONArray("languages").length())
        val header = backend.headers.first()["clikgate-app-languages"]!!
        assertEquals(100, header.split(',').size)
    }

    @Test
    fun whatIsForThisPersonAloneIsNeverWrittenToThePhoneAndComesAgainAtTheNextLaunch() {
        val greeting = message(container("root", heading("h", "greeting"), text()))
        val words = org.json.JSONObject(Layouts.TEXTS).put("greeting", "Sent by {first_name_of_referrer}")
        val e = entry(
            id(1), "inline_card", greeting, "home_top", "translations" to Layouts.obj("en" to words),
            "placeholder_fallbacks" to Layouts.obj("first_name_of_referrer" to Layouts.obj("en" to "a friend")),
        )
        backend.publish(e, extra = Layouts.obj("values" to Layouts.obj("first_name_of_referrer" to "Adaeze")))
        start()
        awaitMessage()
        assertEquals("Sent by " + piece("Adaeze"), surface().viewOf("h")!!.contentDescription)
        await(what = "the manifest kept on the phone") { File(folder(), "manifest.body").isFile }
        quiesce()
        fun kept(): List<File> = listOf(app.noBackupFilesDir, app.filesDir, app.cacheDir).flatMap { it.walkTopDown().filter { f -> f.isFile }.toList() }
        val stored = org.json.JSONObject(File(folder(), "manifest.body").readText())
        assertFalse("the stored manifest holds no values", stored.has("values"))
        assertEquals("its messages are all there", 1, stored.getJSONArray("messages").length())
        for (f in kept()) assertFalse("${f.name} holds the referrer's name", String(f.readBytes(), Charsets.ISO_8859_1).contains("Adaeze"))
        // The next launch: the message is asked for whole (never answered "nothing new"), so the name is shown again
        val unchanged = backend.notModified.get()
        closeApp()
        start()
        awaitMessage()
        await(what = "the value again") { surface().viewOf("h")?.contentDescription == "Sent by " + piece("Adaeze") }
        assertEquals("the manifest came whole", unchanged, backend.notModified.get())
        quiesce()
        for (f in kept()) assertFalse("${f.name} holds the referrer's name", String(f.readBytes(), Charsets.ISO_8859_1).contains("Adaeze"))
    }

    @Test
    fun aManifestWithNothingForThisPersonIsStoredAsItCameAndAskedForAsNothingNew() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        await(what = "the manifest kept on the phone") { File(folder(), "manifest.body").isFile }
        quiesce()
        val unchanged = backend.notModified.get()
        closeApp()
        start()
        awaitMessage()
        await(what = "the manifest asked for again") { backend.notModified.get() > unchanged }
    }
}
