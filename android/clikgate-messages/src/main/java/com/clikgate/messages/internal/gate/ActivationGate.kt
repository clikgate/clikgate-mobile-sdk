package com.clikgate.messages.internal.gate

import com.clikgate.ClikgateRequestContext
import com.clikgate.messages.internal.safety.CrashSentinel
import com.clikgate.messages.internal.safety.MessageRef
import com.clikgate.messages.internal.safety.MessageThreads
import com.clikgate.messages.internal.safety.MsgLog
import com.clikgate.messages.internal.safety.Safety
import com.clikgate.messages.internal.safety.SkipReason
import com.clikgate.messages.internal.safety.StateStore
import java.security.MessageDigest
import java.util.concurrent.CopyOnWriteArrayList

/** Why the module is doing nothing. */
internal enum class OffReason {
    /** Not looked at yet. */
    UNKNOWN,
    /** `Clikgate.configure` hasn't run. */
    NOT_CONFIGURED,
    /** Nothing published in this mode yet, or messages are paused or stopped for the organisation. */
    NOT_PUBLISHED,
    /** `ClikgateMessages.setEnabled(false)`. */
    DISABLED_IN_CODE,
    /** The core makes no calls (opted out, consent, SDK key refused, SDK blocked). */
    CORE_SAYS_NO,
    /** Switched off on this phone for a day after the app closed twice while a message was drawn. */
    SAFE_MODE,
    /** Repeated errors in this launch. */
    BREAKER,
    /** The app was given none of its organisation's signing keys: no message could ever be checked. */
    NO_SIGNING_KEYS,
    /** The Clikgate SDK in the app is not a version this add-on works with ([Compatibility]). */
    SDK_VERSION,
}

/** The module is on: which mode it works in and why it woke. Holds no SDK key. */
internal class ActiveMode(
    /** `live` or `test`: the mode of the app's SDK key. Live and Test never mix. */
    @JvmField val mode: String,
    /** Tells one SDK key from another without keeping the key. */
    @JvmField val keyFingerprint: String,
    /** True when only a paired test phone woke the module (nothing is published yet). */
    @JvmField val pairedOnly: Boolean,
)

internal interface GateListener {
    /** State thread. The module may now read its files, ask for the manifest, download and draw. */
    fun onActive(mode: ActiveMode)

    /** State thread. Stop everything; messages on screen are already coming down. */
    fun onDormant(reason: OffReason)

    /** State thread, before [onActive]: the SDK key's mode or the key itself changed, so stored message state
     * (manifest, limits, events waiting) belongs to another mode and must be dropped. */
    fun onModeChanged() {}

    /**
     * State thread. The organisation paused all messages, or Clikgate stopped them ([paused] true), or that ended.
     * While paused nothing is shown or downloaded, but the manifest is still asked for at its usual pace.
     */
    fun onPaused(paused: Boolean) {}
}

/**
 * The activation gate and the off switches.
 *
 * Until the organisation publishes its first message in the mode of the app's SDK key, the module is dormant: it
 * makes no network call, starts no thread, reads no file, downloads nothing and draws nothing. It learns that a
 * message exists from the core's own `/v1/sdk/config` answer (the `inapp_messages` feature switch, true for the
 * key's mode once a message was ever published in it, the plan includes messages and the rollout switch is on),
 * which the core fetches anyway, so waking needs no call of its own.
 *
 * Off switches, any of which takes messages on screen down at once:
 * - the organisation's "Pause all" and Clikgate's stop: the manifest says so ([manifestSays]). The module then
 *   shows and downloads nothing but keeps asking for the manifest, so switching back on reaches the phone within
 *   one check;
 * - the plan or the rollout switch: the config switch goes off, and a manifest that says so puts the module to
 *   sleep at once ([serverSaysOff]);
 * - `ClikgateMessages.setEnabled(false)` in the app's code (remembered across launches);
 * - the core's own gates (opt-out, consent, a refused key): the module never calls when the core wouldn't;
 * - safe mode after suspected crashes ([CrashSentinel]) and the circuit breaker ([Safety.tripped]).
 *
 * A test-key build paired with the dashboard ("Preview on my phone") also wakes, so drafts can be previewed
 * before anything is published. Live keys never do.
 */
internal class ActivationGate(
    private val core: CoreAccess,
    /** The module's saved state; null until the module knows the app (then nothing is saved or woken yet). */
    private val store: () -> StateStore?,
    private val clock: () -> Long = System::currentTimeMillis,
    /**
     * True when the app was given signing keys (`ClikgateMessages.setSigningKeys`). A message is shown only when
     * one of them signed it, so without any the module stays dormant: no call, no thread, no file.
     */
    private val hasKeys: () -> Boolean = { true },
) {
    private val listeners = CopyOnWriteArrayList<GateListener>()

    /** The in-code switch. Null: the app didn't call `setEnabled` in this launch (the remembered value applies). */
    @Volatile
    private var codeSwitch: Boolean? = null

    @Volatile
    private var remembered: Boolean = true

    @Volatile
    private var active: ActiveMode? = null

    @Volatile
    private var waking = false

    @Volatile
    private var pairProbed = false

    /** After the server said "off": no new attempt before this time (wall clock), whatever the config says. */
    @Volatile
    private var serverOffUntil = 0L

    /** After a wake that the core or this phone's state refused: no new attempt before this time. */
    @Volatile
    private var retryAt = 0L

    @Volatile
    private var safeModeUntil = 0L

    @Volatile
    private var pairedUntil = 0L

    @Volatile
    @JvmField
    var offReason: OffReason = OffReason.UNKNOWN

    /**
     * The Clikgate SDK in this app is not a version this add-on works with: it stays off until the app is started
     * again (a version doesn't change while an app runs).
     */
    @Volatile
    private var refused = false

    /** The Clikgate SDK's version as the SDK itself gave it when the module woke; null until then. */
    @Volatile
    @JvmField
    var sdkVersion: String? = null

    /**
     * Told once, on the main thread, when the module didn't start because the Clikgate SDK is too old for it:
     * its version (null when the SDK is too old to say). Whoever listens tells Clikgate, so that "Check my setup"
     * can say what to update.
     */
    @Volatile
    @JvmField
    var onSdkTooOld: ((String?) -> Unit)? = null

    /** Set once the module woke for the first time in this launch (state thread). */
    @Volatile
    @JvmField
    var sentinel: CrashSentinel? = null

    /** The manifest said the organisation's messages are paused or stopped. */
    @Volatile
    private var paused = false

    val current: ActiveMode? get() = active
    val isActive: Boolean get() = active != null

    /** True while messages may be shown and their images downloaded: the gate is open and nothing paused them. */
    val mayShow: Boolean get() = active != null && !paused
    val isPaused: Boolean get() = paused

    /** True on a test phone paired with the dashboard (for a week): only there are previews of drafts taken. */
    val isPaired: Boolean get() = pairedUntil > clock()
    val enabledInCode: Boolean get() = codeSwitch ?: remembered

    fun addListener(listener: GateListener) = listeners.add(listener)

    /** `ClikgateMessages.setEnabled`. Any thread. Off takes messages down at once. */
    fun setEnabled(enabled: Boolean) {
        codeSwitch = enabled
        rememberSwitch()
        if (!enabled) {
            MessageThreads.onMain { Safety.hideAll() }
            sleep(OffReason.DISABLED_IN_CODE)
        } else {
            MessageThreads.onMain { evaluate() }
        }
    }

    /** Saves the in-code switch, if the app set it and the module knows where its state lives. Any thread. */
    fun rememberSwitch() {
        val value = codeSwitch ?: return
        if (store() == null) return
        MessageThreads.onState { store()?.put(K_ENABLED, value) }
    }

    /**
     * Looks at the switches and wakes or sleeps the module. Main thread; costs a few memory reads while the
     * module is dormant (no thread, no file, no call). Called when the app touches the module, when a screen
     * comes to the front, and a few seconds after (the core's config may just have arrived).
     */
    fun evaluate() {
        if (refused) return sleep(OffReason.SDK_VERSION)
        try {
            look()
        } catch (_: LinkageError) {
            // The Clikgate SDK in the app doesn't have a call this add-on makes: it is older than the add-on needs
            refuse(Compatibility.needs(), tooOld = true, version = null)
        }
    }

    private fun look() {
        val now = clock()
        val reason = when {
            !enabledInCode -> OffReason.DISABLED_IN_CODE
            Safety.tripped -> OffReason.BREAKER
            now < safeModeUntil && safeModeUntil - now <= CrashSentinel.SAFE_MODE_MS -> OffReason.SAFE_MODE
            !core.configured -> OffReason.NOT_CONFIGURED
            !hasKeys() -> OffReason.NO_SIGNING_KEYS
            else -> null
        }
        if (reason != null) return sleep(reason)
        val mode = active
        if (core.featureOn()) {
            if (mode == null && now < serverOffUntil && serverOffUntil - now <= SERVER_OFF_MS) return
            return wake(pairedOnly = false)
        }
        if (mode != null && mode.pairedOnly && pairedUntil > now) return
        if (mode != null) return sleep(OffReason.NOT_PUBLISHED)
        offReason = OffReason.NOT_PUBLISHED
        probePairing()
    }

    /**
     * The add-on doesn't start with the Clikgate SDK that is in the app: [line] goes to the log, once, and the
     * module stays off for as long as the app runs. Nothing is thrown and nothing of the app changes.
     */
    private fun refuse(line: String, tooOld: Boolean, version: String?) {
        synchronized(this) {
            if (refused) return
            refused = true
            waking = false
        }
        MsgLog.w(line)
        sleep(OffReason.SDK_VERSION)
        if (tooOld) MessageThreads.onMain { onSdkTooOld?.invoke(version) }
    }

    /**
     * False (and the module is off for as long as the app runs) when [ctx] comes from a Clikgate SDK this add-on
     * doesn't work with. Asked when the module is about to wake, not before: a module that has nothing to do yet
     * (nothing published) does nothing at all, and that includes this.
     */
    private fun worksWith(ctx: ClikgateRequestContext): Boolean {
        val version = try {
            Compatibility.sdkOf(ctx)
        } catch (_: LinkageError) {
            refuse(Compatibility.needs(), tooOld = true, version = null)
            return false
        }
        val problem = Compatibility.problem(version) ?: run {
            sdkVersion = version
            return true
        }
        refuse(problem, tooOld = version != null && Compatibility.tooOld(version), version = version)
        return false
    }

    /** A test-key build may have been paired in an earlier launch: look once, off the main thread. */
    private fun probePairing() {
        if (pairProbed || waking) return
        pairProbed = true
        core.context { ctx ->
            if (ctx == null || !isTestKey(ctx.sdkKey)) return@context
            val fp = fingerprint(ctx.sdkKey)
            MessageThreads.onState {
                val s = store() ?: return@onState
                val until = s.long(K_PAIRED_UNTIL)
                if (until > clock() && s.string(K_KEY) == fp) {
                    pairedUntil = until
                    MessageThreads.onMain { wake(pairedOnly = true) }
                }
            }
        }
    }

    private fun wake(pairedOnly: Boolean) {
        val current = active
        if (current != null) {
            // Published while only the pairing kept it awake: the same mode, now fully on
            if (current.pairedOnly && !pairedOnly) active = ActiveMode(current.mode, current.keyFingerprint, false)
            return
        }
        synchronized(this) {
            if (waking || clock().let { it < retryAt && retryAt - it <= RETRY_MS }) return
            waking = true
        }
        // A wake that is lost on the way leaves the module asleep, ready to be woken again
        val asleep = { waking = false }
        MessageThreads.onState(asleep) {
            val s = store()
            if (s == null) {
                waking = false
                return@onState
            }
            remembered = s.boolean(K_ENABLED, true)
            val guard = sentinel ?: CrashSentinel(s, clock).also { created ->
                sentinel = created
                for (suspect in created.recover()) Safety.refuse(suspect, SkipReason.PREVIOUS_CRASH)
            }
            safeModeUntil = guard.safeModeUntil()
            val refusal = when {
                !enabledInCode -> OffReason.DISABLED_IN_CODE
                guard.safeMode() -> OffReason.SAFE_MODE
                else -> null
            }
            if (refusal != null) {
                waking = false
                offReason = refusal
                return@onState
            }
            MessageThreads.onMain {
                try {
                    core.context { ctx ->
                        if (ctx == null) {
                            retryAt = clock() + RETRY_MS
                            waking = false
                            offReason = OffReason.CORE_SAYS_NO
                            return@context
                        }
                        // Before anything else is done with it: is this a Clikgate SDK the add-on works with?
                        if (!worksWith(ctx)) return@context
                        val mode = if (isTestKey(ctx.sdkKey)) MODE_TEST else MODE_LIVE
                        val fp = fingerprint(ctx.sdkKey)
                        MessageThreads.onState(asleep) { activate(mode, fp, pairedOnly) }
                    }
                } catch (_: LinkageError) {
                    refuse(Compatibility.needs(), tooOld = true, version = null)
                }
            }
        }
    }

    private fun activate(mode: String, fp: String, pairedOnly: Boolean) {
        val s = store()
        if (s == null) {
            waking = false
            return
        }
        var changed = false
        if (s.string(K_MODE) != mode || s.string(K_KEY) != fp) {
            // Live and Test never mix, and neither do two apps' keys: stored message state starts again
            changed = s.string(K_MODE) != null
            s.clear(keep = setOf(K_ENABLED, CrashSentinel.K_SAFE_UNTIL, CrashSentinel.K_LAST_STRIKE))
            s.put(K_MODE, mode)
            s.put(K_KEY, fp)
            pairedUntil = 0
        }
        if (changed) for (l in listeners) l.onModeChanged()
        sentinel?.blockForMs = if (mode == MODE_TEST) CrashSentinel.TEST_BLOCK_MS else CrashSentinel.LIVE_BLOCK_MS
        val now = ActiveMode(mode, fp, pairedOnly)
        synchronized(this) {
            waking = false
            // A switch thrown while waking wins; a pairing never wakes a live key or another key
            if (!enabledInCode || Safety.tripped) return
            if (pairedOnly && (mode != MODE_TEST || pairedUntil <= clock())) return
            active = now
        }
        MsgLog.d("in-app messages on ($mode)")
        for (l in listeners) l.onActive(now)
        MessageThreads.onMain { evaluate() }
    }

    private fun sleep(reason: OffReason) {
        offReason = reason
        synchronized(this) {
            if (active == null) return
            active = null
            paused = false
        }
        MessageThreads.onMain { Safety.hideAll() }
        // Everyone is told to stop, even if the state thread can't run this
        val tell = { for (l in listeners) l.onDormant(reason) }
        MessageThreads.onState(tell, tell)
        MsgLog.d("in-app messages off (${reason.name.lowercase()})")
    }

    /**
     * What a verified manifest said about the organisation's messages. State thread.
     * - `active: true`: messages may show (a pause has ended).
     * - `active: false` because of `paused` or `stopped` ("Pause all", Clikgate's stop): everything on screen comes
     *   down at once and nothing is shown or downloaded, but the module stays awake and keeps asking for the
     *   manifest, so the end of the pause reaches the phone within one check.
     * - `active: false` for any other reason (`unavailable`, `nothing_published`, one this SDK doesn't know):
     *   [serverSaysOff].
     */
    fun manifestSays(activeNow: Boolean, reason: String?) {
        if (active == null) return
        if (!activeNow && reason != REASON_PAUSED && reason != REASON_STOPPED) return serverSaysOff()
        val pause = !activeNow
        synchronized(this) {
            if (active == null || paused == pause) return
            paused = pause
        }
        if (pause) MessageThreads.onMain { Safety.hideAll() }
        for (l in listeners) l.onPaused(pause)
        MsgLog.d(if (pause) "in-app messages paused" else "in-app messages no longer paused")
    }

    /**
     * The manifest answered `active: false` because messages aren't available to this organisation (its plan,
     * the rollout switch, nothing published), or a call was refused for that reason. The module sleeps and tells
     * the core, which treats the switch as off until its next config; and whatever that config says, the module
     * makes no further manifest call for [SERVER_OFF_MS]. A paired test phone keeps checking. State thread.
     */
    fun serverSaysOff() {
        val now = active ?: return
        serverOffUntil = clock() + SERVER_OFF_MS
        core.reportOff()
        if (now.mode == MODE_TEST && pairedUntil > clock()) {
            active = ActiveMode(now.mode, now.keyFingerprint, true)
            return
        }
        sleep(OffReason.NOT_PUBLISHED)
    }

    /** `/v1/sdk/inapp/pair` succeeded (test keys only): this phone stays awake for previews. State thread. */
    fun paired(sdkKey: String) {
        if (!isTestKey(sdkKey)) return
        val s = store() ?: return
        val until = clock() + PAIRING_MS
        pairedUntil = until
        s.put(K_PAIRED_UNTIL, until)
        s.put(K_KEY, fingerprint(sdkKey))
        s.put(K_MODE, MODE_TEST)
        MessageThreads.onMain { if (enabledInCode && core.configured && active == null) wake(pairedOnly = true) }
    }

    /** Tests only: as at launch. */
    fun resetForTests() {
        codeSwitch = null
        remembered = true
        active = null
        waking = false
        pairProbed = false
        serverOffUntil = 0
        retryAt = 0
        safeModeUntil = 0
        pairedUntil = 0
        offReason = OffReason.UNKNOWN
        refused = false
        sdkVersion = null
        sentinel = null
        listeners.clear()
    }

    /** True when [ref] may be drawn as far as this phone's crash history goes. State or work thread. */
    fun notBlocked(ref: MessageRef): Boolean = sentinel?.isBlocked(ref) != true

    companion object {
        const val REASON_PAUSED = "paused"
        const val REASON_STOPPED = "stopped"
        const val MODE_LIVE = "live"
        const val MODE_TEST = "test"
        const val PAIRING_MS = 7 * 24 * 60 * 60 * 1000L
        /** After the manifest said "off": the earliest next manifest call. */
        const val SERVER_OFF_MS = 60 * 60 * 1000L
        /** After the core refused a call (opted out, consent): the earliest next attempt to wake. */
        const val RETRY_MS = 30 * 1000L
        const val K_ENABLED = "enabled"
        const val K_MODE = "mode"
        const val K_KEY = "key"
        const val K_PAIRED_UNTIL = "paired_until"

        fun isTestKey(sdkKey: String): Boolean = sdkKey.startsWith("cg_sdk_test_")

        /** The first 16 hex characters of the key's SHA-256: enough to tell keys apart, useless to recover one. */
        fun fingerprint(sdkKey: String): String {
            val digest = MessageDigest.getInstance("SHA-256").digest(sdkKey.toByteArray(Charsets.UTF_8))
            val out = StringBuilder(16)
            for (i in 0 until 8) {
                val b = digest[i].toInt() and 0xff
                out.append(HEX[b ushr 4]).append(HEX[b and 15])
            }
            return out.toString()
        }

        private const val HEX = "0123456789abcdef"
    }
}
