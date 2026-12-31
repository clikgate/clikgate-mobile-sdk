package com.clikgate.messages.richpush

import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import androidx.test.core.app.ApplicationProvider
import com.clikgate.ClikgateRequestContext
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.richpush.internal.Drawer
import com.clikgate.messages.richpush.internal.Engine
import com.clikgate.messages.richpush.internal.Net
import com.clikgate.messages.richpush.internal.Push
import com.clikgate.messages.richpush.testkit.FakeNet
import com.clikgate.messages.richpush.testkit.roomyNetwork
import java.io.File
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf

/**
 * Every case of the signed fixtures the Clikgate API itself produced: each push draws its design, or falls back to
 * its plain text for the reason the case names. Ids change whenever the fixtures are made again: they are read from
 * the files, never written here.
 */
@RunWith(RobolectricTestRunner::class)
internal class FixturesTest {
    private val folder = File("../../shared/rich-push-fixtures")
    private val index = JSONObject(File(folder, "index.json").readText())
    private val now = index.getLong("generated_at") * 1000
    private val app: Context = ApplicationProvider.getApplicationContext()

    /** The app the fixtures were made for. */
    private val context = object : ContextWrapper(app) {
        override fun getPackageName(): String = index.getString("android_package")
        override fun getApplicationContext(): Context = this
    }
    private val manager = app.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    @Before
    fun setUp() {
        roomyNetwork(app)
        // The fixtures' app is installed (a notification's own layout is read from its package)
        val name = index.getString("android_package")
        shadowOf(app.packageManager).installPackage(PackageInfo().also { p -> p.packageName = name; p.applicationInfo = ApplicationInfo().also { it.packageName = name } })
    }

    @After
    fun tearDown() {
        MessagesRuntime.signingKeys = emptyList()
    }

    private fun keys(): List<String> = index.getJSONObject("public_keys").let { k -> k.keys().asSequence().map { k.getString(it) }.toList() }

    private fun context(mode: String) = ClikgateRequestContext(
        "11111111-2222-3333-4444-555555555555", if (mode == "test") "cg_sdk_test_0123456789" else "cg_sdk_live_0123456789",
        "production", "https://sdk.clikgate.com", "token-never-sent", "user-never-sent", "android/test", null,
    )

    private fun serve(net: FakeNet, design: JSONObject, path: String) {
        net.answers[path] = Net.Answer(design.optInt("status", 200), design.getString("body_text").toByteArray(Charsets.UTF_8), design.optString("etag").takeIf { it.isNotEmpty() })
    }

    private class Run(val engine: Engine, val net: FakeNet, val push: Push, val group: String)

    private fun run(case: JSONObject, wipe: Boolean = true): Run {
        if (wipe) context.noBackupFilesDir.listFiles()?.forEach { it.deleteRecursively() }
        val net = FakeNet(context(case.getString("mode")))
        net.answer("/v1/sdk/rich-push/events", 200, "{}")
        for (sha in index.getJSONObject("assets").keys()) net.answer("/v1/sdk/rich-push/assets/$sha", 200, File(folder, "assets/$sha").readBytes())
        serve(net, case.getJSONObject("design"), case.getJSONObject("design").getString("path"))
        val data = case.getJSONObject("push").getJSONObject("fcm_android").getJSONObject("data").let { d -> d.keys().asSequence().associateWith { d.getString(it) } }
        val push = Push.read(data, now) ?: throw AssertionError(case.getString("name") + ": push not read")
        return Run(Engine(context, net) { now }, net, push, data.getValue("cg_g"))
    }

    private fun events(net: FakeNet): List<JSONObject> = net.calls.filter { it.second == "/v1/sdk/rich-push/events" }.flatMap { c ->
        val a = JSONObject(c.third!!).getJSONArray("events")
        (0 until a.length()).map { a.getJSONObject(it) }
    }

    private fun expected(v: Any): String = if (v is JSONObject) v.getString("android") else v as String

    private fun check(name: String, case: JSONObject, r: Run, expect: String) {
        manager.cancelAll()
        r.net.calls.clear()
        r.engine.handle(r.push)
        val n = shadowOf(manager).getNotification(Drawer.tag(r.group), Drawer.ID)
        assertNotNull("$name: a notification", n)
        val sent = events(r.net)
        val ids = case.getJSONObject("ids")
        for (e in sent) {
            assertEquals("$name: delivery", ids.getString("delivery_id"), e.getString("delivery_id"))
            assertEquals("$name: group", ids.getString("group"), e.getString("group"))
            assertEquals("$name: design", ids.getString("design_id"), e.getString("design_id"))
        }
        if (expect == "rich") {
            assertEquals("$name: drawn", listOf("rich_push_shown"), sent.map { it.getString("type") + (it.optString("reason").takeIf { r -> r.isNotEmpty() }?.let { r -> " $r" } ?: "") })
            assertTrue("$name: the design, not the plain text", n!!.extras.getString(Notification.EXTRA_TEMPLATE) != null || n.contentView != null || n.bigContentView != null)
        } else {
            assertEquals("$name: falls back", listOf("rich_push_fallback"), sent.map { it.getString("type") })
            assertEquals("$name: reason", expect, sent.single().getString("reason"))
            assertEquals("$name: plain title", r.push.let { (it as Push.Draw).fallbackTitle }, n!!.extras.getCharSequence(Notification.EXTRA_TITLE)?.toString())
        }
    }

    @Test
    fun everyCaseDrawsOrFallsBackAsItSays() {
        MessagesRuntime.signingKeys = keys()
        val cases = index.getJSONArray("cases")
        assertTrue(cases.length() >= 13)
        for (i in 0 until cases.length()) {
            val name = cases.getString(i)
            val case = JSONObject(File(folder, "cases/$name.json").readText())
            check(name, case, run(case), expected(case.get("expect")))
        }
    }

    @Test
    fun afterARevocationOnlyWhatAnotherKeySignedIsDrawn() {
        MessagesRuntime.signingKeys = keys()
        var seen = 0
        val cases = index.getJSONArray("cases")
        for (i in 0 until cases.length()) {
            val name = cases.getString(i)
            val case = JSONObject(File(folder, "cases/$name.json").readText())
            if (!case.has("after_revocation")) continue
            seen++
            val first = run(case)
            check(name, case, first, expected(case.get("expect")))
            // Five minutes on, the design is asked for again: the answer now carries the organisation's notice
            context.noBackupFilesDir.walkTopDown().filter { it.isFile && it.parentFile?.name == "designs" }.forEach { it.setLastModified(System.currentTimeMillis() - 6 * 60_000L) }
            val again = run(case, wipe = false)
            serve(again.net, case.getJSONObject("after_revocation"), case.getJSONObject("design").getString("path"))
            check("$name (after the revocation)", case, again, expected(case.get("expect_after_revocation")))
        }
        assertEquals(2, seen)
    }
}
