package com.clikgate.reactnative.guidance

import android.view.View
import com.clikgate.messages.guidance.ClikgateEngageGuidance
import com.facebook.react.bridge.ReactApplicationContext

/**
 * The `ClikgateEngageGuidance` TurboModule: JavaScript's `installGuidance()` calls the native add-on's `install()`
 * and tells it how to read the anchors `<ClikgateAnchor>` marks (a React Native `nativeID`). It holds no other
 * logic and never throws.
 */
class ClikgateEngageGuidanceModule(reactContext: ReactApplicationContext) :
  NativeClikgateEngageGuidanceSpec(reactContext) {

  override fun getName(): String = NAME

  override fun install(): Boolean = try {
    ClikgateEngageGuidance.addAnchorNameReader(::anchorName)
    ClikgateEngageGuidance.install()
  } catch (_: Throwable) {
    false
  }

  companion object {
    const val NAME = "ClikgateEngageGuidance"
    private const val PREFIX = "clikgate-anchor:"

    /** The anchor name `<ClikgateAnchor name>` gave a view, from the `nativeID` React Native keeps on it. */
    fun anchorName(view: View): String? =
      (view.getTag(com.facebook.react.R.id.view_tag_native_id) as? String)
        ?.takeIf { it.startsWith(PREFIX) }
        ?.substring(PREFIX.length)
  }
}
