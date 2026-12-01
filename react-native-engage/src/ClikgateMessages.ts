import {
  type ClikgateActionHandler,
  actionKeys,
  keepHandler,
  listenForActions,
  sendActionKeys,
} from './internal/actions';
import {
  type OffReason,
  enabledInApp,
  environmentAllows,
  gateState,
  nativeStarted,
  setConfigured,
  setEnabledInApp,
} from './internal/gate';
import { guard, guardAsync } from './internal/guard';
import { say } from './internal/log';
import {
  nativeCheckSetup,
  nativeConfigure,
  nativePair,
  tell,
} from './internal/native';
import { wrapperSteps } from './features/setupSteps';
import { type ClikgateMessageTheme, themeArgs } from './features/theme';
import { CLIKGATE_SDK_MIN, VERSION } from './version';

/** What `ClikgateMessages.configure` takes. */
export interface ClikgateMessagesConfig {
  /**
   * Your organisation's public signing keys, as text (`cgpk_live_…`, `cgpk_backup_…`,
   * `cgpk_test_…`): the ones your signing setup printed. They aren't secret. The app shows a
   * message only when one of these keys signed it. Never put a secret key (`cgsk_…`) in an app.
   */
  signingKeys: readonly string[];
  /** Your app's languages, as BCP-47 codes (`en-NG`, `pcm`, `yo`, `ha`, `ig`, `fr`). */
  languages?: readonly string[] | null;
  /** The language your app is in now. Call `setLanguage` when it changes. */
  language?: string | null;
  /** Your app's look, for "Match my app" messages, and its font for every message. Call `setTheme` when it changes. */
  theme?: ClikgateMessageTheme | null;
  /** Custom actions buttons can run, by key (for example `open_kyc`). */
  actions?: Readonly<Record<string, ClikgateActionHandler>>;
  /** Pages your app opens by path (for example `/wallet/fund`), suggested to your team in the editor. */
  paths?: readonly string[];
}

/** One step of "Check my setup", by name, and whether it passed. */
export interface ClikgateSetupStep {
  readonly name: string;
  readonly passed: boolean;
}

/** Whether in-app messages are on in this app, and the reason code when they aren't. */
export interface ClikgateMessagesStatus {
  readonly on: boolean;
  readonly reason: OffReason | null;
}

const MOST_KEYS = 16;
const LONGEST_KEY = 200;
const MOST_LANGUAGES = 100;
const MOST_PATHS = 500;
const LONGEST_PAIRING_TEXT = 2048;
const LANGUAGE = /^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8}){0,2}$/;
const SECRET_KEY = /cgsk_/i;

/** What the app said before `configure`: handed to the native add-on when it starts. */
const early: {
  screen: string | null;
  language: string | null;
  theme: Record<string, unknown> | null;
  paths: string[];
  debugLog: boolean;
} = { screen: null, language: null, theme: null, paths: [], debugLog: false };

/**
 * The public keys among `given`, each once, as they were written (the native add-on reads and
 * checks them). A secret key never leaves this function: it is left out, and the log says so
 * without showing it.
 */
function publicKeys(given: unknown): string[] {
  const out: string[] = [];
  if (!Array.isArray(given)) return out;
  for (const item of given) {
    if (typeof item !== 'string') continue;
    const key = item.trim();
    if (key.length === 0 || key.length > LONGEST_KEY) continue;
    if (SECRET_KEY.test(key)) {
      say(
        'Clikgate Engage: a secret signing key (cgsk_…) was given to configure and left out. ' +
          'Secret keys stay on your server; an app holds the public keys (cgpk_…) only.'
      );
      continue;
    }
    if (!out.includes(key)) out.push(key);
    if (out.length >= MOST_KEYS) break;
  }
  return out;
}

function languageCodes(given: unknown): string[] | null {
  if (!Array.isArray(given)) return null;
  const out: string[] = [];
  for (const item of given) {
    if (
      typeof item === 'string' &&
      LANGUAGE.test(item) &&
      !out.includes(item)
    ) {
      out.push(item);
    }
    if (out.length >= MOST_LANGUAGES) break;
  }
  return out;
}

function appPaths(given: unknown, known: readonly string[]): string[] {
  const out: string[] = [];
  if (!Array.isArray(given)) return out;
  for (const item of given) {
    if (
      typeof item === 'string' &&
      item.startsWith('/') &&
      !item.startsWith('//') &&
      item.length <= 200 &&
      !out.includes(item) &&
      !known.includes(item)
    ) {
      out.push(item);
    }
    if (out.length + known.length >= MOST_PATHS) break;
  }
  return out;
}

function languageCode(given: unknown): string | null {
  return typeof given === 'string' && LANGUAGE.test(given) ? given : null;
}

/** Why the native add-on didn't start, with the one line for the log. */
function refusal(reason: string | null): OffReason {
  if (reason === 'no_signing_keys') {
    say(
      'Clikgate Engage: configure was given no public signing key (cgpk_…). In-app messages are off.'
    );
    return 'no_signing_keys';
  }
  say(
    "Clikgate Engage: the native add-on didn't start (the device log says why). In-app messages are off."
  );
  return 'native_refused';
}

/**
 * In-app messages: messages your team creates in the Clikgate dashboard and your app shows with
 * its own native views, in named places (`ClikgatePlace`) and over its screens
 * (`ClikgateOverlayHost`).
 *
 * This is a thin layer over the native Clikgate Engage add-ons for Android and iOS, which check
 * every message's signature, store its images, lay it out and draw it. Nothing here runs until
 * `configure` is called, and nothing here can show a message by itself. Every call is safe to
 * make in any build: where in-app messages can't run, calls do nothing and `status()` says why.
 */
export const ClikgateMessages = {
  /** Version of this package. */
  version: VERSION,

  /**
   * Starts in-app messages. Call it once when your app starts, after `Clikgate.configure`.
   * Resolves `true` when they may run in this build; it never rejects.
   *
   * ```ts
   * await Clikgate.configure({ sdkKey });
   * await ClikgateMessages.configure({
   *   signingKeys: ['cgpk_live_…', 'cgpk_backup_…', 'cgpk_test_…'],
   *   languages: ['en-NG', 'pcm', 'yo'],
   *   language: i18n.language,
   *   actions: { open_kyc: () => navigation.navigate('Kyc') },
   * });
   * ```
   *
   * Until your organisation publishes its first message, the native add-on then does nothing at
   * all: no network call, no download, no drawing.
   */
  configure(config: ClikgateMessagesConfig): Promise<boolean> {
    return guardAsync('api.configure', false, async () => {
      if (!environmentAllows()) return false;
      const given: Partial<ClikgateMessagesConfig> =
        typeof config === 'object' && config !== null ? config : {};
      const signingKeys = publicKeys(given.signingKeys);
      const actions = given.actions;
      if (typeof actions === 'object' && actions !== null) {
        for (const [key, handler] of Object.entries(actions)) {
          keepHandler(key, handler);
        }
      }
      early.paths.push(...appPaths(given.paths, early.paths));
      // Custom actions are known to the native add-on before it reads its first message
      listenForActions();
      const sent = {
        actions: actionKeys(),
        paths: early.paths.slice(),
        screen: early.screen,
        language: languageCode(given.language) ?? early.language,
        theme: themeArgs(given.theme) ?? early.theme,
        enabled: enabledInApp(),
        debugLog: early.debugLog,
      };
      if (sent.language !== null) early.language = sent.language;
      early.theme = sent.theme;
      const answer = await nativeConfigure({
        signingKeys,
        languages: languageCodes(given.languages),
        language: sent.language,
        theme: sent.theme,
        actions: sent.actions,
        paths: sent.paths,
        screen: sent.screen,
        // The app's own switch as it is in this run of the app, on both platforms
        enabled: sent.enabled,
        debugLog: sent.debugLog,
        wrapper: {
          name: 'react-native',
          version: VERSION,
          requiresSdk: CLIKGATE_SDK_MIN,
        },
      });
      const started =
        signingKeys.length === 0
          ? refusal('no_signing_keys')
          : answer.ok
            ? 'yes'
            : refusal(answer.reason);
      setConfigured(started);
      // What the app said while the native add-on was starting reaches it now
      if (early.language !== null && early.language !== sent.language) {
        tell('setLanguage', early.language);
      }
      if (early.theme !== null && early.theme !== sent.theme) {
        tell('setTheme', early.theme);
      }
      if (early.screen !== null && early.screen !== sent.screen) {
        tell('setScreen', early.screen);
      }
      if (enabledInApp() !== sent.enabled) tell('setEnabled', enabledInApp());
      if (early.debugLog !== sent.debugLog) {
        tell('setDebugLog', early.debugLog);
      }
      if (actionKeys().length !== sent.actions.length) sendActionKeys();
      if (early.paths.length > sent.paths.length) {
        tell('registerPaths', early.paths.slice(sent.paths.length));
      }
      return started === 'yes';
    });
  },

  /**
   * Your app's look for "Match my app" messages, and its font for every message: colours (light
   * and dark), corner radius, appearance, font family and weights. Call it at start (or pass
   * `theme` to `configure`) and again whenever your theme changes; messages on screen are drawn
   * again with it. Values that aren't usable are left out.
   */
  setTheme(theme: ClikgateMessageTheme): void {
    guard('api.setTheme', undefined, () => {
      const args = themeArgs(theme);
      if (args === null) return;
      early.theme = args;
      if (nativeStarted()) tell('setTheme', args);
    });
  },

  /**
   * Your app switched its language: a message on screen is drawn again in it at once, or closes
   * when it has no version in that language and no fallback. With i18next:
   * `i18n.on('languageChanged', (code) => ClikgateMessages.setLanguage(code))`.
   */
  setLanguage(code: string): void {
    guard('api.setLanguage', undefined, () => {
      const language = languageCode(code);
      if (language === null) return;
      early.language = language;
      if (nativeStarted()) tell('setLanguage', language);
    });
  },

  /**
   * The screen the person is on, by the name your team sees in the dashboard (for example
   * `wallet`). Pop-up messages can show when a screen opens or after some seconds on it, and
   * never on quiet screens (by default any screen whose name has `login`, `pin`, `otp`,
   * `password` or `payment` in it). Call it whenever the screen changes, for example from your
   * navigation container's `onReady` and `onStateChange`.
   */
  setScreen(name: string): void {
    guard('api.setScreen', undefined, () => {
      if (typeof name !== 'string') return;
      const screen = name.trim();
      if (screen.length === 0 || screen.length > 100) return;
      early.screen = screen;
      if (nativeStarted()) tell('setScreen', screen);
    });
  },

  /**
   * Your own off switch. `false` takes down any message on screen at once and stops in-app
   * messages completely (no calls, no downloads, no drawing) until you pass `true` again. It
   * holds for this run of the app: call it at each start for as long as messages should stay
   * off. Deep links, attribution, goals and referrals are never affected.
   */
  setEnabled(enabled: boolean): void {
    guard('api.setEnabled', undefined, () => {
      const value = enabled !== false;
      setEnabledInApp(value);
      if (nativeStarted()) tell('setEnabled', value);
    });
  },

  /** False after `setEnabled(false)`. */
  isEnabled(): boolean {
    return enabledInApp();
  },

  /**
   * Registers a custom action (for example `open_kyc`: lowercase letters, digits and `_`) that
   * buttons can run. Your team picks it in the editor; `handler` runs just after the tap, with
   * the values the message gives. Register your actions before `configure` (or pass them to it):
   * a message whose button names an action the app hasn't registered isn't shown. If the handler
   * throws, the message stays and the tap is reported as failed.
   */
  registerAction(key: string, handler: ClikgateActionHandler): void {
    guard('api.registerAction', undefined, () => {
      if (!keepHandler(key, handler)) return;
      if (nativeStarted()) sendActionKeys();
    });
  },

  /**
   * Pages your app opens by path (for example `/wallet/fund` or `/product/:id`), suggested to
   * your team in the editor.
   */
  registerPaths(paths: readonly string[]): void {
    guard('api.registerPaths', undefined, () => {
      const fresh = appPaths(paths, early.paths);
      if (fresh.length === 0) return;
      early.paths.push(...fresh);
      if (nativeStarted()) tell('registerPaths', fresh);
    });
  },

  /**
   * Pairs this phone with the dashboard ("Preview on my phone", "Show now"), with the code the
   * dashboard shows or the text of its QR code. It works in test builds and in the app from the
   * store; what a paired phone may show is decided by the native add-on from each message's
   * signature. Resolves whether the phone was paired; it never rejects.
   */
  pair(code: string): Promise<boolean> {
    return guardAsync('api.pair', false, async () => {
      if (typeof code !== 'string') return false;
      const text = code.trim();
      if (text.length === 0 || text.length > LONGEST_PAIRING_TEXT) return false;
      if (!gateState().on) return false;
      return nativePair(text);
    });
  },

  /**
   * "Check my setup". First this package's own steps (the platform, the New Architecture, its
   * native code, the Clikgate SDK, the signing keys, the start: see `status()`), as far as they
   * are known; then, while in-app messages are on, the native add-on's: the theme, the places,
   * the screens, every button's page and custom action in the messages this phone has, the
   * languages and the font. With a test SDK key the add-on's result also appears in the
   * dashboard.
   */
  checkSetup(): Promise<ClikgateSetupStep[]> {
    return guardAsync('api.checkSetup', [] as ClikgateSetupStep[], async () => {
      const state = gateState();
      const own: ClikgateSetupStep[] = wrapperSteps(state);
      if (!state.on) return own;
      return own.concat(await nativeCheckSetup());
    });
  },

  /** Deletes the stored images and messages and fetches them again, to try the first download (a test tool). */
  clearCache(): void {
    guard('api.clearCache', undefined, () => {
      if (nativeStarted()) tell('clearCache');
    });
  },

  /**
   * Explains in the device log why each message did or didn't show, with internal ids only. The
   * native add-ons keep it to test builds; anywhere else it stays off.
   */
  setDebugLogEnabled(enabled: boolean): void {
    guard('api.debugLog', undefined, () => {
      early.debugLog = enabled === true;
      if (nativeStarted()) tell('setDebugLog', early.debugLog);
    });
  },

  /** Whether in-app messages are on in this app, and the reason code when they aren't. */
  status(): ClikgateMessagesStatus {
    return guard<ClikgateMessagesStatus>(
      'api.status',
      { on: false, reason: 'circuit_open' },
      () => {
        const state = gateState();
        return { on: state.on, reason: state.reason };
      }
    );
  },
};

/** The screen last given to `setScreen`: a place that names no screen of its own sits on this one. */
export function screenNow(): string | null {
  return early.screen;
}

/** Tests only: as when the app has just started. */
export function resetApiForTests(): void {
  early.screen = null;
  early.language = null;
  early.theme = null;
  early.paths = [];
  early.debugLog = false;
}
