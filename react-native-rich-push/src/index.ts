import type { Spec } from './specs/NativeClikgateRichPush';

// The native module is looked up where it is first needed, so importing this package never touches native code.
declare const require: (name: string) => unknown;

/** The version of @clikgate/react-native-rich-push (package.json). */
export const VERSION = '3.2.0';

let installed = false;

function call<T>(run: (native: Spec) => T): T | undefined {
  try {
    const native = (
      require('./specs/NativeClikgateRichPush') as { default?: Spec | null }
    ).default;
    return native ? run(native) : undefined;
  } catch {
    // Not linked, or the native side failed: the app runs as before
    return undefined;
  }
}

/**
 * Makes the app able to draw Clikgate rich push designs. Call it once when your JavaScript starts, after
 * `ClikgateMessages.configure`, with the same public signing keys. `appGroup` is the App Group your app shares with
 * its notification extensions on iOS (left out: the `ClikgateAppGroup` entry of your Info.plist). More calls change
 * nothing.
 *
 * The designs are drawn by the native add-ons, so this only asks them to install. Returns true when they are
 * installed. Returns false, never throws, and changes nothing when the native add-ons aren't in this build (web,
 * Expo Go, an app not rebuilt since the package was added): phones then get the plain version of each push.
 */
export function installRichPush(
  signingKeys: readonly string[],
  appGroup?: string
): boolean {
  if (!installed) {
    installed =
      call((n) => n.install([...signingKeys], appGroup ?? null)) === true;
  }
  if (!installed && __DEV__) {
    console.warn(
      '[Clikgate] Rich push not installed: rebuild the app after adding @clikgate/react-native-rich-push.'
    );
  }
  return installed;
}

/**
 * Hands a push your messaging library received to the native add-on: call it from your data message handlers
 * (in the foreground and in the background). Returns true when the push is a Clikgate rich push, which the add-on
 * then draws (or its plain version, if the design can't be drawn); false when it isn't one, so your app handles it
 * as before. Never throws.
 */
export function handleRichPush(data: object | null | undefined): boolean {
  return data != null && call((n) => n.handle(data)) === true;
}
