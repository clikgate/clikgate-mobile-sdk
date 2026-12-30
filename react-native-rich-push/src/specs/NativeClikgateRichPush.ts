import type { TurboModule } from 'react-native';
import { TurboModuleRegistry } from 'react-native';

import type { UnsafeObject } from './codegenTypes';

/**
 * Codegen spec of the native module `ClikgateRichPush`: two calls into the native rich push add-ons for Android and
 * iOS, which check, fetch and draw the designs. Nothing here draws.
 */
export interface Spec extends TurboModule {
  /**
   * Calls the native add-on's `install()`. True when it is installed; false, with nothing changed, when the add-on
   * can't work with the Clikgate SDK in this build. Answered at once.
   */
  install(): boolean;

  /**
   * Hands a received push's data to the native add-on. True when it is a Clikgate rich push (the add-on draws it,
   * or its plain version, and keeps working after this returns); false when it isn't one, so the app handles it.
   * Answered at once.
   */
  handle(data: UnsafeObject): boolean;
}

/** `null` when the native module isn't in this build (web, tests, Expo Go, an app not rebuilt). */
export default TurboModuleRegistry == null
  ? null
  : TurboModuleRegistry.get<Spec>('ClikgateRichPush');
