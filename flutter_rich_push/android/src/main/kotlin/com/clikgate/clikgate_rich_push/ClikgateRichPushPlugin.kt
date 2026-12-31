package com.clikgate.clikgate_rich_push

import android.content.Context
import com.clikgate.richpush.ClikgateRichPush
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Android side of clikgate_rich_push: passes `install` and `handle` to the native rich push add-on for apps without
 * native Clikgate Engage (com.clikgate:clikgate-rich-push-core), which checks, fetches and draws the designs, and
 * hands Dart the taps that open an in-app message or the app's own action. No logic of its own; never throws.
 * Attached in every Flutter engine, so a background message handler can call it too.
 */
class ClikgateRichPushPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null
    private var context: Context? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "com.clikgate/rich_push").also { it.setMethodCallHandler(this) }
        // Taken from the first engine on, so a tap that starts the app waits here until Dart listens
        ClikgateRichPush.setOnAction(::forward)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        if (listening === channel) listening = null
        channel = null
        context = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val context = context ?: return result.success(false)
        val answer = try {
            when (call.method) {
                "install" -> ClikgateRichPush.install(
                    context,
                    call.argument<List<*>>("signingKeys").orEmpty().filterIsInstance<String>(),
                )
                // FCM data is a map of strings: anything else isn't part of a push and is left out
                "handle" -> ClikgateRichPush.handle(
                    context,
                    (call.argument<Map<*, *>>("data") ?: emptyMap<Any, Any>())
                        .mapNotNull { (k, v) -> if (k is String && v is String) k to v else null }
                        .toMap(),
                )
                "listen" -> {
                    listening = if (call.argument<Boolean>("on") == true) channel else null
                    // A tap from the last minute that came before anyone listened
                    val waiting = held
                    held = null
                    if (waiting != null && System.currentTimeMillis() - heldAt < 60_000L) listening?.invokeMethod("action", waiting)
                    true
                }
                else -> return result.notImplemented()
            }
        } catch (_: Throwable) {
            false
        }
        result.success(answer)
    }

    private companion object {
        /** The channel of the engine whose Dart code listens for taps (the app's own, not a background one). */
        @JvmField @Volatile var listening: MethodChannel? = null

        /** The last tap that came while nobody listened, and when (main thread only). */
        @JvmField var held: Map<String, Any>? = null
        @JvmField var heldAt = 0L

        /**
         * A tap on an in-app message or custom action, on the main thread: handed to Dart, which handles it. Before
         * Dart listens (the app is still starting) it is kept, and handed over when Dart does.
         */
        fun forward(type: String, target: String, values: Map<String, String>): Boolean {
            val tap = mapOf("type" to type, "target" to target, "values" to values)
            val channel = listening
            if (channel != null) channel.invokeMethod("action", tap) else {
                held = tap
                heldAt = System.currentTimeMillis()
            }
            return true
        }
    }
}
