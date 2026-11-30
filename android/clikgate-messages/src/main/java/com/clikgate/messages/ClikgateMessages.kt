package com.clikgate.messages

import android.content.Context
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite

/**
 * In-app messages: messages your team creates in the Clikgate dashboard and your app shows with its own views,
 * in named places ([ClikgatePlaceView]) and over the screen.
 *
 * Until your organisation publishes its first message, this does nothing at all: no network call, no download,
 * no drawing. Nothing it does can crash or freeze your app: a message that can't be shown safely isn't shown.
 */
public object ClikgateMessages {

    /**
     * Lets in-app messages appear in this app. Call it once from `Application.onCreate`, after
     * `Clikgate.configure`. It only starts following your app's screens; it returns at once.
     */
    @JvmStatic
    public fun attach(context: Context) {
        Guard.run(GuardSite.CALLBACK, null, Unit) { MessagesRuntime.attach(context) }
    }

    /**
     * Your own off switch. `false` takes down any message on screen at once and stops the module completely (no
     * calls, no downloads, no drawing) until you pass `true` again; it is remembered across launches. Safe to
     * call from any thread, before or after [attach].
     */
    @JvmStatic
    public fun setEnabled(enabled: Boolean) {
        Guard.run(GuardSite.CALLBACK, null, Unit) { MessagesRuntime.gate.setEnabled(enabled) }
    }

    /** False after `setEnabled(false)`. */
    @JvmStatic
    public val isEnabled: Boolean
        get() = MessagesRuntime.gate.enabledInCode
}
