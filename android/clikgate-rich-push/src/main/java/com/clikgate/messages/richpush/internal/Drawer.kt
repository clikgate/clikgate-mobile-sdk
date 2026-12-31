package com.clikgate.messages.richpush.internal

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.drawable.AdaptiveIconDrawable
import android.os.Build
import android.os.Bundle
import android.text.format.DateFormat
import android.view.View
import android.widget.RemoteViews
import com.clikgate.messages.internal.gate.SafeAction
import com.clikgate.messages.internal.manifest.Languages
import com.clikgate.messages.richpush.R
import java.util.Date

/**
 * Builds the notifications: the design, its "done" state, or the plain version. Only the platform's own notification
 * parts are used (and one small layout for a carousel's expanded view), so the phone's own look, light or dark, text
 * size and screen reader apply as they do to any notification.
 */
internal class Drawer(private val context: Context) {

    /**
     * True when a notification on [channel] would be seen: the app's notifications are allowed (Android 7 and later
     * can say) and the channel isn't turned off (Android 8 and later).
     */
    fun canShow(channel: String?): Boolean = try {
        val m = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        when {
            Build.VERSION.SDK_INT >= 24 && !m.areNotificationsEnabled() -> false
            Build.VERSION.SDK_INT >= 26 -> m.getNotificationChannel(channel(channel))?.importance != NotificationManager.IMPORTANCE_NONE
            else -> true
        }
    } catch (_: Throwable) {
        true
    }

    /** The plain version: the push's own title and text; a tap opens its link, else the app. */
    fun plain(push: Push.Draw): Notification {
        val open = push.fallbackLink?.let { Opening(KIND_LINK, it, null) }
        return builder(push.channel, false).setContentTitle(push.fallbackTitle).setContentText(push.fallbackText)
            .setStyle(Notification.BigTextStyle().bigText(push.fallbackText))
            .setContentIntent(tap(push, null, null, open))
            .setDeleteIntent(receiver(push, KIND_DISMISSED, null, 0))
            .build()
    }

    /** The signed "done" state that replaces a push ("Paid"): its title and text, no buttons, no sound. */
    fun done(push: Push, title: String, text: String): Notification =
        builder(null, true).setContentTitle(title).setContentText(text).setStyle(Notification.BigTextStyle().bigText(text))
            .setContentIntent(tap(push, null, null, null)).build()

    /** The design, showing picture [slide] of a carousel. [quiet]: it takes the place of the plain version. */
    fun rich(d: Design, push: Push.Draw, pictures: Map<String, Bitmap>, slide: Int, quiet: Boolean): Notification {
        val b = builder(push.channel, quiet).setContentTitle(d.title).setContentText(d.text)
            .setContentIntent(tap(push, null, null, opening(d.tap, d)))
            .setDeleteIntent(receiver(push, KIND_DISMISSED, null, 0))
        val image = d.image?.let { pictures[it.sha] }
        when (d.template) {
            Template.BIG_IMAGE -> {
                val style = Notification.BigPictureStyle().bigPicture(image).setSummaryText(d.text)
                // The picture shows big once the notification is opened up, and small beside it before
                style.bigLargeIcon(null as Bitmap?)
                b.setLargeIcon(image?.let { icon(it) }).setStyle(style)
            }
            Template.COUNTDOWN -> {
                b.setLargeIcon(image?.let { icon(it) }).setStyle(Notification.BigTextStyle().bigText(d.text))
                val now = System.currentTimeMillis()
                if (d.endsAtMs <= now) {
                    d.endedText?.let { b.setSubText(it) }
                } else {
                    b.setWhen(d.endsAtMs).setShowWhen(true)
                    if (Build.VERSION.SDK_INT >= 24) {
                        // The system's own countdown, ticking in the notification
                        b.setUsesChronometer(true).setChronometerCountDown(true)
                    } else {
                        b.setSubText(context.getString(R.string.clikgate_rich_push_ends_at, DateFormat.getTimeFormat(context).format(Date(d.endsAtMs))))
                    }
                    // Taken off once the time is up: a countdown never shows a time that has passed
                    if (Build.VERSION.SDK_INT >= 26) b.setTimeoutAfter(d.endsAtMs - now)
                }
            }
            Template.PROGRESS_BAR -> {
                b.setLargeIcon(image?.let { icon(it) }).setStyle(Notification.BigTextStyle().bigText(d.text))
                b.setProgress(100, d.progress, false)
                d.progressLabel?.let { b.setSubText(it) }
            }
            Template.CAROUSEL -> carousel(b, d, push, pictures, slide.coerceIn(0, d.slides.size - 1))
        }
        for (button in d.buttons) {
            val pi = when (button.kind) {
                "open" -> tap(push, button.id, null, opening(button.action, d))
                "remind_later" -> receiver(push, KIND_REMIND, button.id, button.remindHours)
                else -> receiver(push, KIND_ANSWER, button.id, 0, button.answer)
            }
            @Suppress("DEPRECATION")
            val action = Notification.Action.Builder(0, button.label, pi)
            // An answer is given only by whoever can unlock the phone (Android 12 and later)
            if (button.kind == "answer" && Build.VERSION.SDK_INT >= 31) action.setAuthenticationRequired(true)
            b.addAction(action.build())
        }
        return b.build()
    }

    private fun carousel(b: Notification.Builder, d: Design, push: Push.Draw, pictures: Map<String, Bitmap>, index: Int) {
        val s = d.slides[index]
        val picture = pictures[s.image.sha]
        val title = s.title ?: d.title
        if (Build.VERSION.SDK_INT < 24) {
            // Android 5 and 6: the first picture as a big picture, which a tap opens
            b.setStyle(Notification.BigPictureStyle().bigPicture(picture).setBigContentTitle(title).setSummaryText(d.text))
            b.setContentIntent(tap(push, null, s.id, opening(s.action ?: d.tap, d)))
            return
        }
        val v = RemoteViews(context.packageName, R.layout.clikgate_rich_push_carousel)
        v.setTextViewText(R.id.clikgate_rp_title, title)
        v.setTextViewText(R.id.clikgate_rp_text, d.text)
        v.setViewVisibility(R.id.clikgate_rp_text, if (d.text.isEmpty()) View.GONE else View.VISIBLE)
        v.setImageViewBitmap(R.id.clikgate_rp_image, picture)
        v.setContentDescription(R.id.clikgate_rp_image, title)
        val count = d.slides.size
        v.setTextViewText(R.id.clikgate_rp_count, context.getString(R.string.clikgate_rich_push_picture_of, index + 1, count))
        v.setOnClickPendingIntent(R.id.clikgate_rp_previous, receiver(push, KIND_SLIDE, null, (index - 1 + count) % count))
        v.setOnClickPendingIntent(R.id.clikgate_rp_next, receiver(push, KIND_SLIDE, null, (index + 1) % count))
        v.setOnClickPendingIntent(R.id.clikgate_rp_image, tap(push, null, s.id, opening(s.action ?: d.tap, d)))
        b.setLargeIcon(picture?.let { icon(it) }).setCustomBigContentView(v)
        b.setStyle(Notification.DecoratedCustomViewStyle())
    }

    private fun builder(channel: String?, quiet: Boolean): Notification.Builder {
        val b = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(context, channel(channel)) else {
            @Suppress("DEPRECATION")
            Notification.Builder(context).setPriority(Notification.PRIORITY_HIGH)
        }
        b.setSmallIcon(smallIcon()).setAutoCancel(true).setOnlyAlertOnce(true).setShowWhen(true)
        val color = Settings.color.takeIf { it != 0 } ?: meta()?.getInt(COLOR, 0)?.takeIf { it != 0 }?.let { res ->
            try {
                if (Build.VERSION.SDK_INT >= 23) context.getColor(res) else 0
            } catch (_: Throwable) {
                0
            }
        } ?: 0
        if (color != 0) b.setColor(color)
        @Suppress("DEPRECATION")
        if (quiet) {
            b.setDefaults(0).setSound(null).setVibrate(null)
        } else if (Build.VERSION.SDK_INT < 26) {
            // Before channels, a push alerts only with a sound or a vibration of its own
            b.setDefaults(Notification.DEFAULT_ALL)
        }
        return b
    }

    /**
     * The app's chosen icon, else Firebase's in the manifest, else the app's own. Android 8.0 can't draw an adaptive
     * icon there (its system bar stops working), and a notification needs an icon: a plain system one in both cases.
     */
    private fun smallIcon(): Int {
        val icon = Settings.smallIcon.takeIf { it != 0 } ?: meta()?.getInt(ICON, 0)?.takeIf { it != 0 } ?: context.applicationInfo.icon
        if (icon == 0) return android.R.drawable.ic_dialog_info
        if (Build.VERSION.SDK_INT == 26) {
            try {
                if (context.getDrawable(icon) is AdaptiveIconDrawable) return android.R.drawable.ic_dialog_info
            } catch (_: Throwable) {
                return android.R.drawable.ic_dialog_info
            }
        }
        return icon
    }

    /** The channel the push named, else the app's chosen one, else the one in its manifest, else the add-on's. */
    @android.annotation.TargetApi(26)
    private fun channel(named: String?): String {
        val m = context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        for (id in listOf(named, Settings.channel, meta()?.getString(CHANNEL_META))) {
            if (id != null && m.getNotificationChannel(id) != null) return id
        }
        if (m.getNotificationChannel(CHANNEL) == null) {
            m.createNotificationChannel(NotificationChannel(CHANNEL, context.getString(R.string.clikgate_rich_push_channel), NotificationManager.IMPORTANCE_HIGH))
        }
        return CHANNEL
    }

    /** What the app's manifest says for Firebase's own notifications (icon, colour, channel); null for nothing. */
    private fun meta(): Bundle? = try {
        context.packageManager.getApplicationInfo(context.packageName, PackageManager.GET_META_DATA).metaData
    } catch (_: Throwable) {
        null
    }

    private fun icon(b: Bitmap): Bitmap {
        val side = Pictures.ICON_SIDE
        if (maxOf(b.width, b.height) <= side) return b
        val scale = side.toFloat() / maxOf(b.width, b.height)
        return Bitmap.createScaledBitmap(b, maxOf(1, (b.width * scale).toInt()), maxOf(1, (b.height * scale).toInt()), true)
    }

    /** What a tap opens, worked out now from the checked action; null opens the app. */
    class Opening(@JvmField val kind: String, @JvmField val target: String, @JvmField val data: Map<String, String>?)

    private fun opening(action: SafeAction?, d: Design): Opening? {
        var a = action
        while (a != null) {
            val given = a.data.mapValues { Languages.fill(it.value, d.values, null) }
            val o = when (a.kind) {
                SafeAction.Kind.APP_PATH -> a.resolved(d.values)?.let { Opening(KIND_PATH, it, given) }
                SafeAction.Kind.APP_LINK -> a.resolved(d.values)?.let { Opening(KIND_LINK, it, null) }
                SafeAction.Kind.WEB -> a.resolved(d.values)?.let { Opening(KIND_WEB, it, null) }
                SafeAction.Kind.MESSAGE -> a.target?.let { Opening(KIND_MESSAGE, it, null) }
                SafeAction.Kind.CUSTOM -> a.target?.let { Opening(KIND_CUSTOM, it, given) }
                else -> null
            }
            if (o != null) return o
            a = a.fallback
        }
        return null
    }

    /** Opens what [open] says through the add-on's own screen, which notes the tap first. */
    private fun tap(push: Push, button: String?, slide: String?, open: Opening?): PendingIntent {
        val i = Intent(context, RichPushTap::class.java).setData(address(push.group, "tap/" + (button ?: "") + "/" + (slide ?: "")))
            .putExtras(extras(push)).putExtra(X_BUTTON, button).putExtra(X_SLIDE_ID, slide)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_HISTORY or Intent.FLAG_ACTIVITY_EXCLUDE_FROM_RECENTS)
        if (open != null) {
            i.putExtra(X_KIND, open.kind).putExtra(X_TARGET, open.target)
            open.data?.let { d -> i.putExtra(X_DATA, Bundle().also { b -> for ((k, v) in d) b.putString(k, v) }) }
        }
        return PendingIntent.getActivity(context, 0, i, flags())
    }

    private fun receiver(push: Push, kind: String, button: String?, number: Int, answer: String? = null): PendingIntent {
        val what = kind + "/" + (button ?: "") + "/" + number
        val i = Intent(context, RichPushReceiver::class.java).setPackage(context.packageName).setData(address(push.group, what))
            .putExtras(extras(push)).putExtra(X_KIND, kind).putExtra(X_BUTTON, button).putExtra(X_NUMBER, number).putExtra(X_ANSWER, answer)
        return PendingIntent.getBroadcast(context, 0, i, flags())
    }

    companion object {
        /** Each push is one notification: its tag is the push group, the id is always this. */
        const val ID = 0
        const val PREFIX = "clikgate.rp:"
        const val CHANNEL = "clikgate_rich_push"
        private const val ICON = "com.google.firebase.messaging.default_notification_icon"
        private const val COLOR = "com.google.firebase.messaging.default_notification_color"
        private const val CHANNEL_META = "com.google.firebase.messaging.default_notification_channel_id"
        const val KIND_DISMISSED = "dismissed"
        const val KIND_ANSWER = "answer"
        const val KIND_REMIND = "remind"
        const val KIND_SLIDE = "slide"
        const val KIND_PATH = "path"
        const val KIND_LINK = "link"
        const val KIND_WEB = "web"
        const val KIND_MESSAGE = "message"
        const val KIND_CUSTOM = "custom"
        const val X_KIND = "clikgate.rp.kind"
        const val X_TARGET = "clikgate.rp.target"
        const val X_DATA = "clikgate.rp.data"
        const val X_BUTTON = "clikgate.rp.button"
        const val X_SLIDE_ID = "clikgate.rp.slide"
        const val X_NUMBER = "clikgate.rp.number"
        const val X_ANSWER = "clikgate.rp.answer"
        const val X_PUSH = "clikgate.rp.push"

        fun tag(group: String): String = PREFIX + group

        fun flags(): Int = PendingIntent.FLAG_UPDATE_CURRENT or if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0

        /**
         * What tells one of the add-on's pending intents from another: the push group and what it is for. Never
         * opened: it only keeps two pushes' intents apart.
         */
        fun address(group: String, what: String): android.net.Uri = android.net.Uri.Builder().scheme("clikgate-rp").authority(group).path(what).build()

        /**
         * The push's own data, carried by its taps so a tap, a reminder or a carousel's next picture knows the push
         * again. It stays in the notification, with the system, as the push's text does; the add-on writes none of
         * it down.
         */
        fun extras(push: Push): Bundle {
            val data = Bundle()
            push.delivery?.let { data.putString(Push.DELIVERY, it) }
            data.putString(Push.GROUP, push.group)
            data.putString(Push.DESIGN, push.designId)
            data.putString(Push.VERSION, push.version.toString())
            push.variant?.let { data.putString(Push.VARIANT, it) }
            if (push is Push.Draw) {
                // A reminder isn't shown after the push's own end
                if (push.expiresMs != 0L) data.putString(Push.EXPIRES, (push.expiresMs / 1000).toString())
                data.putString(Push.TYPE, Push.DRAW)
                data.putString(Push.TITLE, push.fallbackTitle)
                data.putString(Push.TEXT, push.fallbackText)
                push.fallbackLink?.let { data.putString(Push.LINK, it) }
                push.channel?.let { data.putString(Push.CHANNEL, it) }
                val values = org.json.JSONObject(push.values as Map<*, *>)
                push.endsAt?.let { values.put("ends_at", it) }
                push.progress?.let { values.put("progress", it) }
                if (values.length() > 0) data.putString(Push.VALUES, values.toString())
            } else {
                data.putString(Push.TYPE, Push.CLEAN_UP)
                data.putString(Push.HOW, "done")
            }
            return Bundle().also { it.putBundle(X_PUSH, data) }
        }

        /** The push a tap carries, or null. */
        fun pushOf(intent: Intent): Push? = try {
            val data = intent.getBundleExtra(X_PUSH)
            if (data == null) null else Push.read(data.keySet().associateWith { data.getString(it) })
        } catch (_: Throwable) {
            null
        }
    }
}
