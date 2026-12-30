package com.clikgate.reactnative.guidance

import com.facebook.react.BaseReactPackage
import com.facebook.react.bridge.NativeModule
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.module.model.ReactModuleInfo
import com.facebook.react.module.model.ReactModuleInfoProvider

/**
 * Autolinked package of guidance and widgets for React Native. Nothing is created at startup: the module
 * is made when JavaScript first calls `installGuidance()`.
 */
class ClikgateEngageGuidancePackage : BaseReactPackage() {
  override fun getModule(name: String, reactContext: ReactApplicationContext): NativeModule? =
    if (name == ClikgateEngageGuidanceModule.NAME) ClikgateEngageGuidanceModule(reactContext) else null

  // Positional arguments: React Native 0.76 names the constructor parameters `_name`,
  // `_className`, ... and later versions `name`, `className`, ...
  override fun getReactModuleInfoProvider() = ReactModuleInfoProvider {
    mapOf(
      ClikgateEngageGuidanceModule.NAME to ReactModuleInfo(
        /* name */ ClikgateEngageGuidanceModule.NAME,
        /* className */ ClikgateEngageGuidanceModule::class.java.name,
        /* canOverrideExistingModule */ false,
        /* needsEagerInit */ false,
        /* isCxxModule */ false,
        /* isTurboModule */ true,
      ),
    )
  }
}
