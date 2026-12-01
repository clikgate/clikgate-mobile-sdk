import { Platform } from 'react-native';

import { bridgeProblem, sdkProblem } from './compat';
import { breakerOpen, guard, onBreaker } from './guard';
import { say } from './log';
import { nativeInfo, nativeModule, tell } from './native';

declare const require: (name: string) => unknown;

/**
 * Why in-app messages are off in this app, as a code. `null` while they are on.
 *
 * - `unsupported_platform`: not Android or iOS.
 * - `old_architecture`: the app runs React Native's old architecture, which the Clikgate SDK doesn't support.
 * - `not_linked`: the native code of this package isn't in the build.
 * - `sdk_missing`, `sdk_too_old`, `sdk_too_new`: the Clikgate SDK (`@clikgate/react-native`) isn't one this release works with.
 * - `native_mismatch`: the native code in the app was built from another release of this package.
 * - `not_configured`: `ClikgateMessages.configure` hasn't been called (or hasn't answered) yet.
 * - `no_signing_keys`: `configure` was given no public signing key.
 * - `native_refused`: the native add-on didn't start (its own line in the device log says why).
 * - `disabled`: the app called `setEnabled(false)`.
 * - `circuit_open`: three failures in ten minutes; off, natively too, until the app starts again.
 */
export type OffReason =
  | 'unsupported_platform'
  | 'old_architecture'
  | 'not_linked'
  | 'sdk_missing'
  | 'sdk_too_old'
  | 'sdk_too_new'
  | 'native_mismatch'
  | 'not_configured'
  | 'no_signing_keys'
  | 'native_refused'
  | 'disabled'
  | 'circuit_open';

export interface GateState {
  /** True when this package may create native views and call the native add-on. */
  readonly on: boolean;
  readonly reason: OffReason | null;
}

type Environment = { ok: true } | { ok: false; reason: OffReason };

let environment: Environment | undefined;
let configured: 'no' | 'yes' | OffReason = 'no';
let enabled = true;
let state: GateState = { on: false, reason: 'not_configured' };
const listeners = new Set<() => void>();
let stopBreaker: (() => void) | null = null;

function off(reason: OffReason, line: string | null): Environment {
  if (line !== null) say(line);
  return { ok: false, reason };
}

/** True when React Native draws with the New Architecture's renderer. */
function newArchitecture(): boolean {
  return (
    (globalThis as { nativeFabricUIManager?: unknown }).nativeFabricUIManager !=
    null
  );
}

/** The version of `@clikgate/react-native` in the app; `undefined` when the package isn't there. */
function sdkVersion(): unknown {
  try {
    const sdk = require('@clikgate/react-native') as {
      VERSION?: unknown;
    } | null;
    return sdk == null ? undefined : (sdk.VERSION ?? null);
  } catch {
    return undefined;
  }
}

function look(): Environment {
  if (Platform.OS !== 'android' && Platform.OS !== 'ios') {
    return off('unsupported_platform', null);
  }
  if (!newArchitecture()) {
    return off(
      'old_architecture',
      "Clikgate Engage needs React Native's New Architecture, as @clikgate/react-native does. In-app messages are off."
    );
  }
  if (nativeModule() === null) {
    return off(
      'not_linked',
      "Clikgate Engage: its native code isn't in this build. Rebuild the app after installing " +
        '@clikgate/react-native-engage (Expo: a development build or prebuild, not Expo Go). In-app messages are off.'
    );
  }
  const sdk = sdkProblem(sdkVersion());
  if (sdk !== null) return off(sdk.reason, sdk.line);
  const bridge = bridgeProblem(nativeInfo());
  if (bridge !== null) return off('native_mismatch', bridge);
  return { ok: true };
}

/**
 * Whether in-app messages can run in this build at all: looked at once, the first time anything
 * asks. Whatever goes wrong while looking counts as "no".
 */
function canRun(): Environment {
  if (environment === undefined) {
    environment = guard(
      'gate.environment',
      { ok: false, reason: 'not_linked' } as Environment,
      look
    );
    if (stopBreaker === null) stopBreaker = onBreaker(breakerOpened);
  }
  return environment;
}

/**
 * Three failures: off means off. The native add-on is switched off too, so no message shows over
 * an app whose JavaScript side says in-app messages are off, and it isn't switched on again in
 * this run of the app.
 */
function breakerOpened(): void {
  if (nativeStarted()) tell('setEnabled', false);
  refresh();
}

function compute(): GateState {
  // Nothing is looked at before the app asks for in-app messages
  if (environment === undefined && configured === 'no') {
    return { on: false, reason: 'not_configured' };
  }
  const env = canRun();
  if (!env.ok) return { on: false, reason: env.reason };
  if (breakerOpen()) return { on: false, reason: 'circuit_open' };
  if (configured === 'no') return { on: false, reason: 'not_configured' };
  if (configured !== 'yes') return { on: false, reason: configured };
  if (!enabled) return { on: false, reason: 'disabled' };
  return { on: true, reason: null };
}

function refresh(): void {
  const next = compute();
  if (next.on === state.on && next.reason === state.reason) return;
  state = next;
  for (const listener of Array.from(listeners)) {
    guard('gate.listener', undefined, listener);
  }
}

/** The gate as it is now. The same object until something changes. */
export function gateState(): GateState {
  return state;
}

/** Told whenever the gate changes. Returns the function that stops telling. */
export function subscribeToGate(listener: () => void): () => void {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

/** Looks at the build (once) and says whether in-app messages can run in it. */
export function environmentAllows(): boolean {
  const ok = canRun().ok;
  refresh();
  return ok;
}

/** `configure` was answered: in-app messages may start, or why they didn't. */
export function setConfigured(result: 'yes' | OffReason): void {
  configured = result;
  refresh();
}

/** The app's own switch. */
export function setEnabledInApp(value: boolean): void {
  enabled = value;
  refresh();
}

export function enabledInApp(): boolean {
  return enabled;
}

/**
 * What the native add-on's own switch is told: on, unless the app switched in-app messages off or
 * three failures did.
 */
export function nativeMayRun(): boolean {
  return enabled && !breakerOpen();
}

/**
 * True once the native add-on was started in this run of the app: calls that only tell it
 * something (the language, the screen) reach it from then on, also while messages are switched off.
 */
export function nativeStarted(): boolean {
  return environment !== undefined && environment.ok && configured !== 'no';
}

/** Tests only: as when the app has just started. */
export function resetGateForTests(): void {
  environment = undefined;
  configured = 'no';
  enabled = true;
  state = { on: false, reason: 'not_configured' };
  listeners.clear();
  if (stopBreaker !== null) stopBreaker();
  stopBreaker = null;
}
