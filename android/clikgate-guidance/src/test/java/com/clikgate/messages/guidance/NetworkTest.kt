package com.clikgate.messages.guidance

import android.app.Application
import android.net.ConnectivityManager
import android.net.NetworkInfo
import android.os.Looper
import android.telephony.TelephonyManager
import androidx.test.core.app.ApplicationProvider
import com.clikgate.ClikgateRequestContext
import com.clikgate.messages.guidance.internal.Guide
import com.clikgate.messages.guidance.internal.Item
import com.clikgate.messages.guidance.internal.Lane
import com.clikgate.messages.guidance.internal.Net
import com.clikgate.messages.internal.assets.AssetNeed
import com.clikgate.messages.internal.layout.MessageFormat
import com.clikgate.messages.internal.manifest.Entry
import com.clikgate.messages.internal.safety.MessageRef
import java.security.MessageDigest
import java.time.Duration
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowNetworkInfo
import org.robolectric.shadows.ShadowSystemClock

/** The guidance list and pictures: asked on Engage's rhythm, a failure waits (and the wait grows), one call at a time. */
@RunWith(RobolectricTestRunner::class)
internal class NetworkTest {
    private val app: Application = ApplicationProvider.getApplicationContext()
    private val ctx = ClikgateRequestContext(
        "11111111-2222-3333-4444-555555555555", "cg_sdk_live_0123456789", "production", "https://sdk.clikgate.com",
        "token-never-sent", "user-never-sent", "android/test", null,
    )
    private var version: String? = "v1"
    private val answers = HashMap<String, Net.Answer?>()
    private val calls = ArrayList<String>()
    private var during: (() -> Unit)? = null

    private val fake = object : Net() {
        override fun context(waitMs: Long): ClikgateRequestContext = ctx
        override fun call(ctx: ClikgateRequestContext, method: String, path: String, body: ByteArray?, maxBytes: Int, timeMs: Long, etag: String?): Answer? {
            calls.add(path.substringBefore('?'))
            during?.let {
                during = null
                it()
            }
            return answers[path.substringBefore('?')]
        }
    }
    private val list = "/v1/sdk/guidance/manifest"

    @Before
    fun setUp() {
        app.noBackupFilesDir.listFiles()?.forEach { it.deleteRecursively() }
        // Wi-Fi: the test system's default network is a 2G one
        shadowOf(app.getSystemService(ConnectivityManager::class.java)).setActiveNetworkInfo(
            ShadowNetworkInfo.newInstance(NetworkInfo.DetailedState.CONNECTED, ConnectivityManager.TYPE_WIFI, 0, true, NetworkInfo.State.CONNECTED),
        )
        Guide.prepare(app)
        Guide.net = fake
        Guide.engageOn = { true }
        Guide.engageVersion = { version }
        Lane.inline = true
        Guide.newSession()
        resetGuide()
    }

    @After
    fun tearDown() {
        Lane.inline = false
        Guide.net = Net()
        Guide.items = emptyList()
    }

    /** The guide object lives for the whole test run: its waits start again for each test. */
    private fun resetGuide() {
        for (name in listOf("fetchedAt", "listedFor", "waitUntil", "failures", "off", "etag")) {
            val f = Guide::class.java.getDeclaredField(name)
            f.isAccessible = true
            when (f.type) {
                java.lang.Long.TYPE -> f.setLong(Guide, 0L)
                Integer.TYPE -> f.setInt(Guide, 0)
                java.lang.Boolean.TYPE -> f.setBoolean(Guide, false)
                else -> f.set(Guide, null)
            }
        }
        for (name in listOf("pictureWait", "picturesThisHour", "fetchesThisHour")) {
            val f = Guide::class.java.getDeclaredField(name)
            f.isAccessible = true
            when (val v = f.get(Guide)) {
                is MutableMap<*, *> -> v.clear()
                is MutableList<*> -> v.clear()
            }
        }
    }

    private fun later(ms: Long) = ShadowSystemClock.advanceBy(Duration.ofMillis(ms))

    private fun fetch() = Guide.fetch(ctx)

    private fun count(path: String) = calls.count { it == path }

    @Test
    fun theListIsAskedAtStartThenOnlyWhenEngageSeesSomethingNew() {
        answers[list] = Net.Answer(200, """{"messages":[]}""".toByteArray())
        fetch()
        fetch()
        later(3_600_000)
        fetch()
        assertEquals(1, count(list))
        version = "v2"
        fetch()
        assertEquals(2, count(list))
    }

    @Test
    fun aFailedListWaitsAMinuteDoublingToAnHour() {
        answers[list] = Net.Answer(503, ByteArray(0))
        fetch()
        var wait = 60_000L
        var expected = 1
        repeat(8) {
            later(wait - 1)
            fetch()
            assertEquals("no call inside the wait of $wait ms", expected, count(list))
            later(1)
            fetch()
            expected++
            assertEquals(expected, count(list))
            wait = minOf(wait * 2, 3_600_000L)
        }
    }

    @Test
    fun retryAfterIsFollowedUpToAQuarterOfAnHour() {
        answers[list] = Net.Answer(429, ByteArray(0), null, 86_400)
        fetch()
        later(899_999)
        fetch()
        assertEquals(1, count(list))
        later(1)
        fetch()
        assertEquals(2, count(list))
    }

    @Test
    fun aRefusedKeyWaitsAnHourAndClientErrorsDontLoop() {
        answers[list] = Net.Answer(401, ByteArray(0))
        fetch()
        repeat(59) {
            later(60_000)
            fetch()
        }
        assertEquals(1, count(list))
        later(60_000)
        answers[list] = Net.Answer(404, ByteArray(0))
        fetch()
        repeat(10) { fetch() }
        assertEquals(2, count(list))
        // Switched off: nothing more until the next start
        later(3_600_000)
        answers[list] = Net.Answer(403, ByteArray(0))
        fetch()
        version = "v9"
        later(3_600_000)
        fetch()
        assertEquals(3, count(list))
    }

    @Test
    fun withDataSaverTheListIsAskedAtMostOnceInTenMinutes() {
        answers[list] = Net.Answer(200, """{"messages":[]}""".toByteArray())
        fetch()
        shadowOf(app.getSystemService(ConnectivityManager::class.java)).setActiveNetworkInfo(
            ShadowNetworkInfo.newInstance(NetworkInfo.DetailedState.CONNECTED, ConnectivityManager.TYPE_MOBILE, TelephonyManager.NETWORK_TYPE_EDGE, true, NetworkInfo.State.CONNECTED),
        )
        version = "v2"
        later(599_000)
        fetch()
        assertEquals(1, count(list))
        later(1_000)
        fetch()
        assertEquals(2, count(list))
    }

    @Test
    fun oneListCallAtATime() {
        answers[list] = Net.Answer(503, ByteArray(0))
        // A second ask while the first is out (a screen that comes to the front) makes no call
        during = { fetch() }
        fetch()
        assertEquals(1, count(list))
    }

    @Test
    fun withEngageOffNothingIsAsked() {
        Guide.engageOn = { false }
        fetch()
        assertTrue(calls.isEmpty())
    }

    // ------------------------------------------------------------------------------------------------ pictures

    private val bytes = ByteArray(100) { it.toByte() }
    private val sha = MessageDigest.getInstance("SHA-256").digest(bytes).joinToString("") { "%02x".format(it) }
    private val asset = "/v1/sdk/inapp/assets/$sha"

    private fun withPicture(): Item {
        val message = JSONObject().put("format", "tooltip").put("content", JSONObject())
        val entry = Entry(message, JSONObject(), MessageRef("iam_01JE0000000000000000000011", 1), MessageFormat.DIALOG)
        val v = JSONObject().put("1x", JSONObject().put("sha256", sha).put("bytes", bytes.size).put("width", 10).put("height", 10))
            .put("2x", JSONObject().put("sha256", sha).put("bytes", bytes.size).put("width", 10).put("height", 10))
            .put("3x", JSONObject().put("sha256", sha).put("bytes", bytes.size).put("width", 10).put("height", 10))
        entry.needs = mapOf("a" to AssetNeed.from(JSONObject().put("variants", v), 1f, false, "a")!!)
        return Item(entry, "tooltip", null, message, false)
    }

    private fun idle() = shadowOf(Looper.getMainLooper()).idle()

    @Test
    fun aPictureThatAlwaysFailsIsAskedOnTheGrowingWaitNotEverySecond() {
        answers[asset] = Net.Answer(503, ByteArray(0))
        val item = withPicture()
        // An hour of a guide's screen in front: a look every second
        repeat(3_600) {
            Guide.pictures(item)
            idle()
            later(1_000)
        }
        // 0, 60, 180, 420, 900, 1800, 3600 s: at most 7 tries in the hour
        assertTrue("asked ${count(asset)} times", count(asset) in 5..7)
        assertTrue(Guide.mayShow(item))
    }

    @Test
    fun aPictureThatIsGoneOrNotTheSignedBytesEndsTheGuideForTheSession() {
        val item = withPicture()
        answers[asset] = Net.Answer(404, ByteArray(0))
        Guide.pictures(item)
        idle()
        assertFalse(Guide.mayShow(item))
        Guide.newSession()
        answers[asset] = Net.Answer(200, ByteArray(100))
        Guide.pictures(item)
        idle()
        assertFalse(Guide.mayShow(item))
        repeat(10) {
            Guide.pictures(item)
            idle()
        }
        assertEquals(2, count(asset))
    }

    @Test
    fun aPictureThatCameIsUsed() {
        val item = withPicture()
        answers[asset] = Net.Answer(200, bytes)
        Guide.pictures(item)
        idle()
        assertTrue(Guide.images(item) != null)
    }
}
