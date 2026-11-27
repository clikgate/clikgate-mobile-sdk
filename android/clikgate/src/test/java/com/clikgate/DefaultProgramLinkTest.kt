package com.clikgate

import com.clikgate.FakeApi.Companion.error
import com.clikgate.FakeApi.Companion.ok
import com.clikgate.engage.ClikgateEngage
import com.clikgate.engage.CoreContextSource
import com.clikgate.engage.EngageErrors
import com.clikgate.engage.ReferralLink
import okhttp3.mockwebserver.MockResponse
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner

/** `referrals.createLink()` without a program ID: the default programme, its own saved link, and its errors. */
@RunWith(RobolectricTestRunner::class)
class DefaultProgramLinkTest {
    private lateinit var env: TestEnv
    private val program = "rpg_01JAB3C4D5E6F7G8H9JKMNPQRS"
    private val link = "POST /v1/sdk/referrals/link"

    @Before fun setUp() {
        env = TestEnv()
        env.api.on(link, ok(Fixtures.text("referral_link_response")))
        // No programme links prepared after identifyUser(): only the calls of each case
        val config = Fixtures.json("config_response").apply { remove("referral_programs") }
        env.api.on("GET /v1/sdk/config", ok(config.toString()))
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

    private fun signedIn() {
        env.configure()
        Clikgate.identifyUser(customerId = "user_42", identityToken = "sig.1760954400")
        eventually { env.storage.customerUserId == "user_42" && env.storage.installDone }
    }

    private fun createLink(programId: String? = null) =
        await<ReferralLink> { ClikgateEngage.referrals.createLink(programId, callback = it) }

    @Test
    fun withoutAProgramIdTheBodyHasNoProgramIdAndTheLinkIsSavedUnderItsOwnKey() {
        signedIn()
        val l = createLink().getOrThrow()
        assertEquals("ADA42X", l.code)
        assertEquals(program, l.programId)
        val body = env.api.body(env.api.calls(link).last())
        assertFalse(body.has("program_id"))
        assertEquals(Fixtures.json("referral_link_request_default").toString(), body.toString())
        assertNotNull(env.core().savedLink(com.clikgate.internal.DEFAULT_LINK_KEY))
        assertNull("never mixed with the programme named by ID", env.core().savedLink(program))
    }

    @Test
    fun theDefaultSavedLinkAnswersOnlyTheDefaultCase() {
        signedIn()
        createLink().getOrThrow()
        val before = env.api.calls(link).size
        env.api.on(link, MockResponse().setResponseCode(503))
        env.api.on("GET /v1/sdk/referrals/me/link", MockResponse().setResponseCode(503))
        // Saved: answered at once, refreshed in the background by reading the default programme's link
        assertEquals("ADA42X", createLink().getOrThrow().code)
        eventually { env.api.calls("GET /v1/sdk/referrals/me/link").isNotEmpty() }
        assertNull(env.api.calls("GET /v1/sdk/referrals/me/link").single().requestUrl!!.queryParameter("program_id"))
        // A programme named by ID has nothing saved: the API answers (here, an outage)
        assertEquals(ClikgateError.SERVER_ERROR, createLink(program).errorOrNull()!!.code)
        assertEquals(before + 1, env.api.calls(link).size)
        assertEquals(program, env.api.body(env.api.calls(link).last()).optString("program_id"))
    }

    @Test
    fun anExplicitProgramStillSendsItsId() {
        signedIn()
        createLink(program).getOrThrow()
        assertEquals(program, env.api.body(env.api.calls(link).last()).getString("program_id"))
        assertNotNull(env.core().savedLink(program))
        assertNull(env.core().savedLink(com.clikgate.internal.DEFAULT_LINK_KEY))
    }

    @Test
    fun noDestinationIsTyped() {
        signedIn()
        env.api.on(link, error(409, Fixtures.text("error_no_destination")))
        val err = createLink().errorOrNull()!!
        assertEquals(EngageErrors.NO_DESTINATION, err.code)
        assertEquals(409, err.status)
        assertEquals("Add your website or app to start sharing referral links.", err.message)
    }

    @Test
    fun planFeatureUnavailableNamesTheFeature() {
        signedIn()
        env.api.on(link, error(403, Fixtures.text("error_plan_feature_unavailable")))
        val err = createLink().errorOrNull()!!
        assertEquals(EngageErrors.PLAN_FEATURE_UNAVAILABLE, err.code)
        assertEquals(403, err.status)
        assertEquals("referrals", err.feature)
        // Not a switched-off feature: referrals stay on for the app
        assertTrue(Clikgate.isFeatureEnabled("referrals"))
    }

    @Test
    fun aBlankProgramIdIsStillRefused() {
        signedIn()
        assertEquals(ClikgateError.INVALID_ARGUMENT, createLink(" ").errorOrNull()!!.code)
    }
}
