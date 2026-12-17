package com.clikgate.reactnative.blocks

import com.clikgate.messages.blocks.ClikgateEngageBlocks
import com.facebook.react.bridge.ReactApplicationContext

/**
 * The `ClikgateEngageBlocks` TurboModule: JavaScript's `installBlocks()` calls the native add-on's `install()`,
 * which is safe from any thread and more than once. It holds no logic of its own and never throws.
 */
class ClikgateEngageBlocksModule(reactContext: ReactApplicationContext) :
  NativeClikgateEngageBlocksSpec(reactContext) {

  override fun getName(): String = NAME

  override fun install(): Boolean = try {
    ClikgateEngageBlocks.install()
  } catch (_: Throwable) {
    false
  }

  companion object {
    const val NAME = "ClikgateEngageBlocks"
  }
}
