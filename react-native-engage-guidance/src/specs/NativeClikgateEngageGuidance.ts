import type { TurboModule } from 'react-native';
import { TurboModuleRegistry } from 'react-native';

/**
 * Codegen spec of the native module `ClikgateEngageGuidance`: one call into the native guidance add-ons for Android
 * and iOS, which read and draw tooltips, coach marks, spotlights and widgets. Nothing here draws.
 */
export interface Spec extends TurboModule {
  /**
   * Calls the native add-on's `install()` and lets it find the anchors `<ClikgateAnchor>` marks. True when it is
   * installed; false, with nothing changed, when the add-on and Clikgate Engage aren't the same version. Answered
   * at once.
   */
  install(): boolean;
}

/** `null` when the native module isn't in this build (web, tests, Expo Go, an app not rebuilt). */
export default TurboModuleRegistry == null
  ? null
  : TurboModuleRegistry.get<Spec>('ClikgateEngageGuidance');
