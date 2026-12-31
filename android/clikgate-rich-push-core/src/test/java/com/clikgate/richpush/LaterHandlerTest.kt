package com.clikgate.richpush

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.Looper
import androidx.test.core.app.ApplicationProvider
import com.clikgate.richpush.internal.Host
import com.clikgate.richpush.internal.Settings
import java.time.Duration
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.shadows.ShadowSystemClock

/** A tap that starts the app before the app has set its action handler reaches the handler once it is set. */
@RunWith(RobolectricTestRunner::class)
internal class LaterHandlerTest {
    private val context: Context = ApplicationProvider.getApplicationContext()
    private val got = ArrayList<String>()
    private val handler: (String, String, Map<String, String>) -> Boolean = { type, target, data ->
        got.add("$type $target ${data["plan"]}")
        true
    }

    @Before
    fun setUp() {
        // The app has a launcher screen the tap opens
        val pm = shadowOf(context.packageManager)
        val screen = ComponentName(context.packageName, "com.example.Main")
        pm.addActivityIfNotPresent(screen)
        pm.addIntentFilterForActivity(screen, IntentFilter(Intent.ACTION_MAIN).apply { addCategory(Intent.CATEGORY_LAUNCHER) })
        ClikgateRichPush.setOnAction(null)
    }

    @After
    fun tearDown() {
        ClikgateRichPush.setOnAction(null)
    }

    private fun idle() = shadowOf(Looper.getMainLooper()).idle()

    @Test
    fun aTapBeforeTheHandlerIsGivenToItWhenItIsSet() {
        assertTrue(Host.custom(context, "pay_now", mapOf("plan" to "gold")))
        // The tap opened the app
        assertEquals(Intent.ACTION_MAIN, shadowOf(ApplicationProvider.getApplicationContext<android.app.Application>()).nextStartedActivity?.action)
        idle()
        assertTrue(got.isEmpty())
        ClikgateRichPush.setOnAction(handler)
        idle()
        assertEquals(listOf("custom pay_now gold"), got)
        // Given once only
        ClikgateRichPush.setOnAction(handler)
        idle()
        assertEquals(1, got.size)
    }

    @Test
    fun anInAppMessageTapIsKeptToo() {
        assertTrue(Host.message(context, "iam_01JE0000000000000000000009", emptyMap()))
        ClikgateRichPush.setOnAction(handler)
        idle()
        assertEquals(listOf("message iam_01JE0000000000000000000009 null"), got)
    }

    @Test
    fun aTapIsKeptForAMinuteOnly() {
        assertTrue(Host.custom(context, "pay_now", mapOf("plan" to "gold")))
        ShadowSystemClock.advanceBy(Duration.ofSeconds(61))
        ClikgateRichPush.setOnAction(handler)
        idle()
        assertTrue(got.isEmpty())
    }

    @Test
    fun withAHandlerSetTheTapGoesStraightToIt() {
        ClikgateRichPush.setOnAction(handler)
        assertTrue(Host.custom(context, "pay_now", mapOf("plan" to "silver")))
        idle()
        assertEquals(listOf("custom pay_now silver"), got)
        assertEquals(handler, Settings.onAction)
    }
}
