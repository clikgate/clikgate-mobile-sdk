package com.clikgate.messages.internal.runtime

import com.clikgate.messages.internal.gate.ActiveMode
import com.clikgate.messages.internal.gate.OffReason
import com.clikgate.messages.internal.gate.RealCore
import com.clikgate.messages.internal.manifest.Messages

/**
 * Where everything built on top of the safety layer and the renderer core is plugged in: the block components,
 * the design modes and the theme, the message source (manifest, audiences, schedules, limits, languages), the
 * action performer, the events, the formats' extras. Nothing here runs at startup: [install] is called the first
 * time the activation gate opens, on the state thread.
 */
internal object MessageFeatures {
    /** Once, when the module first wakes. Register components and fill the runtime's slots here. */
    fun install(runtime: MessagesRuntime) {
        // With the real core SDK (tests of the renderer core plug in their own pieces instead)
        if (runtime.core === RealCore || Messages.wireForTests) Messages.install(runtime)
    }

    /** Every time the gate opens: read stored state, start the manifest checks. State thread. */
    fun onActive(mode: ActiveMode) {
        Messages.active(mode)
    }

    /** Every time the gate closes: stop timers and calls. Messages on screen are already coming down. */
    fun onDormant(@Suppress("UNUSED_PARAMETER") reason: OffReason) {
        Messages.dormant()
    }

    /**
     * The organisation paused all messages or Clikgate stopped them ([paused] true), or that ended. While paused,
     * keep asking for the manifest at its usual pace and show nothing; messages on screen are already coming down.
     */
    fun onPaused(paused: Boolean) {
        Messages.paused(paused)
    }

    /** The phone was just paired with the dashboard: its first preview comes once it has been confirmed there. */
    fun onPaired() {
        Messages.paired()
    }

    /** The person unpaired this phone: a preview that is on screen leaves now. */
    fun onUnpaired() {
        Messages.unpaired()
    }

    /** The SDK key's mode (or the key) changed: stored manifests, limits and waiting events belong to the old one. */
    fun onModeChanged() {
        Messages.modeChanged()
    }
}
