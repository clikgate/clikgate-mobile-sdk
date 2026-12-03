import { guardAsync } from './guard';

declare const require: (name: string) => unknown;

/** A test SDK key begins with this: an app that has one is in Test mode. */
const TEST_KEY = 'cg_sdk_test_';

let known: 'test' | 'live' | undefined;
let asking: Promise<boolean | null> | null = null;

/**
 * Whether the app is in Test mode: its Clikgate SDK key is a test key. The Clikgate SDK
 * (`@clikgate/react-native`) is asked for the key it was configured with; only the kind of key is
 * kept, never the key. Null while that can't be told (the Clikgate SDK isn't configured yet, or
 * doesn't say): what is for Test mode only then stays off, and the next call asks again.
 */
export function testMode(): Promise<boolean | null> {
  if (known !== undefined) return Promise.resolve(known === 'test');
  // Asked once at a time, however many calls wait for the answer
  if (asking === null) {
    asking = ask().then((answer) => {
      asking = null;
      return answer;
    });
  }
  return asking;
}

function ask(): Promise<boolean | null> {
  return guardAsync('native.call', null, async () => {
    let context: unknown;
    try {
      // Inside the try, as the gate's own look at the Clikgate SDK is: a bundler that lets a
      // missing package through must not stop at this line
      const sdk = require('@clikgate/react-native') as {
        Clikgate?: {
          getRequestContext?: (options: { wait: boolean }) => Promise<unknown>;
        };
      } | null;
      const getContext = sdk?.Clikgate?.getRequestContext;
      if (typeof getContext !== 'function') return null;
      context = await getContext.call(sdk?.Clikgate, { wait: false });
    } catch {
      // Not there, not configured yet, switched off, or the person opted out: not a failure of
      // this package
      return null;
    }
    const key =
      typeof context === 'object' && context !== null
        ? (context as { sdkKey?: unknown }).sdkKey
        : null;
    if (typeof key !== 'string' || key.length === 0) return null;
    known = key.startsWith(TEST_KEY) ? 'test' : 'live';
    return known === 'test';
  });
}

/** Tests only: as when the app has just started. */
export function resetModeForTests(): void {
  known = undefined;
  asking = null;
}
