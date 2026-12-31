package com.clikgate.reactnative.guidance

import android.view.View
import android.view.ViewGroup
import com.clikgate.messages.guidance.ClikgateGuidance
import com.facebook.react.bridge.ReactApplicationContext

/**
 * The `ClikgateEngageGuidance` TurboModule: JavaScript's `installGuidance()` calls the native add-on's `install()`
 * after giving it a finder for the anchors `<ClikgateAnchor>` marks (a React Native view whose nativeID is
 * `clikgate-anchor:<name>`). It holds no other logic and never throws.
 */
class ClikgateEngageGuidanceModule(reactContext: ReactApplicationContext) :
  NativeClikgateEngageGuidanceSpec(reactContext) {

  override fun getName(): String = NAME

  override fun install(): Boolean = try {
    ClikgateGuidance.addAnchorFinder(::anchors)
    ClikgateGuidance.install(reactApplicationContext)
  } catch (_: Throwable) {
    false
  }

  companion object {
    const val NAME = "ClikgateEngageGuidance"
    private const val PREFIX = "clikgate-anchor:"

    /** The marked views under [root], by anchor name (the first of a name wins). Only each view's nativeID is read. */
    fun anchors(root: View): Map<String, View> = HashMap<String, View>().also { collect(root, it) }

    private fun collect(view: View, found: HashMap<String, View>) {
      val id = view.getTag(com.facebook.react.R.id.view_tag_native_id) as? String
      if (id != null && id.startsWith(PREFIX)) found.putIfAbsent(id.substring(PREFIX.length), view)
      if (view is ViewGroup) for (i in 0 until view.childCount) collect(view.getChildAt(i), found)
    }
  }
}
