package com.clikgate.messages.features

import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.internal.gate.Compatibility
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FakeCore
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts.button
import com.clikgate.messages.testkit.Layouts.container
import com.clikgate.messages.testkit.Layouts.heading
import com.clikgate.messages.testkit.Layouts.message
import com.clikgate.messages.testkit.Layouts.obj
import com.clikgate.messages.testkit.Layouts.text
import com.clikgate.messages.testkit.TestKeys
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * While nothing is published yet as far as the Clikgate SDK's cached settings know, the add-on makes one small check
 * per app launch, so that a first message shows at once instead of up to an hour later.
 */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class AsleepCheckTest : FeatureTest() {
    private val card = message(container("root", heading(), text(), button(), style = obj("padding" to 16, "spacing" to 8, "background" to "#FFFFFF")))

    /** The app opens with the Clikgate SDK's settings saying nothing is published yet. */
    private fun launch(keys: List<String> = TestKeys.PUBLIC, switchedOff: Boolean = false, front: Boolean = true) {
        core = FakeCore(feature = false, sdkKey = "cg_sdk_live_0123456789", apiBaseUrl = backend.url, sdkVersion = "android/" + Compatibility.SDK_MIN)
        MessagesRuntime.core = core
        animations(false)
        if (front) screen()
        if (switchedOff) ClikgateMessages.setEnabled(false)
        ClikgateMessages.setSigningKeys(keys)
        ClikgateMessages.attach(app)
        quiesce()
        settle(500)
        quiesce()
    }

    @org.junit.Before
    fun on() = launchCheck()

    private fun paths(): List<String> = backend.calls.map { it.first.substringBefore('?') }

    @Test
    fun anAsleepColdStartMakesExactlyOneCheck() {
        launch()
        await(what = "the check") { backend.versionCalls.get() == 1 }
        settle(1_000)
        assertEquals(listOf("/v1/sdk/inapp/version"), paths())
        assertFalse("nothing is published: still asleep", MessagesRuntime.active)
    }

    @Test
    fun anActiveAnswerWakesTheAddOnAtOnceAndFetchesTheManifest() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        launch()
        await(what = "the add-on awake") { MessagesRuntime.active }
        awaitMessage("the first message, without waiting for the SDK's settings")
        assertTrue(backend.manifestCalls.get() >= 1)
    }

    @Test
    fun anInactiveAnswerStaysAsleepWithNoMoreCallsUntilTheNextLaunch() {
        launch()
        await(what = "the check") { backend.versionCalls.get() == 1 }
        // Screens come and go, the app goes away and comes back: nothing more is asked
        screen()
        controller.pause().stop()
        idle()
        quiesce()
        controller.start().resume()
        controller.windowFocusChanged(true)
        settle(1_500)
        assertEquals("no call on a return to the front", 1, backend.calls.size)
        assertFalse(MessagesRuntime.active)
        // The next launch checks once again
        closeApp()
        launch()
        await(what = "the next launch's check") { backend.versionCalls.get() == 2 }
        settle(500)
        assertEquals(2, backend.calls.size)
    }

    @Test
    fun aFailedCheckStaysAsleep() {
        backend.versionStatus = 503
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        launch()
        await(what = "the check") { backend.versionCalls.get() == 1 }
        settle(1_500)
        assertFalse(MessagesRuntime.active)
        assertEquals("no retry before the next launch", 1, backend.calls.size)
    }

    @Test
    fun theAppsOwnSwitchMeansNoCheck() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        launch(switchedOff = true)
        settle(1_000)
        assertTrue(paths().isEmpty())
    }

    @Test
    fun noSigningKeyForTheModeMeansNoCheck() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        // A live SDK key and only the test signing key
        launch(keys = listOf(TestKeys.TEST.publicText))
        settle(1_000)
        assertTrue(paths().isEmpty())
        assertFalse(MessagesRuntime.active)
    }

    @Test
    fun noCheckWhileTheAppIsNotInFront() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        launch(front = false)
        settle(1_000)
        assertTrue(paths().isEmpty())
        // Its first screen comes: the launch's check
        screen()
        await(what = "the check with the app in front") { backend.versionCalls.get() == 1 }
    }

    @Test
    fun withTheSdksSwitchAlreadyOnNothingChanges() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        start()
        awaitMessage()
        // As before: the open's version check, then the manifest; no check of its own while asleep
        assertEquals("/v1/sdk/inapp/version", paths().first())
        assertEquals(1, backend.versionCalls.get())
    }

    @Test
    fun aSwitchTheAppTurnedOffInAnEarlierLaunchMeansNoCheckInTheNext() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        // The app switched in-app messages off once, in an earlier launch, and never says so again
        launch(switchedOff = true)
        settle(500)
        closeApp()
        launchCheck()
        launch()
        settle(1_500)
        assertTrue("an app that was promised no calls gets none: ${paths()}", paths().isEmpty())
        assertFalse(MessagesRuntime.active)
        // Switched on again, the next launch checks as ever
        ClikgateMessages.setEnabled(true)
        quiesce()
        closeApp()
        launchCheck()
        launch()
        await(what = "the check, now that the switch is on") { backend.versionCalls.get() >= 1 }
    }

    @Test
    fun whileTheAddOnRestsAfterSuspectedCrashesNoCheckIsMade() {
        backend.publish(entry(id(1), "inline_card", card, "home_top"))
        // What two launches that ended with a message being drawn leave on the phone: the add-on rests for a day
        val state = java.io.File(app.noBackupFilesDir, "clikgate_messages/state.json")
        state.parentFile!!.mkdirs()
        state.writeText(org.json.JSONObject().put("safe_until", MessagesRuntime.clock() + 60 * 60 * 1000L).toString())
        launch()
        settle(1_500)
        assertTrue("no call while the add-on rests: ${paths()}", paths().isEmpty())
        assertFalse(MessagesRuntime.active)
        // Once the day is over, a launch checks again
        closeApp()
        now += 25 * 60 * 60 * 1000L
        launchCheck()
        launch()
        await(what = "the check after the rest") { backend.versionCalls.get() >= 1 }
    }
}
