package com.clikgate.messages.internal.gate

import com.clikgate.Clikgate
import com.clikgate.ClikgateError
import com.clikgate.ClikgateRequestContext
import com.clikgate.ClikgateResult

/**
 * Everything the message module asks of the core SDK. The core is used only through its public API, so the core
 * artifact is the same with or without this module. Replaced in tests.
 */
internal interface CoreAccess {
    /** `Clikgate.configure` has run. */
    val configured: Boolean

    /**
     * The core's cached `/v1/sdk/config` says in-app messages are on for this app's SDK key: the organisation has
     * published a message in the key's mode (Live or Test) and nothing has switched messages off. Read from
     * memory: no network call, no disk.
     */
    fun featureOn(): Boolean

    /**
     * What a `/v1/sdk/inapp/...` call needs (SDK key, installation id, API address), on the main thread; null when
     * the core says no call may be made (opted out, consent not given, the SDK key refused, the SDK blocked).
     */
    fun context(callback: (ClikgateRequestContext?) -> Unit)

    /** The server said messages are off: the core treats the feature as off until its next config. */
    fun reportOff()

    /**
     * The Clikgate link that brought the person to the app last, as the core remembers it (the click and the
     * link that `Clikgate.attributionMetadata()` names); null when there is none or the core may not say. Read
     * from memory: no network call. Any thread.
     */
    fun lastLink(): OpenedLink? = null
}

internal object RealCore : CoreAccess {
    /** The feature switch in `features` of `/v1/sdk/config`. Missing (an older server) counts as off. */
    const val FEATURE = "inapp_messages"

    override val configured: Boolean get() = Clikgate.isConfigured

    override fun featureOn(): Boolean = Clikgate.isFeatureEnabled(FEATURE)

    override fun context(callback: (ClikgateRequestContext?) -> Unit) {
        Clikgate.requestContext(false) { result ->
            callback((result as? ClikgateResult.Success)?.value)
        }
    }

    override fun reportOff() = Clikgate.reportServerError(ClikgateError.FEATURE_DISABLED, FEATURE)

    override fun lastLink(): OpenedLink? {
        val said = Clikgate.attributionMetadata()
        return OpenedLink(said["cg_click_id"] ?: return null, said["cg_link_id"] ?: return null)
    }
}
