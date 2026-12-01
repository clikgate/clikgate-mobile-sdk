@file:OptIn(ClikgateInternalApi::class)

package com.clikgate.reactnative.messages

import android.app.Activity
import android.content.Context
import com.clikgate.ClikgateInternalApi
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.ClikgateMessagesHost
import com.clikgate.messages.ClikgatePlaceHeightListener
import com.clikgate.messages.ClikgatePlaceView

/**
 * What this bridge needs from the Clikgate Engage add-on beyond the calls an app makes: the add-on's calls for
 * hosts (packages that put in-app messages into an app made with another framework), each in one place. The
 * one name taken from the Clikgate SDK here is the marker those calls ask a caller to accept.
 */
internal object EngageHooks {
  /**
   * Says which package wraps the add-on, with its version and the oldest Clikgate SDK for React Native it works
   * with: Clikgate is told them beside the add-on's own, and a phone preview says which framework drew the
   * message. Before the signing keys are given.
   */
  fun wrapper(name: String, version: String, requiresSdk: String) {
    ClikgateMessagesHost.setWrapper(name, version, requiresSdk)
  }

  /**
   * Messages may show over the app's screens. A React Native app starts the add-on from JavaScript, after its
   * first screen is already in front: [activity] counts as started and in front from now on.
   */
  fun attach(context: Context, activity: Activity?) {
    if (activity != null) ClikgateMessagesHost.attach(activity) else ClikgateMessages.attach(context)
  }

  /**
   * Whether messages may show over the app: true while JavaScript's overlay host is in the app's tree. While it
   * is false the add-on presents nothing over the app: a pop-up that is up leaves (the person didn't close it),
   * and the moment that would have brought one up is asked about again once a host is there.
   */
  fun overlays(allowed: Boolean) {
    ClikgateMessagesHost.setPopUpsAllowed(allowed)
  }

  /**
   * React Native takes a place out of its screen and puts it back as it pleases (a view tree made again, a tab
   * switched, a screen detached while another is in front): a place with the same name and the same messages
   * that is back within a few seconds goes on with the showing it left, so a view is counted once.
   */
  fun keepShowing(place: ClikgatePlaceView) {
    ClikgateMessagesHost.keepShowing(place)
  }

  /**
   * [listener] hears the height [place] is going to, in pixels, and whether it is on its way there, once for
   * each change. Null stops it.
   */
  fun onHeight(place: ClikgatePlaceView, listener: ((heightPx: Int, moving: Boolean) -> Unit)?) {
    ClikgateMessagesHost.onHeight(
      place,
      if (listener == null) null else ClikgatePlaceHeightListener { heightPx, moving -> listener(heightPx, moving) },
    )
  }

  /**
   * The screen [place] sits on, as the app named it for this place in JavaScript. A React Native app is one
   * window, where a screen under another is still attached and drawn: while the app is on another screen than
   * the place's, what the place shows counts no view, and the dashboard lists the place under its own screen.
   * Null: the place is on whichever screen is in front.
   */
  fun screen(place: ClikgatePlaceView, name: String?) {
    ClikgateMessagesHost.setScreen(place, name)
  }

  /**
   * The app's font as files in its assets, by weight (100 to 900), with the font's name as Clikgate shows it: a
   * React Native app names its fonts and keeps them as files. An empty map takes them away.
   */
  fun fontFiles(files: Map<Int, String>, name: String?) {
    ClikgateMessagesHost.setFontFiles(files, name)
  }

  /**
   * The JavaScript around [place] failed: what the place shows is taken down and reported as not shown, once,
   * for [reason] (one of the shared reasons), as any failure of a message is.
   */
  fun failPlace(place: ClikgatePlaceView, reason: String) {
    ClikgateMessagesHost.fail(place, reason)
  }

  /**
   * The handler of the custom action [key] in JavaScript was missing or failed after the add-on had called it:
   * the tap is reported as failed.
   */
  fun actionFailed(key: String) {
    ClikgateMessagesHost.actionFailed(key)
  }
}
