import type { TurboModule } from 'react-native';
import { TurboModuleRegistry } from 'react-native';
import type { UnsafeObject } from './codegenTypes';

/**
 * Codegen spec of the native module `ClikgateMessages`: the calls from JavaScript into the native
 * Clikgate Engage add-ons. Nothing here draws, checks or fetches a message; the native add-ons do.
 *
 * Calls return nothing or resolve; they never reject for something the app did. Custom actions a
 * message's button asks for arrive as `ClikgateMessagesAction` events (`NativeEventEmitter`),
 * and a question for the app's own values as `ClikgateMessagesValues`, hence `addListener` /
 * `removeListeners`.
 */
export interface Spec extends TurboModule {
  /** What this build's native side is: `{bridge, version, platform}`. Answered at once, no work. */
  info(): UnsafeObject;

  /**
   * Starts in-app messages with `{signingKeys, languages, language, theme, actions, paths, screen, enabled, debugLog, checkIntervalSeconds, variables, descriptions, values, wrapper}`
   * (`checkIntervalSeconds` only when the app gave one; the native add-on clamps it to 60–900;
   * `variables` and `descriptions` as in `setLocalVariables`, only when the app named any;
   * `values: true` only when the app has a function for its values, as `setValuesSource`).
   * Resolves `{ok, reason, keysKept}`. The signing keys of the first call that brings any hold for
   * this run of the app: a later call can't change them (`keysKept`).
   */
  configure(args: UnsafeObject): Promise<UnsafeObject>;
  /** The app's look for "Match my app" messages: `{colors, darkColors, cornerRadius, appearance, fontFamily, fontWeights}`. */
  setTheme(theme: UnsafeObject): void;
  setLanguage(code: string): void;
  setScreen(name: string): void;
  setEnabled(enabled: boolean): void;
  /** The app's overlay host is mounted: messages may show over the app from now on. */
  attachOverlays(): void;
  /** The app's last overlay host is gone (or messages went off): no message may show over the app. */
  detachOverlays(): void;

  /** The keys of the custom actions JavaScript has handlers for. */
  registerActions(keys: Array<string>): void;
  registerPaths(paths: Array<string>): void;
  /** A custom action's handler was missing or threw. */
  actionFailed(key: string): void;
  /** The JavaScript around a place failed: what the place shows is taken down. */
  placeFailed(placeKey: string, reason: string): void;

  /**
   * The app's own variables: their names and, at the same positions, their descriptions (empty
   * text: none). Never a value.
   */
  setLocalVariables(names: Array<string>, descriptions: Array<string>): void;
  /**
   * Whether JavaScript has a function that gives the app's values. While it has one, the native
   * module sends a `ClikgateMessagesValues` event `{ask, needed}` each time the native add-on
   * asks for values, and waits for `answerValues` no longer than the add-on does.
   */
  setValuesSource(present: boolean): void;
  /**
   * The answer to the question `ask`: the values the app gave, as text by name (none: the
   * fallbacks show). Answered at once, like `info`, so the answer waits behind no other call;
   * true when the question was still open. An answer that comes too late, or twice, is dropped.
   */
  answerValues(ask: number, values: UnsafeObject): boolean;

  /** Pairs this phone with the dashboard, with the code or the text of its QR code. */
  pair(text: string): Promise<boolean>;
  /** Ends this phone's time as a preview phone. */
  unpair(): void;
  /** Resolves `{steps: [{name, passed}]}`. */
  checkSetup(): Promise<UnsafeObject>;
  /** A tool for Test mode: JavaScript calls it only while the app's Clikgate SDK key is a test key. */
  clearCache(): void;
  setDebugLog(enabled: boolean): void;

  addListener(eventName: string): void;
  removeListeners(count: number): void;
}

/** `null` when the native module isn't in this build (web, tests, Expo Go, an app not rebuilt). */
export default TurboModuleRegistry == null
  ? null
  : TurboModuleRegistry.get<Spec>('ClikgateMessages');
