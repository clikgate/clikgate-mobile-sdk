package com.clikgate.messages.internal.actions

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import com.clikgate.ClikgateResult
import com.clikgate.engage.ClikgateEngage
import com.clikgate.messages.internal.gate.CoreBridge
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.manifest.Languages
import com.clikgate.messages.internal.runtime.ActionPerformer
import com.clikgate.messages.internal.runtime.ActionSource
import com.clikgate.messages.internal.safety.MsgLog

/** What the rest of the module needs to know about a tap, and the app's own handlers. */
internal interface TapListener {
    /** A checked action was tapped (for the tap event and the limits). Main thread. */
    fun tapped(action: SafeAction, source: ActionSource)

    /** "Show another in-app message". Main thread. */
    fun followOn(messageId: String, source: ActionSource)

    /** The runtime values for placeholders in addresses and custom values. */
    fun values(): Map<String, String>

    /** The handler the app registered for a custom action, if any. */
    fun custom(key: String): ((Map<String, String>) -> Unit)?
}

/**
 * Does what a button or a tap on a message says. It only ever gets a [SafeAction] (the safety check passed when
 * the manifest was read, and again when the message was laid out), and fills the placeholders through
 * [SafeAction.resolved], which checks the address again.
 *
 * - **A page of the app, by path:** handed to the listener the app gave `Clikgate.onDeepLink`, as if a Clikgate
 *   link had been tapped. If the core can't be reached, the button's fallback opens.
 * - **A link the app itself handles** (its scheme or the organisation's link domain): an intent limited to the
 *   app's own package, so no other app can open it.
 * - **A Clikgate link:** its app page, else its web page. The tap is the message's, not a link click.
 * - **A web page:** `https` only, in a browser tab inside the app or in the browser, never in another app.
 * - **Another message, the referral invite, a custom action the app registered.**
 *
 * A button of a pop-up closes it; an inline message stays.
 */
internal class ActionLauncher(private val listener: TapListener) : ActionPerformer {
    override fun perform(action: SafeAction, source: ActionSource): Boolean {
        listener.tapped(action, source)
        val overlay = source.session.ref.placeKey == null
        if (action.kind == SafeAction.Kind.MESSAGE) {
            listener.followOn(action.target ?: return overlay, source)
            return overlay
        }
        open(action, source.context)
        return overlay
    }

    private fun open(action: SafeAction, context: Context) {
        val values = listener.values()
        val opened = when (action.kind) {
            SafeAction.Kind.APP_PATH -> action.resolved(values)?.let { CoreBridge.deliver(it, HashMap<String, Any?>(action.data)) } == true
            SafeAction.Kind.APP_LINK -> action.resolved(values)?.let { start(context, view(it).setPackage(context.packageName)) } == true
            SafeAction.Kind.WEB -> action.resolved(values)?.let { start(context, web(it, action.inApp)) } == true
            SafeAction.Kind.REFERRAL_INVITE -> invite(context, action.target)
            SafeAction.Kind.CUSTOM -> {
                val handler = listener.custom(action.target ?: "")
                if (handler != null) handler(action.data.mapValues { Languages.fill(it.value, values, null) })
                handler != null
            }
            else -> true
        }
        if (!opened) {
            val fallback = action.fallback
            MsgLog.d("tap: couldn't open ${action.kind.wire}" + if (fallback != null) ", opening the fallback" else "")
            if (fallback != null) open(fallback, context)
        }
    }

    private fun view(url: String): Intent = Intent(Intent.ACTION_VIEW, Uri.parse(url))

    /** A browser, whichever app the address belongs to: a tab inside the app (Custom Tabs) or the browser itself. */
    private fun web(url: String, inApp: Boolean): Intent {
        val i = view(url).addCategory(Intent.CATEGORY_BROWSABLE)
        i.selector = Intent.makeMainSelectorActivity(Intent.ACTION_MAIN, Intent.CATEGORY_APP_BROWSER)
        if (inApp) {
            // The Custom Tabs request, without the library: a session extra (none) asks the browser for a tab
            val extras = Bundle()
            extras.putBinder(CUSTOM_TABS_SESSION, null)
            i.putExtras(extras)
        }
        return i
    }

    private fun start(context: Context, intent: Intent): Boolean = try {
        if (context !is Activity) intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        context.startActivity(intent)
        true
    } catch (_: Throwable) {
        false
    }

    /** The referral share sheet with the person's own link (needs them identified with `Clikgate.identifyUser`). */
    private fun invite(context: Context, program: String?): Boolean {
        if (program == null) return false
        val app = context.applicationContext
        ClikgateEngage.referrals.myLink(program) { result ->
            val link = (result as? ClikgateResult.Success)?.value
            if (link == null) MsgLog.d("tap: no referral link to share") else try {
                ClikgateEngage.share.referralLink(context.takeIf { it is Activity && !it.isFinishing } ?: app, link)
            } catch (_: Throwable) {
            }
        }
        return true
    }

    private companion object {
        const val CUSTOM_TABS_SESSION = "android.support.customtabs.extra.SESSION"
    }
}
