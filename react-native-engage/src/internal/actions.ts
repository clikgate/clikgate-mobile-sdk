import { failed, guard } from './guard';
import { ACTION_EVENT, listenTo, tell } from './native';

/** Runs a custom action a message's button names (for example `open_kyc`), with the values the message gives. */
export type ClikgateActionHandler = (
  values: Readonly<Record<string, string>>
) => void | Promise<void>;

/** A custom action's key: lowercase letters, digits and `_`, starting with a letter, at most 60 characters. */
export const ACTION_KEY = /^[a-z][a-z0-9_]{0,59}$/;

const MOST_ACTIONS = 200;
const MOST_VALUES = 100;
const LONGEST_VALUE = 4000;

const handlers = new Map<string, ClikgateActionHandler>();
let stopListening: (() => void) | null = null;

/**
 * Keeps `handler` for the custom action `key`. A handler given again for the same key takes the
 * place of the earlier one. False when the key isn't one, or there are too many.
 */
export function keepHandler(
  key: unknown,
  handler: ClikgateActionHandler
): boolean {
  if (typeof key !== 'string' || !ACTION_KEY.test(key)) return false;
  if (typeof handler !== 'function') return false;
  if (!handlers.has(key) && handlers.size >= MOST_ACTIONS) return false;
  handlers.set(key, handler);
  return true;
}

/** The keys JavaScript has handlers for. */
export function actionKeys(): string[] {
  return Array.from(handlers.keys());
}

/** The values a message gives an action, as text; anything else the native side sent is left out. */
function valuesOf(given: unknown): Record<string, string> {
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

const THREW = Symbol('threw');

/** The app's own handler failed: the tap is reported as failed, the message stays where it is. */
function afterFailure(key: string, error: unknown): void {
  tell('actionFailed', key);
  // The developer sees their own error while developing; a release build says nothing more
  if (typeof __DEV__ !== 'undefined' && __DEV__ && error !== undefined) {
    try {
      console.error(error);
    } catch {
      // nothing to do
    }
  }
}

/**
 * A message's button asked for a custom action. The handler is the app's own code: it runs inside
 * the guard, whatever it throws (now or later, from a promise) stays here, and its time is its own.
 */
export function dispatchAction(event: unknown): void {
  guard('action.dispatch', undefined, () => {
    const said =
      typeof event === 'object' && event !== null
        ? (event as { key?: unknown; values?: unknown })
        : {};
    const key = said.key;
    if (typeof key !== 'string' || !ACTION_KEY.test(key)) {
      throw new TypeError('event');
    }
    const handler = handlers.get(key);
    if (handler === undefined) {
      // Registered by an earlier run of the JavaScript (a reload), or never: nothing can run
      tell('actionFailed', key);
      return;
    }
    const values = valuesOf(said.values);
    let thrown: unknown;
    const result = guard<unknown>('action.handler', THREW, () => {
      try {
        return handler(values);
      } catch (error) {
        thrown = error;
        throw error;
      }
    });
    if (result === THREW) return afterFailure(key, thrown);
    if (
      typeof result === 'object' &&
      result !== null &&
      typeof (result as { then?: unknown }).then === 'function'
    ) {
      (result as Promise<unknown>).then(undefined, (error: unknown) => {
        failed('action.handler', error);
        afterFailure(key, error);
      });
    }
  });
}

/** Starts listening for custom actions from the native module (once). */
export function listenForActions(): void {
  if (stopListening === null) {
    stopListening = listenTo(ACTION_EVENT, dispatchAction);
  }
}

/** Tells the native add-on which custom actions JavaScript can run. */
export function sendActionKeys(): void {
  tell('registerActions', actionKeys());
}

/** Tests only: as when the app has just started. */
export function resetActionsForTests(): void {
  handlers.clear();
  if (stopListening !== null) stopListening();
  stopListening = null;
}
