/**
 * One run of an app, for tests: a fake native module, a fake native place view, the Clikgate SDK
 * the app has, and this package loaded fresh (its state is what an app has just after it started).
 */
import type * as ReactNamespace from 'react';
import type * as RendererNamespace from 'react-test-renderer';

import type * as Api from '../index';
import type * as GuardModule from '../internal/guard';
import type * as GateModule from '../internal/gate';

/** A fake `ClikgateMessages` native module: every method a jest.fn. */
export function createNative(overrides: Record<string, unknown> = {}) {
  return {
    info: jest.fn((): object => ({
      bridge: 1,
      version: '3.0.0',
      platform: 'test',
    })),
    configure: jest.fn((_args: object): Promise<object> =>
      Promise.resolve({ ok: true, reason: null, keysKept: false })
    ),
    setTheme: jest.fn((_theme: object) => {}),
    setLanguage: jest.fn((_code: string) => {}),
    setScreen: jest.fn((_name: string) => {}),
    setEnabled: jest.fn((_enabled: boolean) => {}),
    attachOverlays: jest.fn(() => {}),
    detachOverlays: jest.fn(() => {}),
    registerActions: jest.fn((_keys: string[]) => {}),
    registerPaths: jest.fn((_paths: string[]) => {}),
    actionFailed: jest.fn((_key: string) => {}),
    placeFailed: jest.fn((_placeKey: string, _reason: string) => {}),
    setLocalVariables: jest.fn(
      (_names: string[], _descriptions: string[]) => {}
    ),
    setValuesSource: jest.fn((_present: boolean) => {}),
    answerValues: jest.fn(
      (_ask: number, _values: Record<string, string>): boolean => true
    ),
    pair: jest.fn((_text: string): Promise<boolean> => Promise.resolve(true)),
    unpair: jest.fn(() => {}),
    checkSetup: jest.fn((): Promise<object> =>
      Promise.resolve({ steps: [{ name: 'sdk_version', passed: true }] })
    ),
    clearCache: jest.fn(() => {}),
    setDebugLog: jest.fn((_enabled: boolean) => {}),
    addListener: jest.fn((_eventName: string) => {}),
    removeListeners: jest.fn((_count: number) => {}),
    ...overrides,
  };
}

export type FakeNative = ReturnType<typeof createNative>;

export interface LaunchOptions {
  /** The native module in the build; null: not linked. */
  native?: FakeNative | null;
  /** `@clikgate/react-native`'s VERSION; undefined: the package isn't installed. */
  sdk?: unknown;
  /** Whether `@clikgate/react-native` is installed at all. */
  sdkInstalled?: boolean;
  /**
   * What the Clikgate SDK answers when it is asked for the key it was configured with: a key (a
   * test key when left out, so the tools for Test mode work), or a function that answers or
   * rejects as the Clikgate SDK would. Null: this Clikgate SDK has no such call.
   */
  sdkKey?: string | null | (() => Promise<unknown>);
  platform?: string;
  newArchitecture?: boolean;
  /** The native place view; a function component here stands for one that can't be had. */
  placeView?: unknown;
}

export interface App {
  api: typeof Api;
  native: FakeNative | null;
  React: typeof ReactNamespace;
  renderer: typeof RendererNamespace;
  guard: typeof GuardModule;
  gate: typeof GateModule;
  /** Every line this package wrote for the developer. */
  lines: () => string[];
  /** Sends the event the native module sends for a custom action. */
  emitAction: (event: unknown) => void;
  /** Sends the event the native module sends (on iOS) when a button opens a page of the app. */
  emitPath: (event: unknown) => void;
  /** How many listeners the native module's action event has. */
  actionListeners: () => number;
  /** Sends the event the native module sends when the native add-on asks for the app's values. */
  emitValues: (event: unknown) => void;
  /** How many listeners the native module's values event has. */
  valuesListeners: () => number;
  /** The Clikgate SDK's call that says which key it was configured with (null: it has none). */
  sdkContext: jest.Mock | null;
  /** Lets what was started without being waited for (a call that asks the Clikgate SDK first) finish. */
  settle: () => Promise<void>;
  warn: jest.SpyInstance;
}

export const PLACE_VIEW = 'ClikgatePlaceView';
export const KEYS = [
  'cgpk_live_agtu4odsredx3bo54ljijntclfrhie7h5q3lvve7o2vstaiavdfxyjkogipq',
];

/** Starts the app again: everything this package remembers is gone, as after a real start. */
export function launch(options: LaunchOptions = {}): App {
  jest.resetModules();
  const native = options.native === undefined ? createNative() : options.native;
  const globals = globalThis as { nativeFabricUIManager?: unknown };
  // On the old architecture the renderer's global isn't there. (It is set to undefined, not deleted:
  // React Native's own test setup reads it by its bare name.)
  globals.nativeFabricUIManager =
    options.newArchitecture === false ? undefined : {};

  const key =
    options.sdkKey === undefined ? 'cg_sdk_test_example' : options.sdkKey;
  const sdkContext: jest.Mock | null =
    key === null
      ? null
      : jest.fn(
          typeof key === 'function'
            ? key
            : () => Promise.resolve({ sdkKey: key, installationId: 'inst-1' })
        );
  jest.doMock('../specs/NativeClikgateMessages', () => ({
    __esModule: true,
    default: native,
  }));
  jest.doMock('../specs/ClikgatePlaceViewNativeComponent', () => ({
    __esModule: true,
    default: options.placeView === undefined ? PLACE_VIEW : options.placeView,
  }));
  if (options.sdkInstalled === false) {
    jest.doMock(
      '@clikgate/react-native',
      () => {
        throw new Error("Cannot find module '@clikgate/react-native'");
      },
      { virtual: true }
    );
  } else {
    const version = 'sdk' in options ? options.sdk : '2.1.8';
    jest.doMock(
      '@clikgate/react-native',
      () =>
        sdkContext === null
          ? { VERSION: version }
          : { VERSION: version, Clikgate: { getRequestContext: sdkContext } },
      { virtual: true }
    );
  }

  const RN = require('react-native');
  RN.Platform.OS = options.platform ?? 'android';
  const warn = jest.spyOn(console, 'warn').mockImplementation(() => {});
  const api = require('../index') as typeof Api;
  return {
    api,
    native,
    React: require('react'),
    renderer: require('react-test-renderer'),
    guard: require('../internal/guard'),
    gate: require('../internal/gate'),
    warn,
    lines: () =>
      warn.mock.calls
        .map((call) => String(call[0]))
        .filter((line) => line.startsWith('[Clikgate Engage] ')),
    emitAction: (event) =>
      RN.DeviceEventEmitter.emit('ClikgateMessagesAction', event),
    emitPath: (event) =>
      RN.DeviceEventEmitter.emit('ClikgateMessagesPath', event),
    actionListeners: () =>
      RN.DeviceEventEmitter.listenerCount('ClikgateMessagesAction'),
    emitValues: (event) =>
      RN.DeviceEventEmitter.emit('ClikgateMessagesValues', event),
    valuesListeners: () =>
      RN.DeviceEventEmitter.listenerCount('ClikgateMessagesValues'),
    sdkContext,
    settle: async () => {
      for (let i = 0; i < 5; i++) await Promise.resolve();
    },
  };
}

/** Starts the app and starts in-app messages in it. */
export async function launchConfigured(
  options: LaunchOptions = {},
  config: Record<string, unknown> = {}
): Promise<App> {
  const app = launch(options);
  await app.api.ClikgateMessages.configure({
    signingKeys: KEYS,
    ...config,
  } as never);
  return app;
}

/** What a native place sends when it wants room. */
export function heightEvent(height: unknown, animated: unknown = false) {
  return { nativeEvent: { height, animated } };
}
