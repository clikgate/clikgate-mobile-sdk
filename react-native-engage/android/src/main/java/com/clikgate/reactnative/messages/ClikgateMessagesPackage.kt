package com.clikgate.reactnative.messages

import com.facebook.react.BaseReactPackage
import com.facebook.react.bridge.NativeModule
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.module.model.ReactModuleInfo
import com.facebook.react.module.model.ReactModuleInfoProvider
import com.facebook.react.uimanager.ViewManager

/**
 * Autolinked package of Clikgate Engage for React Native: the `ClikgateMessages` TurboModule and the native
 * view of a place (`ClikgatePlaceView`). Nothing is created at startup: the module is made when JavaScript
 * first asks for it, the view when a place is first drawn.
 */
class ClikgateMessagesPackage : BaseReactPackage() {
  override fun getModule(name: String, reactContext: ReactApplicationContext): NativeModule? =
    if (name == ClikgateMessagesModule.NAME) ClikgateMessagesModule(reactContext) else null

  // Positional arguments: React Native 0.76 names the constructor parameters `_name`,
  // `_className`, ... and later versions `name`, `className`, ...
  override fun getReactModuleInfoProvider() = ReactModuleInfoProvider {
    mapOf(
      ClikgateMessagesModule.NAME to ReactModuleInfo(
        /* name */ ClikgateMessagesModule.NAME,
        /* className */ ClikgateMessagesModule::class.java.name,
        /* canOverrideExistingModule */ false,
        /* needsEagerInit */ false,
        /* isCxxModule */ false,
        /* isTurboModule */ true,
      ),
    )
  }

  override fun createViewManagers(reactContext: ReactApplicationContext): List<ViewManager<*, *>> =
    listOf(ClikgatePlaceViewManager())
}
