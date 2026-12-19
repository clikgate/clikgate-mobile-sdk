// Single source of truth for names, versions and domains the setup command writes into projects.
// Package coordinates and versions must equal the SDKs in this repository (android/gradle.properties,
// ios/Clikgate.podspec, flutter/pubspec.yaml, react-native/package.json): scripts/check_cli_sdk_versions.mjs
// fails when they drift.

import type { Platform } from './args';

export const CLI_VERSION = '2.1.6';

export const DEFAULT_API_URL = 'https://api.clikgate.com';
export const DASHBOARD_URL = 'https://app.clikgate.com';
export const DOCS_URL = 'https://clikgate.com/docs/setup-command';

/** The shared test link domain. Apps never declare it: debug builds get `<link_subdomain>.dev.ciz.to`. */
export const TEST_LINK_DOMAIN = 'dev.ciz.to';
/** Parent of every app's live link subdomain on Starter and up (`<link_subdomain>.ciz.to`). */
export const APP_LINK_PARENT = 'ciz.to';
/** Parent of an app's live link subdomain on the Free plan (`<link_subdomain>.ciz.ng`). */
export const FREE_APP_LINK_PARENT = 'ciz.ng';
/** Parents an app's live link subdomain can have. `ciz.ng` itself is a shared domain; `yourapp.ciz.ng` is not. */
export const APP_LINK_PARENTS = [APP_LINK_PARENT, FREE_APP_LINK_PARENT] as const;
/**
 * Clikgate's shared platform domains: many organisations' links live on them, so their
 * AASA / assetlinks list no customer app and they can't open one. Never written into a project; doctor
 * warns when a project still declares one.
 */
export const SHARED_PLATFORM_DOMAINS = ['ciz.to', 'ciz.ng', TEST_LINK_DOMAIN];
export const SHARED_DOMAIN_FIX = "remove this: shared domains can't open your app";

/**
 * `yourapp.ciz.to` (live; `yourapp.ciz.ng` on Free) → `yourapp.dev.ciz.to` (debug builds, every plan).
 * Only a fallback: the server's `link_hostnames` / `app_link_domains` say which parent the plan uses.
 */
export function appLinkHosts(subdomain: string, parent: string = APP_LINK_PARENT): { live: string; test: string } {
  return { live: `${subdomain}.${parent}`, test: `${subdomain}.${TEST_LINK_DOMAIN}` };
}

/** The parent (`ciz.to` or `ciz.ng`) of an app's live link host, else `ciz.to`. */
export function appLinkParentOf(liveHost: string | undefined): string {
  return APP_LINK_PARENTS.find((p) => liveHost?.toLowerCase().endsWith(`.${p}`)) ?? APP_LINK_PARENT;
}

/** A test host: an app's `<sub>.dev.ciz.to`, or the shared `dev.ciz.to` itself. */
export function isTestHost(host: string): boolean {
  return host === TEST_LINK_DOMAIN || host.endsWith(`.${TEST_LINK_DOMAIN}`);
}

/**
 * The app subdomain of a `<sub>.ciz.to` or (Free) `<sub>.ciz.ng` host (not `<sub>.dev.ciz.to`),
 * else undefined.
 */
export function appSubdomainOf(host: string): string | undefined {
  const m = /^([a-z0-9](?:[a-z0-9-]{1,28}[a-z0-9])?)\.(?:ciz\.to|ciz\.ng)$/.exec(host);
  return m && m[1] !== 'dev' ? m[1] : undefined;
}

export const MARKER_START = 'clikgate-setup:start';
export const MARKER_END = 'clikgate-setup:end';

export const SDK = {
  flutter: { package: 'clikgate_flutter', constraint: '^2.1.8', minimum: '2.1.8' },
  reactNative: { package: '@clikgate/react-native', constraint: '^2.1.8', minimum: '2.1.8' },
  android: { group: 'com.clikgate', artifact: 'clikgate-android', version: '2.1.8' },
  ios: { pod: 'Clikgate', podConstraint: '2.1.7', spm: 'https://github.com/clikgate/clikgate-ios-sdk', version: '2.1.8', pushProduct: 'ClikgatePush' },
} as const;

/**
 * Clikgate Engage: the add-on package with in-app messages, installed next to the unchanged Clikgate SDK when the
 * person wants in-app messages. Tracked like SDK above: scripts/check_cli_sdk_versions.mjs compares each entry with
 * the Engage package's own manifest in this repository (found by its package name). The iOS product is
 * `ClikgateEngage` in the same Swift package as Clikgate; its Swift module is `ClikgateMessages`.
 * There is no pod of it on CocoaPods, so iOS apps get it with Swift Package Manager only.
 */
export const ENGAGE = {
  flutter: { package: 'clikgate_engage', constraint: '^3.0.0', minimum: '3.0.0' },
  reactNative: { package: '@clikgate/react-native-engage', constraint: '^3.0.0', minimum: '3.0.0' },
  android: { group: 'com.clikgate', artifact: 'clikgate-engage', version: '1.0.0' },
  ios: { product: 'ClikgateEngage', module: 'ClikgateMessages', version: '1.0.0' },
} as const;

/**
 * The "Next steps" goal example per project type: one goal() method with the Provider enum. On a Payment goal
 * the app only reports the payment (provider and reference); it counts when the provider or server confirms it.
 */
export const GOAL_SNIPPET: Record<Platform, string> = {
  android: 'Clikgate.goal("purchase", reference = "T123456", provider = Provider.PAYSTACK)',
  ios: 'Clikgate.shared.goal("purchase", reference: "T123456", provider: .paystack)',
  flutter: "Clikgate.goal('purchase', reference: 'T123456', provider: ClikgateProvider.paystack)",
  'react-native': "Clikgate.goal('purchase', { reference: 'T123456', provider: ClikgateProvider.Paystack })",
  expo: "Clikgate.goal('purchase', { reference: 'T123456', provider: ClikgateProvider.Paystack })",
};

/**
 * Identifying signed-in users. Path A (the default): the business's server returns an identity
 * token made with the server SDK's createIdentityToken (secret in CLIKGATE_IDENTITY_SECRET, server only) and the app
 * passes it to identifyUser(). Path B: the app sends getInstallationId() to its own server, which calls identifyUser.
 */
export const IDENTIFY_GUIDE_URL = 'https://clikgate.com/docs/identify-users';
export const IDENTIFY_SNIPPET: Record<Platform, string> = {
  android: 'Clikgate.identifyUser(customerId = user.id, identityToken = response.clikgateIdentityToken)',
  ios: 'Clikgate.shared.identifyUser(customerId: user.id, identityToken: response.clikgateIdentityToken)',
  flutter: 'Clikgate.identifyUser(customerId: user.id, identityToken: response.clikgateIdentityToken)',
  'react-native': 'Clikgate.identifyUser({ customerId: user.id, identityToken: response.clikgateIdentityToken })',
  expo: 'Clikgate.identifyUser({ customerId: user.id, identityToken: response.clikgateIdentityToken })',
};
export const INSTALLATION_ID_SNIPPET: Record<Platform, string> = {
  android: 'Clikgate.getInstallationId()',
  ios: 'try await Clikgate.shared.installationId()',
  flutter: 'await Clikgate.getInstallationId()',
  'react-native': 'await Clikgate.getInstallationId()',
  expo: 'await Clikgate.getInstallationId()',
};

// ------------------------------------------------------------------- websites

/** The web script's URL, as in the dashboard's snippet. */
export const WEB_SCRIPT_URL = 'https://sdk.clikgate.com/v1/static/clikgate.js';
/** The keep route on the business's own server (the web script's `data-server-endpoint`). */
export const KEEP_ROUTE_PATH = '/cg/keep';
/** A publishable web key. Not secret; never an API key (`cg_live_…`) or SDK key in a page. */
export const WEB_KEY = /^cgw_(test|live)_[A-Za-z0-9_-]+$/;
export const WEB_KEY_PLACEHOLDER = 'cgw_test_REPLACE_ME';
/** Honest wording only: never "never lost", "forever" or "guaranteed". */
export const SAFARI_NOTE =
  "Safari, and every browser on iPhone, keeps a click ID saved by a script for up to 7 days (sometimes less). When your server saves it, it lasts as long as you choose, up to the browser's limit.";

/**
 * Server SDK packages for the keep route. The command never writes these into a project (it adds only the mobile
 * SDKs); it prints the install command. No versions here: the keep route ships in each server SDK's next minor
 * (after 1.1.0). If a minimum version is ever written or checked, add it here and to check_cli_sdk_versions.mjs.
 */
export const SERVER_SDK = {
  node: '@clikgate/node',
  python: 'clikgate',
  laravel: 'clikgate/clikgate-laravel',
  springBoot: 'com.clikgate:clikgate-spring-boot-starter',
  dotnet: 'Clikgate.AspNetCore',
  go: 'github.com/clikgate/clikgate-go',
} as const;

/**
 * Where the Play app signing key's SHA-256 is. Play Console's menu names have changed over time, so every message
 * uses this one text with the older name and a search hint.
 */
export const PLAY_SIGNING_PATH =
  "Play Console › your app › App integrity › App signing (in older menus: Setup › App signing) › App signing key certificate › SHA-256 (or search Play Console for 'App signing')";

// ------------------------------------------------------------------- message signing

/** The signing settings file the server SDKs and the signing service read (rules, key vault references, public keys). */
export const SIGNING_SETTINGS_FILE = 'clikgate-signing.yaml';
export const SIGNING_PAGE = 'Settings › In-app messages › Signing';
/** Where secret signing keys are made: in the dashboard, in the person's own browser. No command makes them. */
export const SIGNING_KEYGEN_PATH = `${SIGNING_PAGE} › Create signing keys`;
export const SIGNING_DOCS_URL = 'https://clikgate.com/docs/in-app-messages/signing';

/**
 * The app lines that build the public signing keys into an app. They belong to the Clikgate Engage package (in-app
 * messages). The keys aren't secret. When an SDK renames its call, change it here.
 */
export function signingKeysSnippets(keys: string[]): { platform: Platform | 'flutter-react-native'; label: string; lines: string[] }[] {
  const list = keys.map((k) => `"${k}"`).join(', ');
  return [
    { platform: 'ios', label: `iOS (${ENGAGE.ios.product})`, lines: [`import ${ENGAGE.ios.module}`, `${ENGAGE.ios.module}.configure(signingKeys: [${list}])`] },
    { platform: 'android', label: `Android (${ENGAGE.android.group}:${ENGAGE.android.artifact})`, lines: [`ClikgateMessages.setSigningKeys(listOf(${list}))`] },
    {
      platform: 'flutter-react-native',
      label: `Flutter (${ENGAGE.flutter.package}), React Native (${ENGAGE.reactNative.package})`,
      lines: [`the same three keys in the package's signing keys setting (${SIGNING_DOCS_URL})`],
    },
  ];
}

export const SUCCESS_LINE = 'Clikgate sees every click. Setup complete.';

export const EXIT = { OK: 0, PROBLEMS: 1, CANCELLED: 2, SIGN_IN_FAILED: 3 } as const;

export const SDK_KEY_TEST = /^cg_sdk_test_[A-Za-z0-9_-]+$/;
export const SDK_KEY_LIVE = /^cg_sdk_live_[A-Za-z0-9_-]+$/;
/** Any Clikgate SDK key as it appears in source code. */
export const SDK_KEY_ANY = /cg_sdk_(test|live)_[A-Za-z0-9_-]+/;

/** A secret API key (`cg_live_…` / `cg_test_…`), for doctor in CI (`CLIKGATE_API_KEY` or `--api-key`). */
export const API_KEY = /^cg_(live|test)_[A-Za-z0-9_-]+$/;
/** The environment variable doctor reads an API key from. */
export const API_KEY_ENV = 'CLIKGATE_API_KEY';
/** The read-only scope doctor needs in CI: the apps list and the setup check, nothing changed. */
export const APPS_READ_SCOPE = 'apps:read';
/** The scope changing an app needs (doctor --fix with an API key). */
export const APPS_SCOPE = 'apps:manage';
/** Where API keys are created (the dashboard's navigation). */
export const API_KEYS_PAGE = 'Developers › API keys & clients › Create API key';
/** The dashboard's labels for the two scopes. */
export const APPS_READ_LABEL = 'View apps';
export const APPS_MANAGE_LABEL = 'Manage apps and SDK keys';
/** Where to create a read-only key for doctor in CI. */
export const API_KEY_PATH = `${API_KEYS_PAGE} › Scopes › ${APPS_READ_LABEL}`;

/** `cg_live_abcd…`: never more of an API key than its prefix and four characters. */
export function maskApiKey(key: string): string {
  const m = /^(cg_(?:live|test)_)(.*)$/.exec(key);
  return m ? `${m[1]}${m[2].slice(0, 4)}…` : '••••';
}

/** Checks an API key; the message never contains the key. */
export function apiKeyProblem(key: string, source: string): string | undefined {
  if (API_KEY.test(key)) return undefined;
  if (/^cg_sdk_/.test(key)) return `${source} is an SDK key (cg_sdk_…); doctor needs a secret API key (cg_live_… or cg_test_…) with the ${APPS_READ_SCOPE} scope (${API_KEY_PATH}).`;
  if (/^cg_cli_/.test(key)) return `${source} is a setup-command sign-in token; use a secret API key (cg_live_… or cg_test_…) with the ${APPS_READ_SCOPE} scope (${API_KEY_PATH}).`;
  return `${source} isn't a Clikgate API key (cg_live_… or cg_test_…). Create one with the ${APPS_READ_SCOPE} scope: ${API_KEY_PATH}.`;
}

export function maskKey(key: string): string {
  const m = /^(cg_sdk_(?:test|live)_)(.*)$/.exec(key);
  if (!m) return '••••';
  return `${m[1]}${m[2].slice(0, 4)}…`;
}
