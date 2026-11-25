package com.clikgate

import com.clikgate.FakeApi.Companion.ok
import com.clikgate.engage.ClikgateEngage
import com.clikgate.engage.CoreContextSource
import com.clikgate.engage.ReferralLink
import com.clikgate.internal.DEFAULT_LINK_KEY
import org.json.JSONArray
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import java.util.concurrent.TimeUnit

/** The identify answer's `referral_links` are saved, so `referrals.myLink` answers without a request. */
@RunWith(RobolectricTestRunner::class)
class IdentifyLinksTest {
    private lateinit var env: TestEnv
    private val program = "rpg_01JAB3C4D5E6F7G8H9JKMNPQRS"
    private val other = "rpg_01JAB3C4D5E6F7G8H9JKMNPQRT"
    private val meLink = "GET /v1/sdk/referrals/me/link"
    private val prepare = "POST /v1/sdk/referrals/link"

    @Before fun setUp() {
        env = TestEnv()
        env.api.on("POST /v1/sdk/identify", ok(Fixtures.text("identify_response_referral_links")))
        env.api.on(meLink, ok(Fixtures.text("referral_my_link_response")))
        env.api.on(prepare, ok(Fixtures.text("referral_link_response")))
        ClikgateEngage.client.source = CoreContextSource
        ClikgateEngage.client.retryDelayMs = 1
        ClikgateEngage.clearCache()
    }

    @After fun tearDown() {
        ClikgateEngage.client.retryDelayMs = 500
        ClikgateEngage.clearCache()
        env.tearDown()
    }

    private fun <T> await(start: (ClikgateCallback<T>) -> Unit): ClikgateResult<T> {
        var result: ClikgateResult<T>? = null
        start { result = it }
        eventually(8_000) { result != null }
        return result!!
    }

    private fun myLink(p: String = program) = await<ReferralLink> { ClikgateEngage.referrals.myLink(p, it) }

    private fun signIn(customer: String = "user_42") {
        Clikgate.identifyUser(customerId = customer, identityToken = "sig.1760954400")
        eventually { !env.storage.identifyPending && env.core().isIdleForTests() }
    }

    @Test
    fun identifySavesEachLinkAndTheDefaultOneUnderItsOwnKey() {
        env.configure()
        eventually { env.storage.installDone }
        signIn()
        assertEquals("ADA42X", env.core().savedLink(program)!!.getString("code"))
        assertEquals("ADA42Y", env.core().savedLink(other)!!.getString("code"))
        assertEquals("ADA42X", env.core().savedLink(DEFAULT_LINK_KEY)!!.getString("code"))
        assertNull("only the link fields", env.core().savedLink(program)!!.opt("is_default"))
        assertEquals("ADA42Y", myLink(other).getOrThrow().code)
        assertEquals("ADA42X", await<ReferralLink> { ClikgateEngage.referrals.createLink(callback = it) }.getOrThrow().code)
    }

    @Test
    fun theFirstMyLinkWaitsForTheIdentifyOnItsWayAndSendsNoRead() {
        env.configure()
        eventually { env.storage.installDone }
        env.api.on(
            "POST /v1/sdk/identify",
            ok(Fixtures.text("identify_response_referral_links")).setHeadersDelay(400, TimeUnit.MILLISECONDS),
        )
        Clikgate.identifyUser(customerId = "user_42", identityToken = "sig.1760954400")
        val link = myLink().getOrThrow()
        assertEquals("ADA42X", link.code)
        assertEquals(1, env.api.calls("POST /v1/sdk/identify").size)
        // Only the minute's background refresh may follow; the answer never waited for a read
        assertTrue(env.api.calls(meLink).size <= 1)
        assertTrue(env.api.calls("GET /v1/sdk/referrals/me").isEmpty())
    }

    @Test
    fun aMissingLinkAfterTheIdentifyIsRead() {
        env.configure()
        eventually { env.storage.installDone }
        env.api.on("POST /v1/sdk/identify", ok(Fixtures.text("identify_response")))
        signIn()
        assertEquals("ADA42X", myLink().getOrThrow().code)
        assertEquals(program, env.api.calls(meLink).single().requestUrl!!.queryParameter("program_id"))
    }

    @Test
    fun aVerifiedListReplacesTheSavedLinks() {
        env.configure()
        eventually { env.storage.installDone }
        signIn()
        val only = Fixtures.json("identify_response_referral_links")
        only.put("referral_links", JSONArray().put(only.getJSONArray("referral_links").getJSONObject(1)))
        env.api.on("POST /v1/sdk/identify", ok(only.toString()))
        signIn()
        assertNull("a removed link goes away", env.core().savedLink(program))
        assertNull(env.core().savedLink(DEFAULT_LINK_KEY))
        assertNotNull(env.core().savedLink(other))
    }

    @Test
    fun anUnverifiedIdentifyNeverWipesTheSavedLinks() {
        env.configure()
        eventually { env.storage.installDone }
        signIn()
        env.api.on("POST /v1/sdk/identify", ok(Fixtures.text("identify_response_referral_links_unverified")))
        signIn()
        assertNotNull(env.core().savedLink(program))
        assertNotNull(env.core().savedLink(other))
    }

    @Test
    fun anOlderServerKeepsTheSavedLinks() {
        env.configure()
        eventually { env.storage.installDone }
        signIn()
        env.api.on("POST /v1/sdk/identify", ok(Fixtures.text("identify_response")))
        signIn()
        assertNotNull(env.core().savedLink(program))
    }

    @Test
    fun anotherCustomerNeverGetsTheLinks() {
        env.configure()
        eventually { env.storage.installDone }
        env.api.on(
            "POST /v1/sdk/identify",
            ok(Fixtures.text("identify_response_referral_links")).setHeadersDelay(300, TimeUnit.MILLISECONDS),
            ok(Fixtures.text("identify_response")),
        )
        Clikgate.identifyUser(customerId = "user_42", identityToken = "sig.1760954400")
        eventually { env.api.calls("POST /v1/sdk/identify").isNotEmpty() }
        Clikgate.identifyUser(customerId = "user_77")
        eventually(8_000) { !env.storage.identifyPending && env.core().isIdleForTests() }
        assertNull(env.core().savedLink(program))
    }

    @Test
    fun linksPreparedAfterIdentifySkipThoseTheAnswerBrought() {
        env.configure()
        eventually { env.storage.installDone }
        ClikgateEngage.client.prepareLinks()
        signIn()
        settle(300)
        // config_response's programme came with the identify answer: nothing to create
        assertTrue(env.api.calls(prepare).isEmpty())
        env.api.on("POST /v1/sdk/identify", ok(Fixtures.text("identify_response")))
        Clikgate.identifyUser(customerId = "user_77", identityToken = "sig.1760954401")
        eventually { env.api.calls(prepare).size == 1 }
    }

    @Test
    fun trackingOffSavesNothing() {
        env.configure()
        eventually { env.storage.installDone }
        env.api.on("POST /v1/sdk/identify", ok(Fixtures.text("identify_response_referral_links")).setHeadersDelay(300, TimeUnit.MILLISECONDS))
        Clikgate.identifyUser(customerId = "user_42", identityToken = "sig.1760954400")
        eventually { env.api.calls("POST /v1/sdk/identify").isNotEmpty() }
        Clikgate.setTrackingEnabled(false)
        settle(800)
        assertNull(env.storage.savedLinksJson)
    }
}
