package com.clikgate.richpush.internal

import android.app.Activity
import android.app.AlarmManager
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import com.clikgate.richpush.internal.kit.CoreBridge
import com.clikgate.richpush.internal.kit.Threads
import org.json.JSONObject

/**
 * The add-on's screen for a tap on a push, one of its buttons or a carousel's picture: it shows nothing. It notes
 * the tap, takes the push off and opens what the signed design said (a page of this app, an https page, what the
 * app's own handler does with an in-app message or a custom action, or the app), then closes. A screen of its own, not a receiver, so the page opens
 * straight from the tap as Android asks.
 */
internal class RichPushTap : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        try {
            val push = Drawer.pushOf(intent)
            if (push != null) {
                (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(Drawer.tag(push.group), Drawer.ID)
                val button = intent.getStringExtra(Drawer.X_BUTTON)
                val extra = JSONObject()
                if (button != null) extra.put("button_id", button) else intent.getStringExtra(Drawer.X_SLIDE_ID)?.let { extra.put("slide_id", it) }
                Taps.note(applicationContext, push, if (button != null) "rich_push_button" else "rich_push_opened", extra)
            }
            val data = intent.getBundleExtra(Drawer.X_DATA)?.let { b -> b.keySet().associateWith { b.getString(it) ?: "" } } ?: emptyMap()
            Taps.open(applicationContext, intent.getStringExtra(Drawer.X_KIND), intent.getStringExtra(Drawer.X_TARGET), data)
        } catch (_: Throwable) {
            Taps.launch(applicationContext)
        }
        finish()
    }
}

/** Answers, reminders, dismissals and a carousel's arrows. */
internal class RichPushReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val push = Drawer.pushOf(intent) as? Push.Draw ?: return
        val kind = intent.getStringExtra(Drawer.X_KIND)
        val app = context.applicationContext
        val button = intent.getStringExtra(Drawer.X_BUTTON)
        when (kind) {
            Drawer.KIND_ANSWER, Drawer.KIND_REMIND -> {
                (app.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(Drawer.tag(push.group), Drawer.ID)
                val extra = JSONObject().put("button_id", button)
                intent.getStringExtra(Drawer.X_ANSWER)?.let { extra.put("answer", it) }
                Taps.note(app, push, "rich_push_button", extra)
                // "Remind me later": the same push again after the hours the design names, from the phone alone
                if (kind == Drawer.KIND_REMIND) Taps.remind(app, intent, intent.getIntExtra(Drawer.X_NUMBER, 24))
                return
            }
            Drawer.KIND_DISMISSED -> {
                Taps.note(app, push, "rich_push_dismissed", null)
                return
            }
            Drawer.KIND_SLIDE, Taps.KIND_DUE -> Unit
            else -> return
        }
        // A carousel's arrow or a reminder that is due: drawn again from what the phone holds
        val pending = goAsync()
        val finished = java.util.concurrent.atomic.AtomicBoolean(false)
        val done = { if (finished.compareAndSet(false, true)) pending.finish() }
        val queued = Threads.onWork {
            try {
                val slide = kind == Drawer.KIND_SLIDE
                Taps.redraw(app, push, if (slide) intent.getIntExtra(Drawer.X_NUMBER, 0) else 0, slide)
            } catch (_: Throwable) {
            } finally {
                done()
            }
        }
        if (!queued) done()
    }
}

internal object Taps {
    const val KIND_DUE = "due"

    @Volatile
    private var engine: Engine? = null

    fun engine(context: Context): Engine = engine ?: synchronized(this) { engine ?: Engine(context.applicationContext).also { engine = it } }

    /** Notes an event of [push] (ids only) and sends what waits. */
    fun note(context: Context, push: Push, type: String, extra: JSONObject?) {
        val app = context.applicationContext
        Threads.onWork {
            val e = engine(app)
            val ctx = Net().context(3_000L)
            e.event(ctx, type, push, extra)
            if (ctx != null) e.flush(ctx, System.currentTimeMillis() + 8_000L)
        }
    }

    /** The design again, showing picture [index] ([quiet]: a carousel's arrow), or as a reminder that sounds. */
    fun redraw(context: Context, push: Push.Draw, index: Int, quiet: Boolean) {
        val e = engine(context)
        val ready = e.held(push)
        val n = when {
            ready != null -> e.drawer.rich(ready.design, push, ready.pictures, index, quiet)
            quiet -> return
            else -> e.drawer.plain(push)
        }
        (context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).notify(Drawer.tag(push.group), Drawer.ID, n)
    }

    /** Shows the push of [intent] again in [hours] (an inexact alarm: no exact-alarm permission, no network). */
    fun remind(context: Context, intent: Intent, hours: Int) {
        val again = Intent(context, RichPushReceiver::class.java).setPackage(context.packageName)
            .putExtras(intent.extras ?: Bundle()).putExtra(Drawer.X_KIND, KIND_DUE)
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0
        val pi = PendingIntent.getBroadcast(context, (intent.getBundleExtra(Drawer.X_PUSH)?.getString(Push.GROUP) + "/due").hashCode(), again, flags)
        try {
            (context.getSystemService(Context.ALARM_SERVICE) as AlarmManager).set(AlarmManager.RTC_WAKEUP, System.currentTimeMillis() + hours.coerceIn(1, 72) * 3_600_000L, pi)
        } catch (_: Throwable) {
        }
    }

    /** Opens what a tap names; anything that can't be opened opens the app. Main thread. */
    fun open(context: Context, kind: String?, target: String?, data: Map<String, String>) {
        val opened = target != null && when (kind) {
            // A page of this app by its path: the app opens, and the path goes to its own deep link handler
            Drawer.KIND_PATH -> launch(context) && deliver(target, data, 0)
            // A page of this app by an address: only this app may take it
            Drawer.KIND_LINK -> start(context, Intent(Intent.ACTION_VIEW, Uri.parse(target)).setPackage(context.packageName))
            Drawer.KIND_WEB -> target.startsWith("https://") && start(context, Intent(Intent.ACTION_VIEW, Uri.parse(target)).addCategory(Intent.CATEGORY_BROWSABLE))
            // Another in-app message or the app's own action: the app's handler, when it set one
            Drawer.KIND_MESSAGE -> handled(context, "message", target, data)
            Drawer.KIND_CUSTOM -> handled(context, "custom", target, data)
            else -> false
        }
        if (!opened) launch(context)
    }

    /** Hands [path] to the app's `Clikgate.onDeepLink` listener once the app has set it (it may still be starting). */
    private fun deliver(path: String, data: Map<String, String>, tries: Int): Boolean {
        if (CoreBridge.hasListener()) return CoreBridge.deliver(path, HashMap<String, Any?>(data)) || true
        if (tries < 10) Threads.postMain({ deliver(path, data, tries + 1) }, 300)
        return true
    }

    /** The app opens, and its handler is given [type] and [target] once it is running; false without a handler. */
    private fun handled(context: Context, type: String, target: String, data: Map<String, String>): Boolean {
        val handler = Settings.onAction ?: return false
        if (!launch(context)) return false
        Threads.postMain({ handler(type, target, data) })
        return true
    }

    fun launch(context: Context): Boolean = context.packageManager.getLaunchIntentForPackage(context.packageName)?.let { start(context, it) } == true

    private fun start(context: Context, i: Intent): Boolean = try {
        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (i.resolveActivity(context.packageManager) == null) false else {
            context.startActivity(i)
            true
        }
    } catch (_: Throwable) {
        false
    }
}
