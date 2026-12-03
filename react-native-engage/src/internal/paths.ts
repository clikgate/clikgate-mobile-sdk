import { DeviceEventEmitter, Platform } from 'react-native';

import { say } from './log';
import { PATH_EVENT, listenTo } from './native';

/**
 * The event the Clikgate SDK's own JavaScript (`@clikgate/react-native`) listens to for deep
 * links, and the kind it gives a link that a message's button opened: both as the native Android
 * add-on has them, which hands such a page to the Clikgate SDK itself. A test holds them equal to
 * the Clikgate SDK's source.
 */
export const SDK_DEEP_LINK_EVENT = 'ClikgateDeepLink';
export const MATCH_TYPE = 'in_app_message';

const LONGEST_PATH = 2000;
const MOST_VALUES = 100;
const LONGEST_VALUE = 4000;

let stopListening: (() => void) | null = null;

/** The values a link carries, as text; anything else the native side sent is left out. */
function textValues(given: unknown): Record<string, string> {
  const out: Record<string, string> = {};
  if (typeof given !== 'object' || given === null) return out;
  let count = 0;
  for (const [name, value] of Object.entries(given as object)) {
    if (typeof value !== 'string' || value.length > LONGEST_VALUE) continue;
    if (++count > MOST_VALUES) break;
    out[name] = value;
  }
  return out;
}

/**
 * A message's button opened a page of the app by its path. On iOS the native add-on hands the
 * path here; it goes to the app's `Clikgate.onDeepLink` listeners, as a deep link with that path
 * and the link's values, exactly as the same button reaches them on Android. Nothing is looked
 * up and nothing is opened here: the app's own listener decides what the path shows.
 */
export function deliverPath(event: unknown): void {
  const said =
    typeof event === 'object' && event !== null
      ? (event as { path?: unknown; data?: unknown })
      : {};
  const path = said.path;
  if (
    typeof path !== 'string' ||
    !path.startsWith('/') ||
    path.startsWith('//') ||
    path.length > LONGEST_PATH
  ) {
    throw new TypeError('event');
  }
  if (DeviceEventEmitter.listenerCount(SDK_DEEP_LINK_EVENT) === 0) {
    say(
      "Clikgate Engage: a message's button opened a page of the app, but nothing listens for deep links. " +
        'Call Clikgate.configure before ClikgateMessages.configure, and give Clikgate.onDeepLink a listener.'
    );
    return;
  }
  DeviceEventEmitter.emit(SDK_DEEP_LINK_EVENT, {
    url: null,
    path,
    data: textValues(said.data),
    isDeferred: false,
    clickId: null,
    matchType: MATCH_TYPE,
    link: null,
    referral: null,
    blockMessage: null,
  });
}

/**
 * Starts listening for app pages from the native module (once). Only iOS sends them: on Android
 * the native add-on hands a page to the Clikgate SDK itself.
 */
export function listenForPaths(): void {
  if (Platform.OS !== 'ios' || stopListening !== null) return;
  stopListening = listenTo(PATH_EVENT, deliverPath);
}

/** Tests only: as when the app has just started. */
export function resetPathsForTests(): void {
  if (stopListening !== null) stopListening();
  stopListening = null;
}
