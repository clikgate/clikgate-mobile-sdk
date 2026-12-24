package com.clikgate

import android.app.Activity
import android.app.ComponentCaller
import android.content.Intent
import android.net.Uri
import com.clikgate.FakeApi.Companion.ok
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.Implementation
import org.robolectric.annotation.Implements
import org.robolectric.util.ReflectionHelpers

/** The app that started an activity shares its identity: the system then names its package. */
@Implements(ComponentCaller::class)
class NamedCaller {
    @Implementation
    fun getPackage(): String? = name

    companion object {
        @JvmField var name: String? = null
    }
}

/**
 * What a link open says about where it came from (`open_source` on `/resolve` and `/install`): only what the
 * system itself says, each part left out when the system doesn't give it or gives something that isn't a name.
 */
@RunWith(RobolectricTestRunner::class)
@Config(shadows = [NamedCaller::class])
class OpenSourceTest {
    private lateinit var env: TestEnv
    private val link = "https://inv.myapp.com/p/dress"

    @Before fun setUp() {
        NamedCaller.name = null
        env = TestEnv()
        env.api.on("POST /v1/sdk/resolve", ok(Fixtures.text("resolve_response_matched")))
    }

    @After fun tearDown() {
        // The SDK remembers the last activity it was handed; other tests expect none.
        com.clikgate.internal.CustomTabsOpener.currentActivity = null
        env.tearDown()
    }

    private fun view(url: String = link) = Intent(Intent.ACTION_VIEW, Uri.parse(url))

    private fun installed() {
        env.configure()
        eventually { env.storage.installDone }
    }

    private fun startedWith(intent: Intent): Activity = Robolectric.buildActivity(Activity::class.java, intent).create().get()

    /** The `open_source` of the [n]th `/resolve` call, checked against the request's schema. */
    private fun resolved(n: Int = 1): JSONObject? {
        eventually { env.api.calls("POST /v1/sdk/resolve").size >= n }
        val body = env.api.body(env.api.calls("POST /v1/sdk/resolve")[n - 1])
        SchemaCheck.assertValid("resolve_request", body)
        return body.optJSONObject("open_source")
    }

    @Test
    fun anAppThatSentTheLinkIsNamedByItsPackage() {
        installed()
        val intent = view().addCategory(Intent.CATEGORY_BROWSABLE).putExtra(Intent.EXTRA_REFERRER, Uri.parse("android-app://com.whatsapp"))
        assertTrue(Clikgate.handleIntent(startedWith(intent), intent))
        val source = resolved()!!
        assertEquals("com.whatsapp", source.getString("referrer"))
        assertEquals("app", source.getString("referrer_kind"))
        assertTrue(source.getBoolean("browsable"))
        assertFalse(source.getBoolean("had_last_click"))
        assertFalse("no app shared its identity", source.has("caller"))
    }

    @Test
    fun aWebPageThatSentTheLinkIsNamedByItsHostAlone() {
        installed()
        val intent = view().putExtra(Intent.EXTRA_REFERRER_NAME, "https://www.google.com/search?q=dress#top")
        assertTrue(Clikgate.handleIntent(startedWith(intent), intent))
        val source = resolved()!!
        assertEquals("www.google.com", source.getString("referrer"))
        assertEquals("web", source.getString("referrer_kind"))
        assertFalse(source.getBoolean("browsable"))
    }

    @Test
    fun aLaterIntentIsReadByItsOwnReferrerNotTheOneTheActivityStartedWith() {
        installed()
        val first = view("https://inv.myapp.com/p/1").putExtra(Intent.EXTRA_REFERRER, Uri.parse("android-app://com.whatsapp"))
        val activity = startedWith(first)
        NamedCaller.name = "com.first.app"
        // onNewIntent, and the app didn't call setIntent
        val later = view("https://inv.myapp.com/p/2").putExtra(Intent.EXTRA_REFERRER, Uri.parse("android-app://org.telegram.messenger"))
        assertTrue(Clikgate.handleIntent(activity, later))
        val source = resolved()!!
        assertEquals("org.telegram.messenger", source.getString("referrer"))
        assertFalse("outside onNewIntent nothing says who sent a later intent", source.has("caller"))
        // One with no referrer of its own says nothing about one
        assertTrue(Clikgate.handleIntent(activity, view("https://inv.myapp.com/p/3")))
        assertFalse(resolved(2)!!.has("referrer"))
        assertFalse(resolved(2)!!.has("referrer_kind"))
    }

    @Test
    fun theAppThatStartedTheActivityIsNamedWhenItSharesItsIdentity() {
        installed()
        NamedCaller.name = "com.sender.app"
        val intent = view()
        val activity = startedWith(intent)
        assertTrue(Clikgate.handleIntent(activity, intent))
        assertEquals("com.sender.app", resolved()!!.getString("caller"))
        // Inside onNewIntent the system gives the sender of that very intent
        ReflectionHelpers.setField(Activity::class.java, activity, "mCurrentCaller", activity.initialCaller)
        NamedCaller.name = "com.other.app"
        assertTrue(Clikgate.handleIntent(activity, view("https://inv.myapp.com/p/2")))
        assertEquals("com.other.app", resolved(2)!!.getString("caller"))
    }

    @Test
    fun aValueThatIsNoNameIsLeftOutNeverCutToFit() {
        installed()
        val bad = listOf(
            "android-app://-com.bad", "android-app://com.bad%20name", "android-app://" + "a".repeat(256), "android-app://",
            "content://com.provider", "intent://com.whatsapp", "javascript:alert(1)", "com.whatsapp",
        )
        NamedCaller.name = "com.bad name"
        for ((i, referrer) in bad.withIndex()) {
            val intent = view("https://inv.myapp.com/p/$i").putExtra(Intent.EXTRA_REFERRER_NAME, referrer)
            assertTrue(Clikgate.handleIntent(startedWith(intent), intent))
            val source = resolved(i + 1)!!
            assertFalse(referrer, source.has("referrer"))
            assertFalse(referrer, source.has("referrer_kind"))
            assertFalse(referrer, source.has("caller"))
            assertTrue(referrer, source.has("browsable"))
        }
        // The longest name there is
        val longest = "a".repeat(255)
        val intent = view("https://inv.myapp.com/p/long").putExtra(Intent.EXTRA_REFERRER_NAME, "android-app://$longest")
        assertTrue(Clikgate.handleIntent(startedWith(intent), intent))
        assertEquals(longest, resolved(bad.size + 1)!!.getString("referrer"))
    }

    @Test
    fun aLinkOpenedAfterAnEarlierClickSaysSo() {
        installed()
        assertTrue(Clikgate.handleIntent(null, view("https://inv.myapp.com/p/1")))
        val first = resolved()!!
        assertFalse(first.getBoolean("had_last_click"))
        assertFalse("with no activity only the intent speaks", first.has("referrer"))
        eventually { env.storage.lastClickJson != null }
        assertTrue(Clikgate.handleIntent(null, view("https://inv.myapp.com/p/2")))
        assertTrue(resolved(2)!!.getBoolean("had_last_click"))
    }

    @Test
    fun theLinkThatOpenedAFreshInstallCarriesItOnInstall() {
        env.api.on("POST /v1/sdk/install", ok(Fixtures.text("install_response_referral")))
        env.api.on("GET /v1/sdk/config", ok(Fixtures.text("config_response")).setBodyDelay(200, java.util.concurrent.TimeUnit.MILLISECONDS))
        env.configure()
        val intent = view("https://inv.myapp.com/r/ADA42").addCategory(Intent.CATEGORY_BROWSABLE)
            .putExtra(Intent.EXTRA_REFERRER, Uri.parse("android-app://com.android.chrome"))
        assertTrue(Clikgate.handleIntent(startedWith(intent), intent))
        eventually { env.storage.installDone }
        val body = env.api.body(env.api.calls("POST /v1/sdk/install").single())
        SchemaCheck.assertValid("install_request", body)
        val source = body.getJSONObject("open_source")
        assertEquals("com.android.chrome", source.getString("referrer"))
        assertEquals("app", source.getString("referrer_kind"))
        assertTrue(source.getBoolean("browsable"))
        assertFalse(source.getBoolean("had_last_click"))
    }

    @Test
    fun anIntentHandledBeforeConfigureKeepsWhatItSaid() {
        val intent = view().putExtra(Intent.EXTRA_REFERRER, Uri.parse("android-app://com.whatsapp"))
        assertFalse(Clikgate.handleIntent(startedWith(intent), intent))
        env.configure()
        eventually { env.storage.installDone }
        val source = env.api.body(env.api.calls("POST /v1/sdk/install").single()).getJSONObject("open_source")
        assertEquals("com.whatsapp", source.getString("referrer"))
    }

    @Test
    fun anInstallNoLinkOpenedAndAUrlTheAppPassedSayNothing() {
        installed()
        assertFalse(env.api.body(env.api.calls("POST /v1/sdk/install").single()).has("open_source"))
        assertTrue(Clikgate.handleUrl(link))
        eventually { env.api.calls("POST /v1/sdk/resolve").isNotEmpty() }
        assertFalse(env.api.body(env.api.calls("POST /v1/sdk/resolve").single()).has("open_source"))
    }

    @Test
    fun withoutAnActivityOnlyWhatTheIntentCarriesIsReadAndNothingFails() {
        // A bridge for another framework may have no activity to hand over, before configure() and after it
        val early = view().putExtra(Intent.EXTRA_REFERRER, Uri.parse("android-app://com.whatsapp"))
        assertFalse(Clikgate.handleIntent(null, early))
        installed()
        assertEquals("com.whatsapp", env.api.body(env.api.calls("POST /v1/sdk/install").single()).getJSONObject("open_source").getString("referrer"))
        val later = view("https://inv.myapp.com/p/shoes").putExtra(Intent.EXTRA_REFERRER, Uri.parse("https://news.example.com/a?b=c"))
        assertTrue(Clikgate.handleIntent(null, later))
        eventually { env.api.calls("POST /v1/sdk/resolve").isNotEmpty() }
        val source = env.api.body(env.api.calls("POST /v1/sdk/resolve").last()).getJSONObject("open_source")
        assertEquals("news.example.com", source.getString("referrer"))
        assertEquals("web", source.getString("referrer_kind"))
        assertFalse(source.has("caller"))
        // And an intent with nothing to say, or none at all
        assertTrue(Clikgate.handleIntent(null, view("https://inv.myapp.com/p/hat")))
        assertFalse(Clikgate.handleIntent(null, null))
    }

    /** An activity that counts how often it is asked where it was started from. */
    class Asked : Activity() {
        var times = 0

        override fun getReferrer(): Uri? {
            times++
            return super.getReferrer()
        }
    }

    @Test
    fun withTrackingOffTheIntentIsNotEvenAskedWhereItCameFrom() {
        installed()
        val intent = view()
        val activity = Robolectric.buildActivity(Asked::class.java, intent).create().get()
        Clikgate.setTrackingEnabled(false)
        eventually { !env.storage.trackingEnabled }
        activity.times = 0
        assertTrue(Clikgate.handleIntent(activity, intent))
        assertEquals(0, activity.times)
        Clikgate.setTrackingEnabled(true)
        eventually { env.storage.trackingEnabled }
        val again = view()
        activity.intent = again
        assertTrue(Clikgate.handleIntent(activity, again))
        assertTrue(activity.times > 0)
    }

    @Test
    fun withTrackingOffNothingIsKeptOrSent() {
        installed()
        Clikgate.setTrackingEnabled(false)
        val intent = view().putExtra(Intent.EXTRA_REFERRER, Uri.parse("android-app://com.whatsapp"))
        assertTrue(Clikgate.handleIntent(startedWith(intent), intent))
        settle(300)
        assertTrue(env.api.calls("POST /v1/sdk/resolve").isEmpty())
        // ...and it isn't sent later either, with a link the app passes itself once tracking is back on
        Clikgate.setTrackingEnabled(true)
        assertTrue(Clikgate.handleUrl(link))
        eventually { env.api.calls("POST /v1/sdk/resolve").isNotEmpty() }
        assertFalse(env.api.body(env.api.calls("POST /v1/sdk/resolve").single()).has("open_source"))
    }
}
