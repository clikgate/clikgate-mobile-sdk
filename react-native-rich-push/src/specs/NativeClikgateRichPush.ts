import type { TurboModule } from 'react-native';
import { TurboModuleRegistry } from 'react-native';

import type { UnsafeObject } from './codegenTypes';

/**
 * Codegen spec of the native module `ClikgateRichPush`: two calls into the native rich push add-ons for Android and
 * iOS, which check, fetch and draw the designs. Nothing here draws.
 */
export interface Spec extends TurboModule {
  /**
   * Calls the native add-on's install. iOS takes the organisation's public signing keys and the App Group shared
   * with the notification extensions (null: the app's `ClikgateAppGroup` Info.plist entry); Android uses the keys
   * Clikgate Engage has. True when it is installed; false, with nothing changed, otherwise. Answered at once.
   */
  install(signingKeys: Array<string>, appGroup: string | null): boolean;

  /**
   * Hands a received push's data to the native add-on. True when it is a Clikgate rich push (Android: a design to
   * draw or a clean-up; iOS: a clean-up, the designs being drawn by the extensions); false when it isn't one, so
   * the app handles it. iOS answers at once. Android answers at once while the app is in front (the design is
   * fetched and drawn on a thread of its own); in a background task it answers once the design is drawn, within
   * the add-on's time limit.
   */
  handle(data: UnsafeObject): boolean;
}

/** `null` when the native module isn't in this build (web, tests, Expo Go, an app not rebuilt). */
export default TurboModuleRegistry == null
  ? null
  : TurboModuleRegistry.get<Spec>('ClikgateRichPush');
