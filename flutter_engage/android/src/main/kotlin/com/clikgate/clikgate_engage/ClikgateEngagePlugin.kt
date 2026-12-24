package com.clikgate.clikgate_engage

import android.app.Activity
import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.StatFs
import android.util.Log
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.TimeZone

/**
 * The Android side of clikgate_engage: the few things only native code can tell the add-on or do for it. What
 * the app is to the phone (its package name, its name, its folders, how much memory and space there is, which
 * network it is on, how far a time zone is from UTC), and opening a web page that the add-on's own check has
 * already passed. A page of the app, or a link on the app's own scheme, never comes here: it is handed to the
 * app's own handler in Dart, inside the app. No message logic lives here: everything else is Dart.
 */
class ClikgateEngagePlugin : FlutterPlugin, MethodChannel.MethodCallHandler, ActivityAware {
    private var context: Context? = null
    private var activity: Activity? = null
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        context = null
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val app = context
        if (app == null) {
            result.success(null)
            return
        }
        try {
            when (call.method) {
                "facts" -> result.success(facts(app))
                "freeBytes" -> result.success(StatFs(app.cacheDir.absolutePath).availableBytes)
                "network" -> result.success(network(app))
                "ownsScheme" -> result.success(owns(app, call.arguments as? String))
                "open" -> result.success(open(app, call.argument<Int>("how") ?: -1, call.argument<String>("address")))
                "zoneOffset" -> result.success(zoneOffset(call.argument<String>("zone"), call.argument<Number>("at")))
                "log" -> {
                    // The one line that says why the add-on didn't start or paused itself; never anything of a message
                    Log.w(TAG, (call.arguments as? String ?: "").take(300))
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (_: Throwable) {
            // Whatever goes wrong here is answered as "can't tell": the Dart side then takes the safe way
            result.success(null)
        }
    }

    private fun facts(app: Context): Map<String, Any?> {
        val manager = app.getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager
        return mapOf(
            "platform" to "android",
            // The app's own name on this phone: a signed message says which apps it is for by this
            "identifier" to app.packageName,
            // Kept for good and never in a backup; and the cache, which the system may empty
            "durable" to app.noBackupFilesDir.absolutePath,
            "cache" to app.cacheDir.absolutePath,
            "lowMemory" to (manager == null || manager.isLowRamDevice || manager.memoryClass <= 128),
            "model" to (Build.MANUFACTURER + " " + Build.MODEL).trim(),
            "system" to (Build.VERSION.RELEASE ?: ""),
            // The app's own name, for the question asked before this phone is paired as a preview phone
            "name" to app.applicationInfo.loadLabel(app.packageManager).toString(),
            // The app's own version, for messages meant for some versions of the app only
            "version" to (runCatching { app.packageManager.getPackageInfo(app.packageName, 0).versionName }.getOrNull() ?: ""),
        )
    }

    /** Seconds east of UTC in the time zone [zone] at [at] (milliseconds since 1970); null for a zone the phone doesn't know. */
    private fun zoneOffset(zone: String?, at: Number?): Int? {
        if (zone == null || at == null) return null
        val found = TimeZone.getTimeZone(zone)
        // An unknown name comes back as GMT under another name
        if (found.id != zone) return null
        return found.getOffset(at.toLong()) / 1000
    }

    /** 0: no network. 1: a metered one (mobile data). 2: one that isn't (Wi-Fi). */
    private fun network(app: Context): Int {
        val manager = app.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return 1
        try {
            if (Build.VERSION.SDK_INT >= 23) {
                val active = manager.activeNetwork ?: return 0
                val abilities = manager.getNetworkCapabilities(active) ?: return 0
                if (!abilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) return 0
                return if (abilities.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)) 2 else 1
            }
            @Suppress("DEPRECATION")
            val info = manager.activeNetworkInfo
            @Suppress("DEPRECATION")
            if (info == null || !info.isConnected) return 0
            return if (manager.isActiveNetworkMetered) 1 else 2
        } catch (_: SecurityException) {
            // The app took the network-state permission out: treated as mobile data, the careful answer
            return 1
        }
    }

    /** True when a link on [scheme] is one this app itself handles. */
    private fun owns(app: Context, scheme: String?): Boolean {
        if (scheme == null || !SCHEME.matches(scheme)) return false
        val probe = Intent(Intent.ACTION_VIEW, Uri.parse("$scheme://clikgate"))
            .addCategory(Intent.CATEGORY_BROWSABLE)
            .setPackage(app.packageName)
        return app.packageManager.queryIntentActivities(probe, PackageManager.MATCH_DEFAULT_ONLY).isNotEmpty()
    }

    /**
     * Opens the web page [address], which the add-on's action check has passed. [how] 1: in a browser tab inside
     * the app. 2: in the phone's browser. Only `https`; anything else opens nothing.
     */
    private fun open(app: Context, how: Int, address: String?): Boolean {
        val uri = Uri.parse(address ?: return false)
        if (uri.scheme?.lowercase() != "https" || (how != 1 && how != 2)) return false
        val from: Context = activity ?: app
        if (start(from, web(uri, how == 1, true))) return true
        // No browser entry on this phone: a browser app is named outright. The page never goes out as an open web
        // link, which this app's own link handler could take back.
        val browser = browser(app) ?: return false
        return start(from, web(uri, how == 1, false).setPackage(browser))
    }

    /** A browser on the phone that isn't this app: the default one when there is one, else any. */
    private fun browser(app: Context): String? = try {
        val pm = app.packageManager
        val probe = Intent(Intent.ACTION_VIEW, Uri.parse("https://example.invalid/")).addCategory(Intent.CATEGORY_BROWSABLE)
        val first = pm.resolveActivity(probe, PackageManager.MATCH_DEFAULT_ONLY)?.activityInfo?.packageName
        val all = pm.queryIntentActivities(probe, if (Build.VERSION.SDK_INT >= 23) PackageManager.MATCH_ALL else 0)
            .map { it.activityInfo.packageName }.filter { it != app.packageName }
        if (first in all) first else all.firstOrNull()
    } catch (_: Exception) {
        null
    }

    /**
     * A web page in a browser, whichever app the address belongs to: a tab inside the app (Custom Tabs, asked for
     * without the library) or the browser itself, found by the phone's browser entry. Some phones' browsers have
     * no such entry: then the caller names a browser app itself.
     */
    private fun web(uri: Uri, inApp: Boolean, browserEntry: Boolean): Intent {
        val intent = Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE)
        if (browserEntry) intent.selector = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_APP_BROWSER)
        if (inApp) {
            val extras = Bundle()
            extras.putBinder(CUSTOM_TABS_SESSION, null)
            intent.putExtras(extras)
        }
        return intent
    }

    private fun start(from: Context, intent: Intent): Boolean = try {
        if (from !is Activity) intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        from.startActivity(intent)
        true
    } catch (_: Throwable) {
        false
    }

    private companion object {
        const val CHANNEL = "com.clikgate/engage_messages"
        const val TAG = "ClikgateEngage"
        const val CUSTOM_TABS_SESSION = "android.support.customtabs.extra.SESSION"
        val SCHEME = Regex("[a-z][a-z0-9+.-]{0,62}")
    }
}
