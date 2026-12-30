package com.clikgate.reactnative.richpush

import com.clikgate.richpush.ClikgateRichPush
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReadableMap
import com.facebook.react.bridge.ReadableType

/**
 * The `ClikgateRichPush` TurboModule: JavaScript's `installRichPush()` and `handleRichPush(data)` call the native
 * add-on. It holds no logic of its own and never throws.
 */
class ClikgateRichPushModule(reactContext: ReactApplicationContext) :
  NativeClikgateRichPushSpec(reactContext) {

  override fun getName(): String = NAME

  override fun install(): Boolean = try {
    ClikgateRichPush.install(reactApplicationContext)
  } catch (_: Throwable) {
    false
  }

  // FCM data is a map of strings: anything else in the JavaScript object isn't part of a push and is left out
  override fun handle(data: ReadableMap): Boolean = try {
    val values = HashMap<String, String>()
    val keys = data.keySetIterator()
    while (keys.hasNextKey()) {
      val key = keys.nextKey()
      if (data.getType(key) == ReadableType.String) data.getString(key)?.let { values[key] = it }
    }
    ClikgateRichPush.handle(reactApplicationContext, values)
  } catch (_: Throwable) {
    false
  }

  companion object {
    const val NAME = "ClikgateRichPush"
  }
}
