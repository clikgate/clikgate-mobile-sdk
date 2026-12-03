package com.clikgate.messages.compose

import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.luminance
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.viewinterop.AndroidView
import com.clikgate.messages.ClikgateMessageTheme
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.ClikgatePlaceView

/*
 * The Compose way into in-app messages, for apps that already use Jetpack Compose. The SDK is compiled against
 * Compose but never adds it to an app. These composables only host the SDK's guarded views and read your theme:
 * messages are drawn, measured and protected by the same code as in a View-based app.
 */

/**
 * A named place where your team can show an inline banner, card or carousel (see [ClikgatePlaceView]). It takes
 * no space while it has no message. Give it the width the message should have and leave its height to it.
 *
 * ```kotlin
 * ClikgatePlace("home_top", Modifier.fillMaxWidth())
 * ```
 */
@Composable
public fun ClikgatePlace(placeKey: String, modifier: Modifier = Modifier) {
    AndroidView(factory = { context -> ClikgatePlaceView(context) }, modifier = modifier, update = { view -> view.placeKey = placeKey })
}

/** Reports the screen the person is on while this is composed (see [ClikgateMessages.setScreen]). */
@Composable
public fun ClikgateScreen(name: String) {
    DisposableEffect(name) {
        ClikgateMessages.setScreen(name)
        onDispose { }
    }
}

/**
 * Gives "Match my app" messages the colours of your Material 3 theme: call it inside your `MaterialTheme`, in light
 * and in dark. Primary, secondary, surface, text (on surface), accent (tertiary), on primary and muted (outline).
 */
@Composable
public fun ClikgateMaterialTheme(cornerRadius: Float = 12f, font: Int = 0, fontName: String? = null) {
    val c = MaterialTheme.colorScheme
    val colors = mapOf(
        ClikgateMessageTheme.PRIMARY to c.primary.toArgb(),
        ClikgateMessageTheme.SECONDARY to c.secondary.toArgb(),
        ClikgateMessageTheme.SURFACE to c.surface.toArgb(),
        ClikgateMessageTheme.TEXT to c.onSurface.toArgb(),
        ClikgateMessageTheme.ACCENT to c.tertiary.toArgb(),
        ClikgateMessageTheme.ON_PRIMARY to c.onPrimary.toArgb(),
        ClikgateMessageTheme.MUTED to c.outline.toArgb(),
    )
    val dark = c.surface.luminance() < 0.5f
    DisposableEffect(colors, dark, cornerRadius, font, fontName) {
        if (dark) MaterialColors.dark = colors else MaterialColors.light = colors
        ClikgateMessages.setTheme(
            ClikgateMessageTheme(MaterialColors.light ?: colors, MaterialColors.dark ?: emptyMap(), cornerRadius, ClikgateMessageTheme.SYSTEM, font, emptyMap(), fontName),
        )
        onDispose { }
    }
}

/** The light and dark colours read so far, so that both reach the theme. */
private object MaterialColors {
    @Volatile var light: Map<String, Int>? = null
    @Volatile var dark: Map<String, Int>? = null
}
