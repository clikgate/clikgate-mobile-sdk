import type { Platform } from './args';
import { setupCommand, setupSubcommand } from './command';
import type { Check } from './doctor';
import { PLAY_SIGNING_PATH } from './verify';
import { LIVE_KEYS_FIELD, TEST_IDS_FIELD, TEST_KEYS_FIELD, TEST_LINK_FIELD } from './testBuilds';

/**
 * Step-by-step resolutions for checks that warn, fail or couldn't run. Dashboard paths follow the dashboard's
 * navigation (Connect › Apps, Connect › Branded domains, Developers › SDKs).
 */

export const APPS_PATH = 'Connect › Apps';
export const TEAM_ID_FIELD = 'Connect › Apps › your app › Identifiers and store links › Apple Team ID';
export const SUBDOMAIN_FIELD = 'Connect › Apps › your app › Link subdomain';
export const DOMAINS_PATH = 'Connect › Branded domains';
export const SDK_KEYS_PATH = 'Developers › SDKs › your app › SDK key';

export interface GuideContext {
  platform: Platform;
  /** The Android package name, for adb commands. */
  androidPackage?: string;
}

const doctor = () => '`' + setupSubcommand('doctor') + '`';
const doctorFix = () => '`' + setupSubcommand('doctor') + ' --fix`';
const setup = () => '`' + setupCommand() + '`';

/** How to pick the SDK key by build type, per project type. */
function keySnippet(p: Platform): string {
  switch (p) {
    case 'flutter':
      return "in lib/main.dart: `sdkKey: kReleaseMode ? 'cg_sdk_live_…' : 'cg_sdk_test_…'` (import 'package:flutter/foundation.dart')";
    case 'react-native':
    case 'expo':
      return "in the start-up code: `sdkKey: __DEV__ ? 'cg_sdk_test_…' : 'cg_sdk_live_…'`";
    case 'android':
      return 'in the start-up code: `sdkKey = if (BuildConfig.DEBUG) "cg_sdk_test_…" else "cg_sdk_live_…"` (buildFeatures { buildConfig = true })';
    case 'ios':
      return 'in the start-up code: `#if DEBUG` use "cg_sdk_test_…" `#else` "cg_sdk_live_…" `#endif`';
  }
}

function verifyAndroid(ctx: GuideContext): string {
  const pkg = ctx.androidPackage ?? '<your.package>';
  return `On an Android 12+ device with the build installed: \`adb shell pm verify-app-links --re-verify ${pkg}\`, then \`adb shell pm get-app-links ${pkg}\` shows "verified" for each host.`;
}

const PROBLEM_STEPS: Record<string, (host: string, ctx: GuideContext) => string[]> = {
  domain_not_active: (h) => [`In the dashboard open ${DOMAINS_PATH} › ${h}.`, 'Add the DNS record it shows at your DNS provider, then press Verify.', `When the domain shows Active, run ${doctor()} again.`],
  unreachable: (h) => [`In ${DOMAINS_PATH} › ${h}, check that the DNS record still points at Clikgate and the certificate is active.`, `Open https://${h}/.well-known/assetlinks.json in a browser: it should load without a redirect.`, `Run ${doctor()} again.`],
  not_served: (h) => [`In ${DOMAINS_PATH} › ${h}, check the domain is Active.`, `Open https://${h}/.well-known/apple-app-site-association and https://${h}/.well-known/assetlinks.json: both should load.`, `Run ${doctor()} again.`],
  redirected: (h) => [`https://${h}/.well-known/… must answer without a redirect. Point ${h}'s DNS record at Clikgate (${DOMAINS_PATH} › ${h} shows the record), not at another service or a proxy that redirects.`, `Run ${doctor()} again.`],
  invalid_json: () => ['Contact Clikgate support (dev@clikgate.com) with the host name.', `Run ${doctor()} again once they confirm.`],
  missing_team_id: () => [`Find your Team ID: developer.apple.com › Account › Membership details › Team ID.`, `Add it in ${TEAM_ID_FIELD}, or run ${doctorFix()} (it uses the Team ID from your Xcode project).`, `Run ${doctor()} again in a few minutes.`],
  missing_fingerprints: (h) =>
    /\.dev\.ciz\.to$/.test(h)
      ? [`Run ${doctorFix()} to add this computer's debug key to the test keys, or add your team's debug keys in ${TEST_KEYS_FIELD}.`, `Run ${doctor()} again in a few minutes.`]
      : [`Copy the SHA-256 from ${PLAY_SIGNING_PATH}.`, `Paste it into ${LIVE_KEYS_FIELD}, or run ${doctorFix()} and paste it when asked (or pass --play-signing-sha256 <SHA-256>).`, `Run ${doctor()} again in a few minutes.`],
  wrong_fingerprint: (h) =>
    /\.dev\.ciz\.to$/.test(h)
      ? [`Run ${doctorFix()} to add the key this computer signs debug builds with to the test keys.`, `Teammates run the same command on their computers (or add their keys in ${TEST_KEYS_FIELD}).`, `Run ${doctor()} again in a few minutes.`]
      : [`Copy the app signing key's SHA-256 from ${PLAY_SIGNING_PATH} (and your upload key's from the same page).`, `Add them in ${LIVE_KEYS_FIELD}, or run ${doctorFix()} and paste the Play key when asked.`, `Run ${doctor()} again in a few minutes.`],
  app_not_listed: (h) => [`Check the app's identifiers in ${APPS_PATH} › your app › Identifiers and store links.`, `Clikgate refreshes ${h}'s file within 5 minutes; run ${doctor()} again then.`],
  link_subdomain_not_confirmed: () => [`Open ${SUBDOMAIN_FIELD} and confirm the name (or run ${setup()} and confirm it).`, `Run ${doctorFix()} to add the link subdomain to your project, then ${doctor()}.`],
};

/** Steps for one check; undefined when it passed. */
export function guideFor(c: Check, ctx: GuideContext): string[] | undefined {
  if (c.status === 'pass' || (c.status === 'skip' && c.optional && c.id !== 'android.play_app_signing')) return undefined;
  if (c.steps?.length) return c.steps;
  const id = c.id;
  const again = `Run ${doctor()} again to confirm.`;
  if (c.code && PROBLEM_STEPS[c.code]) {
    const host = /^clikgate\.domain\.(.+)\.(aasa|assetlinks)$/.exec(id)?.[1] ?? '';
    return PROBLEM_STEPS[c.code](host, ctx);
  }
  if (id === 'sdk.dependency' || id === 'startup.code' || id === 'expo.plugin') return [`Run ${setup()}: it shows the change and asks before writing.`, again];
  if (id === 'sdk.version') return ['Update the Clikgate SDK to the version shown (pubspec.yaml, package.json, build.gradle or Podfile/Swift package), then reinstall packages.', again];
  if (id === 'sdk.key.release')
    return [
      `In the dashboard switch to Live (top bar), open ${SDK_KEYS_PATH} and copy the live key (cg_sdk_live_…). The setup command never handles live keys.`,
      c.fix?.startsWith('Put the live key') ? `${c.fix} Keep the test key in the debug build's file.` : `Use the live key in release builds only, ${keySnippet(ctx.platform)}.`,
      `Build a release version and run ${doctor()} again.`,
    ];
  if (id === 'sdk.key.debug')
    return [
      `In the dashboard switch to Test, open ${SDK_KEYS_PATH} and copy the test key (cg_sdk_test_…).`,
      c.fix?.startsWith('Put the test key') ? c.fix : `Use it in debug builds, ${keySnippet(ctx.platform)}.`,
      again,
    ];
  if (id === 'sdk.key') return [`Choose the key by build type, ${keySnippet(ctx.platform)}.`, 'If the key comes from elsewhere (environment, --dart-define, build config), make sure release builds get the live key and debug builds the test key.', again];
  if (id === 'android.release_no_test_domain')
    return [
      'Open the release manifest named in the title and delete the `<data android:host="….dev.ciz.to" />` line (keep the filter\'s other hosts).',
      `Run ${doctorFix()}: it adds the test host to src/debug/AndroidManifest.xml if it's missing.`,
      again,
    ];
  if (id === 'android.debug_test_domain' || id === 'android.release_domains' || id === 'android.backup_rules' || id === 'ios.release_domains' || id.startsWith('ios.entitlements.') || id.startsWith('ios.developer_mode.'))
    return c.fixable
      ? [`Run ${doctorFix()}: it shows each file change and asks before removing anything.`, 'Rebuild and reinstall the app (the OS reads app links at install).', again]
      : [`Run ${setup()} to add the link domains to your project (sign in so it knows your app's hosts).`, again];
  if (id.endsWith('.shared_domains')) return ['Remove the shared domains named in the title from your manifests or entitlements (they list no customer app, so they never open yours).', `Run ${doctorFix()} to make sure your own link subdomain is there.`, again];
  if (id === 'clikgate.signed_in') return [`Run ${doctor()} in a terminal (not with --json).`, 'Answer Yes to "Sign in to Clikgate…" and approve the sign-in in your browser.', 'Doctor then checks the app-links files, Google and Apple, and prints the readiness table.'];
  if (/^clikgate\.(android|ios)\.app$/.test(id)) return [`Run ${setup()} to create or pick the Clikgate app for this project (or create it in ${APPS_PATH}).`, again];
  if (id === 'clikgate.android.fingerprints' || id === 'android.play_app_signing')
    return [
      `Open ${PLAY_SIGNING_PATH} and copy the SHA-256 (the app signing key, not only the upload key).`,
      `Run ${doctorFix()} and paste it when asked (or \`${setupSubcommand('doctor')} --fix --play-signing-sha256 <SHA-256>\`), or add it in ${LIVE_KEYS_FIELD}.`,
      `Run ${doctor()} again in a few minutes; then install the app from Play (internal testing is fine) and open a live link.`,
    ];
  if (id === 'clikgate.ios.team_id') return PROBLEM_STEPS.missing_team_id('', ctx);
  if (id.endsWith('.link_subdomain')) return PROBLEM_STEPS.link_subdomain_not_confirmed('', ctx);
  if (id === 'clikgate.android.test_signing_key' && c.status === 'warn')
    return [`Run ${doctorFix()} so the key is in the test keys.`, `Remove it from ${LIVE_KEYS_FIELD} (doctor never removes keys).`, again];
  if (id === 'clikgate.android.test_signing_key' || /^clikgate\.(android|ios)\.test_identifiers$/.test(id))
    return [`Run ${doctorFix()} (adds this computer's debug key and debug app ID), or add them in ${id.endsWith('test_identifiers') ? TEST_IDS_FIELD : TEST_KEYS_FIELD}.`, `Run ${doctor()} again in a few minutes.`];
  if (id.endsWith('.test_build_url')) return [`Run \`${setupCommand()} --test-build-url <https link>\` (TestFlight public link, Firebase App Distribution or Play internal app sharing), or add it in ${TEST_LINK_FIELD}.`, again];
  if (id.startsWith('google.assetlinks.') && c.status !== 'skip')
    return [
      `Compare the SHA-256 in ${LIVE_KEYS_FIELD} (live hosts) or ${TEST_KEYS_FIELD} (test host) with the key the build is signed with (Play: ${PLAY_SIGNING_PATH}; debug: \`keytool -list -v -keystore ~/.android/debug.keystore -storepass android\`).`,
      `Fix the list (${doctorFix()} adds your keys), wait 5 minutes for Clikgate's file and Google's copy to refresh.`,
      verifyAndroid(ctx),
      again,
    ];
  if (id.startsWith('google.assetlinks.') || id.startsWith('apple.cdn.') ) {
    if (c.status === 'skip') return ['Check this computer can reach the internet (a proxy or firewall may block googleapis.com or cdn-apple.com).', again];
    return [
      'Nothing to change in your project or in Clikgate: the origin file already lists your app.',
      `Wait for Apple's CDN to refresh (it does so on its own schedule), then run ${doctor()} again until this passes.`,
      'Then delete the app and reinstall it from TestFlight or the App Store: iOS reads the file when the app is installed.',
      'Debug builds from Xcode read the origin file directly, so test links work there meanwhile.',
    ];
  }
  if (id === 'live.first_event') return ['Run a debug build (test SDK key) on a device or emulator and open it once.', `Run ${doctor()} again (it waits up to 5 minutes for the first event).`];
  if (id.startsWith('clikgate.sdk.')) return ['Do what the warning says (usually: update the Clikgate SDK and reinstall).', 'Run the app once, then run doctor again.'];
  if (c.status === 'skip') return ['This check couldn\'t run; the detail says why.', again];
  if (c.fix) return [c.fix, again];
  return undefined;
}

/** Ids `doctor --fix` can fix (when the matching change is in the fix plan). */
export const FILE_FIX_IDS = /^(android\.(debug_test_domain|release_domains|backup_rules)|ios\.(release_domains|entitlements\..+|developer_mode\..+))$/;
