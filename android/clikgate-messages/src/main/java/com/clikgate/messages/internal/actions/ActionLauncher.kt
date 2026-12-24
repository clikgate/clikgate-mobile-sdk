package com.clikgate.messages.internal.actions

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import android.os.SystemClock
import com.clikgate.ClikgateCallback
import com.clikgate.ClikgateResult
import com.clikgate.engage.ClikgateEngage
import com.clikgate.engage.ReferralLink
import com.clikgate.messages.internal.gate.CoreBridge
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.manifest.Languages
import com.clikgate.messages.internal.runtime.ActionPerformer
import com.clikgate.messages.internal.runtime.ActionSource
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.MsgLog
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import java.lang.ref.WeakReference

/** What the rest of the module needs to know about a tap, and the app's own handlers. */
internal interface TapListener {
    /** A checked action was tapped (for the tap event and the limits). Main thread. */
    fun tapped(action: SafeAction, source: ActionSource)

    /** "Show another in-app message". Main thread. */
    fun followOn(messageId: String, source: ActionSource)

    /** What the placeholders in the addresses and custom values of the message [ref] are filled with. */
    fun values(ref: MessageRef): Map<String, String>

    /** The handler the app registered for a custom action, if any. */
    fun custom(key: String): ((Map<String, String>) -> Unit)?

    /** True when this app version opens the page at [path] (a path with its query). */
    fun knowsPath(path: String): Boolean

    /**
     * True while the message [ref] may be on screen by the clock: inside the time it was signed for and its
     * schedule, and, for a preview, on a phone that is still a preview phone. Main thread.
     */
    fun live(ref: MessageRef): Boolean = true

    /** A message was found on screen after its time: whatever is on screen is looked at again. Main thread. */
    fun ended() {}
}

/**
 * Does what a button or a tap on a message says. It only ever gets a [SafeAction] (the safety check passed when
 * the manifest was read, and again when the message was laid out), and fills the placeholders through
 * [SafeAction.resolved], which checks the address again.
 *
 * - **A page of the app, by path:** handed to the listener the app gave `Clikgate.onDeepLink`, as if a Clikgate
 *   link had been tapped. The button's fallback opens instead when the app set no listener, or when it registered
 *   its paths and this one matches none of them (this app version doesn't know the page). A page that the message
 *   names by an `https` address is opened the same way, by the path of that address: the address itself is never
 *   opened, resolved or asked about.
 * - **A link on the app's own scheme:** an intent limited to the app's own package, so no other app can open it.
 * - **A Clikgate link:** its app page, else its web page. The tap is the message's, not a link click.
 * - **A web page:** `https` only, in a browser tab inside the app or in the browser. When the phone's browser
 *   can't be reached by its browser entry, the page goes out as an ordinary web link.
 * - **Another message, the referral invite, a custom action the app registered.** The app's handler runs in a
 *   task of its own just after the tap: what it does and what it throws are the app's, never the message's.
 *
 * A tap that opens nothing (nor its fallback) is reported as `action_failed`. A button of a pop-up closes it; an
 * inline message stays. A tap on a message whose time is over (its signed end, its schedule's end, the end of a
 * preview or of the phone's pairing) does nothing but take it off the screen.
 */
internal class ActionLauncher(private val listener: TapListener) : ActionPerformer {
    override fun perform(action: SafeAction, source: ActionSource): Boolean {
        val overlay = source.session.ref.placeKey == null
        // Tapped through another app's window drawn over the message: only closing it is done
        if (action.kind != SafeAction.Kind.CLOSE && SystemClock.uptimeMillis() - Guard.coveredAt < 1_000L) return false
        if (!listener.live(source.session.ref)) {
            // Its time ran out while it was on screen: the tap opens nothing and counts for nothing, a pop-up
            // closes, and what is in the places is asked about again
            MsgLog.d("tap: the message's time is over")
            listener.ended()
            return overlay
        }
        listener.tapped(action, source)
        if (action.kind == SafeAction.Kind.MESSAGE) {
            listener.followOn(action.target ?: return overlay, source)
            return overlay
        }
        if (!open(action, source.context, source.session.ref)) Safety.note(source.session.ref, SkipReason.ACTION_FAILED)
        return overlay
    }

    /** True when [action] or its fallback opened (or was handed on to whatever opens it). */
    private fun open(action: SafeAction, context: Context, ref: MessageRef): Boolean {
        val values = listener.values(ref)
        val opened = when (action.kind) {
            SafeAction.Kind.APP_PATH -> action.resolved(values)?.let { listener.knowsPath(it) && CoreBridge.deliver(it, HashMap<String, Any?>(given(action, values))) } == true
            SafeAction.Kind.APP_LINK -> action.resolved(values)?.let { start(context, view(it).setPackage(context.packageName)) } == true
            SafeAction.Kind.WEB -> action.resolved(values)?.let { browse(context, it, action.inApp) } == true
            SafeAction.Kind.REFERRAL_INVITE -> invite(context, action.target, ref)
            SafeAction.Kind.CUSTOM -> custom(action, values, ref)
            else -> true
        }
        if (opened) return true
        val fallback = action.fallback
        MsgLog.d("tap: couldn't open ${action.kind.wire}" + if (fallback != null) ", opening the fallback" else "")
        return fallback != null && open(fallback, context, ref)
    }

    /**
     * The app's handler, in a task of its own right after the tap: the time it takes and anything it throws are
     * the app's (reported as `action_failed`, the error's kind in the debug log), and never end the message.
     */
    private fun custom(action: SafeAction, values: Map<String, String>, ref: MessageRef): Boolean {
        val handler = listener.custom(action.target ?: "") ?: return false
        val given = given(action, values)
        MessageThreads.postMain({
            Guard.mainDo(GuardSite.ACTION, null) {
                try {
                    lastCustom = Triple(action.target ?: "", ref, SystemClock.uptimeMillis())
                    handler(given)
                } catch (t: Throwable) {
                    MsgLog.d("tap: custom action threw (${t.javaClass.simpleName})")
                    Safety.note(ref, SkipReason.ACTION_FAILED)
                }
            }
        })
        return true
    }

    /**
     * What [action] hands the app (a Clikgate link's data, a custom action's values), with its placeholders filled
     * in as the message's texts were: the checked value, else the signed fallback. Plain, as the app reads it.
     */
    private fun given(action: SafeAction, values: Map<String, String>): Map<String, String> =
        action.data.mapValues { Languages.fill(it.value, values, null) }

    private fun view(url: String): Intent = Intent(Intent.ACTION_VIEW, Uri.parse(url))

    /**
     * A web page in a browser, whichever app the address belongs to: a tab inside the app (Custom Tabs) or the
     * browser itself, through the phone's browser entry. Some phones' browsers have no such entry: then the page
     * goes out as an ordinary web link.
     */
    private fun browse(context: Context, url: String, inApp: Boolean): Boolean =
        start(context, web(url, inApp, true)) || start(context, web(url, inApp, false))

    private fun web(url: String, inApp: Boolean, browserEntry: Boolean): Intent {
        val i = view(url).addCategory(Intent.CATEGORY_BROWSABLE)
        // The selector finds the browser by its browser entry; the page goes to the activity it finds. (Not
        // makeMainSelectorActivity: that is an intent to start, with a selector of its own, not a selector)
        if (browserEntry) i.selector = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_APP_BROWSER)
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

    /**
     * The referral share sheet with the person's own link in [program], or in the app's default programme when the
     * button names none (needs them identified with `Clikgate.identifyUser`). No link, or no share sheet, is
     * reported as `action_failed`.
     */
    private fun invite(context: Context, program: String?, ref: MessageRef): Boolean {
        val app = context.applicationContext
        val screen = WeakReference(context)
        // The core answers on a thread of its own choosing: the share sheet opens on the main thread, guarded
        val done = ClikgateCallback<ReferralLink> { result ->
            MessageThreads.onMain {
                Guard.mainDo(GuardSite.CALLBACK, null) {
                    val link = (result as? ClikgateResult.Success)?.value
                    val target = screen.get()?.takeIf { it !is Activity || !it.isFinishing } ?: app
                    val shared = link != null && try {
                        ClikgateEngage.share.referralLink(target, link)
                    } catch (_: Throwable) {
                        false
                    }
                    if (!shared) {
                        MsgLog.d(if (link == null) "tap: no referral link to share" else "tap: the share sheet didn't open")
                        Safety.note(ref, SkipReason.ACTION_FAILED)
                    }
                }
            }
        }
        return try {
            if (program == null) ClikgateEngage.referrals.createLink(callback = done) else ClikgateEngage.referrals.myLink(program, done)
            true
        } catch (_: Throwable) {
            false
        }
    }

    companion object {
        private const val CUSTOM_TABS_SESSION = "android.support.customtabs.extra.SESSION"

        /** The custom action that ran last, the message its button was in, and when. Main thread. */
        private var lastCustom: Triple<String, MessageRef, Long>? = null

        /** How long after a custom action ran its handler may still be said to have failed. */
        private const val LATE_FAILURE_MS = 30_000L

        /**
         * The handler of the custom action [key] failed after it was called (a host in another framework runs it
         * in its own time and hears of the failure later): the tap is reported as failed, for the message whose
         * button ran that action last. Main thread.
         */
        fun failed(key: String) {
            val last = lastCustom ?: return
            if (last.first != key || SystemClock.uptimeMillis() - last.third > LATE_FAILURE_MS) return
            lastCustom = null
            MsgLog.d("tap: custom action failed afterwards")
            Safety.note(last.second, SkipReason.ACTION_FAILED)
        }

        /** Tests only. */
        fun resetForTests() {
            lastCustom = null
        }
    }
}

/**
 * The app's registered paths as patterns, matched as the server matches them: a path's segments equal a
 * pattern's, where `:name` and `{name}` stand for any one segment, and a last `*` for the rest (none included).
 */
internal object AppPaths {
    fun known(path: String, patterns: Collection<String>): Boolean {
        val parts = path.substringBefore('?').trim('/').split('/')
        for (pattern in patterns) {
            val p = pattern.substringBefore('?').trim('/').split('/')
            if (p == parts) return true
            if (p.isNotEmpty() && p.last() == "*" && parts.size >= p.size - 1 && parts.subList(0, p.size - 1) == p.subList(0, p.size - 1)) return true
            if (p.size == parts.size && p.indices.all { i -> p[i] == parts[i] || p[i].startsWith(":") || (p[i].startsWith("{") && p[i].endsWith("}")) }) return true
        }
        return false
    }
}
