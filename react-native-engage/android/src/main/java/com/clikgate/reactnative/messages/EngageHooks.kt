package com.clikgate.reactnative.messages

import android.app.Activity
import android.view.View
import android.view.ViewGroup
import com.clikgate.messages.ClikgatePlaceView

/**
 * The few things this bridge needs from the Clikgate Engage add-on beyond the calls an app makes, each in one
 * place. Everything here uses only what the add-on offers every app today; where the add-on gains a call made
 * for hosts like this one, only this file changes.
 */
internal object EngageHooks {
  /**
   * The height [place] takes once it has stopped moving, in pixels: its message's own height, or nothing while
   * it is empty or on its way out. The place must have been measured for its width.
   */
  fun restingHeight(place: ClikgatePlaceView): Int {
    if (place.visibility != View.VISIBLE || place.childCount == 0) return 0
    val message = place.getChildAt(0) ?: return 0
    return message.measuredHeight + place.paddingTop + place.paddingBottom
  }

  /** True while [place] is on its way to [resting] (it opens and closes in one short move). */
  fun isMoving(place: ClikgatePlaceView, resting: Int): Boolean =
    place.visibility == View.VISIBLE && place.measuredHeight != resting

  /**
   * The JavaScript around [place] failed: what the place shows is taken down. (The add-on has no call yet that
   * also reports the message as skipped for this reason.)
   */
  @Suppress("UNUSED_PARAMETER")
  fun takeDown(place: ClikgatePlaceView, reason: String) {
    place.placeKey = null
  }

  /**
   * A custom action's handler in JavaScript was missing or threw. (The add-on has no call yet to report a tap
   * as failed afterwards; a handler that fails at once is reported by the add-on itself.)
   */
  @Suppress("UNUSED_PARAMETER")
  fun actionFailed(key: String) = Unit

  /**
   * The add-on follows the app's screens from the moment it starts. A React Native app starts it from
   * JavaScript, after its first screen is already in front; a place view inside that screen is how the add-on
   * learns of it. The view has no name, no size and shows nothing.
   */
  fun noticeScreen(host: ViewGroup, activity: Activity): ClikgatePlaceView {
    val beacon = ClikgatePlaceView(activity)
    host.addView(beacon, ViewGroup.LayoutParams(0, 0))
    return beacon
  }
}
