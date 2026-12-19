package com.clikgate.messages

import android.app.Activity
import android.content.ClipboardManager
import android.content.Context
import android.content.pm.ApplicationInfo
import com.clikgate.messages.internal.gate.Pairing
import com.clikgate.messages.internal.gate.PairingConfirm
import com.clikgate.messages.internal.gate.PairingEntry
import com.clikgate.messages.internal.manifest.Languages
import com.clikgate.messages.internal.gate.OffReason
import com.clikgate.messages.internal.manifest.Messages
import com.clikgate.messages.internal.manifest.Updates
import com.clikgate.messages.internal.runtime.LocalValueSource
import com.clikgate.messages.internal.runtime.LocalValues
import com.clikgate.messages.internal.runtime.MessagesRuntime
import com.clikgate.messages.internal.safety.Guard
import com.clikgate.messages.internal.safety.GuardSite
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.MsgLog
import com.clikgate.messages.internal.safety.Safety
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import org.json.JSONObject

/** Runs a custom action a message's button names (for example `open_kyc`), with the values the message gives. */
public fun interface ClikgateActionHandler {
    public fun onAction(values: Map<String, String>)
}

/** One step of "Check my setup", by name, and whether it passed. */
public class ClikgateSetupStep internal constructor(public val name: String, public val passed: Boolean)

/** Receives the steps of "Check my setup" on the main thread. */
public fun interface ClikgateSetupListener {
    public fun onChecked(steps: List<ClikgateSetupStep>)
}

/** Told on the main thread whether pairing worked. */
public fun interface ClikgatePairingListener {
    public fun onPaired(paired: Boolean)
}

/**
 * One of your app's own variables, for your team to use in messages as `{{name}}` (for example `first_name`).
 * Names are shared with Clikgate; values stay on this device and are never sent to Clikgate. [name]: a letter,
 * then up to 39 letters, digits or `_`. [description] tells your team what it holds, in a few words; never put a
 * value in it.
 */
public class ClikgateLocalVariable(public val name: String, public val description: String? = null)

/**
 * Gives the values of your app's own variables for a message about to be drawn. Names are shared with Clikgate;
 * values stay on this device and are never sent to Clikgate.
 */
public fun interface ClikgateMessageValues {
    /**
     * Runs off the main thread, just before a message that uses [needed] is drawn. Return a value for each name you
     * have now (plain text, cut to 60 characters); a name left out, or an answer that takes longer than 300 ms,
     * shows the message's fallback.
     */
    public fun values(needed: List<String>): Map<String, String?>
}

/**
 * In-app messages: messages your team creates in the Clikgate dashboard and your app shows with its own views,
 * in named places ([ClikgatePlaceView]) and over the screen.
 *
 * Until your organisation publishes its first message, this makes one small check per app launch and nothing
 * else: no download, no drawing. Messages are prepared off the main thread, every call into a message runs inside a guard with a
 * time limit, and a message that fails or runs too long is taken down and reported instead of being shown.
 */
public object ClikgateMessages {

    /**
     * Lets in-app messages appear in this app, in named places and over its screens. Call it once from
     * `Application.onCreate`, after `Clikgate.configure`. It only starts following your app's screens; it returns
     * at once.
     */
    @JvmStatic
    public fun attach(context: Context) {
        Guard.run(GuardSite.CALLBACK, null, Unit) {
            Messages.remember(context)
            Messages.attachCalled = true
            MessagesRuntime.attach(context)
        }
    }

    /**
     * Your organisation's public signing keys, as text (`cgpk_live_…`, `cgpk_backup_…`, `cgpk_test_…`): the ones
     * your signing service's setup printed. They aren't secret. Call it once from `Application.onCreate`, before
     * or after [attach].
     *
     * Every message is signed by your organisation's own signing service, and this app shows a message only when
     * one of these keys signed it, for this app, its mode (live keys for a live SDK key, the test key for a test
     * one) and its time. Nothing Clikgate or the network sends can add a key or change a signed message. Without
     * keys, in-app messages stay off. A text that isn't a public key is left out (the debug log says why); never
     * put a secret key (`cgsk_…`) in an app.
     */
    @JvmStatic
    public fun setSigningKeys(keys: List<String>) {
        Guard.run(GuardSite.CALLBACK, null, Unit) {
            val given = keys.take(16)
            if (given == MessagesRuntime.signingKeys) return@run
            MessagesRuntime.signingKeys = given
            // Awake already: what is stored is checked again with the new keys. Asleep: the gate looks again
            if (MessagesRuntime.active) MessageThreads.onState { Messages.keysChanged() }
            MessageThreads.onMain { MessagesRuntime.gate.evaluate() }
        }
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

    /**
     * How often, while your app is in front, it asks Clikgate whether anything changed (a new message, an edit, a
     * pause): `checkInterval = 120.seconds`. 180 seconds unless you set it; from 60 to 900 seconds, and a value
     * outside that is brought into it (the debug log says so in one line). Only when the answer changed are the
     * messages fetched. Clikgate can make every phone check less often, never more often; in Data Saver or on a 2G
     * connection it checks every 10 minutes (or at your interval, if that is longer). Nothing is checked while the
     * app is in the background. Set it before or after [attach].
     */
    @JvmStatic
    public var checkInterval: Duration
        get() = Updates.appSeconds.seconds
        set(value) {
            Guard.run(GuardSite.CALLBACK, null, Unit) { Updates.ask(value.inWholeSeconds) }
        }

    /**
     * Your app's look for "Match my app" messages, and its font for every message. Call it at start (before or
     * after [attach]) and again whenever your theme changes; messages on screen are drawn again with it.
     */
    @JvmStatic
    public fun setTheme(theme: ClikgateMessageTheme) {
        Guard.run(GuardSite.CALLBACK, null, Unit) {
            Messages.themeSetup = theme
            if (MessagesRuntime.active) MessageThreads.onState { Messages.loadTheme() }
        }
    }

    /**
     * Your app's languages and the one it is in, as BCP-47 codes (`en-NG`, `pcm`, `yo`, `ha`, `ig`, `fr`). Not
     * needed on Android 13 and later when your app declares its languages in a locale config: the SDK reads them,
     * and the language chosen for the app. Pass null to keep reading them.
     */
    @JvmStatic
    @JvmOverloads
    public fun configure(languages: List<String>? = null, language: String? = null) {
        Guard.run(GuardSite.CALLBACK, null, Unit) {
            Messages.languagesOverride = languages?.filter { Languages.normalize(it) != null }
            if (language != null) Messages.languageOverride = language
            if (MessagesRuntime.active) MessageThreads.onState { Messages.readLanguages() }
        }
    }

    /**
     * Your app switched its language: a message on screen is drawn again in it at once, or closes when it has no
     * version in that language and no fallback.
     */
    @JvmStatic
    public fun setLanguage(code: String) {
        Guard.run(GuardSite.CALLBACK, null, Unit) {
            if (Languages.normalize(code) == null) return@run
            Messages.languageOverride = code
            if (MessagesRuntime.active) MessageThreads.onState { Messages.readLanguages() }
        }
    }

    /**
     * The screen the person is on, by the name your team sees in the dashboard (for example `wallet`). Pop-up
     * messages can show when a screen opens or after some seconds on it, and never on quiet screens (by default any
     * screen whose name has `login`, `pin`, `otp`, `password` or `payment` in it). Call it in the screen's
     * `onCreate` or before `super.onResume()` (with Compose, `ClikgateScreen`), so the name is known before a
     * message can show; a name is remembered for its activity, so returning to it needs no new call. Once your
     * app names screens, no pop-up message covers a screen it never named (another library's screen, say).
     */
    @JvmStatic
    public fun setScreen(name: String) {
        Guard.run(GuardSite.CALLBACK, null, Unit) {
            val n = name.trim()
            if (n.isNotEmpty() && n.length <= 100) Messages.screenShown(n)
        }
    }

    /**
     * Registers a custom action (for example `open_kyc`: lowercase letters, digits and `_`) that buttons can run.
     * Your team picks it in the editor; [handler] runs on the main thread, just after the tap, with the values the
     * message gives. Register your actions once, in `Application.onCreate`: a handler is kept for the life of the
     * process, so it shouldn't hold on to a screen. If it throws, the message stays and the tap is reported as
     * failed. A message with a button for an action that isn't registered isn't shown; it is tried again as soon
     * as the action is registered.
     */
    @JvmStatic
    public fun registerAction(key: String, handler: ClikgateActionHandler) {
        Guard.run(GuardSite.CALLBACK, null, Unit) {
            val ok = key.length in 1..60 && key[0] in 'a'..'z' && key.all { it in 'a'..'z' || it in '0'..'9' || it == '_' }
            if (!ok || Messages.actions.size >= 200) return@run
            val fresh = Messages.actions.put(key) { values -> handler.onAction(values) } == null
            // Registered after messages were read: one that was set aside for want of this action is tried again
            if (fresh && Safety.actionsChanged()) MessagesRuntime.invalidate()
        }
    }

    /**
     * Names are shared with Clikgate; values stay on this device and are never sent to Clikgate.
     *
     * The variables your app can fill in messages (`{{first_name}}`). Their names and descriptions are reported
     * with your app version, so your team can pick them in the editor; give the values with [onMessageValues].
     * Call it once, in `Application.onCreate`; a later call replaces the list. At most 200.
     */
    @JvmStatic
    public fun setLocalVariables(variables: List<ClikgateLocalVariable>) {
        Guard.run(GuardSite.CALLBACK, null, Unit) {
            Messages.localVariables(variables.map { it.name to it.description })
        }
    }

    /**
     * Names are shared with Clikgate; values stay on this device and are never sent to Clikgate.
     *
     * Gives the values of the variables you named with [setLocalVariables]. [values] is asked off the main thread,
     * only when a message that uses one is about to be drawn, and only for the names that message uses. A value is
     * used for that one drawing and nowhere else: it isn't stored, logged or sent. If it throws or takes longer than
     * 300 ms, the message shows its fallback. Pictures your team asks for from a paired phone always show placeholders
     * in their place.
     */
    @JvmStatic
    public fun onMessageValues(values: ClikgateMessageValues) {
        Guard.run(GuardSite.CALLBACK, null, Unit) {
            LocalValues.source = LocalValueSource { needed, answer -> answer(values.values(needed)) }
        }
    }

    /**
     * Pages your app opens by path (for example `/wallet/fund` or `/product/:id`; a last segment `*` stands for
     * the rest of a path), suggested to your team in the editor. Once you register any, a button whose page matches none of them opens its fallback instead of
     * reaching your deep link listener (this app version doesn't know that page). Register none and every page
     * goes to your listener.
     */
    @JvmStatic
    public fun registerPaths(paths: List<String>) {
        Guard.run(GuardSite.CALLBACK, null, Unit) {
            for (p in paths) if (p.startsWith("/") && !p.startsWith("//") && p.length <= 200 && Messages.paths.size < 500) Messages.paths.add(p)
        }
    }

    /**
     * "Check my setup": checks the theme, the places, the screens, every button's page and custom action in the
     * messages this phone has, the languages and the font. With a test SDK key the result also appears in the
     * dashboard. [listener] runs on the main thread.
     */
    @JvmStatic
    public fun checkSetup(listener: ClikgateSetupListener) {
        Guard.run(GuardSite.CALLBACK, null, Unit) {
            val done = { steps: Map<String, Boolean> ->
                MessageThreads.onMain { Guard.run(GuardSite.CALLBACK, null, Unit) { listener.onChecked(steps.map { ClikgateSetupStep(it.key, it.value) }) } }
            }
            if (!MessagesRuntime.active) {
                // Off because the Clikgate SDK in the app isn't a version this add-on works with, or for another reason
                val versionFits = MessagesRuntime.gate.offReason != OffReason.SDK_VERSION
                val steps = LinkedHashMap<String, Boolean>()
                steps["sdk_version"] = versionFits
                steps["activated"] = false
                return@run done(steps)
            }
            MessageThreads.onState {
                val steps = Messages.setupCheck()
                Messages.report(JSONObject(steps as Map<*, *>))
                done(steps)
            }
        }
    }

    /**
     * Pairs this phone with the dashboard as a preview phone ("Preview on my phone", "Show now"), with the code
     * the dashboard shows or the text of its QR code (`clikgate-pair:…`). It works in every kind of build: a test
     * build (a test SDK key) and the app from the store (a live SDK key). A code works once, for ten minutes.
     *
     * The phone asks the person holding it first, on a small screen of the add-on's own that names your app and
     * says what pairing does. Only "Pair" sends the code: whatever handed it to this call (a scanner, a field, a
     * link that opened the app), nothing pairs a phone without that answer. It needs a screen of your app in front
     * to ask on.
     *
     * [listener] hears the answer on the main thread: true when Clikgate took the code; false for a text that
     * isn't a code, for "Not now", when there was no screen to ask on, and while in-app messages are off for the
     * rest of the launch after repeated errors (nothing is asked or sent then, and the code stays unused until
     * the app is started again). Whoever made the code then confirms this
     * phone in the dashboard, and only after that is a preview sent to it. A preview of a draft is signed by your
     * organisation for this one phone and is shown by no other.
     */
    @JvmStatic
    public fun pair(code: String, listener: ClikgatePairingListener) {
        // Every answer, a refused code's too, comes on the main thread
        val answer = { ok: Boolean -> Guard.run(GuardSite.CALLBACK, null, Unit) { listener.onPaired(ok) } }
        MessageThreads.onMain {
            val on = MessagesRuntime.tracker.current
            // Asked on the screen in front, and only for a text that is a code. Nothing is sent before "Pair"
            // Not while the breaker has stopped the module for this launch: it couldn't wake for a preview
            val asked = on != null && MessagesRuntime.tracker.foreground && !Safety.tripped && Pairing.codeFrom(code) != null &&
                PairingConfirm.show(on) { yes ->
                    if (yes == true) Pairing.pair(code, MessagesRuntime.http, MessagesRuntime.gate, answer) else answer(false)
                }
            if (!asked) answer(false)
        }
    }

    /**
     * Pairs with the code on the clipboard: scan the dashboard's QR code with the camera, copy its text, then call
     * this from a debug screen of your app. The phone asks first, as [pair] does. Debuggable builds only: in any
     * other build the clipboard isn't read and the answer is false.
     */
    @JvmStatic
    public fun pairFromClipboard(context: Context, listener: ClikgatePairingListener) {
        val text = Guard.run(GuardSite.CALLBACK, null, null) {
            // Asked first: a build that isn't debuggable never reads the clipboard (the system tells the person
            // when an app does)
            val debuggable = (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0
            if (!debuggable) return@run null
            val clip = (context.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager)?.primaryClip
            if (clip != null && clip.itemCount > 0) clip.getItemAt(0).text?.toString() else null
        }
        // No code to send (also when the build isn't debuggable) is answered like a refused one, on the main thread
        pair(text ?: "", listener)
    }

    /**
     * Shows a small screen to type or paste the dashboard's pairing code into, over [activity]. Debuggable builds
     * only: in any other build nothing is shown and this answers false. [listener] hears whether the phone was
     * paired (false too when the screen is closed). Call it from a debug menu of your app, on the main thread.
     */
    @JvmStatic
    public fun showPairingScreen(activity: Activity, listener: ClikgatePairingListener): Boolean =
        Guard.run(GuardSite.CALLBACK, null, false) {
            if (!MessagesRuntime.attached || !MessageThreads.isMain()) return@run false
            PairingEntry.show(activity, MessagesRuntime.http, MessagesRuntime.gate) { ok -> listener.onPaired(ok) }
        }

    /**
     * Ends this phone's time as a preview phone: it forgets its preview ID and its pairing, a preview that is on
     * screen is taken off, and Clikgate is told, so that the dashboard lists the phone no more. The phone is
     * unpaired at once, also when that call doesn't get through. Any thread. To preview again, pair it again.
     */
    @JvmStatic
    public fun unpair() {
        Guard.runDo(GuardSite.CALLBACK, null) { Pairing.unpair(MessagesRuntime.http, MessagesRuntime.gate) }
    }

    /**
     * Deletes the stored images and messages and fetches them again, to try the first download. A test tool: it
     * works with a test SDK key only, and does nothing in an app with a live key.
     */
    @JvmStatic
    public fun clearCache() {
        Guard.run(GuardSite.CALLBACK, null, Unit) { if (MessagesRuntime.active) MessageThreads.onState { Messages.clearCache() } }
    }

    /**
     * Explains in Logcat (tag `ClikgateMessages`) why each message did or didn't show, with internal ids only.
     * It works in debuggable builds with a test SDK key; anywhere else it stays off. A build that R8 shrinks
     * doesn't carry the log's lines (the add-on's consumer rules leave them out), so there it says nothing.
     */
    @JvmStatic
    public var isDebugLogEnabled: Boolean
        get() = MsgLog.debug
        set(value) {
            Guard.run(GuardSite.CALLBACK, null, Unit) {
                Messages.debugWanted = value
                if (!value) MsgLog.debug = false else if (MessagesRuntime.active) MessageThreads.onState { Messages.refreshDebug() }
            }
        }
}
