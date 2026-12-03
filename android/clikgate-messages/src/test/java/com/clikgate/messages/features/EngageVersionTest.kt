package com.clikgate.messages.features

import android.view.View
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.internal.gate.Compatibility
import com.clikgate.messages.internal.gate.OffReason
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FakeCore
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts
import com.clikgate.messages.testkit.TestKeys
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowLog

/**
 * The add-on in an app whose Clikgate SDK it doesn't work with: it doesn't start, the app goes on as if the add-on
 * weren't there, and the developer is told what to update, in the log and through "Check my setup".
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class EngageVersionTest : FeatureTest() {
    /** An app with the add-on and a Clikgate SDK of [version]; a message is published for it. */
    private fun appWith(version: String) {
        backend.publish(entry(id(1), "inline_card", Layouts.card(), "home_top"))
        core = FakeCore(feature = true, apiBaseUrl = backend.url, sdkVersion = "android/$version")
        MessagesRuntime.core = core
        animations(false)
        screen()
        ClikgateMessages.setSigningKeys(TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
    }

    private fun warnings(): List<String> = ShadowLog.getLogsForTag("ClikgateMessages").filter { it.type >= android.util.Log.WARN }.map { it.msg }

    @Test
    fun withAClikgateSdkTooOldTheAddOnStaysOffTellsClikgateOnceAndAsksForNothing() {
        appWith("1.9.0")
        await(what = "the versions to reach Clikgate") { backend.reports.isNotEmpty() }
        settle(600)
        // What Clikgate is told, and nothing else: the dashboard's "Check my setup" then says what to update
        val told = backend.reports.single()
        assertEquals(setOf("engage_version", "clikgate_sdk_version", "requires_clikgate_sdk"), told.keys().asSequence().toSet())
        assertEquals(Compatibility.ENGAGE, told.getString("engage_version"))
        assertEquals("1.9.0", told.getString("clikgate_sdk_version"))
        assertEquals(Compatibility.SDK_MIN, told.getString("requires_clikgate_sdk"))
        // The add-on itself did not start: no manifest, no image, no event, nothing in the place
        assertFalse(MessagesRuntime.active)
        assertEquals(OffReason.SDK_VERSION, MessagesRuntime.gate.offReason)
        assertEquals(0, backend.manifestCalls.get())
        assertEquals(listOf("/v1/sdk/inapp/report"), backend.calls.map { it.first })
        assertEquals(View.GONE, place.visibility)
        assertEquals(1, warnings().size)
        assertTrue(warnings()[0], warnings()[0].startsWith("Clikgate Engage ${Compatibility.ENGAGE} needs Clikgate SDK ${Compatibility.SDK_MIN} or later"))
        // The app goes on using the module's calls: none of them throws, none of them does anything
        ClikgateMessages.setScreen("home")
        ClikgateMessages.setEnabled(true)
        var steps: Map<String, Boolean>? = null
        ClikgateMessages.checkSetup { list -> steps = list.associate { it.name to it.passed } }
        await(what = "the setup steps") { steps != null }
        assertEquals(mapOf("sdk_version" to false, "activated" to false), steps)
        controller.pause().resume()
        settle(600)
        assertEquals(1, backend.calls.size)
        assertEquals(1, warnings().size)
    }

    @Test
    fun withAClikgateSdkOfALaterLineTheAddOnStaysOffAndMakesNoCallAtAll() {
        appWith(Compatibility.SDK_BELOW)
        await(what = "the refusal") { MessagesRuntime.gate.offReason == OffReason.SDK_VERSION }
        settle(600)
        assertFalse(MessagesRuntime.active)
        assertTrue("nothing is sent: ${backend.calls.map { it.first }}", backend.calls.isEmpty())
        assertEquals(View.GONE, place.visibility)
        assertEquals(1, warnings().size)
        assertTrue(warnings()[0], warnings()[0].contains("Update Clikgate Engage"))
    }
}
