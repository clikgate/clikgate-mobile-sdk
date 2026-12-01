package com.clikgate.reactnative.messages

import com.facebook.react.module.annotations.ReactModule
import com.facebook.react.uimanager.SimpleViewManager
import com.facebook.react.uimanager.ThemedReactContext
import com.facebook.react.uimanager.ViewManagerDelegate
import com.facebook.react.uimanager.annotations.ReactProp
import com.facebook.react.viewmanagers.ClikgatePlaceViewManagerDelegate
import com.facebook.react.viewmanagers.ClikgatePlaceViewManagerInterface

/** The view manager of `ClikgatePlaceView` (see [RNClikgatePlaceView]). */
@ReactModule(name = ClikgatePlaceViewManager.NAME)
internal class ClikgatePlaceViewManager :
  SimpleViewManager<RNClikgatePlaceView>(),
  ClikgatePlaceViewManagerInterface<RNClikgatePlaceView> {

  private val delegate: ViewManagerDelegate<RNClikgatePlaceView> = ClikgatePlaceViewManagerDelegate(this)

  override fun getDelegate(): ViewManagerDelegate<RNClikgatePlaceView> = delegate

  override fun getName(): String = NAME

  override fun createViewInstance(context: ThemedReactContext): RNClikgatePlaceView = RNClikgatePlaceView(context)

  @ReactProp(name = "placeKey")
  override fun setPlaceKey(view: RNClikgatePlaceView, value: String?) {
    view.setPlaceKey(value)
  }

  // On Android the add-on knows the screen a place sits on from ClikgateMessages.setScreen
  @ReactProp(name = "screenName")
  override fun setScreenName(view: RNClikgatePlaceView, value: String?) = Unit

  override fun onDropViewInstance(view: RNClikgatePlaceView) {
    super.onDropViewInstance(view)
    view.drop()
  }

  override fun getExportedCustomDirectEventTypeConstants(): Map<String, Any> =
    mapOf(PlaceHeightEvent.NAME to mapOf("registrationName" to "onPlaceHeight"))

  companion object {
    const val NAME = "ClikgatePlaceView"
  }
}
