package com.clikgate.messages

import android.app.Activity
import com.clikgate.ClikgateInternalApi
import com.clikgate.messages.internal.actions.ActionLauncher
import com.clikgate.messages.internal.gate.Compatibility
import com.clikgate.messages.internal.gate.Pairing
import com.clikgate.messages.internal.gate.PairingConfirm
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.SkipReason

/** Told the height a place needs, in pixels, and whether the place is on its way there (true) or there (false). */
@ClikgateInternalApi
public fun interface ClikgatePlaceHeightListener {
    public fun onHeight(heightPx: Int, moving: Boolean)
}

/**
 * For Clikgate's own packages that put in-app messages into an app made with another framework (React Native,
 * Flutter): what such a host needs beyond the calls an app makes. Apps don't use these; they may change without
 * notice. None of them throws.
 *
 * An app made with such a framework is one window: its screens come and go inside it, and the host has an overlay
 * host of its own that it puts on the screen or takes off. So the host says what a window would otherwise say:
 * whether pop-up messages may come up at all ([setPopUpsAllowed]) and which screen a place sits on ([setScreen]).
 */
@ClikgateInternalApi
public object ClikgateMessagesHost {
    /** This add-on's version (`1.0.0`). */
    @JvmStatic
    public val version: String get() = Compatibility.ENGAGE

    /** The oldest Clikgate SDK for Android this add-on works with. */
    @JvmStatic
    public val requiresSdk: String get() = Compatibility.SDK_MIN

    /**
     * Why in-app messages are off right now, in one word: `not_published` (nothing published yet, or paused for
     * the organisation), `no_signing_keys`, `disabled_in_code`, `not_configured`, `core_says_no`, `sdk_version`,
     * `safe_mode`, `breaker`, `unknown` (not looked at yet). Null while they are on.
     */
    @JvmStatic
    public fun offReason(): String? = if (MessagesRuntime.active) null else MessagesRuntime.gate.offReason.name.lowercase()

    /**
     * The line the add-on wrote to the log when it didn't start because the Clikgate SDK in the app isn't a
     * version it works with; null when that didn't happen.
     */
    @JvmStatic
    public fun refusal(): String? = MessagesRuntime.gate.refusal

    /**
     * Says which package wraps the add-on: [name] as the Clikgate SDK's own wrapper is called (`react-native`,
     * `flutter`), that package's [version], and [requiresSdk], the oldest version of the framework's Clikgate SDK
     * package it works with. Clikgate is then told them beside the add-on's own versions (the packages the app's
     * developer installs and updates), and a phone preview says which framework drew the message. Call it before
     * [ClikgateMessages.setSigningKeys]. False when a value isn't what it should be (then nothing changes).
     */
    @JvmStatic
    public fun setWrapper(name: String, version: String, requiresSdk: String): Boolean =
        Guard.run(GuardSite.CALLBACK, null, false) { Compatibility.wrap(name, version, requiresSdk) }

    /**
     * Starts the add-on in an app whose screen is already in front (a host that starts it from its own code,
     * after the app's first screen came up): [ClikgateMessages.attach], and [activity] counts as started and in
     * front from now on, so pop-up messages can open over it. Any thread.
     */
    @JvmStatic
    public fun attach(activity: Activity) {
        Guard.run(GuardSite.CALLBACK, null, Unit) {
            ClikgateMessages.attach(activity)
            MessagesRuntime.arrived(activity)
        }
    }

    /**
     * Whether pop-up messages (bottom sheets, dialogs, full-screen messages) may come up over the app. A host in
     * another framework says no when it starts and yes while its own overlay host is on the screen. While it is
     * no, nothing is presented over the app: a pop-up that is up leaves (the person didn't close it), and the
     * moment that would have brought one up is asked about again when it is yes. "Check my setup" then says the
     * overlay host is missing. In an app that never calls this, pop-ups are let through. Any thread.
     */
    @JvmStatic
    public fun setPopUpsAllowed(allowed: Boolean) {
        Guard.run(GuardSite.CALLBACK, null, Unit) { Messages.popUps(allowed) }
    }

    /** What [setPopUpsAllowed] was last told; true when it never was. */
    @JvmStatic
    public val popUpsAllowed: Boolean get() = MessagesRuntime.popUps

    /**
     * Says which of the app's screens [place] sits on: [screen], a name as [ClikgateMessages.setScreen] takes it.
     * For a host whose screens share one window, where a screen under another is still attached and shown: while
     * the app is on another screen than the place's, what the place shows counts no view, and the dashboard lists
     * the place under its own screen. Null: the place is on whichever screen is in front, as in an app with a
     * window for each screen. Any thread.
     */
    @JvmStatic
    public fun setScreen(place: ClikgatePlaceView, screen: String?) {
        val name = screen?.trim()?.takeIf { it.isNotEmpty() && it.length <= 100 }
        MessageThreads.onMain { Guard.mainDo(GuardSite.CALLBACK, null) { place.host.screen = name } }
    }

    /**
     * The host's own code around [place] failed: what the place shows is taken down and reported as not shown,
     * once, for [reason] (one of the shared reasons, `render_failed` for anything else), as any failure of a
     * message is. Any thread.
     */
    @JvmStatic
    public fun fail(place: ClikgatePlaceView, reason: String) {
        val why = SkipReason.values().firstOrNull { it.code == reason } ?: SkipReason.RENDER_FAILED
        MessageThreads.onMain { Guard.mainDo(GuardSite.CALLBACK, null) { place.host.fail(why) } }
    }

    /**
     * The handler of the custom action [key] failed after the add-on had called it (a host that runs handlers
     * in its own time hears of it later): the tap is reported as failed (`action_failed`), for the message whose
     * button ran that action in the last half minute. Any thread.
     */
    @JvmStatic
    public fun actionFailed(key: String) {
        MessageThreads.onMain { Guard.mainDo(GuardSite.CALLBACK, null) { ActionLauncher.failed(key) } }
    }

    /**
     * A link that opened the app. True when it is the dashboard's pairing code as a link (`clikgate-pair:<code>`,
     * the text of its QR code where the organisation has no link domain). A link pairs nothing by itself: the
     * person is asked first, on a small screen that names the app and says what pairing does, and only "Pair"
     * pairs the phone as [ClikgateMessages.pair] does. [listener] hears the answer: false too for "Not now" and
     * when no screen of the app is in front to ask on. False for any other link: nothing happens, and the link is
     * the app's as before.
     */
    @JvmStatic
    public fun pairFromLink(link: String, listener: ClikgatePairingListener): Boolean {
        if (!link.startsWith(Pairing.PREFIX, ignoreCase = true) || Pairing.codeFrom(link) == null) return false
        MessageThreads.onMain {
            val no = { Guard.run(GuardSite.CALLBACK, null, Unit) { listener.onPaired(false) } }
            val on = MessagesRuntime.tracker.current
            val asked = on != null && MessagesRuntime.tracker.foreground &&
                PairingConfirm.show(on) { yes -> if (yes == true) ClikgateMessages.pair(link, listener) else no() }
            if (!asked) no()
        }
        return true
    }

    /**
     * [listener] hears the height [place] needs, once each time that changes: when a message comes, when it goes
     * (0) and when the place has finished moving. For a host that lays the place out itself. Null stops it. Main
     * thread.
     */
    @JvmStatic
    public fun onHeight(place: ClikgatePlaceView, listener: ClikgatePlaceHeightListener?) {
        place.host.onHeight = if (listener == null) null else ({ height, moving -> listener.onHeight(height, moving) })
    }

    /**
     * The host takes [place] out of its screen and puts it back as it pleases (its view tree is made again, a tab
     * is switched): a place with the same name and the same messages that is back within five seconds goes on
     * with the showing it left, so a view is counted once. Main thread.
     */
    @JvmStatic
    public fun keepShowing(place: ClikgatePlaceView) {
        place.host.remounts = true
    }

    /**
     * The app's font as files, for apps that name their fonts and keep them as files: weight (100 to 900) to a
     * path inside the app's assets (`fonts/Inter-Bold.ttf`) or a file's full path, and the font's [name] as
     * Clikgate shows it. Each weight is drawn with exactly its file. An empty map takes them away.
     */
    @JvmStatic
    public fun setFontFiles(files: Map<Int, String>, name: String?) {
        Guard.run(GuardSite.CALLBACK, null, Unit) {
            Messages.fontFiles = HashMap(files)
            Messages.fontFilesName = name?.take(60)
            if (MessagesRuntime.active) MessageThreads.onState { Messages.loadTheme() }
        }
    }
}
