package com.clikgate.reactnative.richpush

import com.facebook.react.BaseReactPackage
import com.facebook.react.bridge.NativeModule
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.module.model.ReactModuleInfo
import com.facebook.react.module.model.ReactModuleInfoProvider

/**
 * Autolinked package of rich push for React Native. Nothing is created at startup: the module is made
 * when JavaScript first calls `installRichPush()` or `handleRichPush()`.
 */
class ClikgateRichPushPackage : BaseReactPackage() {
  override fun getModule(name: String, reactContext: ReactApplicationContext): NativeModule? =
    if (name == ClikgateRichPushModule.NAME) ClikgateRichPushModule(reactContext) else null

  // Positional arguments: React Native 0.76 names the constructor parameters `_name`,
  // `_className`, ... and later versions `name`, `className`, ...
  override fun getReactModuleInfoProvider() = ReactModuleInfoProvider {
    mapOf(
      ClikgateRichPushModule.NAME to ReactModuleInfo(
        /* name */ ClikgateRichPushModule.NAME,
        /* className */ ClikgateRichPushModule::class.java.name,
        /* canOverrideExistingModule */ false,
        /* needsEagerInit */ false,
        /* isCxxModule */ false,
        /* isTurboModule */ true,
      ),
    )
  }
}
