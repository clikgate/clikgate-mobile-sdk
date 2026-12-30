package com.clikgate.messages.richpush

import android.content.Context
import com.clikgate.messages.internal.gate.Compatibility
import com.clikgate.messages.internal.layout.BlockAddOn
import com.clikgate.messages.richpush.internal.Host
import com.clikgate.messages.richpush.internal.Push
import com.clikgate.messages.richpush.internal.Settings
import com.clikgate.messages.richpush.internal.Taps

/**
 * Rich push designs: the pushes your team designs in Clikgate (a big image with buttons, a countdown, a progress bar,
 * a carousel), drawn on the phone by this add-on from the push's data.
 *
 * Call [install] once when the app starts, and hand every push to [handle] from your
 * `FirebaseMessagingService.onMessageReceived`:
 *
 * ```kotlin
 * override fun onMessageReceived(message: RemoteMessage) {
 *     if (Clikgate.isClikgateMessage(message.data)) return
 *     if (ClikgateRichPush.handle(this, message.data)) return
 *     // your own pushes
 * }
 * ```
 *
 * Each design is checked against your organisation's public signing keys (the ones given to
 * `ClikgateMessages.setSigningKeys`) before it is drawn. Whenever a design can't be drawn (no network, a picture that
 * didn't arrive, a signature that doesn't hold, a value that wasn't sent), the push's plain title and text are shown
 * instead, so a failed design still leaves the person with the push. Taps, buttons and dismissals are reported with
 * ids only: never the push's words, its values or anything about the person.
 */
public object ClikgateRichPush {
    /**
     * Starts the add-on: tells Clikgate that this app version can draw rich push designs (once per app version),
     * sends the taps waiting to be sent and takes off pushes whose flow is done. Safe to call from any thread, and
     * more than once.
     *
     * Returns false, and changes nothing, when the Clikgate Engage in the app isn't the version this add-on was made
     * for: the two are released together and always have the same version.
     */
    @JvmStatic
    public fun install(context: Context): Boolean {
        if (!compatible()) return false
        val app = context.applicationContext
        if (!installed) {
            installed = true
            Host.lane { Taps.engine(app).started(BUILT_FOR) }
        }
        return true
    }

    /** True when [data] is a push for this add-on: a design to draw, or the clean-up of one. */
    @JvmStatic
    public fun isRichPush(data: Map<String, *>?): Boolean = Push.isOurs(data)

    /**
     * Draws the push in [data] when it is one for this add-on, and returns true; returns false for any other push,
     * which is left to you. Call it from `onMessageReceived` (Firebase calls that off the main thread, and the
     * design is drawn before it returns, within the time Firebase gives). Called on the main thread, it shows the
     * plain version at once and draws the design in the background. A design push that can't be drawn here (one
     * this version can't read, or an add-on that doesn't match the app's Clikgate Engage) shows its plain title and
     * text.
     */
    @JvmStatic
    public fun handle(context: Context, data: Map<String, String>): Boolean {
        if (!Push.isOurs(data)) return false
        val push = try {
            Push.read(data)?.takeIf { compatible() }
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

    private fun compatible(): Boolean = try {
        BlockAddOn.version == BUILT_FOR
    } catch (_: Throwable) {
        false
    }

    /** The Clikgate Engage this add-on was compiled with. */
    private const val BUILT_FOR = Compatibility.ENGAGE
}
