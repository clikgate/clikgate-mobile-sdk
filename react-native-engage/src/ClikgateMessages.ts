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
  nativeMayRun,
  nativeStarted,
  setConfigured,
  setEnabledInApp,
} from './internal/gate';
import { breakerOpen, guard, guardAsync } from './internal/guard';
import { say } from './internal/log';
import { testMode } from './internal/mode';
import {
  nativeCheckSetup,
  nativeConfigure,
  nativePair,
  tell,
} from './internal/native';
import { listenForPaths } from './internal/paths';
import {
  type ClikgateLocalVariable,
  type ClikgateMessageValues,
  type VariableLists,
  hasSource,
  keepSource,
  listenForValues,
  variableLists,
} from './internal/values';
import { wrapperSteps } from './features/setupSteps';
import { type ClikgateMessageTheme, themeArgs } from './features/theme';
import { CLIKGATE_SDK_MIN, VERSION } from './version';

/** What `ClikgateMessages.configure` takes. */
export interface ClikgateMessagesConfig {
  /**
   * Your organisation's public signing keys, as text (`cgpk_live_…`, `cgpk_backup_…`,
   * `cgpk_test_…`): the ones your signing setup printed. They aren't secret. The app shows a
   * message only when one of these keys signed it. Never put a secret key (`cgsk_…`) in an app.
   *
   * The keys of the first `configure` that brings any hold for as long as the app runs: a later
   * call can't change them. New keys reach your users with a new version of your app.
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
  /**
   * Pages your app opens by path (for example `/wallet/fund` or `/product/:id`). They are
   * suggested to your team in the editor, and they are the list the phone checks: once your app
   * has registered any, a button whose page matches none of them opens its fallback instead.
   * Register none and every page goes to your `Clikgate.onDeepLink` listener.
   */
  paths?: readonly string[];
  /**
   * How often, in seconds, the phone asks Clikgate whether anything changed while your app is in
   * the foreground, so new messages, edits and pauses arrive without an app restart. It also asks
   * when the app opens, when it returns to the foreground and when the network comes back.
   *
   * Default 180 (3 minutes); allowed 60 to 900. The native add-on clamps a value outside that
   * range and writes one line to the debug log. Rules that always win over this setting: Clikgate
   * can only make checks less frequent; Data Saver (Android), Low Data Mode (iOS) or a 2G
   * connection use 600 seconds or this setting if it is longer; a check is skipped when the SDK
   * already talked to Clikgate within the interval; there are never checks in the background; and
   * at most 60 checks are made per hour.
   *
   * @default 180
   */
  checkIntervalSeconds?: number;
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
/** What a public key's text looks like. Whether it is a key is the native add-on's to say. */
const PUBLIC_KEY = /^cgpk_(live|backup|test)_[a-z2-7]+$/;

/** What the app said before `configure`: handed to the native add-on when it starts. */
const early: {
  screen: string | null;
  language: string | null;
  theme: Record<string, unknown> | null;
  paths: string[];
  debugLog: boolean;
  variables: VariableLists | null;
} = {
  screen: null,
  language: null,
  theme: null,
  paths: [],
  debugLog: false,
  variables: null,
};

/**
 * The public keys among `given`, each once, as they were written (the native add-on reads and
 * checks them). Only a text with the form of a public key leaves this function. A secret key is
 * left out, and the log says so without showing it; so is anything else (another kind of key
 * pasted by mistake, half a key).
 */
function publicKeys(given: unknown): string[] {
  const out: string[] = [];
  if (!Array.isArray(given)) return out;
  for (const item of given) {
    if (typeof item !== 'string') continue;
    const key = item.trim();
    if (key.length === 0) continue;
    if (SECRET_KEY.test(key)) {
      say(
        'Clikgate Engage: a secret signing key (cgsk_…) was given to configure and left out. ' +
          'Secret keys stay on your server; an app holds the public keys (cgpk_…) only.'
      );
      continue;
    }
    if (key.length > LONGEST_KEY || !PUBLIC_KEY.test(key)) {
      say(
        "Clikgate Engage: a text given to configure as a signing key isn't a public key " +
          '(cgpk_live_…, cgpk_backup_… or cgpk_test_…) and was left out.'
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

/**
 * The app's check interval, as it gave it: the native add-on clamps it. Left out (the add-on's
 * default holds) when it isn't a finite number, with one line.
 */
function checkInterval(given: unknown): number | null {
  if (given === undefined || given === null) return null;
  if (typeof given === 'number' && Number.isFinite(given)) return given;
  say(
    "Clikgate Engage: checkIntervalSeconds isn't a number of seconds and was left out. " +
      'The default, 180 seconds, applies.'
  );
  return null;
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
    "Clikgate Engage: the native add-on didn't start. In-app messages are off."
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
   *   checkIntervalSeconds: 180,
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
      listenForPaths();
      // So is the app's function for its values, and JavaScript listens before it says so
      if (hasSource()) listenForValues();
      const sent = {
        actions: actionKeys(),
        paths: early.paths.slice(),
        screen: early.screen,
        language: languageCode(given.language) ?? early.language,
        theme: themeArgs(given.theme) ?? early.theme,
        enabled: nativeMayRun(),
        debugLog: early.debugLog,
        variables: early.variables,
        values: hasSource(),
      };
      if (sent.language !== null) early.language = sent.language;
      early.theme = sent.theme;
      const interval = checkInterval(given.checkIntervalSeconds);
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
        // Passed as the app gave it, only when it gave one: the native add-on clamps it
        ...(interval === null ? {} : { checkIntervalSeconds: interval }),
        // The app's own variables: names and descriptions only, when the app named any
        ...(sent.variables === null
          ? {}
          : {
              variables: sent.variables.names,
              descriptions: sent.variables.descriptions,
            }),
        // That the app has a function for their values, when it has. A value never goes with
        // this call
        ...(sent.values ? { values: true } : {}),
        wrapper: {
          name: 'react-native',
          version: VERSION,
          requiresSdk: CLIKGATE_SDK_MIN,
        },
      });
      if (answer.keysKept) {
        say(
          'Clikgate Engage: configure was called again with other signing keys, or with none. ' +
            'The first ones hold until the app starts again.'
        );
      }
      // The keys the native add-on holds are what counts: the ones given now, or the first ones
      const started =
        signingKeys.length === 0 && !answer.keysKept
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
      if (nativeMayRun() !== sent.enabled) tell('setEnabled', nativeMayRun());
      if (early.debugLog !== sent.debugLog) {
        tell('setDebugLog', early.debugLog);
      }
      if (actionKeys().length !== sent.actions.length) sendActionKeys();
      if (early.paths.length > sent.paths.length) {
        tell('registerPaths', early.paths.slice(sent.paths.length));
      }
      if (early.variables !== null && early.variables !== sent.variables) {
        tell(
          'setLocalVariables',
          early.variables.names,
          early.variables.descriptions
        );
      }
      if (hasSource() !== sent.values) {
        if (hasSource()) listenForValues();
        tell('setValuesSource', hasSource());
      }
      // After three failures in-app messages stay off until the app starts again
      return started === 'yes' && !breakerOpen();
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
      // Said again for the same screen, it is a new visit of that screen for the native add-on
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
      // After three failures the native add-on stays off, whatever the app's own switch says
      if (nativeStarted()) tell('setEnabled', nativeMayRun());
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
   * Pages your app opens by path (for example `/wallet/fund` or `/product/:id`). They are
   * suggested to your team in the editor, and they are the list the phone checks: once your app
   * has registered any, a button whose page matches none of them opens its fallback instead of
   * reaching your `Clikgate.onDeepLink` listener. Register none and every page goes to your
   * listener.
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
   * Names are shared with Clikgate; values stay on this device and are never sent to Clikgate.
   *
   * The variables your app can fill in messages (`{{first_name}}`, `{{balance|your balance}}`).
   * Their names and descriptions are reported with your app version, so your team can pick them
   * in the editor; give the values with `onMessageValues`. Call it once when your app starts; a
   * later call replaces the list. A name is a letter, then up to 39 letters, digits or `_`; at
   * most 200. Never put a value in a description.
   *
   * ```ts
   * Engage.setLocalVariables([
   *   { name: 'first_name', description: 'Customer first name' },
   *   { name: 'balance', description: 'Wallet balance, like ₦12,400' },
   *   { name: 'tier', description: 'Bronze, Silver or Gold' },
   * ]);
   * ```
   */
  setLocalVariables(variables: readonly ClikgateLocalVariable[]): void {
    guard('api.setLocalVariables', undefined, () => {
      const lists = variableLists(variables);
      if (lists === null) return;
      early.variables = lists;
      if (nativeStarted()) {
        tell('setLocalVariables', lists.names, lists.descriptions);
      }
    });
  },

  /**
   * Names are shared with Clikgate; values stay on this device and are never sent to Clikgate.
   *
   * Gives the values of the variables you named with `setLocalVariables`, matched by name.
   * `values` is called only when a message that uses one is about to be drawn, with only the
   * names that message uses; return a value for each name you have now, as text (it is cut to 60
   * characters). It may be `async`: you have 300 ms. A name left out, a value that isn't text, a
   * function that throws or an answer that comes later shows the message's fallback, and the
   * message still shows on time. A value is used for that one drawing and nowhere else: it isn't
   * stored, logged or sent. When nobody is signed in, return nothing. Pictures your team asks for
   * from a paired phone cover the values, unless the phone was paired with "Pair and show my
   * values". Pass `null` to take the function away.
   *
   * ```ts
   * Engage.onMessageValues(async (needed) => ({
   *   first_name: session.user?.firstName,
   *   balance: formatNaira(await wallet.currentBalance()),
   *   tier: session.user?.tier,
   * }));
   * ```
   */
  onMessageValues(values: ClikgateMessageValues | null): void {
    guard('api.onMessageValues', undefined, () => {
      const had = hasSource();
      keepSource(values);
      if (!nativeStarted() || hasSource() === had) return;
      // JavaScript listens before the native add-on hears that there is a function to ask
      if (hasSource()) listenForValues();
      tell('setValuesSource', hasSource());
    });
  },

  /**
   * Pairs this phone with the dashboard ("Preview on my phone", "Show now"), with the code the
   * dashboard shows (or the text `clikgate-pair:<code>` its QR code holds where your organisation
   * has no link domain). Scanning the QR code of an organisation with a link domain needs no
   * call: it is a Clikgate link, and the native add-on asks the person on the phone before it
   * pairs. Give `pair` only a code the person holding the phone typed or scanned on a screen of
   * yours. It works in test builds and in the app from the store; what a paired phone may show
   * is decided by the native add-on from each message's signature. Resolves whether the phone
   * was paired; it never rejects.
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
   * Ends this phone's time as a preview phone: it forgets its pairing, a preview on screen is
   * taken off, and Clikgate is told, so the dashboard lists the phone no more. The phone is
   * unpaired at once, also when Clikgate can't be reached. It answers nothing and never throws;
   * before `configure` has answered it does nothing. To preview again, pair the phone again.
   */
  unpair(): void {
    guard('api.unpair', undefined, () => {
      if (nativeStarted()) tell('unpair');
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

  /**
   * A test tool: deletes the stored images and messages and fetches them again, to try the first
   * download. It works in Test mode only, that is while your app's Clikgate SDK key is a test key
   * (`cg_sdk_test_…`). With a live key it does nothing, so a call left in your code never costs
   * your users a download.
   */
  clearCache(): void {
    guard('api.clearCache', undefined, () => {
      if (!nativeStarted()) return;
      const asked = testMode().then((test) => {
        if (test === true) return tell('clearCache');
        say(
          test === false
            ? 'Clikgate Engage: clearCache is a tool for Test mode. With a live SDK key it does nothing.'
            : "Clikgate Engage: clearCache is a tool for Test mode, and the app's SDK key isn't known yet. " +
                'Call it after Clikgate.configure has answered.'
        );
      });
      // testMode never rejects; whatever tell or say did wrong is theirs
      asked.then(undefined, () => {});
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

/** Tests only: as when the app has just started. */
export function resetApiForTests(): void {
  early.screen = null;
  early.language = null;
  early.theme = null;
  early.paths = [];
  early.debugLog = false;
  early.variables = null;
}
