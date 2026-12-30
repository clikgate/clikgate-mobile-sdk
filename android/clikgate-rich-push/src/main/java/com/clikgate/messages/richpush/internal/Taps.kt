package com.clikgate.messages.richpush.internal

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
import com.clikgate.messages.internal.gate.CoreBridge
import java.util.Calendar
import java.util.concurrent.atomic.AtomicBoolean
import org.json.JSONObject

/**
 * The add-on's screen for a tap on a push, one of its buttons or a carousel's picture: it shows nothing. It notes
 * the tap, takes the push off and opens what the signed design said (a page of this app, an https page, an in-app
 * message, the app's own action, or the app), then closes. A screen of its own, not a receiver, so the page opens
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

/**
 * Answers, reminders, dismissals and a carousel's arrows. Each keeps the broadcast open while its work runs, and
 * gives it back within the time Android allows a receiver, whatever the work is doing.
 */
internal class RichPushReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val push = Drawer.pushOf(intent) as? Push.Draw ?: return
        val kind = intent.getStringExtra(Drawer.X_KIND) ?: return
        if (kind !in KINDS) return
        val app = context.applicationContext
        val pending = goAsync()
        val finished = AtomicBoolean(false)
        val done = {
            if (finished.compareAndSet(false, true)) {
                try {
                    pending.finish()
                } catch (_: Throwable) {
                }
            }
        }
        Host.main(Taps.RECEIVER_MS) { done() }
        val queued = Host.work {
            try {
                Taps.received(app, intent, push, kind)
            } catch (_: Throwable) {
            } finally {
                done()
            }
        }
        if (!queued) done()
    }

    private companion object {
        val KINDS = setOf(Drawer.KIND_ANSWER, Drawer.KIND_REMIND, Drawer.KIND_DISMISSED, Drawer.KIND_SLIDE, Taps.KIND_DUE)
    }
}

internal object Taps {
    const val KIND_DUE = "due"

    /** A receiver gives its broadcast back by then (Android allows about 10 seconds). */
    const val RECEIVER_MS = 8_000L

    /** Reminders aren't shown at night: one due between 21:00 and 07:00 (the phone's time) waits for the morning. */
    private const val NIGHT_FROM = 21
    private const val MORNING = 7

    @Volatile
    private var engine: Engine? = null

    fun engine(context: Context): Engine = engine ?: synchronized(this) { engine ?: Engine(context.applicationContext).also { engine = it } }

    /** Tests only: the engine taps and receivers use. */
    fun use(e: Engine?) {
        engine = e
    }

    /** What a receiver was asked to do. Short work: what is to be sent is written down first, and sent after. */
    fun received(context: Context, intent: Intent, push: Push.Draw, kind: String) {
        val e = engine(context)
        when (kind) {
            Drawer.KIND_ANSWER, Drawer.KIND_REMIND -> {
                (context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(Drawer.tag(push.group), Drawer.ID)
                val extra = JSONObject().put("button_id", intent.getStringExtra(Drawer.X_BUTTON))
                intent.getStringExtra(Drawer.X_ANSWER)?.let { extra.put("answer", it) }
                e.event("rich_push_button", push, extra)
                // "Remind me later": the same push again after the hours the design names, from the phone alone
                if (kind == Drawer.KIND_REMIND) remind(context, push, intent.getIntExtra(Drawer.X_NUMBER, 24))
                send(context)
            }
            Drawer.KIND_DISMISSED -> {
                e.event("rich_push_dismissed", push, null)
                send(context)
            }
            Drawer.KIND_SLIDE -> redraw(context, push, intent.getIntExtra(Drawer.X_NUMBER, 0))
            KIND_DUE -> due(context, push)
        }
    }

    /** Notes an event of [push] (ids only) and sends what waits. */
    fun note(context: Context, push: Push, type: String, extra: JSONObject?) {
        val app = context.applicationContext
        Host.work {
            engine(app).event(type, push, extra)
            send(app)
        }
    }

    /** Sends what waits, off the threads that serve taps. */
    private fun send(context: Context) {
        Host.lane {
            val e = engine(context)
            val ctx = e.net.context(3_000L) ?: return@lane
            e.flush(ctx, System.currentTimeMillis() + 8_000L)
        }
    }

    /** A carousel's arrow: the design again, quietly, showing picture [index]; nothing changes when it can't be. */
    fun redraw(context: Context, push: Push.Draw, index: Int) {
        val e = engine(context)
        val ready = e.held(push, index) as? Engine.Ready ?: return
        notify(context, push, e.drawer.rich(ready.design, push, ready.pictures, index, true))
    }

    /**
     * A reminder that is due: shown again, with sound, unless the push was cleaned up meanwhile, its own end passed,
     * its signed time or its countdown is over, or the app's notifications are off. Without the design, the plain
     * version.
     */
    fun due(context: Context, push: Push.Draw) {
        val e = engine(context)
        val now = e.now()
        synchronized(e.store.lock) { e.store.dropReminder(push.group) }
        if (synchronized(e.store.lock) { e.store.dismissed(push.group, now) }) return
        if (push.expiresMs != 0L && now >= push.expiresMs) return
        // An alarm held back by the phone can come at night: it waits for the morning
        val morning = outsideNight(now)
        if (morning > now) return arm(context, push, morning)
        if (!e.drawer.canShow(push.channel)) return
        val n = when (val got = e.held(push)) {
            is Engine.Ready -> {
                if (got.design.template == Template.COUNTDOWN && got.design.endsAtMs <= now) return
                e.drawer.rich(got.design, push, got.pictures, 0, false)
            }
            Fallback.EXPIRED -> return
            else -> e.drawer.plain(push)
        }
        notify(context, push, n)
    }

    private fun notify(context: Context, push: Push, n: android.app.Notification) {
        (context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).notify(Drawer.tag(push.group), Drawer.ID, n)
    }

    /**
     * Shows [push] again in [hours] (an inexact alarm: no exact-alarm permission, no network), moved to the morning
     * when that falls at night. It is written down too, so it is set again at the next app start when the phone
     * restarted or the app was stopped meanwhile.
     */
    fun remind(context: Context, push: Push.Draw, hours: Int) {
        arm(context, push, outsideNight(engine(context).now() + hours.coerceIn(1, 72) * 3_600_000L))
    }

    private fun arm(context: Context, push: Push.Draw, atMs: Long) {
        val data = Drawer.extras(push).getBundle(Drawer.X_PUSH) ?: return
        val o = JSONObject()
        for (k in data.keySet()) data.getString(k)?.let { o.put(k, it) }
        val e = engine(context)
        synchronized(e.store.lock) { e.store.keepReminder(push.group, atMs, o) }
        val again = dueIntent(context, push.group).putExtra(Drawer.X_PUSH, data).putExtra(Drawer.X_KIND, KIND_DUE)
        try {
            (context.getSystemService(Context.ALARM_SERVICE) as AlarmManager)
                .set(AlarmManager.RTC_WAKEUP, atMs, PendingIntent.getBroadcast(context, 0, again, Drawer.flags()))
        } catch (_: Throwable) {
        }
    }

    private fun dueIntent(context: Context, group: String): Intent =
        Intent(context, RichPushReceiver::class.java).setPackage(context.packageName).setData(Drawer.address(group, KIND_DUE))

    /** Calls off the reminder of [group], set or written down. */
    fun cancelReminder(context: Context, group: String) {
        try {
            val flags = PendingIntent.FLAG_NO_CREATE or if (Build.VERSION.SDK_INT >= 23) PendingIntent.FLAG_IMMUTABLE else 0
            PendingIntent.getBroadcast(context, 0, dueIntent(context, group), flags)?.let { pi ->
                (context.getSystemService(Context.ALARM_SERVICE) as AlarmManager).cancel(pi)
                pi.cancel()
            }
        } catch (_: Throwable) {
        }
        val e = engine(context)
        synchronized(e.store.lock) { e.store.dropReminder(group) }
    }

    /**
     * At app start: the reminders written down are set again (a restart or a stopped app loses alarms); one that
     * became due meanwhile is shown now.
     */
    fun rearm(context: Context, e: Engine) {
        val all = synchronized(e.store.lock) { e.store.reminders() }
        val now = e.now()
        for (group in all.keys().asSequence().toList()) {
            val r = all.optJSONObject(group) ?: continue
            val data = r.optJSONObject("push") ?: continue
            val map = HashMap<String, Any?>()
            for (k in data.keys()) map[k] = data.opt(k) as? String
            val push = Push.read(map, now) as? Push.Draw
            if (push == null) {
                synchronized(e.store.lock) { e.store.dropReminder(group) }
                continue
            }
            val at = r.optLong("at")
            if (at <= now) due(context, push) else arm(context, push, at)
        }
    }

    /** [ms], or 07:00 after it when it falls between 21:00 and 07:00 on the phone's clock. */
    fun outsideNight(ms: Long): Long {
        val c = Calendar.getInstance()
        c.timeInMillis = ms
        val hour = c.get(Calendar.HOUR_OF_DAY)
        if (hour in MORNING until NIGHT_FROM) return ms
        if (hour >= NIGHT_FROM) c.add(Calendar.DAY_OF_YEAR, 1)
        c.set(Calendar.HOUR_OF_DAY, MORNING)
        c.set(Calendar.MINUTE, 0)
        c.set(Calendar.SECOND, 0)
        c.set(Calendar.MILLISECOND, 0)
        return c.timeInMillis
    }

    /** Opens what a tap names; anything that can't be opened opens the app. Main thread. */
    fun open(context: Context, kind: String?, target: String?, data: Map<String, String>) {
        val opened = target != null && when (kind) {
            // A page of this app by its path: the app opens, and the path goes to its own deep link handler
            Drawer.KIND_PATH -> launch(context) && deliver(target, data, 0)
            // A page of this app by an address: only this app may take it
            Drawer.KIND_LINK -> start(context, Intent(Intent.ACTION_VIEW, Uri.parse(target)).setPackage(context.packageName))
            Drawer.KIND_WEB -> target.startsWith("https://") && start(context, Intent(Intent.ACTION_VIEW, Uri.parse(target)).addCategory(Intent.CATEGORY_BROWSABLE))
            Drawer.KIND_MESSAGE -> Host.message(context, target, data)
            Drawer.KIND_CUSTOM -> Host.custom(context, target, data)
            else -> false
        }
        if (!opened) launch(context)
    }

    /**
     * Hands [path] to the app's `Clikgate.onDeepLink` listener once the app has set it (it may still be starting:
     * up to 10 seconds, as long as an in-app message is waited for).
     */
    private fun deliver(path: String, data: Map<String, String>, tries: Int): Boolean {
        if (CoreBridge.hasListener()) return CoreBridge.deliver(path, HashMap<String, Any?>(data)) || true
        if (tries < 33) Host.main(300L) { deliver(path, data, tries + 1) }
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
