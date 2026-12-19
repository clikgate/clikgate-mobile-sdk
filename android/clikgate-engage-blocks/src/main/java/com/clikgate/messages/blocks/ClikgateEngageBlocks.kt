package com.clikgate.messages.blocks

import com.clikgate.messages.internal.gate.Compatibility
import com.clikgate.messages.internal.layout.BlockAddOn
import com.clikgate.messages.internal.manifest.Updates
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.MessageThreads

/**
 * The Question and Reveal blocks of in-app messages: questions with choices, ratings and short answers, and rewards
 * that are revealed with a tap.
 *
 * They are an add-on to Clikgate Engage. Call [install] once, when the app starts (before or after Clikgate itself
 * starts). From then on the app says it can draw the two blocks each time it asks Clikgate for its messages, and
 * only then is it sent messages that hold one. An app that never calls it is never sent one, and nothing else about
 * its messages changes.
 */
public object ClikgateEngageBlocks {
    /**
     * Makes the app able to show messages with a Question or a Reveal block. Safe to call from any thread, and more
     * than once.
     *
     * Returns false, and changes nothing, when the Clikgate Engage in the app isn't the version this add-on was made
     * for: the two are released together and always have the same version.
     */
    @JvmStatic
    public fun install(): Boolean = try {
        if (BlockAddOn.version != BUILT_FOR) {
            false
        } else {
            if (BlockAddOn.installed == null) {
                BlockAddOn.installed = AddOn
                // Messages the app already holds were asked for without the blocks: ask once more, within the
                // manifest's hourly cap and its wait after failures
                if (MessagesRuntime.active) MessageThreads.onState { Updates.askAgain() }
            }
            true
        }
    } catch (_: Throwable) {
        // An older Clikgate Engage, which has no place for the blocks
        false
    }

    /** The Clikgate Engage this add-on was compiled with (its version is a constant, so it is this build's own). */
    private const val BUILT_FOR = Compatibility.ENGAGE
}
