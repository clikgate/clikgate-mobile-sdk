import type { Spec } from './specs/NativeClikgateEngageBlocks';

// The native module is looked up where it is first needed, so importing this package never touches native code.
declare const require: (name: string) => unknown;

/** The version of @clikgate/react-native-engage-blocks (package.json). */
export const VERSION = '3.0.0';

let installed = false;

/**
 * Makes the app able to show in-app messages with a Question or a Reveal block. Call it once when your JavaScript
 * starts, before or after `ClikgateMessages.configure`. More calls change nothing.
 *
 * The blocks are drawn by the native add-ons, so this only asks them to install. From then on the app tells Clikgate
 * it can draw the two blocks each time it asks for its messages, and only then is it sent messages that hold one.
 *
 * Returns true when the blocks are installed. Returns false, never throws, and changes nothing, when the native
 * add-ons aren't in this build (web, Expo Go, an app not rebuilt since the package was added) or when they and
 * Clikgate Engage aren't the same version: messages with the blocks are then never sent to this app.
 */
export function installBlocks(): boolean {
  if (installed) return true;
  try {
    const native = (
      require('./specs/NativeClikgateEngageBlocks') as { default?: Spec | null }
    ).default;
    installed = native?.install() === true;
  } catch {
    // Not linked, or the native side failed: the app runs as before, without the blocks
  }
  if (!installed && __DEV__) {
    console.warn(
      '[Clikgate] Question and Reveal blocks not installed: rebuild the app after adding @clikgate/react-native-engage-blocks, with @clikgate/react-native-engage of the same version.'
    );
  }
  return installed;
}
