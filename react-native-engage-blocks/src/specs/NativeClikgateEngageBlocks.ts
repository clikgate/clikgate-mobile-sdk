import type { TurboModule } from 'react-native';
import { TurboModuleRegistry } from 'react-native';

/**
 * Codegen spec of the native module `ClikgateEngageBlocks`: one call into the native blocks add-ons for Android and
 * iOS, which read and draw the Question and Reveal blocks. Nothing here draws.
 */
export interface Spec extends TurboModule {
  /**
   * Calls the native add-on's `install()`: from then on the app tells Clikgate it can draw the two blocks. True
   * when it is installed; false, with nothing changed, when the add-on and Clikgate Engage aren't the same
   * version. Answered at once.
   */
  install(): boolean;
}

/** `null` when the native module isn't in this build (web, tests, Expo Go, an app not rebuilt). */
export default TurboModuleRegistry == null
  ? null
  : TurboModuleRegistry.get<Spec>('ClikgateEngageBlocks');
