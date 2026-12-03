package com.clikgate.messages.features

import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.text
import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * What the add-on keeps about this one phone never goes into a backup. A preview of a draft is signed for one
 * phone's preview ID: a second phone restored from this one's backup must not come up with the same ID. So the ID,
 * and everything else the add-on remembers, lives only where Android keeps files out of backups and out of a copy
 * to a new phone; images are in the cache, which is never backed up either.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class NoBackupTest : FeatureTest() {
    private val card = message(container("root", heading(), text(), button()))

    /** Every file under [root] whose bytes hold [text]. */
    private fun holding(root: File, text: String): List<File> = root.walkTopDown().filter { f ->
        f.isFile && try {
            String(f.readBytes(), Charsets.ISO_8859_1).contains(text)
        } catch (_: Throwable) {
            false
        }
    }.toList()

    @Test
    fun thePreviewIdAndTheAddOnsOwnFilesAreOnlyWhereNothingIsBackedUp() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        pairPhone()
        val previewId = MessagesRuntime.gate.previewId
        assertNotNull("the phone is a preview phone", previewId)
        quiesce()
        settle(300)
        val data = app.dataDir
        val kept = holding(data, previewId!!)
        assertTrue("the ID is kept, so the phone is still paired after the app is closed", kept.isNotEmpty())
        val safe = app.noBackupFilesDir.canonicalPath + File.separator
        for (f in kept) assertTrue("kept where backups don't reach: $f", f.canonicalPath.startsWith(safe))
        // Nothing of the add-on's own is anywhere a backup or a copy to a new phone would take it from
        val elsewhere = data.walkTopDown().filter { f ->
            f.isFile && "clikgate_messages" in f.path.replace('\\', '/') &&
                !f.canonicalPath.startsWith(safe) && !f.canonicalPath.startsWith(app.cacheDir.canonicalPath + File.separator)
        }.toList()
        assertEquals("the add-on's files outside the no-backup folder and the cache", emptyList<File>(), elsewhere)
    }
}
