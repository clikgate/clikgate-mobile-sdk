// Stand-in for the public API of com.clikgate:clikgate-rich-push-core, which the Flutter bridge calls.
// scripts/check_addon_bridges_android.sh compiles and measures the bridge against it, and compares it with the
// add-on's API listing (android/clikgate-rich-push-core/api) when that is in this repository.
package com.clikgate.richpush

import android.content.Context

object ClikgateRichPush {
    @JvmStatic fun install(context: Context, signingKeys: List<String>): Boolean = false
    @JvmStatic fun handle(context: Context, data: Map<String, String>): Boolean = false
    @JvmStatic fun setOnAction(handler: ((type: String, target: String, values: Map<String, String>) -> Boolean)?) {}
}
