package com.clikgate.reactnative.messages

import android.view.ViewGroup
import com.clikgate.messages.ClikgateMessages
import com.clikgate.messages.ClikgatePlaceView
import com.facebook.react.module.annotations.ReactModule
import com.facebook.react.uimanager.SimpleViewManager
import com.facebook.react.uimanager.ThemedReactContext
import com.facebook.react.uimanager.ViewManagerDelegate
import com.facebook.react.viewmanagers.ClikgateOverlayHostViewManagerDelegate
import com.facebook.react.viewmanagers.ClikgateOverlayHostViewManagerInterface

/**
 * The native view behind `ClikgateOverlayHost`. It has no size and draws nothing. Coming into the app's window
 * is the moment messages may show over the app: the add-on is told, and learns which screen is in front. The
 * add-on then puts bottom sheets, dialogs and full-screen messages over that screen with views of its own, and
 * takes them away again; nothing of React Native's is touched. Main thread only.
 */
internal class RNClikgateOverlayHostView(private val reactContext: ThemedReactContext) : ViewGroup(reactContext) {
  private var beacon: ClikgatePlaceView? = null

  override fun onAttachedToWindow() {
    super.onAttachedToWindow()
    try {
      val activity = reactContext.currentActivity
      ClikgateMessages.attach(activity ?: reactContext)
      if (beacon == null && activity != null) beacon = EngageHooks.noticeScreen(this, activity)
    } catch (t: Throwable) {
      // Messages over the app stay off; the app is untouched
    }
  }

  // The view holds only the beacon, which has no size: there is nothing to measure or lay out
  override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
    setMeasuredDimension(MeasureSpec.getSize(widthMeasureSpec), MeasureSpec.getSize(heightMeasureSpec))
  }

  override fun onLayout(changed: Boolean, left: Int, top: Int, right: Int, bottom: Int) = Unit

  /** React Native is done with this view. */
  fun drop() {
    val native = beacon ?: return
    beacon = null
    try {
      removeView(native)
    } catch (t: Throwable) {
      // Nothing to do
    }
  }
}

/** The view manager of `ClikgateOverlayHostView` (see [RNClikgateOverlayHostView]). */
@ReactModule(name = ClikgateOverlayHostViewManager.NAME)
internal class ClikgateOverlayHostViewManager :
  SimpleViewManager<RNClikgateOverlayHostView>(),
  ClikgateOverlayHostViewManagerInterface<RNClikgateOverlayHostView> {

  private val delegate: ViewManagerDelegate<RNClikgateOverlayHostView> = ClikgateOverlayHostViewManagerDelegate(this)

  override fun getDelegate(): ViewManagerDelegate<RNClikgateOverlayHostView> = delegate

  override fun getName(): String = NAME

  override fun createViewInstance(context: ThemedReactContext): RNClikgateOverlayHostView = RNClikgateOverlayHostView(context)

  override fun onDropViewInstance(view: RNClikgateOverlayHostView) {
    super.onDropViewInstance(view)
    view.drop()
  }

  companion object {
    const val NAME = "ClikgateOverlayHostView"
  }
}
