import { NativeEventEmitter } from 'react-native';

import type { Spec } from '../specs/NativeClikgateMessages';
import { failed, guard, guardAsync, guarded } from './guard';

// Modules are loaded where they are first needed, inside the guard, so importing this package
// never touches native code and never fails.
declare const require: (name: string) => unknown;

/** The event the native module sends when a message's button asks for a custom action. */
export const ACTION_EVENT = 'ClikgateMessagesAction';

let cached: Spec | null | undefined;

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

/** What the native side says it is (`{bridge, version, platform}`), or null. */
export function nativeInfo(): Record<string, unknown> | null {
  const module = nativeModule();
  if (module === null) return null;
  return guard('native.call', null, () => {
    const info: unknown = module.info();
    quiet(info);
    return isRecord(info) ? info : null;
  });
}

/** Starts the native add-on. Resolves whether it took the call, and why not. Never rejects. */
export function nativeConfigure(
  args: Record<string, unknown>
): Promise<{ ok: boolean; reason: string | null }> {
  const refused = { ok: false, reason: 'native_failed' };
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
  | 'registerActions'
  | 'registerPaths'
  | 'actionFailed'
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

/** Resolves whether this phone was paired. Never rejects. */
export function nativePair(text: string): Promise<boolean> {
  const module = nativeModule();
  if (module === null) return Promise.resolve(false);
  return guardAsync('native.call', false, async () => {
    const paired: unknown = await module.pair(text);
    return paired === true;
  });
}

/** Resolves the steps of "Check my setup" as the native add-on ran them. Never rejects. */
export function nativeCheckSetup(): Promise<
  Array<{ name: string; passed: boolean }>
> {
  const none: Array<{ name: string; passed: boolean }> = [];
  const module = nativeModule();
  if (module === null) return Promise.resolve(none);
  return guardAsync('native.call', none, async () => {
    const answer: unknown = await module.checkSetup();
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
 * Listens to the native module's custom action events. `handler` runs inside the guard. Returns
 * the function that stops listening; without the native module there is nothing to listen to.
 */
export function listenToActions(handler: (event: unknown) => void): () => void {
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
      ACTION_EVENT,
      guarded('native.event', handler)
    );
    return guarded('native.event', () => subscription.remove());
  });
}

/** Tests only: looks for the native module again. */
export function resetNativeForTests(): void {
  cached = undefined;
}
