package com.clikgate.reactnative.blocks

import com.facebook.react.BaseReactPackage
import com.facebook.react.bridge.NativeModule
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.module.model.ReactModuleInfo
import com.facebook.react.module.model.ReactModuleInfoProvider

/**
 * Autolinked package of the Question and Reveal blocks for React Native. Nothing is created at startup: the module
 * is made when JavaScript first calls `installBlocks()`.
 */
class ClikgateEngageBlocksPackage : BaseReactPackage() {
  override fun getModule(name: String, reactContext: ReactApplicationContext): NativeModule? =
    if (name == ClikgateEngageBlocksModule.NAME) ClikgateEngageBlocksModule(reactContext) else null

  // Positional arguments: React Native 0.76 names the constructor parameters `_name`,
  // `_className`, ... and later versions `name`, `className`, ...
  override fun getReactModuleInfoProvider() = ReactModuleInfoProvider {
    mapOf(
      ClikgateEngageBlocksModule.NAME to ReactModuleInfo(
        /* name */ ClikgateEngageBlocksModule.NAME,
        /* className */ ClikgateEngageBlocksModule::class.java.name,
        /* canOverrideExistingModule */ false,
        /* needsEagerInit */ false,
        /* isCxxModule */ false,
        /* isTurboModule */ true,
      ),
    )
  }
}
