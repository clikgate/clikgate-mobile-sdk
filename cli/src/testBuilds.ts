import { blocks } from './edit/gradle';
import type { AndroidModule } from './project/android';
import type { IosProject } from './project/ios';
import { setupCommand, setupSubcommand } from './command';
import type { Check } from './doctor';
import { read } from './fsutil';

/**
 * Shared test builds: the signing keys and app IDs of debug builds, and where teammates get a
 * test build. Clikgate lists test keys and test IDs only on the app's test host
 * (`<link_subdomain>.dev.ciz.to`), never on live hosts.
 */

export const TEST_BUILDS_PATH = 'Connect › Apps › your app › Test builds';
export const TEST_KEYS_FIELD = `${TEST_BUILDS_PATH} › Test signing keys (SHA-256)`;
export const TEST_IDS_FIELD = `${TEST_BUILDS_PATH} › Test build IDs`;
export const TEST_LINK_FIELD = `${TEST_BUILDS_PATH} › Test build link`;
export const LIVE_KEYS_FIELD = 'Connect › Apps › your app › Identifiers and store links › SHA-256 certificate fingerprints';

/** Limits the API enforces. */
export const MAX_TEST_FINGERPRINTS = 20;
export const MAX_TEST_IDENTIFIERS = 5;

const PACKAGE_NAME = /^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$/;
const BUNDLE_ID = /^[A-Za-z0-9.-]{3,155}$/;

/** True for an absolute https URL with a host. */
export function isHttpsUrl(value: string): boolean {
  try {
    const u = new URL(value);
    return u.protocol === 'https:' && Boolean(u.hostname) && u.hostname.includes('.');
  } catch {
    return false;
  }
}

/** The `debug` build type's block inside `buildTypes { … }` (Groovy `debug {`, Kotlin `getByName("debug") {`). */
function debugBuildTypeText(text: string): string | undefined {
  const all = blocks(text);
  for (const bt of all.filter((b) => b.name === 'buildTypes' && b.close > 0)) {
    for (const b of all) {
      if (b.depth !== bt.depth + 1 || b.open < bt.open || b.close > bt.close || b.close < 0) continue;
      const head = text.slice(Math.max(bt.open + 1, b.open - 80), b.open);
      const isDebug = b.name === 'debug' || (/^(getByName|named|maybeCreate|create)$/.test(b.name) && /\(\s*["']debug["']\s*\)\s*$/.test(head));
      if (isDebug) return text.slice(b.open + 1, b.close);
    }
  }
  return undefined;
}

/**
 * The application ID of the Android debug build when it differs from release: `applicationIdSuffix`
 * or `applicationId` in the `debug` build type. Flavours and IDs computed in code aren't read.
 */
export function androidDebugAppId(buildText: string, releaseId: string | undefined): string | undefined {
  const debug = debugBuildTypeText(buildText);
  if (!debug) return undefined;
  const id = /\bapplicationId\s*(?:=\s*)?["']([A-Za-z0-9_.]+)["']/.exec(debug)?.[1];
  const suffix = /\bapplicationIdSuffix\s*(?:=\s*)?["']([A-Za-z0-9_.]+)["']/.exec(debug)?.[1];
  const base = id ?? releaseId;
  if (!base) return undefined;
  const full = suffix ? `${base}${suffix.startsWith('.') ? suffix : `.${suffix}`}` : base;
  return full !== releaseId ? full : undefined;
}

/** Bundle IDs of Debug configurations that differ from the release one (and from every release configuration). */
export function iosDebugBundleIds(ios: IosProject, releaseId: string | undefined): string[] {
  const release = new Set(ios.configs.filter((c) => !c.debug && c.bundleId).map((c) => c.bundleId!.toLowerCase()));
  if (releaseId) release.add(releaseId.toLowerCase());
  const out = ios.configs.filter((c) => c.debug && c.bundleId && !release.has(c.bundleId.toLowerCase())).map((c) => c.bundleId!);
  return [...new Set(out)];
}

/** App IDs of this project's debug builds that differ from the app's own ID (valid for the API, at most 5). */
export function debugAppIds(platform: 'android' | 'ios', project: { android?: AndroidModule; ios?: IosProject }, ownId: string | undefined): string[] {
  let ids: string[] = [];
  if (platform === 'android' && project.android) {
    const id = androidDebugAppId(read(project.android.buildFile), ownId);
    ids = id ? [id] : [];
  } else if (platform === 'ios' && project.ios) {
    ids = iosDebugBundleIds(project.ios, ownId);
  }
  const pattern = platform === 'android' ? PACKAGE_NAME : BUNDLE_ID;
  return ids.filter((i) => pattern.test(i) && i.toLowerCase() !== ownId?.toLowerCase()).slice(0, MAX_TEST_IDENTIFIERS);
}

/** What this computer's build has: the debug signing key (Android) and the debug app IDs. */
export interface LocalBuild {
  /** SHA-256 of this computer's debug signing key; undefined when keytool or the keystore is missing. */
  debugKey?: string;
  /** false: no Android project here to read a debug key for (e.g. Expo without android/). */
  debugKeyApplies?: boolean;
  /** Debug app IDs that differ from the app's own ID. */
  debugIds: string[];
}

/** The app's test-build fields, as GET /v1/apps or setup-check report them. */
export interface TestBuildFields {
  sha256_cert_fingerprints?: string[];
  test_sha256_cert_fingerprints?: string[];
  test_identifiers?: string[];
  test_build_url?: string | null;
}

const upper = (xs: string[] | undefined) => new Set((xs ?? []).map((x) => x.toUpperCase()));
const lower = (xs: string[] | undefined) => new Set((xs ?? []).map((x) => x.toLowerCase()));

/** True when the server reports the test-build fields (older APIs don't). */
export function reportsTestBuilds(a: TestBuildFields): boolean {
  return a.test_sha256_cert_fingerprints !== undefined || a.test_identifiers !== undefined || 'test_build_url' in a;
}

/**
 * The safe additions for this computer's build: its debug key to the test keys, its debug app IDs
 * to the test IDs. Never removes anything; the PATCH body carries existing + new (the server merges).
 */
export function testBuildAdditions(platform: 'android' | 'ios', app: TestBuildFields, local: LocalBuild): { body: Record<string, unknown>; added: string[] } {
  const body: Record<string, unknown> = {};
  const added: string[] = [];
  if (platform === 'android' && local.debugKey && !upper(app.test_sha256_cert_fingerprints).has(local.debugKey.toUpperCase())) {
    const existing = app.test_sha256_cert_fingerprints ?? [];
    if (existing.length < MAX_TEST_FINGERPRINTS) {
      body.test_sha256_cert_fingerprints = [...existing, local.debugKey];
      added.push(`this computer's debug signing key (${shortKey(local.debugKey)}) to the test signing keys`);
    }
  }
  const have = lower(app.test_identifiers);
  const newIds = local.debugIds.filter((id) => !have.has(id.toLowerCase()));
  const room = MAX_TEST_IDENTIFIERS - (app.test_identifiers?.length ?? 0);
  if (newIds.length && room > 0) {
    const ids = newIds.slice(0, room);
    body.test_identifiers = [...(app.test_identifiers ?? []), ...ids];
    added.push(`${ids.join(', ')} to the test build IDs`);
  }
  return { body, added };
}

export function shortKey(fp: string): string {
  return `${fp.slice(0, 8)}…${fp.slice(-5)}`;
}

/**
 * Team-testing checks: this computer's debug key and debug app IDs against the app's test builds in
 * Clikgate, and the test build link.
 */
export function teamTestingChecks(platform: 'android' | 'ios', a: TestBuildFields, local: LocalBuild): Check[] {
  const checks: Check[] = [];
  const label = platform === 'ios' ? 'iOS' : 'Android';
  const add = (c: Omit<Check, 'group'>) => checks.push({ group: 'clikgate', ...c });
  const fixCmd = '`' + setupSubcommand('doctor') + ' --fix`';
  const rerun = '`' + setupCommand() + '`';
  if (platform === 'android') {
    const id = 'clikgate.android.test_signing_key';
    if (local.debugKeyApplies === false) {
      // nothing to compare: no Android project on this computer
    } else if (!local.debugKey) {
      add({ id, status: 'skip', title: "Android: this computer's debug signing key", detail: "keytool or the debug keystore wasn't found" });
    } else {
      const key = local.debugKey.toUpperCase();
      const inTest = upper(a.test_sha256_cert_fingerprints).has(key);
      const inLive = upper(a.sha256_cert_fingerprints).has(key);
      if (inLive) {
        add({
          id,
          status: 'warn',
          title: 'Android: your debug key is published on your live domains; it belongs in the test keys',
          detail: shortKey(key),
          fix: `${inTest ? '' : `Add it to the test keys (${TEST_KEYS_FIELD}, or run ${fixCmd} or ${rerun}), then `}remove it from the live list (${LIVE_KEYS_FIELD}). Test keys are listed only on your test host.`,
        });
      } else if (inTest) {
        add({ id, status: 'pass', title: "Android: this computer's debug key is in the test signing keys", detail: shortKey(key) });
      } else {
        add({
          id,
          status: 'fail',
          title: "Android: this computer's debug key isn't in Clikgate",
          detail: shortKey(key),
          fix: `Test links won't open debug builds signed on this computer. Run ${fixCmd} or ${rerun}, or add it in ${TEST_KEYS_FIELD}.`,
        });
      }
    }
  }
  const ids = lower(a.test_identifiers);
  const missing = local.debugIds.filter((i) => !ids.has(i.toLowerCase()));
  if (missing.length) {
    add({
      id: `clikgate.${platform}.test_identifiers`,
      status: 'fail',
      title: `${label}: debug builds use ${missing.join(', ')}, not in the test build IDs`,
      fix: `Test links won't open these builds. Run ${fixCmd} or ${rerun}, or add ${missing.length > 1 ? 'them' : 'it'} in ${TEST_IDS_FIELD}.`,
    });
  } else if (local.debugIds.length) {
    add({ id: `clikgate.${platform}.test_identifiers`, status: 'pass', title: `${label}: debug build ID ${local.debugIds.join(', ')} is in the test build IDs` });
  }
  if (a.test_build_url) {
    add({ id: `clikgate.${platform}.test_build_url`, status: 'pass', title: `${label}: test build link`, detail: a.test_build_url });
  } else {
    add({
      id: `clikgate.${platform}.test_build_url`,
      status: 'warn',
      title: `${label}: teammates without the app go to the store; add a test build link`,
      fix: `Add where teammates get your test build (TestFlight public link, Firebase App Distribution or Play internal app sharing) in ${TEST_LINK_FIELD}, or run \`${setupCommand()} --test-build-url <https url>\`.`,
    });
  }
  return checks;
}
