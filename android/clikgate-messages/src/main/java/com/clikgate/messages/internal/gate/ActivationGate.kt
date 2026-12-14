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
    /** True when only this phone's pairing with the dashboard woke the module (nothing is published yet). */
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

    /** State thread. This phone has just been paired with the dashboard as a preview phone. */
    fun onPaired() {}

    /** State thread. The person unpaired this phone: it is no preview phone any more. */
    fun onUnpaired() {}
}

/**
 * The activation gate and the off switches.
 *
 * Until the organisation publishes its first message in the mode of the app's SDK key, the module is dormant: it
 * downloads nothing and draws nothing, and makes one small check per launch ([checkAsleep]). It learns that a message exists from the core's own
 * `/v1/sdk/config` answer (the `inapp_messages` feature switch, true for the key's mode once a message was ever
 * published in it, the plan includes messages and the rollout switch is on), which the core fetches anyway, so
 * waking needs no call of its own.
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
 * A phone paired with the dashboard ("Preview on my phone") also wakes, so drafts can be previewed before anything
 * is published: a test build, or the app from the store. The pairing is found again in a later launch by one look
 * at the module's saved state, off the main thread ([probePairing]): the one thing a dormant module does. A phone
 * that was never active or paired has no such file, and none is made; no call is made and nothing is drawn.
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

    /**
     * While asleep, one small check per launch of whether a message is published in this mode, so that a phone
     * learns of the first message at once instead of when the core's config is next fetched (up to an hour later).
     * Set by the module: answers on the network thread, true when Clikgate says messages are on. Null: no check.
     */
    @Volatile
    @JvmField
    var asleepCheck: ((String) -> Boolean)? = null

    /** Whether the app is in front now (set by the module); the check is made only then. */
    @Volatile
    @JvmField
    var front: () -> Boolean = { true }

    @Volatile
    private var checkedAsleep = false

    /** The check said messages are on: the module wakes as when the core's switch turns on. */
    @Volatile
    private var publishedSaid = false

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

    /** This phone's preview ID, which it made itself when it was paired; only ever set together with [pairedUntil]. */
    @Volatile
    private var previewPhone: String? = null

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

    /** The line written to the log when the add-on didn't start with the Clikgate SDK in the app; null otherwise. */
    @Volatile
    @JvmField
    var refusal: String? = null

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

    /**
     * True on a phone paired with the dashboard as a preview phone, in a test build or in the app from the store,
     * for [PAIRING_MS] after it was paired or last took a preview. A paired phone has a preview ID.
     */
    val isPaired: Boolean get() = pairedUntil > clock() && previewPhone != null

    /**
     * This phone's preview ID while it is paired, else null. The phone made it itself, from random bits, when it
     * was paired: Clikgate learns it and never chooses it. A preview of a draft is signed for one phone's preview
     * ID, and only that phone takes it.
     */
    val previewId: String? get() = if (pairedUntil > clock()) previewPhone else null

    /** When this phone stops being a preview phone unless it takes another preview before; 0 when it isn't one. */
    val pairingEnds: Long get() = if (previewPhone != null) pairedUntil else 0L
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
     * module is dormant (no call; the first time in a launch, the one look for a saved pairing is started, off
     * the main thread). Called when the app touches the module, when a screen comes to the front, and a few
     * seconds after (the core's config may just have arrived).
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
            safe(now) -> OffReason.SAFE_MODE
            !core.configured -> OffReason.NOT_CONFIGURED
            !hasKeys() -> OffReason.NO_SIGNING_KEYS
            else -> null
        }
        if (reason != null) return sleep(reason)
        val mode = active
        if (core.featureOn() || publishedSaid) {
            if (mode == null && now < serverOffUntil && serverOffUntil - now <= SERVER_OFF_MS) return
            return wake(pairedOnly = false)
        }
        if (mode != null && mode.pairedOnly && pairedUntil > now) return
        if (mode != null) return sleep(OffReason.NOT_PUBLISHED)
        offReason = OffReason.NOT_PUBLISHED
        // A preview phone that went to sleep (the app's own switch, a pause for safety) is awake again for previews
        if (isPaired) return wake(pairedOnly = true)
        probePairing()
        checkAsleep(now)
    }

    /** True while the module rests after the app closed twice with a message being drawn. */
    private fun safe(now: Long): Boolean = now < safeModeUntil && safeModeUntil - now <= CrashSentinel.SAFE_MODE_MS

    /**
     * Once a launch, in front, asleep: asks Clikgate whether messages are on in this mode (one version call,
     * counted against its hourly cap, only with a signing key for the mode). Never while the app's own switch
     * (set in this launch, or remembered from an earlier one), the rest after suspected crashes or a known off
     * switch of the server holds, nor while the core makes no calls. Not on a return to the front.
     */
    private fun checkAsleep(now: Long) {
        val check = asleepCheck ?: return
        if (checkedAsleep || waking || !front()) return
        if (now < serverOffUntil && serverOffUntil - now <= SERVER_OFF_MS) return
        checkedAsleep = true
        core.context { ctx ->
            // The core makes no call yet (consent may come in a moment): the check isn't used up
            if (ctx == null) {
                checkedAsleep = false
                return@context
            }
            // A Clikgate SDK this add-on doesn't work with: no call (the refusal is said when the module wakes)
            val fits = try {
                Compatibility.problem(Compatibility.sdkOf(ctx)) == null
            } catch (_: LinkageError) {
                false
            }
            if (!fits) return@context
            val mode = if (isTestKey(ctx.sdkKey)) MODE_TEST else MODE_LIVE
            MessageThreads.onState {
                // What earlier launches left on the phone is read before any call: the app's switch, and the rest
                store()?.let {
                    remembered = it.boolean(K_ENABLED, true)
                    safeModeUntil = it.long(CrashSentinel.K_SAFE_UNTIL)
                }
                if (!enabledInCode || safe(clock())) {
                    // Not used up: from here on the switches themselves keep the module from asking
                    checkedAsleep = false
                    return@onState
                }
                MessageThreads.onNetwork {
                    if (!check(mode)) return@onNetwork
                    MessageThreads.onMain {
                        if (!enabledInCode) return@onMain
                        publishedSaid = true
                        evaluate()
                    }
                }
            }
        }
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
        refusal = line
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

    /**
     * The phone may have been paired with the dashboard in an earlier launch, in a test build or in the app from
     * the store: look once a launch, off the main thread, also while nothing is published (pairing exists for
     * exactly that time). It is one look at the add-on's own small file, which a phone that was never active or
     * paired doesn't have; no call is made and nothing is drawn.
     */
    private fun probePairing() {
        if (pairProbed || waking) return
        pairProbed = true
        core.context { ctx ->
            if (ctx == null) {
                // The core makes no call yet (consent may come in a moment): the look isn't used up, and is taken
                // the next time the module is looked at
                pairProbed = false
                return@context
            }
            val fp = fingerprint(ctx.sdkKey)
            MessageThreads.onState {
                val s = store() ?: return@onState
                if (loadPairing(s, fp)) MessageThreads.onMain { wake(pairedOnly = true) }
            }
        }
    }

    /**
     * Takes the pairing an earlier launch saved, when it is this SDK key's and hasn't run out. A date further
     * ahead than a pairing can last (the phone's clock was set back) doesn't count. State thread.
     */
    private fun loadPairing(s: StateStore, fp: String): Boolean {
        val now = clock()
        if (pairedUntil > now && previewPhone != null) return true
        // An earlier version kept a choice here to show the app's values in preview pictures. There is no such
        // choice: pictures always cover them, and what was kept is deleted
        if (s.string(K_OLD_CHOICE) != null) s.put(K_OLD_CHOICE, null)
        val until = s.long(K_PAIRED_UNTIL)
        val id = s.string(K_PREVIEW_ID)
        if (until <= now || until - now > PAIRING_MS || s.string(K_PAIRED_KEY) != fp || !MessageSeal.isPreviewId(id)) return false
        previewPhone = id
        pairedUntil = until
        return true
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
        // A pairing belongs to the SDK key the phone was paired with, and to no other
        val pairing = if (s.string(K_PAIRED_KEY) == fp) PAIRING_KEYS else emptySet()
        if (s.string(K_MODE) != mode || s.string(K_KEY) != fp) {
            // Live and Test never mix, and neither do two apps' keys: stored message state starts again
            changed = s.string(K_MODE) != null
            s.clear(keep = setOf(K_ENABLED, K_PAIR_CLICK, CrashSentinel.K_SAFE_UNTIL, CrashSentinel.K_LAST_STRIKE) + pairing)
            s.put(K_MODE, mode)
            s.put(K_KEY, fp)
        }
        if (pairing.isEmpty()) {
            pairedUntil = 0
            previewPhone = null
        } else {
            // Paired in an earlier launch: the phone is still a preview phone, whatever woke the module now
            loadPairing(s, fp)
        }
        if (changed) for (l in listeners) l.onModeChanged()
        sentinel?.blockForMs = if (mode == MODE_TEST) CrashSentinel.TEST_BLOCK_MS else CrashSentinel.LIVE_BLOCK_MS
        val now = ActiveMode(mode, fp, pairedOnly)
        synchronized(this) {
            waking = false
            // A switch thrown while waking wins; a pairing that has run out, or another key's, wakes nothing
            if (!enabledInCode || Safety.tripped) return
            if (pairedOnly && !isPaired) return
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
     * makes no further manifest call for [SERVER_OFF_MS]. A paired phone keeps checking. State thread.
     */
    fun serverSaysOff() {
        publishedSaid = false
        val now = active ?: return
        serverOffUntil = clock() + SERVER_OFF_MS
        core.reportOff()
        if (isPaired) {
            active = ActiveMode(now.mode, now.keyFingerprint, true)
            return
        }
        sleep(OffReason.NOT_PUBLISHED)
    }

    /**
     * True when this phone could be a preview phone: the module has a place to keep the pairing (the app attached
     * it), the app was given signing keys (without them no preview could ever be shown), it hasn't switched
     * in-app messages off, and the breaker hasn't stopped the module for this launch (it can't wake again until
     * the next one, so a pairing could show no preview and wait for none). Asked before a pairing code is sent,
     * because a code works only once. Not on the main thread.
     */
    fun canPair(): Boolean {
        if (Safety.tripped) return false
        val s = store() ?: return false
        return hasKeys() && (codeSwitch ?: s.boolean(K_ENABLED, true)) && !Safety.tripped
    }

    /**
     * `/v1/sdk/inapp/pair` took this phone's code together with the preview ID the phone made for itself
     * ([previewId]): the phone is a preview phone of the SDK key [sdkKey] from now on, in a test build and in the
     * app from the store alike, and stays awake for previews. Returns false when nothing could be kept (then the
     * phone isn't paired). State thread.
     */
    fun paired(sdkKey: String, previewId: String): Boolean {
        if (!MessageSeal.isPreviewId(previewId)) return false
        val s = store() ?: return false
        val until = clock() + PAIRING_MS
        val fp = fingerprint(sdkKey)
        val kept = s.edit { saved ->
            saved.put(K_PAIRED_UNTIL, until).put(K_PREVIEW_ID, previewId).put(K_PAIRED_KEY, fp)
            true
        }
        if (!kept) return false
        // For the module that is awake with this key at once; for one that is asleep, when it wakes ([activate])
        val now = active
        if (now == null || now.keyFingerprint == fp) {
            previewPhone = previewId
            pairedUntil = until
        }
        for (l in listeners) l.onPaired()
        MessageThreads.onMain { if (enabledInCode && core.configured && active == null) wake(pairedOnly = true) }
        return true
    }

    /**
     * The person unpaired this phone: its preview ID and its pairing are forgotten, in memory and in what the
     * phone saved, whichever SDK key they were for. A module that was awake only for previews goes back to sleep.
     * Returns the preview ID the phone had, or null when it had none. State thread.
     */
    fun unpair(): String? {
        val s = store() ?: return null
        val had = previewPhone ?: s.string(K_PREVIEW_ID)
        previewPhone = null
        pairedUntil = 0
        if (had == null && s.long(K_PAIRED_UNTIL) == 0L) return null
        s.edit { saved ->
            for (key in PAIRING_KEYS) saved.remove(key)
            true
        }
        for (l in listeners) l.onUnpaired()
        MessageThreads.onMain { evaluate() }
        return had
    }

    /**
     * True when the person was already asked about the click [clickId] of a pairing link, in this launch or an
     * earlier one. Reads the add-on's saved state when there is one, and makes none. Not on the main thread.
     */
    fun pairingClickKnown(clickId: String): Boolean = store()?.string(K_PAIR_CLICK) == clickId

    /** The click [clickId] of a pairing link has had its answer: it isn't asked about again. Not on the main thread. */
    fun pairingClickAnswered(clickId: String) {
        store()?.put(K_PAIR_CLICK, clickId)
    }

    /**
     * A preview signed for this phone has just passed its check: the phone is in use as a preview phone, so its
     * pairing lasts [PAIRING_MS] from now (written at most once a day). State thread.
     */
    fun previewTaken() {
        val now = clock()
        if (!isPaired || pairedUntil - now > PAIRING_MS - RENEW_MS) return
        val until = now + PAIRING_MS
        pairedUntil = until
        store()?.put(K_PAIRED_UNTIL, until)
    }

    /** Tests only: as at launch. */
    fun resetForTests() {
        codeSwitch = null
        remembered = true
        active = null
        waking = false
        pairProbed = false
        checkedAsleep = false
        publishedSaid = false
        serverOffUntil = 0
        retryAt = 0
        safeModeUntil = 0
        pairedUntil = 0
        previewPhone = null
        offReason = OffReason.UNKNOWN
        refused = false
        refusal = null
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
        /** How long a phone stays a preview phone after it was paired or last took a preview: 90 days. */
        const val PAIRING_MS = 90 * 24 * 60 * 60 * 1000L
        private const val RENEW_MS = 24 * 60 * 60 * 1000L
        /** After the manifest said "off": the earliest next manifest call. */
        const val SERVER_OFF_MS = 60 * 60 * 1000L
        /** After the core refused a call (opted out, consent): the earliest next attempt to wake. */
        const val RETRY_MS = 30 * 1000L
        const val K_ENABLED = "enabled"
        const val K_MODE = "mode"
        const val K_KEY = "key"
        const val K_PAIRED_UNTIL = "paired_until"
        /** This phone's preview ID, and which SDK key (its fingerprint) the phone was paired with. */
        const val K_PREVIEW_ID = "preview_id"
        const val K_PAIRED_KEY = "paired_key"
        /** Pictures taken on this paired phone show the app's own values (the person chose so when pairing). */
        /** Kept with a pairing by an earlier version of the add-on. Never used: removed when a pairing is looked for. */
        private const val K_OLD_CHOICE = "show_values"
        private val PAIRING_KEYS = setOf(K_PAIRED_UNTIL, K_PREVIEW_ID, K_PAIRED_KEY)
        /** The last click of a pairing link the person was asked about. */
        const val K_PAIR_CLICK = "pair_click"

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
