package com.clikgate.messages.assets

import com.clikgate.messages.internal.assets.AssetFetcher
import com.clikgate.messages.internal.assets.AssetGate
import com.clikgate.messages.internal.assets.AssetNeed
import com.clikgate.messages.internal.assets.AssetStore
import com.clikgate.messages.internal.assets.AssetsOf
import com.clikgate.messages.internal.safety.Deadline
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.SkipReporter
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.MessageTest
import java.io.ByteArrayInputStream
import java.io.File
import java.io.InputStream
import java.util.Random
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

@RunWith(RobolectricTestRunner::class)
internal class AssetGateTest : MessageTest() {
    private var now = 1_800_000_000_000L
    private var free = 500L * 1024 * 1024
    private var metered = false
    private lateinit var dir: File
    private lateinit var store: AssetStore

    /** The server: image bytes by checksum. */
    private val served = ConcurrentHashMap<String, ByteArray>()
    private val fetched = CopyOnWriteArrayList<String>()
    private var offline = false

    private val fetcher = AssetFetcher { sha, sink ->
        fetched.add(sha)
        val bytes = served[sha]
        if (offline || bytes == null) null else sink(ByteArrayInputStream(bytes))
    }

    @Before
    fun setUp() {
        dir = File(app.cacheDir, AssetStore.DIR_NAME)
        dir.deleteRecursively()
        store = AssetStore(dir, { free }, { now })
    }

    private fun gate() = AssetGate(store, fetcher, { metered }, { now })

    private fun image(size: Int, seed: Long = size.toLong()): Pair<String, ByteArray> {
        val bytes = ByteArray(size).also { Random(seed).nextBytes(it) }
        val sha = AssetStore.hash(ByteArrayInputStream(bytes), null)!!
        served[sha] = bytes
        return sha to bytes
    }

    private fun need(sha: String, bytes: Int) = AssetNeed("ias_x", sha, bytes.toLong(), 100, 100, 50f, 50f)

    private fun sync(g: AssetGate, vararg messages: AssetsOf) = MessageThreads.onState { g.sync(messages.toList()) }

    // ------------------------------------------------------------------------------------------ the store

    @Test
    fun aDownloadCountsOnlyWhenItIsWholeAndMatchesItsChecksum() {
        val (sha, bytes) = image(50_000)
        assertFalse(store.ready(sha, bytes.size.toLong()))
        // Cut short, the wrong content, or longer than declared: never stored
        assertEquals(AssetStore.Ingest.CORRUPT, store.ingest(sha, bytes.size.toLong(), ByteArrayInputStream(bytes.copyOf(40_000))))
        val wrong = bytes.copyOf().also { it[100] = (it[100] + 1).toByte() }
        assertEquals(AssetStore.Ingest.CORRUPT, store.ingest(sha, bytes.size.toLong(), ByteArrayInputStream(wrong)))
        assertEquals(AssetStore.Ingest.TOO_BIG, store.ingest(sha, bytes.size.toLong(), ByteArrayInputStream(bytes + ByteArray(10))))
        assertEquals(AssetStore.Ingest.CORRUPT, store.ingest(sha, 0, ByteArrayInputStream(ByteArray(0))))
        assertFalse(store.ready(sha, bytes.size.toLong()))
        assertFalse(store.file(sha).exists())
        assertTrue("nothing half-written is left behind", File(dir, "tmp").listFiles().orEmpty().isEmpty())

        assertEquals(AssetStore.Ingest.STORED, store.ingest(sha, bytes.size.toLong(), ByteArrayInputStream(bytes)))
        assertTrue(store.ready(sha, bytes.size.toLong()))
        assertEquals(bytes.size.toLong(), store.usedBytes())
    }

    @Test
    fun aStoredFileIsCheckedAgainAfterARestartAndADamagedOneIsDeleted() {
        val (sha, bytes) = image(30_000)
        store.ingest(sha, bytes.size.toLong(), ByteArrayInputStream(bytes))
        // After the app restarts, the file is still there and still good
        val restarted = AssetStore(dir, { free }, { now })
        assertTrue(restarted.ready(sha, bytes.size.toLong()))
        // Something damaged it on disk (same size, other content)
        store.file(sha).writeBytes(bytes.copyOf().also { it[5] = (it[5] + 1).toByte() })
        val again = AssetStore(dir, { free }, { now })
        assertFalse(again.ready(sha, bytes.size.toLong()))
        assertFalse("deleted, so it is fetched fresh", store.file(sha).exists())
        // A file of the wrong size isn't even read
        store.file(sha).writeBytes(bytes.copyOf(100))
        assertFalse(AssetStore(dir, { free }, { now }).ready(sha, bytes.size.toLong()))
        assertFalse(store.file(sha).exists())
    }

    @Test
    fun onlyChecksumNamesAreEverUsedAsFileNames() {
        for (name in listOf("../../evil", "", "abc", "A".repeat(64), "g".repeat(64), "a".repeat(63), "a".repeat(65), "a".repeat(63) + "/")) {
            assertFalse(AssetStore.isSha(name))
            assertEquals(AssetStore.Ingest.TOO_BIG, store.ingest(name, 4, ByteArrayInputStream(ByteArray(4))))
            assertFalse(store.ready(name, 4))
        }
        assertTrue(AssetStore.isSha("a".repeat(64)))
        assertTrue(dir.listFiles().orEmpty().none { it.isFile })
    }

    @Test
    fun theStoreStaysUnderTenMegabytesAndNeverRemovesWhatALiveMessageNeeds() {
        // 36 images of 300 KB are more than the store may hold
        val all = (0 until 36).map { image(300 * 1024, seed = 1000L + it) }
        val live = all.take(4).map { it.first }.toSet()
        val coming = all.drop(4).take(4).map { it.first }.toSet()
        store.setInUse(live, live + coming)
        for ((i, pair) in all.withIndex()) {
            now += 60_000
            assertEquals("image $i", AssetStore.Ingest.STORED, store.ingest(pair.first, pair.second.size.toLong(), ByteArrayInputStream(pair.second)))
        }
        assertTrue(store.usedBytes() <= AssetStore.CAP_BYTES)
        assertTrue("live messages keep their images", live.all { store.file(it).exists() })
        // What went first: images no message uses, the least recently used of them
        assertFalse(store.file(all[8].first).exists())
        assertTrue(coming.all { store.file(it).exists() })

        // When everything is live there is no room: the new image waits, nothing live is touched
        val everything = dir.listFiles().orEmpty().filter { it.isFile }.map { it.name }.toSet()
        store.setInUse(everything, everything)
        val (extraSha, extra) = image(300 * 1024, seed = 9)
        val more = (0 until 3).map { image(300 * 1024, seed = 2000L + it) }
        var refused = 0
        for ((s, b) in more + (extraSha to extra)) if (store.ingest(s, b.size.toLong(), ByteArrayInputStream(b)) == AssetStore.Ingest.NO_ROOM) refused++
        assertTrue(refused > 0)
        assertTrue(everything.all { store.file(it).exists() })
        assertTrue(store.usedBytes() <= AssetStore.CAP_BYTES)
    }

    @Test
    fun withLittleFreeStorageNothingNewIsStoredAndWhatIsThereStays() {
        val (kept, keptBytes) = image(10_000)
        store.ingest(kept, keptBytes.size.toLong(), ByteArrayInputStream(keptBytes))
        free = AssetStore.LOW_STORAGE_BYTES - 1
        val (sha, bytes) = image(20_000)
        assertEquals(AssetStore.Ingest.LOW_STORAGE, store.ingest(sha, bytes.size.toLong(), ByteArrayInputStream(bytes)))
        assertTrue(store.ready(kept, keptBytes.size.toLong()))
    }

    @Test
    fun housekeepingRemovesLeftoversAndTheImagesNoMessageUsesAnyMore() {
        val (used, usedBytes) = image(10_000, 1)
        val (unused, unusedBytes) = image(10_000, 2)
        store.ingest(used, usedBytes.size.toLong(), ByteArrayInputStream(usedBytes))
        store.ingest(unused, unusedBytes.size.toLong(), ByteArrayInputStream(unusedBytes))
        File(dir, "tmp").mkdirs()
        File(dir, "tmp/half.part").writeText("x")
        File(dir, "not-an-image.txt").writeText("x")
        store.file(used).setLastModified(now)
        store.file(unused).setLastModified(now)
        store.setInUse(setOf(used), setOf(used))

        val fresh = AssetStore(dir, { free }, { now })
        fresh.setInUse(setOf(used), setOf(used))
        fresh.sweep()
        assertFalse(File(dir, "tmp/half.part").exists())
        assertFalse(File(dir, "not-an-image.txt").exists())
        // An image no live or coming message uses any more goes at once, when the manifest is processed
        assertFalse(store.file(unused).exists())
        assertTrue(store.file(used).exists())
        assertEquals(usedBytes.size.toLong(), fresh.usedBytes())
        // An image a coming message will use stays, live or not
        val (coming, comingBytes) = image(10_000, 3)
        fresh.ingest(coming, comingBytes.size.toLong(), ByteArrayInputStream(comingBytes))
        fresh.setInUse(setOf(used), setOf(used, coming))
        fresh.sweep()
        assertTrue(store.file(coming).exists())
        // The manifest no longer has either message
        fresh.setInUse(emptySet(), emptySet())
        fresh.sweep()
        assertFalse(store.file(used).exists())
        assertFalse(store.file(coming).exists())
        assertEquals(0L, fresh.usedBytes())
    }

    @Test
    fun whenAManifestDropsAMessageItsImagesGoWithIt() {
        val g = gate()
        val (keep, keepBytes) = image(15_000, 11)
        val (drop, dropBytes) = image(15_000, 12)
        val kept = need(keep, keepBytes.size)
        val dropped = need(drop, dropBytes.size)
        sync(g, AssetsOf(listOf(kept), true, 0), AssetsOf(listOf(dropped), true, 0))
        await { g.ready(listOf(kept)) && g.ready(listOf(dropped)) }
        // The next manifest has only the first message
        sync(g, AssetsOf(listOf(kept), true, 0))
        await(what = "the dropped message's image to go") { !store.file(drop).exists() }
        assertTrue(store.file(keep).exists())
        assertTrue(g.ready(listOf(kept)))
        assertEquals("nothing was downloaded again", 2, fetched.size)
    }

    // ------------------------------------------------------------------------------------------ the gate

    @Test
    fun aMessageIsReadyOnlyWhenEveryImageIsStoredAndChecked() {
        val (a, aBytes) = image(20_000, 1)
        val (b, bBytes) = image(30_000, 2)
        val needs = listOf(need(a, aBytes.size), need(b, bBytes.size))
        val g = gate()
        // Told on the module's own thread, just after an image is in its place
        val stored = java.util.concurrent.atomic.AtomicInteger()
        g.onStored = { stored.incrementAndGet() }
        assertFalse(g.ready(needs))
        served.remove(b)
        sync(g, AssetsOf(needs, liveNow = true, startsAtMs = 0))
        await(what = "the first image") { store.file(a).exists() }
        settle()
        assertFalse("one image missing: the message does not show", g.ready(needs))
        // The second image becomes available: the retry after the next check brings it
        served[b] = bBytes
        now += AssetGate.RETRY_MS[0] + 1
        sync(g, AssetsOf(needs, liveNow = true, startsAtMs = 0))
        await(what = "the second image") { g.ready(needs) }
        await(what = "both images told") { stored.get() >= 2 }
        settle()
        assertEquals("each image told once", 2, stored.get())
        assertTrue(g.ready(emptyList()))
    }

    @Test
    fun anImageUsedByManyMessagesIsDownloadedOnceAndNeverAgain() {
        val (sha, bytes) = image(40_000)
        val n = need(sha, bytes.size)
        val g = gate()
        sync(g, AssetsOf(listOf(n), true, 0), AssetsOf(listOf(n, n), true, 0), AssetsOf(listOf(n), false, now + 1000))
        await { g.ready(listOf(n)) }
        // Later checks, a text-only edit, other messages with the same image, and a restart: no new download
        repeat(3) { sync(g, AssetsOf(listOf(n), true, 0)) }
        val restarted = AssetGate(AssetStore(dir, { free }, { now }), fetcher, { metered }, { now })
        MessageThreads.onState { restarted.sync(listOf(AssetsOf(listOf(n), true, 0))) }
        settle(300)
        assertEquals(listOf(sha), fetched.toList())
        assertTrue(restarted.ready(listOf(n)))
    }

    @Test
    fun aFailedDownloadIsRetriedLaterNotInALoop() {
        val (sha, bytes) = image(10_000)
        val n = need(sha, bytes.size)
        offline = true
        val g = gate()
        sync(g, AssetsOf(listOf(n), true, 0))
        await { fetched.size == 1 }
        repeat(5) { sync(g, AssetsOf(listOf(n), true, 0)) }
        settle(300)
        assertEquals("no retry before the wait is over", 1, fetched.size)
        offline = false
        MessageThreads.onState { g.retry() }
        await { g.ready(listOf(n)) }
        assertEquals(2, fetched.size)
    }

    @Test
    fun aDownloadWithTheWrongContentIsNeverStored() {
        val (sha, bytes) = image(10_000)
        served[sha] = bytes.copyOf().also { it[0] = (it[0] + 1).toByte() }
        val g = gate()
        val n = need(sha, bytes.size)
        sync(g, AssetsOf(listOf(n), true, 0))
        await { fetched.size == 1 }
        settle()
        assertFalse(g.ready(listOf(n)))
        assertFalse(store.file(sha).exists())
    }

    @Test
    fun aMessageWhoseImageCannotBeStoredSaysWhyOnceAndKeepsWaiting() {
        val reports = CopyOnWriteArrayList<Pair<String, SkipReason>>()
        Safety.setReporter(SkipReporter { ref, reason -> reports.add(ref.key to reason) })
        val g = gate()
        // What arrives isn't the image
        val (wrongSha, wrongBytes) = image(10_000)
        served[wrongSha] = wrongBytes.copyOf().also { it[0] = (it[0] + 1).toByte() }
        // What arrives is larger than the manifest said
        val (longSha, longBytes) = image(12_000)
        served[longSha] = longBytes + ByteArray(10)
        val wrong = MessageRef("iam_wrong", 1)
        val long = MessageRef("iam_long", 2)
        sync(
            g,
            AssetsOf(listOf(need(wrongSha, wrongBytes.size)), true, 0, wrong),
            AssetsOf(listOf(need(longSha, longBytes.size)), true, 0, long),
            // The same image in a second message: both hear about it
            AssetsOf(listOf(need(longSha, longBytes.size)), false, now + 1000, MessageRef("iam_long_too", 1)),
        )
        await(what = "both reports") { reports.size >= 3 }
        settle()
        assertEquals(
            setOf(
                "iam_wrong:1" to SkipReason.ASSET_CORRUPT,
                "iam_long:2" to SkipReason.IMAGE_TOO_LARGE,
                "iam_long_too:1" to SkipReason.IMAGE_TOO_LARGE,
            ),
            reports.toSet(),
        )
        assertEquals("each once", 3, reports.size)
        // Waiting for an image isn't a failure of the message: it may show as soon as the image is there
        assertTrue(Safety.mayShow(wrong))
        assertFalse(Safety.tripped)
        assertFalse(g.ready(listOf(need(wrongSha, wrongBytes.size))))
    }

    @Test
    fun whenLiveMessagesFillTheStoreANewMessageWaitsAndSaysTheStoreIsFull() {
        val reports = CopyOnWriteArrayList<Pair<String, SkipReason>>()
        Safety.setReporter(SkipReporter { ref, reason -> reports.add(ref.key to reason) })
        val g = gate()
        // 34 live images of 300 KB: just under the ten megabytes
        val live = (0 until 34).map { image(300 * 1024, seed = 3000L + it) }
        val (extraSha, extra) = image(300 * 1024, seed = 4000)
        val messages = live.mapIndexed { i, (sha, bytes) -> AssetsOf(listOf(need(sha, bytes.size)), true, 0, MessageRef("iam_live$i", 1)) }
        val late = need(extraSha, extra.size)
        sync(g, *(messages + AssetsOf(listOf(late), true, 0, MessageRef("iam_late", 1))).toTypedArray())
        await(timeoutMs = 30_000, what = "the store to fill") { reports.isNotEmpty() }
        settle()
        assertEquals(listOf("iam_late:1" to SkipReason.ASSET_STORE_FULL), reports.toList())
        assertTrue(store.usedBytes() <= AssetStore.CAP_BYTES)
        assertTrue("nothing a live message needs was removed", live.all { store.file(it.first).exists() })
        assertFalse(g.ready(listOf(late)))
        assertTrue(Safety.mayShow(MessageRef("iam_late", 1)))
    }

    @Test
    fun nothingIsDownloadedWhileTheOrganisationPausesItsMessages() {
        var paused = true
        val g = AssetGate(store, fetcher, { metered }, { now }, allowed = { !paused })
        val (sha, bytes) = image(20_000)
        val n = need(sha, bytes.size)
        sync(g, AssetsOf(listOf(n), true, 0))
        settle()
        assertTrue("not one request while paused", fetched.isEmpty())
        assertFalse(g.ready(listOf(n)))
        // The pause ends
        paused = false
        MessageThreads.onState { g.retry() }
        await { g.ready(listOf(n)) }
        assertEquals(1, fetched.size)
    }

    @Test
    fun largeImagesPreferWifiAndFutureMessagesWaitForIt() {
        metered = true
        val (small, smallBytes) = image(50_000, 1)
        val (large, largeBytes) = image(200_000, 2)
        val (future, futureBytes) = image(60_000, 3)
        val g = gate()
        val inThreeDays = now + 3 * 24 * 60 * 60 * 1000L
        val messages = arrayOf(
            AssetsOf(listOf(need(small, smallBytes.size), need(large, largeBytes.size)), true, 0),
            AssetsOf(listOf(need(future, futureBytes.size)), false, inThreeDays),
        )
        sync(g, *messages)
        await { store.file(small).exists() }
        settle(200)
        assertEquals("on mobile data only the small image of the live message comes at once", listOf(small), fetched.toList())
        // Wi-Fi didn't come: the large image of the live message downloads anyway
        now += AssetGate.WIFI_WAIT_MS + 1
        sync(g, *messages)
        await { store.file(large).exists() }
        settle(200)
        assertFalse("a message that starts in three days waits for Wi-Fi", store.file(future).exists())
        // A day before it starts, any network will do
        now = inThreeDays - AssetGate.SOON_MS + 1
        sync(g, *messages)
        await { store.file(future).exists() }

        // On Wi-Fi everything comes straight away, live first
        fetched.clear()
        metered = false
        val (liveBig, liveBigBytes) = image(250_000, 4)
        val (later, laterBytes) = image(1_000, 5)
        sync(
            g,
            AssetsOf(listOf(need(later, laterBytes.size)), false, now + 3 * 24 * 60 * 60 * 1000L),
            AssetsOf(listOf(need(liveBig, liveBigBytes.size)), true, 0),
        )
        await { store.file(later).exists() && store.file(liveBig).exists() }
        assertEquals(listOf(liveBig, later), fetched.toList())
    }

    @Test
    fun withLittleStorageDownloadsWait() {
        free = AssetStore.LOW_STORAGE_BYTES - 1
        val (sha, bytes) = image(10_000)
        val g = gate()
        sync(g, AssetsOf(listOf(need(sha, bytes.size)), true, 0))
        settle(300)
        assertTrue(fetched.isEmpty())
        free = 500L * 1024 * 1024
        sync(g, AssetsOf(listOf(need(sha, bytes.size)), true, 0))
        await { store.file(sha).exists() }
    }

    @Test
    fun thePhoneDownloadsOnlyTheSizeItsScreenNeeds() {
        fun variant(n: Int) = obj("sha256" to "$n".repeat(64), "bytes" to 1000 * n, "width" to 100 * n, "height" to 50 * n)
        val entry = obj("asset_id" to "ias_a", "width" to 100, "height" to 50, "variants" to obj("1x" to variant(1), "2x" to variant(2), "3x" to variant(3)))
        assertEquals("1".repeat(64), AssetNeed.from(entry, 1.0f, false)!!.sha256)
        assertEquals("2".repeat(64), AssetNeed.from(entry, 1.5f, false)!!.sha256)
        assertEquals("2".repeat(64), AssetNeed.from(entry, 2.0f, false)!!.sha256)
        assertEquals("3".repeat(64), AssetNeed.from(entry, 2.625f, false)!!.sha256)
        assertEquals("3".repeat(64), AssetNeed.from(entry, 4.0f, false)!!.sha256)
        assertEquals("a phone with little memory never takes the largest", "2".repeat(64), AssetNeed.from(entry, 3.0f, true)!!.sha256)
        val need = AssetNeed.from(entry, 3f, false)!!
        assertEquals(100f, need.width, 0f)
        assertEquals(300, need.pixelWidth)
        // A missing size falls back to the next one; nonsense is refused
        val only3 = obj("asset_id" to "ias_a", "variants" to obj("3x" to variant(3)))
        assertEquals("3".repeat(64), AssetNeed.from(only3, 1f, false)!!.sha256)
        assertNull(AssetNeed.from(obj("asset_id" to "ias_a", "variants" to obj("1x" to obj("sha256" to "../x", "bytes" to 5, "width" to 1, "height" to 1))), 1f, false))
        // A file larger than a message image may be (its bytes, a side, its pixels in all) is passed over for the
        // next size; when every size is too large it is returned as such, so its message can say why it isn't shown
        fun sized(bytes: Int, w: Int, h: Int, n: Int = 1) = obj("sha256" to "$n".repeat(64), "bytes" to bytes, "width" to w, "height" to h)
        fun one(v: JSONObject) = AssetNeed.from(obj("asset_id" to "ias_a", "variants" to obj("1x" to v)), 1f, false)!!
        assertFalse(one(sized(512 * 1024, 4096, 1953)).tooLarge)
        assertTrue("over 512 KB", one(sized(512 * 1024 + 1, 100, 100)).tooLarge)
        assertTrue("over 4,096 pixels a side", one(sized(1000, 4097, 10)).tooLarge)
        assertTrue(one(sized(1000, 10, 4097)).tooLarge)
        assertTrue("over 8 megapixels", one(sized(1000, 4000, 2001)).tooLarge)
        assertFalse("8 megapixels exactly", one(sized(1000, 4000, 2000)).tooLarge)
        val big3 = obj("asset_id" to "ias_a", "variants" to obj("2x" to sized(1000, 2000, 1000, 2), "3x" to sized(1000, 6000, 3000, 3)))
        val smaller = AssetNeed.from(big3, 3f, false)!!
        assertEquals("the next size down is used", "2".repeat(64), smaller.sha256)
        assertFalse(smaller.tooLarge)
        assertNull(AssetNeed.from(obj("asset_id" to "ias_a"), 1f, false))
        assertNotNull(Deadline(10))
    }

    private operator fun ByteArray.plus(other: ByteArray): ByteArray = ByteArray(size + other.size).also {
        System.arraycopy(this, 0, it, 0, size)
        System.arraycopy(other, 0, it, size, other.size)
    }
}
