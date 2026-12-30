package com.clikgate.clikgate_rich_push

import android.content.Context
import com.clikgate.messages.richpush.ClikgateRichPush
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Android side of clikgate_rich_push: passes `install` and `handle` to the native rich push add-on
 * (com.clikgate:clikgate-engage-rich-push), which checks, fetches and draws the designs. No logic of its own; never throws.
 * Attached in every Flutter engine, so a background message handler can call it too.
 */
class ClikgateRichPushPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    private var channel: MethodChannel? = null
    private var context: Context? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "com.clikgate/rich_push").also { it.setMethodCallHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        context = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val context = context ?: return result.success(false)
        val answer = try {
            when (call.method) {
                // The add-on takes the signing keys from the native Clikgate Engage
                "install" -> ClikgateRichPush.install(context)
                // FCM data is a map of strings: anything else isn't part of a push and is left out
                "handle" -> ClikgateRichPush.handle(
                    context,
                    (call.argument<Map<*, *>>("data") ?: emptyMap<Any, Any>())
                        .mapNotNull { (k, v) -> if (k is String && v is String) k to v else null }
                        .toMap(),
                )
                else -> return result.notImplemented()
            }
        } catch (_: Throwable) {
            false
        }
        result.success(answer)
    }
}
