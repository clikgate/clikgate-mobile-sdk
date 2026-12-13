import { NativeEventEmitter } from 'react-native';

import type { Spec } from '../specs/NativeClikgateMessages';
import { failed, guard, guardAsync, guarded } from './guard';

// Modules are loaded where they are first needed, inside the guard, so importing this package
// never touches native code and never fails.
declare const require: (name: string) => unknown;

/** The event the native module sends when a message's button asks for a custom action. */
export const ACTION_EVENT = 'ClikgateMessagesAction';

/** The event the native module sends when a message's button opens a page of the app by its path (iOS). */
export const PATH_EVENT = 'ClikgateMessagesPath';

/**
 * The event the native module sends when the native add-on is about to draw a message that uses
 * some of the app's own variables: `{ask, needed}`, a number for the question and the names.
 */
export const VALUES_EVENT = 'ClikgateMessagesValues';

/** How long `pair` and "Check my setup" wait for the native add-on's answer. */
export const PAIR_LIMIT_MS = 30000;
export const CHECK_LIMIT_MS = 15000;

let cached: Spec | null | undefined;
let info: Record<string, unknown> | undefined;

/** The native module, or null when it isn't in this build (web, tests, Expo Go, an app not rebuilt). */
export function nativeModule(): Spec | null {
  if (cached === undefined) {
    cached = guard('native.call', null, () => {
      const spec = require('../specs/NativeClikgateMessages') as {
        default?: Spec | null;
      } | null;
      return spec?.default ?? null;
    });
  }
  return cached;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

/**
 * These calls answer nothing. Should one hand back a promise all the same, its rejection ends
 * here: nothing the native module does is left for the app's own error handling to find.
 */
function quiet(result: unknown): void {
  if (
    typeof result === 'object' &&
    result !== null &&
    typeof (result as { then?: unknown }).then === 'function'
  ) {
    (result as Promise<unknown>).then(undefined, (error: unknown) =>
      failed('native.call', error)
    );
  }
}

/**
 * What the native side says it is (`{bridge, version, platform}`), or null. Asked once: the answer
 * is the build's, and doesn't change while the app runs.
 */
export function nativeInfo(): Record<string, unknown> | null {
  if (info !== undefined) return info;
  const module = nativeModule();
  if (module === null) return null;
  return guard('native.call', null, () => {
    const answer: unknown = module.info();
    quiet(answer);
    if (!isRecord(answer)) return null;
    info = answer;
    return answer;
  });
}

/** What the native add-on answered to `configure`. */
export interface Started {
  ok: boolean;
  reason: string | null;
  /**
   * True when signing keys given by an earlier `configure` in this run of the app were kept, and
   * the ones given now (other ones, or none) were not taken.
   */
  keysKept: boolean;
}

/** Starts the native add-on. Resolves whether it took the call, and why not. Never rejects. */
export function nativeConfigure(
  args: Record<string, unknown>
): Promise<Started> {
  const refused: Started = {
    ok: false,
    reason: 'native_failed',
    keysKept: false,
  };
  const module = nativeModule();
  if (module === null) return Promise.resolve(refused);
  return guardAsync('native.call', refused, async () => {
    const answer: unknown = await module.configure(args);
    return guard('native.answer', refused, () => {
      if (!isRecord(answer) || typeof answer.ok !== 'boolean') {
        throw new TypeError('answer');
      }
      return {
        ok: answer.ok,
        reason: typeof answer.reason === 'string' ? answer.reason : null,
        keysKept: answer.keysKept === true,
      };
    });
  });
}

type Told =
  | 'setTheme'
  | 'setLanguage'
  | 'setScreen'
  | 'setEnabled'
  | 'attachOverlays'
  | 'detachOverlays'
  | 'registerActions'
  | 'registerPaths'
  | 'actionFailed'
  | 'setLocalVariables'
  | 'setValuesSource'
  | 'unpair'
  | 'clearCache'
  | 'setDebugLog';

/** A call that answers nothing. Never throws; without the native module it does nothing. */
export function tell<M extends Told>(
  method: M,
  ...args: Parameters<Spec[M]>
): void {
  const module = nativeModule();
  if (module === null) return;
  guard('native.call', undefined, () => {
    quiet((module[method] as (...a: unknown[]) => unknown)(...args));
  });
}

/** The JavaScript around a place failed: the native place takes down what it shows. */
export function tellPlaceFailed(placeKey: string, reason: string): void {
  const module = nativeModule();
  if (module === null) return;
  guard('native.call', undefined, () =>
    quiet(module.placeFailed(placeKey, reason))
  );
}

/**
 * The app's answer to the question `ask` of the native add-on: the values it gave, as text by
 * name, or nothing. They go to the native add-on on this phone and nowhere else, and nothing of
 * them is kept or written here.
 */
export function tellValues(ask: number, values: Record<string, string>): void {
  const module = nativeModule();
  if (module === null) return;
  guard('native.call', undefined, () =>
    quiet(module.answerValues(ask, values))
  );
}

/**
 * `answer`, or `otherwise` when it hasn't come after `ms`: a native call that never answers
 * doesn't leave the app waiting for ever. The clock stops as soon as the answer is there.
 */
function within<T>(answer: Promise<T>, ms: number, otherwise: T): Promise<T> {
  return new Promise<T>((resolve, reject) => {
    const timer = setTimeout(() => resolve(otherwise), ms);
    answer.then(
      (value) => {
        clearTimeout(timer);
        resolve(value);
      },
      (error: unknown) => {
        clearTimeout(timer);
        reject(error);
      }
    );
  });
}

/** Resolves whether this phone was paired. Never rejects, and never waits for ever. */
export function nativePair(text: string): Promise<boolean> {
  const module = nativeModule();
  if (module === null) return Promise.resolve(false);
  return guardAsync('native.call', false, async () => {
    const paired: unknown = await within<unknown>(
      Promise.resolve(module.pair(text)),
      PAIR_LIMIT_MS,
      false
    );
    return paired === true;
  });
}

/**
 * Resolves the steps of "Check my setup" as the native add-on ran them. Never rejects, and never
 * waits for ever.
 */
export function nativeCheckSetup(): Promise<
  Array<{ name: string; passed: boolean }>
> {
  const none: Array<{ name: string; passed: boolean }> = [];
  const module = nativeModule();
  if (module === null) return Promise.resolve(none);
  return guardAsync('native.call', none, async () => {
    const answer: unknown = await within<unknown>(
      Promise.resolve(module.checkSetup()),
      CHECK_LIMIT_MS,
      { steps: [] }
    );
    return guard('native.answer', none, () => {
      const steps = isRecord(answer) ? answer.steps : null;
      if (!Array.isArray(steps)) throw new TypeError('answer');
      const out: Array<{ name: string; passed: boolean }> = [];
      for (const step of steps.slice(0, 100)) {
        if (isRecord(step) && typeof step.name === 'string') {
          out.push({
            name: step.name.slice(0, 60),
            passed: step.passed === true,
          });
        }
      }
      return out;
    });
  });
}

/**
 * Listens to one of the native module's events (a custom action, an app page, a question for the
 * app's values). `handler` runs
 * inside the guard. Returns the function that stops listening; without the native module there
 * is nothing to listen to.
 */
export function listenTo(
  event: typeof ACTION_EVENT | typeof PATH_EVENT | typeof VALUES_EVENT,
  handler: (event: unknown) => void
): () => void {
  const nothing = () => {};
  const module = nativeModule();
  if (module === null) return nothing;
  return guard('native.event', nothing, () => {
    // React Native tells the module when listeners come and go; those two calls are guarded too
    const counted = {
      addListener: (eventName: string) =>
        guard('native.event', undefined, () =>
          quiet(module.addListener(eventName))
        ),
      removeListeners: (count: number) =>
        guard('native.event', undefined, () =>
          quiet(module.removeListeners(count))
        ),
    };
    const emitter = new NativeEventEmitter(counted as never);
    const subscription = emitter.addListener(
      event,
      guarded('native.event', handler)
    );
    return guarded('native.event', () => subscription.remove());
  });
}

/** Tests only: looks for the native module again. */
export function resetNativeForTests(): void {
  cached = undefined;
  info = undefined;
}
