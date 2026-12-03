package com.clikgate.messages.features

import android.view.View
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.material3.Text
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.ClikgatePlaceView
import com.clikgate.messages.compose.ClikgateMaterialTheme
import com.clikgate.messages.compose.ClikgatePlace
import com.clikgate.messages.compose.ClikgateScreen
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.view.MessageSurfaceView
import com.clikgate.messages.testkit.Backend.Companion.entry
import com.clikgate.messages.testkit.Backend.Companion.id
import com.clikgate.messages.testkit.FakeCore
import com.clikgate.messages.testkit.FeatureTest
import com.clikgate.messages.testkit.Layouts
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** The Compose layer hosts the same guarded views: a place that takes no space while empty, screens, the theme. */
@RunWith(RobolectricTestRunner::class)
@Config(qualifiers = "w360dp-h800dp-xhdpi")
internal class ComposeTest : FeatureTest() {
    private fun places(v: View): List<ClikgatePlaceView> = when (v) {
        is ClikgatePlaceView -> listOf(v)
        is ViewGroup -> (0 until v.childCount).flatMap { places(v.getChildAt(it)) }
        else -> emptyList()
    }

    @Test
    fun aComposePlaceShowsTheMessageWithTheSameViewsAndTheThemeAndScreenReachTheModule() {
        backend.publish(entry(id(1), "inline_card", Layouts.card("match_app"), "home_top"))
        core = FakeCore(feature = true, apiBaseUrl = backend.url)
        MessagesRuntime.core = core
        animations(false)
        val controller = Robolectric.buildActivity(ComponentActivity::class.java)
        val activity = controller.get()
        activity.setContent {
            MaterialTheme(colorScheme = lightColorScheme(primary = Color(0xFF0B5FFF))) {
                ClikgateMaterialTheme(cornerRadius = 16f)
                ClikgateScreen("home")
                Column {
                    Text("Above")
                    ClikgatePlace("home_top", Modifier.fillMaxWidth())
                }
            }
        }
        controller.setup()
        ClikgateMessages.setSigningKeys(com.clikgate.messages.testkit.TestKeys.PUBLIC)
        ClikgateMessages.attach(app)
        await(what = "the module to wake") { MessagesRuntime.active }
        val content = activity.findViewById<ViewGroup>(android.R.id.content)
        await(15_000, "the message in the Compose place") { places(content).firstOrNull()?.childCount == 1 }
        val place = places(content).single()
        assertEquals("home_top", place.placeKey)
        assertTrue(place.getChildAt(0) is MessageSurfaceView)
        assertEquals("home", Messages.screen)
        assertEquals(0xFF0B5FFF.toInt(), Messages.themeSetup!!.colors["primary"])
        controller.pause().stop().destroy()
    }
}
