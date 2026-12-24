package com.clikgate

import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.clikgate.internal.EventQueue
import com.clikgate.internal.Storage
import com.clikgate.internal.baseUrlAllowed
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.io.File

/** The SDK's state and event queue live in the no-backup folder; what an earlier build left is moved there. */
@RunWith(RobolectricTestRunner::class)
class StorageLocationTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val stateFile get() = File(context.noBackupFilesDir, "clikgate.prefs.json")

    @Test
    fun stateIsWrittenToTheNoBackupFolder() {
        val storage = Storage(context)
        val id = storage.installationId()
        storage.identityToken = "token-1"
        storage.installDone = true
        storage.lastOpenAt = 42L
        val saved = JSONObject(stateFile.readText())
        assertEquals(id, saved.getString("installation_id"))
        assertEquals("token-1", saved.getString("identity_token"))
        assertTrue(saved.getBoolean("install_done"))
        assertEquals(42L, saved.getLong("last_open_at"))
        assertTrue(context.getSharedPreferences("clikgate.prefs", 0).all.isEmpty())
        storage.identityToken = null
        assertFalse(JSONObject(stateFile.readText()).has("identity_token"))
        assertNull(storage.identityToken)
    }

    @Test
    fun stateOfAnEarlierBuildIsMovedOnce() {
        val old = context.getSharedPreferences("clikgate.prefs", 0)
        old.edit().putString("installation_id", "11111111-2222-4333-8444-555555555555").putString("identity_token", "token-old")
            .putBoolean("install_done", true).putBoolean("tracking_enabled", false).putLong("last_open_at", 7L).commit()
        val storage = Storage(context)
        assertEquals("11111111-2222-4333-8444-555555555555", storage.installationId())
        assertEquals("token-old", storage.identityToken)
        assertTrue(storage.installDone)
        assertFalse(storage.trackingEnabled)
        assertEquals(7L, storage.lastOpenAt)
        assertTrue(stateFile.exists())
        assertTrue(context.getSharedPreferences("clikgate.prefs", 0).all.isEmpty())
        // A second store in the same process sees the same state
        assertEquals("11111111-2222-4333-8444-555555555555", Storage(context).installationId())
    }

    @Test
    fun aStateFileThatCannotBeReadIsNeverTakenForAFirstLaunch() {
        // What an earlier build left in the old place, and a file in the new place that is damaged
        context.getSharedPreferences("clikgate.prefs", 0).edit().putBoolean("tracking_enabled", true).putString("installation_id", "old-id").commit()
        stateFile.parentFile!!.mkdirs()
        stateFile.writeText("{\"tracking_enabled\":false,\"installation")
        val storage = Storage(context)
        // Tracking counts as off and consent as not given, and nothing of the old place is taken
        assertFalse(storage.trackingEnabled)
        assertNull(storage.consentJson)
        assertNull(storage.identityToken)
        // The file stays as it is, whatever the SDK notes meanwhile
        storage.lastOpenAt = 42L
        storage.installDone = true
        assertEquals("{\"tracking_enabled\":false,\"installation", stateFile.readText())
        assertFalse(context.getSharedPreferences("clikgate.prefs", 0).all.isEmpty())
        // The app says anew what it allows: the SDK starts again from there
        storage.trackingEnabled = true
        val saved = JSONObject(stateFile.readText())
        assertTrue(saved.getBoolean("tracking_enabled"))
        assertEquals(42L, saved.getLong("last_open_at"))
        assertTrue(storage.trackingEnabled)
    }

    @Test
    fun plainHttpIsOnlyForThisDeviceItselfByItsWholeAddress() {
        assertTrue(baseUrlAllowed("https://api.example.com", context))
        val debuggable = context.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE != 0
        context.applicationInfo.flags = context.applicationInfo.flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE.inv()
        try {
            for (ok in listOf("http://127.0.0.1:8080", "http://127.1.2.3", "http://localhost:9000", "http://[::1]:9000")) assertTrue(ok, baseUrlAllowed(ok, context))
            for (no in listOf("http://127.example.com", "http://127.0.0.1.example.com", "http://127.0.0", "http://1270.0.0.1", "http://example.com")) {
                assertFalse(no, baseUrlAllowed(no, context))
            }
        } finally {
            if (debuggable) context.applicationInfo.flags = context.applicationInfo.flags or android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE
        }
    }

    @Test
    fun aServerCanAskThePhoneToWaitAQuarterOfAnHourAtMost() {
        val server = okhttp3.mockwebserver.MockWebServer()
        server.start()
        try {
            val http = com.clikgate.internal.HttpClient(server.url("/").toString(), { emptyMap() })
            fun asked(response: okhttp3.mockwebserver.MockResponse): Long? {
                server.enqueue(response)
                return (http.execute(com.clikgate.internal.ApiRequest("GET", "/v1/sdk/config")) as com.clikgate.internal.ApiResult.Failure).retryAfterMs
            }
            val busy = { okhttp3.mockwebserver.MockResponse().setResponseCode(429) }
            assertEquals(30_000L, asked(busy().setHeader("Retry-After", "30")))
            assertEquals(900_000L, asked(busy().setHeader("Retry-After", "86400")))
            assertEquals(900_000L, asked(busy().setHeader("Retry-After", "9223372036854775807")))
            assertNull(asked(busy().setHeader("Retry-After", "-5")))
            assertNull(asked(busy().setHeader("Retry-After", "NaN")))
            assertNull(asked(busy().setHeader("Retry-After", "99999999999999999999999")))
            assertEquals(900_000L, asked(busy().setBody("{\"error\":{\"code\":\"rate_limited\",\"retry_after_ms\":9223372036854775807}}")))
            assertEquals(1_500L, asked(busy().setBody("{\"error\":{\"code\":\"rate_limited\",\"retry_after_ms\":1500}}")))
        } finally {
            server.shutdown()
        }
    }

    @Test
    fun theEventDatabaseOfAnEarlierBuildIsMoved() {
        val old = context.getDatabasePath("clikgate_events.db")
        old.parentFile!!.mkdirs()
        val before = object : android.database.sqlite.SQLiteOpenHelper(context, "clikgate_events.db", null, 1) {
            override fun onCreate(db: android.database.sqlite.SQLiteDatabase) {
                db.execSQL("CREATE TABLE events (id INTEGER PRIMARY KEY AUTOINCREMENT, event_id TEXT NOT NULL, payload TEXT NOT NULL, bytes INTEGER NOT NULL)")
                db.execSQL("INSERT INTO events (event_id, payload, bytes) VALUES ('e1', '{\"event_id\":\"e1\"}', 17)")
            }
            override fun onUpgrade(db: android.database.sqlite.SQLiteDatabase, o: Int, n: Int) {}
        }
        before.writableDatabase
        before.close()
        assertTrue(old.exists())
        val queue = EventQueue(context)
        try {
            assertEquals(1, queue.count())
            assertFalse(old.exists())
            assertTrue(File(context.noBackupFilesDir, "clikgate_events.db").exists())
        } finally {
            queue.close()
        }
    }

    @Test
    fun onlyHttpsBaseUrlsOutsideThisDevice() {
        val release = object : android.content.ContextWrapper(context) {
            override fun getApplicationInfo() = android.content.pm.ApplicationInfo(context.applicationInfo).apply {
                flags = flags and android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE.inv()
            }
        }
        assertTrue(baseUrlAllowed("https://sdk.clikgate.com", release))
        assertTrue(baseUrlAllowed("http://localhost:8000", release))
        assertTrue(baseUrlAllowed("http://127.0.0.1:8000", release))
        assertFalse(baseUrlAllowed("http://sdk.clikgate.com", release))
        assertFalse(baseUrlAllowed("http://10.0.2.2:8000", release))
        assertFalse(baseUrlAllowed("ftp://sdk.clikgate.com", release))
        assertFalse(baseUrlAllowed("sdk.clikgate.com", release))
        val debug = object : android.content.ContextWrapper(context) {
            override fun getApplicationInfo() = android.content.pm.ApplicationInfo(context.applicationInfo).apply {
                flags = flags or android.content.pm.ApplicationInfo.FLAG_DEBUGGABLE
            }
        }
        assertTrue(baseUrlAllowed("http://10.0.2.2:8000", debug))
    }
}
