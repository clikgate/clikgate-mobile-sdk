package com.clikgate.richpush

import android.content.Context
import com.clikgate.richpush.internal.Host
import com.clikgate.richpush.internal.Push
import com.clikgate.richpush.internal.Settings
import com.clikgate.richpush.internal.Taps

/**
 * Rich push designs: the pushes your team designs in Clikgate (a big image with buttons, a countdown, a progress bar,
 * a carousel), drawn on the phone by this add-on from the push's data.
 *
 * It needs only the Clikgate SDK. Call [install] once when the app starts, with your organisation's public signing
 * keys (the `cgpk_…` keys from the dashboard, the same ones Clikgate Engage takes), and hand every push to [handle]
 * from your `FirebaseMessagingService.onMessageReceived`:
 *
 * ```kotlin
 * override fun onMessageReceived(message: RemoteMessage) {
 *     if (Clikgate.isClikgateMessage(message.data)) return
 *     if (ClikgateRichPush.handle(this, message.data)) return
 *     // your own pushes
 * }
 * ```
 *
 * Each design is checked against those keys before it is drawn. Whenever a design can't be drawn (no network, a picture that
 * didn't arrive, a signature that doesn't hold, a value that wasn't sent), the push's plain title and text are shown
 * instead, so a failed design still leaves the person with the push. Taps, buttons and dismissals are reported with
 * ids only: never the push's words, its values or anything about the person.
 */
public object ClikgateRichPush {
    /**
     * Starts the add-on with your organisation's public signing keys ([signingKeys], `cgpk_…`): tells Clikgate that
     * this app version can draw rich push designs (once per app version), sends the taps waiting to be sent and takes
     * off pushes whose flow is done. Safe to call from any thread, and more than once. The keys are kept on the phone
     * (they are public), and so is what the Clikgate SDK gives for its calls (the SDK key, the API address and the
     * installation; never the identity token or the user id). A push that starts the app before your code has
     * configured the Clikgate SDK is then drawn and reported all the same, unless the person opted out or didn't
     * consent.
     *
     * Returns false, and draws no design, when none of [signingKeys] is a signing key.
     */
    @JvmStatic
    public fun install(context: Context, signingKeys: List<String>): Boolean {
        val keys = signingKeys.filter { it.startsWith("cgpk_") }.distinct().take(MAX_KEYS)
        if (keys.isEmpty()) return false
        Settings.keys = keys
        val app = context.applicationContext
        Host.lane {
            val engine = Taps.engine(app)
            synchronized(engine.store.lock) { engine.store.keepKeys(keys) }
            if (!installed) {
                installed = true
                engine.started(VERSION)
            }
        }
        return true
    }

    /**
     * What a tap does with a design's "another in-app message" or custom action: [handler] is given the action's
     * type (`message` or `custom`), its target (the message id or your action's key) and its values, on the main
     * thread, once the app is open, and returns true when it handled it. Without a handler such a tap opens the app,
     * and the action is kept (in memory, for a minute) for the handler the app sets as it starts.
     * A page of your app opens through your `Clikgate.onDeepLink` listener, and a web page in the browser, with no
     * handler needed.
     */
    @JvmStatic
    public fun setOnAction(handler: ((type: String, target: String, values: Map<String, String>) -> Boolean)?) {
        Settings.onAction = handler
        if (handler != null) Host.handlerSet(handler)
    }

    /** True when [data] is a push for this add-on: a design to draw, or the clean-up of one. */
    @JvmStatic
    public fun isRichPush(data: Map<String, *>?): Boolean = Push.isOurs(data)

    /**
     * Draws the push in [data] when it is one for this add-on, and returns true; returns false for any other push,
     * which is left to you. Call it from `onMessageReceived` (Firebase calls that off the main thread, and the
     * design is drawn before it returns, within the time Firebase gives). Called on the main thread, it shows the
     * plain version at once and draws the design in the background. A design push this version can't read shows
     * its plain title and text.
     */
    @JvmStatic
    public fun handle(context: Context, data: Map<String, String>): Boolean {
        if (!Push.isOurs(data)) return false
        val push = try {
            Push.read(data)
        } catch (_: Throwable) {
            null
        }
        val engine = Taps.engine(context)
        if (push == null) {
            try {
                Push.plainOnly(data)?.let { engine.plainOnly(it) }
            } catch (_: Throwable) {
            }
            return true
        }
        if (Host.isMain()) {
            Host.lane { engine.handle(push) }
        } else {
            try {
                engine.handle(push)
            } catch (_: Throwable) {
            }
        }
        return true
    }

    /**
     * The notification channel the add-on posts to. Without one it uses the channel named in your manifest for
     * Firebase (`com.google.firebase.messaging.default_notification_channel_id`), else a channel of its own.
     */
    @JvmStatic
    public fun setNotificationChannel(channelId: String?) {
        Settings.channel = channelId?.takeIf { it.isNotEmpty() }
    }

    /**
     * The small icon of the add-on's notifications (a white-on-transparent drawable). Without one it uses the icon
     * named in your manifest for Firebase (`com.google.firebase.messaging.default_notification_icon`), else the
     * app's icon.
     */
    @JvmStatic
    public fun setSmallIcon(iconRes: Int) {
        Settings.smallIcon = iconRes
    }

    /** The accent colour of the add-on's notifications (ARGB), unless a design names its own; 0 for the system's. */
    @JvmStatic
    public fun setColor(color: Int) {
        Settings.color = color
    }

    @Volatile
    private var installed = false

    /** This add-on's version, as Clikgate is told it. */
    private const val VERSION = BuildConfig.VERSION
    private const val MAX_KEYS = 8
}
