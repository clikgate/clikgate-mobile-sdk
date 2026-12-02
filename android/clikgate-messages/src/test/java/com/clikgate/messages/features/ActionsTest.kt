package com.clikgate.messages.features

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Intent
import android.content.IntentFilter
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.widget.LinearLayout
import com.clikgate.Clikgate
import com.clikgate.ClikgateDeepLink
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.ClikgatePlaceView
import com.clikgate.messages.internal.gate.CoreBridge
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import java.util.concurrent.CopyOnWriteArrayList
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.android.controller.ActivityController
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/** What a button does when what it opens isn't there, and what the app's own code does with a tap. */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class ActionsTest : FeatureTest() {
    private val received = CopyOnWriteArrayList<ClikgateDeepLink>()

    @After
    fun noListener() {
        Clikgate.onDeepLink(null)
        CoreBridge.resetForTests()
    }

    /** An inline card whose one button does [action]. */
    private fun cardWith(action: JSONObject) {
        backend.publish(entry(id(1), "inline_card", message(container("root", heading(), button(action = action))), "home_top"))
        start()
        awaitMessage()
    }

    private fun tap() {
        surface().viewOf("btn")!!.performClick()
        idle()
    }

    private fun failedTaps() = eventsMade("inapp_render_skipped").filter { it.optString("reason") == "action_failed" }

    private fun started(): Intent? = shadowOf(controller.get()).nextStartedActivity

    @Test
    fun aCustomActionWhoseHandlerThrowsLeavesTheMessageUpAndIsReportedAsAFailedTap() {
        var ran = 0
        ClikgateMessages.registerAction("open_kyc") {
            ran++
            throw IllegalStateException("the app's own bug")
        }
        cardWith(obj("type" to "custom", "key" to "open_kyc"))
        val shown = place.getChildAt(0)
        tap()
        settle(300)
        assertEquals("the handler ran", 1, ran)
        assertEquals("the message is still there", 1, place.childCount)
        assertTrue(place.getChildAt(0) === shown)
        assertEquals(View.VISIBLE, place.visibility)
        assertTrue("its showing is alive", Safety.liveSessions().any { it.ref.messageId == id(1) })
        await(what = "the failed tap") { failedTaps().isNotEmpty() }
        assertFalse("the module's breaker heard nothing of it", Safety.tripped)
        // The next tap runs the handler again: nothing was switched off
        tap()
        settle(200)
        assertEquals(2, ran)
    }

    @Test
    fun aCustomActionsHandlerRunsAfterTheTapNotInsideIt() {
        var ranInside = false
        var tapping = true
        ClikgateMessages.registerAction("open_kyc") { ranInside = tapping }
        cardWith(obj("type" to "custom", "key" to "open_kyc"))
        surface().viewOf("btn")!!.performClick()
        tapping = false
        idle()
        assertFalse("the handler runs in its own task, after the tap", ranInside)
    }

    @Test
    fun aPathTheAppDidntRegisterOpensTheFallbackWhileARegisteredPatternReachesTheListener() {
        Clikgate.onDeepLink { received.add(it) }
        ClikgateMessages.registerPaths(listOf("/wallet/fund", "/product/:id", "/offers/{slug}", "/help/*"))
        val action = obj("type" to "deep_link", "path" to "/new/screen", "fallback" to obj("url" to "https://example.com/new"))
        cardWith(action)
        tap()
        settle(200)
        assertTrue("an unknown page never reaches the listener", received.isEmpty())
        val opened = started()
        assertNotNull("the fallback opened", opened)
        assertEquals("https://example.com/new", opened!!.dataString)
        assertTrue(failedTaps().isEmpty())
    }

    @Test
    fun pathsMatchExactlyByParameterOrByATrailingStar() {
        val registered = listOf("/wallet/fund", "/product/:id", "/offers/{slug}", "/help/*")
        val known = com.clikgate.messages.internal.actions.AppPaths
        assertTrue(known.known("/wallet/fund?amount=5000", registered))
        assertTrue(known.known("/wallet/fund/", registered))
        assertTrue(known.known("/product/42", registered))
        assertTrue(known.known("/offers/black-friday", registered))
        assertTrue(known.known("/help", registered))
        assertTrue(known.known("/help/a/b", registered))
        assertFalse(known.known("/wallet", registered))
        assertFalse(known.known("/product/42/reviews", registered))
        assertFalse(known.known("/new/screen", registered))
    }

    @Test
    fun aRegisteredPathReachesTheAppsListener() {
        Clikgate.onDeepLink { received.add(it) }
        ClikgateMessages.registerPaths(listOf("/product/:id"))
        cardWith(obj("type" to "deep_link", "path" to "/product/42", "fallback" to obj("url" to "https://example.com/new")))
        tap()
        await(what = "the deep link") { received.isNotEmpty() }
        assertEquals("/product/42", received.single().path)
        assertNull("the fallback stays shut", started())
    }

    @Test
    fun withNoPathsRegisteredEveryPathReachesTheListener() {
        Clikgate.onDeepLink { received.add(it) }
        cardWith(obj("type" to "deep_link", "path" to "/anything", "fallback" to obj("url" to "https://example.com/new")))
        tap()
        await(what = "the deep link") { received.isNotEmpty() }
        assertNull(started())
    }

    @Test
    fun anHttpsDeepLinkOpensThePageItsPathNamesAndAsksNobodyWhereItLeads() {
        Clikgate.onDeepLink { received.add(it) }
        // A host nobody listed anywhere, and one this app's activities take as links: neither plays any part
        val pm = shadowOf(app.packageManager)
        val linked = ComponentName(app.packageName, "com.example.Linked")
        pm.addActivityIfNotPresent(linked)
        pm.addIntentFilterForActivity(linked, IntentFilter(Intent.ACTION_VIEW).apply {
            addCategory(Intent.CATEGORY_DEFAULT)
            addCategory(Intent.CATEGORY_BROWSABLE)
            addDataScheme("https")
            addDataAuthority("go.payease.example", null)
        })
        cardWith(obj("type" to "deep_link", "path" to "https://go.payease.example/offers/black-friday?ref=bf", "fallback" to obj("url" to "https://example.com/new")))
        val before = backend.calls.size
        tap()
        await(what = "the deep link") { received.isNotEmpty() }
        settle(200)
        val link = received.single()
        assertEquals("the page is the path of the address", "/offers/black-friday?ref=bf", link.path)
        assertNull("the address itself is handed to nobody", link.url)
        assertEquals("in_app_message", link.matchType)
        assertNull("no screen was started: no browser, no other app, not even this app's own link screen", started())
        val asked = backend.calls.drop(before).map { it.first.substringBefore('?') }
        assertTrue("nothing is asked about the address: $asked", asked.none { "resolve" in it || "click" in it || "link" in it })
        assertTrue(failedTaps().isEmpty())
        assertEquals("the tap is the message's own", 1, eventsMade("inapp_tap").size)
    }

    @Test
    fun anHttpsDeepLinkToAPageThisAppVersionDoesntKnowOpensTheFallback() {
        Clikgate.onDeepLink { received.add(it) }
        ClikgateMessages.registerPaths(listOf("/wallet/fund", "/offers/:slug"))
        cardWith(obj("type" to "deep_link", "path" to "https://go.payease.example/new/screen", "fallback" to obj("url" to "https://example.com/new")))
        tap()
        settle(200)
        assertTrue("an unknown page never reaches the listener", received.isEmpty())
        val opened = started()
        assertNotNull("the fallback opened", opened)
        assertEquals("https://example.com/new", opened!!.dataString)
        assertTrue(failedTaps().isEmpty())
    }

    @Test
    fun whatAClikgateLinkHandsTheAppIsFilledInAsTheTextsAre() {
        Clikgate.onDeepLink { received.add(it) }
        val link = "lnk_01JD3X9K4Q8ZV5T2N6R7W0YBCF"
        backend.publish(
            entry(
                id(1), "inline_card", message(container("root", heading(), button(action = obj("type" to "clikgate_link", "link_id" to link)))), "home_top",
                "placeholder_fallbacks" to obj("partner_display_name" to obj("en" to "our partner")),
            ),
            extra = obj(
                "links" to obj(link to obj("deep_link" to obj(
                    "path" to "/offers/list",
                    "data" to obj("campaign" to "{campaign_name}", "partner" to "by {partner_display_name}", "plain" to "summer"),
                ))),
                "values" to obj("campaign_name" to "Black Friday"),
            ),
        )
        start()
        awaitMessage()
        tap()
        await(what = "the page handed to the app") { received.isNotEmpty() }
        val opened = received.single()
        assertEquals("/offers/list", opened.path)
        // The value that came with delivery, the signed fallback where none came, and words without a placeholder
        // as they are. What the app is handed is plain: no marks around a value
        assertEquals(mapOf<String, Any?>("campaign" to "Black Friday", "partner" to "by our partner", "plain" to "summer"), opened.data)
        assertNull(started())
        assertTrue(failedTaps().isEmpty())
    }

    @Test
    fun aValueFilledIntoAnHttpsDeepLinkStaysOneParameterOfThePage() {
        Clikgate.onDeepLink { received.add(it) }
        ClikgateMessages.registerPaths(listOf("/offers/:slug"))
        val action = obj("type" to "deep_link", "path" to "https://go.payease.example/offers/list?c={campaign_name}&from=msg")
        backend.publish(
            entry(id(1), "inline_card", message(container("root", heading(), button(action = action))), "home_top"),
            extra = obj("values" to obj("campaign_name" to "Black Friday 50% & more")),
        )
        start()
        awaitMessage()
        tap()
        await(what = "the deep link") { received.isNotEmpty() }
        // The value is one component: its "&" and "%" add no parameter and no escape of the page's own
        assertEquals("/offers/list?c=Black%20Friday%2050%25%20%26%20more&from=msg", received.single().path)
        assertNull(started())
        assertTrue(failedTaps().isEmpty())
    }

    @Test
    fun checkMySetupFailsThePathsStepForAnUnregisteredPathWithoutAFallback() {
        Clikgate.onDeepLink { received.add(it) }
        ClikgateMessages.registerPaths(listOf("/wallet/fund"))
        cardWith(obj("type" to "deep_link", "path" to "/new/screen"))
        var steps: Map<String, Boolean>? = null
        ClikgateMessages.checkSetup { list -> steps = list.associate { it.name to it.passed } }
        await(what = "the steps") { steps != null }
        assertFalse(steps!!["paths"]!!)
    }

    /** A screen on a phone whose browser declares no browser entry: nothing answers the browser selector. */
    class NoBrowserEntry : Activity() {
        override fun startActivity(intent: Intent, options: Bundle?) {
            if (intent.selector != null) throw ActivityNotFoundException()
            super.startActivity(intent, options)
        }
    }

    @Test
    fun aWebButtonOpensAsAnOrdinaryLinkWhenThePhonesBrowserHasNoBrowserEntry() {
        @Suppress("UNCHECKED_CAST")
        controller = Robolectric.buildActivity(NoBrowserEntry::class.java) as ActivityController<Activity>
        val activity = controller.get()
        val column = LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL }
        place = ClikgatePlaceView(activity)
        place.placeKey = "home_top"
        column.addView(place, LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT))
        activity.setContentView(column)
        controller.setup()
        controller.windowFocusChanged(true)
        idle()
        val url = "https://example.com/offer"
        backend.publish(entry(id(1), "inline_card", message(container("root", heading(), button(action = obj("type" to "web", "url" to url, "open_in" to "browser")))), "home_top"))
        start(screen = false)
        awaitMessage()
        tap()
        val opened = started()
        assertNotNull("the page went out as a plain web link", opened)
        assertEquals(url, opened!!.dataString)
        assertNull(opened.selector)
        assertTrue(opened.hasCategory(Intent.CATEGORY_BROWSABLE))
        settle(200)
        assertTrue(failedTaps().isEmpty())
    }

    @Test
    fun aButtonThatOpensNothingIsReportedAsAFailedTap() {
        shadowOf(app).checkActivities(true)
        cardWith(obj("type" to "web", "url" to "https://example.com/offer", "open_in" to "in_app"))
        tap()
        assertNull(started())
        await(what = "the failed tap") { failedTaps().isNotEmpty() }
        assertEquals(id(1), failedTaps().single().getString("message_id"))
        assertEquals("the message stays", 1, place.childCount)
    }

    @Test
    fun aReferralInviteWithoutAProgrammeAsksForTheDefaultOneAndATapThatBringsNoLinkIsReported() {
        // Nobody identified: no referral link comes back, in the default programme or any other
        cardWith(obj("type" to "referral_invite"))
        tap()
        await(what = "the failed tap") { failedTaps().isNotEmpty() }
        assertEquals("the message stays", 1, place.childCount)
    }

    @Test
    fun theAppOwnsOnlyAddressesItsActivitiesTakeAsLinks() {
        start()
        val pm = shadowOf(app.packageManager)
        val linked = ComponentName(app.packageName, "com.example.Linked")
        val explicitOnly = ComponentName(app.packageName, "com.example.ExplicitOnly")
        pm.addActivityIfNotPresent(linked)
        pm.addActivityIfNotPresent(explicitOnly)
        pm.addIntentFilterForActivity(linked, IntentFilter(Intent.ACTION_VIEW).apply {
            addCategory(Intent.CATEGORY_DEFAULT)
            addCategory(Intent.CATEGORY_BROWSABLE)
            addDataScheme("payease")
            addDataAuthority("wallet", null)
        })
        // Declared for VIEW, but without the default category: startActivity never resolves to it
        pm.addIntentFilterForActivity(explicitOnly, IntentFilter(Intent.ACTION_VIEW).apply {
            addCategory(Intent.CATEGORY_BROWSABLE)
            addDataScheme("payease")
            addDataAuthority("secret", null)
        })
        assertTrue(Messages.ownsUri("payease://wallet/fund"))
        assertFalse(Messages.ownsUri("payease://secret/area"))
    }
}
