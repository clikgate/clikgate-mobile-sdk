import type { Fetch } from './api/client';
import { userAgent } from './api/client';
import type { SetupCheck } from './api/clikgate';
import { setupSubcommand } from './command';
import { isTestHost } from './constants';
import type { Check } from './doctor';
import type { ReleaseKey } from './releaseSigning';
import { LIVE_KEYS_FIELD, shortKey, type LocalBuild } from './testBuilds';

/**
 * Checks against the platforms' own verdicts, after Clikgate's setup check: Google's Digital Asset Links API
 * (Android), Apple's CDN copy of apple-app-site-association (iOS App Store and TestFlight installs), and the Play app
 * signing key. A network error is a skip with the reason, never a failure.
 */

export const DAL_API = 'https://digitalassetlinks.googleapis.com/v1/assetlinks:check';
export const APPLE_CDN = 'https://app-site-association.cdn-apple.com/a/v1/';
export const PLAY_SIGNING_PATH = 'Play Console › your app › Setup › App signing › App signing key certificate › SHA-256 certificate fingerprint';
const MAX_PAIRS_PER_HOST = 8;
const TIMEOUT_MS = 10_000;

type Got = { ok: true; status: number; body: unknown } | { ok: false; reason: string };

async function getJson(fetchImpl: Fetch, url: string): Promise<Got> {
  try {
    const r = await fetchImpl(url, { headers: { Accept: 'application/json', 'User-Agent': userAgent() }, signal: AbortSignal.timeout(TIMEOUT_MS) });
    let body: unknown = null;
    try {
      body = await r.json();
    } catch {
      body = null;
    }
    return { ok: true, status: r.status, body };
  } catch (e) {
    return { ok: false, reason: (e as Error)?.name === 'TimeoutError' ? 'timed out' : (e as Error)?.message || 'network error' };
  }
}

const upper = (xs: string[] | undefined) => [...new Set((xs ?? []).map((x) => x.toUpperCase()))];

function passedHosts(report: SetupCheck, file: 'aasa' | 'assetlinks'): { hostname: string; test: boolean }[] {
  return (report.domains ?? [])
    .filter((d) => d[file]?.served && d[file]?.contains_app)
    .map((d) => ({ hostname: d.hostname, test: d.mode === 'test' || isTestHost(d.hostname) }));
}

/**
 * Google's verdict per host: release keys on live hosts; test keys (debug and shared test builds) on the test host,
 * for this computer's debug app ID when it has its own. Only hosts whose file Clikgate already found correct.
 */
export async function googleVerdictChecks(report: SetupCheck, local: LocalBuild | undefined, fetchImpl: Fetch, opts: { testHostSkip?: string } = {}): Promise<Check[]> {
  const a = report.app ?? {};
  const pkg = a.package_name;
  if (!pkg) return [];
  const out: Check[] = [];
  for (const { hostname, test } of passedHosts(report, 'assetlinks')) {
    const id = `google.assetlinks.${hostname}`;
    const testKeys = upper(a.test_sha256_cert_fingerprints);
    const fps = test ? (testKeys.length ? testKeys : upper(a.sha256_cert_fingerprints)) : upper(a.sha256_cert_fingerprints);
    const ids = test && local?.debugIds.length ? local.debugIds : [pkg];
    if (!fps.length) continue;
    if (test && opts.testHostSkip) {
      out.push({ id, group: 'clikgate', platform: 'android', status: 'skip', title: `Google: ${hostname} not checked`, detail: opts.testHostSkip });
      continue;
    }
    const pairs = ids.flatMap((p) => fps.map((fp) => ({ p, fp }))).slice(0, MAX_PAIRS_PER_HOST);
    const results = await Promise.all(
      pairs.map(async ({ p, fp }) => {
        const q = new URLSearchParams({
          'source.web.site': `https://${hostname}`,
          relation: 'delegate_permission/common.handle_all_urls',
          'target.android_app.package_name': p,
          'target.android_app.certificate.sha256_fingerprint': fp,
        });
        const r = await getJson(fetchImpl, `${DAL_API}?${q.toString()}`);
        if (!r.ok) return { p, fp, verdict: 'error' as const, reason: r.reason };
        if (r.status !== 200) return { p, fp, verdict: 'error' as const, reason: `HTTP ${r.status}` };
        return { p, fp, verdict: (r.body as { linked?: boolean } | null)?.linked === true ? ('linked' as const) : ('not_linked' as const) };
      })
    );
    const linked = results.filter((r) => r.verdict === 'linked');
    const notLinked = results.filter((r) => r.verdict === 'not_linked');
    const errors = results.filter((r) => r.verdict === 'error');
    const who = [...new Set(results.map((r) => r.p))].join(', ');
    if (notLinked.length) {
      const keys = notLinked.map((r) => `${r.p} ${shortKey(r.fp)}`).join(', ');
      out.push({
        id,
        group: 'clikgate',
        platform: 'android',
        status: linked.length ? 'warn' : 'fail',
        title: linked.length ? `Google links ${hostname} to some of your keys only` : `Google doesn't link ${hostname} to ${who}`,
        detail: `not linked: ${keys}`,
        fix: "Android asks Google whether the link may open your app; Google's answer for these keys is no.",
      });
    } else if (errors.length) {
      out.push({ id, group: 'clikgate', platform: 'android', status: 'skip', title: `Google: ${hostname} not checked`, detail: `Google's Digital Asset Links API didn't answer (${errors[0].reason})` });
    } else {
      out.push({ id, group: 'clikgate', platform: 'android', status: 'pass', title: `Google confirms ${hostname} opens ${who}`, detail: `${linked.length} key${linked.length === 1 ? '' : 's'}` });
    }
  }
  return out;
}

function aasaLists(body: unknown, appId: string): boolean {
  const details = (body as { applinks?: { details?: unknown[] } } | null)?.applinks?.details;
  if (!Array.isArray(details)) return false;
  return details.some((d) => {
    const x = d as { appIDs?: unknown; appID?: unknown };
    return (Array.isArray(x.appIDs) && x.appIDs.includes(appId)) || x.appID === appId;
  });
}

/** Apple's CDN copy, which App Store and TestFlight installs read, for each live host whose origin file is correct. */
export async function appleCdnChecks(report: SetupCheck, fetchImpl: Fetch): Promise<Check[]> {
  const a = report.app ?? {};
  if (!a.team_id || !a.bundle_id) return [];
  const appId = `${a.team_id}.${a.bundle_id}`;
  const out: Check[] = [];
  for (const { hostname, test } of passedHosts(report, 'aasa')) {
    if (test) continue;
    const id = `apple.cdn.${hostname}`;
    const r = await getJson(fetchImpl, `${APPLE_CDN}${encodeURIComponent(hostname)}`);
    if (!r.ok || (r.status !== 200 && r.status !== 404)) {
      out.push({ id, group: 'clikgate', platform: 'ios', status: 'skip', title: `Apple's CDN: ${hostname} not checked`, detail: r.ok ? `HTTP ${r.status}` : r.reason });
    } else if (r.status === 200 && aasaLists(r.body, appId)) {
      out.push({ id, group: 'clikgate', platform: 'ios', status: 'pass', title: `Apple's CDN lists ${appId} for ${hostname}` });
    } else {
      out.push({
        id,
        group: 'clikgate',
        platform: 'ios',
        status: 'warn',
        title: `Apple's copy of ${hostname}'s file is out of date`,
        detail: r.status === 404 ? "Apple hasn't fetched it yet" : `it doesn't list ${appId} yet`,
        fix: "Clikgate's file lists your app; Apple's CDN refreshes on its own schedule, so new App Store and TestFlight installs may not open links yet.",
      });
    }
  }
  return out;
}

/**
 * Play re-signs apps with its app signing key, so a live list holding only the local upload key makes Play installs
 * open the browser ("your web domains aren't associated with your app"). `key` undefined: no Android project here.
 */
export function playSigningCheck(report: SetupCheck, key: ReleaseKey | undefined): Check {
  const live = upper(report.app?.sha256_cert_fingerprints);
  const base = { id: 'android.play_app_signing', group: 'clikgate' as const, platform: 'android' as const, cells: ['live-release' as const] };
  const confirm = `Confirm Play's app signing SHA-256 (${PLAY_SIGNING_PATH}) is in ${LIVE_KEYS_FIELD}.`;
  if (!key || key.status === 'unreadable') {
    return { ...base, status: 'skip', optional: true, title: "Android: Play app signing key not compared (release keystore not readable here)", detail: key?.status === 'unreadable' ? key.reason : 'no Android project here', fix: confirm };
  }
  if (key.status === 'debug') {
    return {
      ...base,
      status: 'warn',
      title: 'Android: release builds are signed with the debug key',
      detail: 'buildTypes › release › signingConfig is signingConfigs.debug',
      fix: `Play doesn't accept debug-signed uploads. Set up an upload key for release builds; Play installs are signed with Play's app signing key. ${confirm}`,
    };
  }
  const fp = key.fingerprint.toUpperCase();
  if (live.length === 0) {
    return { ...base, status: 'warn', title: "Android: no live signing key in Clikgate; your release key isn't there either", detail: shortKey(fp), fix: `Run \`${setupSubcommand('doctor')} --fix\` to add your release key, and add Play's app signing key too. ${confirm}` };
  }
  if (live.length === 1 && live[0] === fp) {
    return {
      ...base,
      status: 'warn',
      title: 'Android: the Play app signing key is probably missing (only your upload key is registered)',
      detail: shortKey(fp),
      fix: `Play installs are signed with Play's app signing key, so they won't open live links until it's registered. ${confirm}`,
    };
  }
  if (live.includes(fp)) {
    return { ...base, status: 'pass', title: `Android: your release key and ${live.length - 1} other key${live.length === 2 ? '' : 's'} are registered`, detail: `confirm one is Play's app signing key (${shortKey(fp)} is yours)` };
  }
  return {
    ...base,
    status: 'warn',
    title: "Android: your release signing key isn't in Clikgate",
    detail: shortKey(fp),
    fix: 'Play installs use the keys already registered; release builds you install yourself (signed with this key) open the browser instead.',
  };
}
