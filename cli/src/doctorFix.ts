import * as path from 'node:path';
import type { App, SetupCheck } from './api/clikgate';
import { SHARED_PLATFORM_DOMAINS, appLinkHosts, appSubdomainOf, isTestHost } from './constants';
import type { Check, ExpectedHosts } from './doctor';
import { editApplinks } from './edit/plistEdit';
import { FILE_FIX_IDS } from './guides';
import { normaliseFingerprint } from './keytool';
import { PlanBuilder, changes, type Plan } from './plan';
import { planAndroidBackup, planAndroidLinks, planIosLinks } from './platforms/native';
import type { Project } from './project/load';
import type { ReleaseKey } from './releaseSigning';
import { readIfExists, rel } from './fsutil';
import { shortKey, testBuildAdditions, reportsTestBuilds, type LocalBuild } from './testBuilds';

/**
 * What `doctor --fix` (or "Fix these problems now?") changes: project files with the setup command's own editors
 * (adds only; removing a test host or `?mode=developer` from release entitlements is asked separately), and the
 * Clikgate app through the API (adds only: keys, debug app IDs, Team ID).
 */

export interface ServerApp {
  platform: 'android' | 'ios';
  app: App;
  report: SetupCheck;
  local: LocalBuild;
  releaseKey?: ReleaseKey;
}

export interface ApiFix {
  platform: 'android' | 'ios';
  appId: string;
  body: Record<string, unknown>;
  /** "this computer's debug signing key (…) to the test signing keys", … */
  added: string[];
}

export interface FixPlan {
  /** Additions to project files. */
  files: Plan;
  /** Removals from release entitlements, applied only after a separate yes (or --yes). */
  removals: Plan;
  api: ApiFix[];
}

/** Hosts per platform: Clikgate's when signed in; else --domain or what the project already lists. */
export function hostsFor(expected: ExpectedHosts | undefined, fallbackLive: string[]): { live: string[]; test?: string } | undefined {
  const live = (expected?.release.length ? expected.release : fallbackLive).filter((h) => !isTestHost(h) && !SHARED_PLATFORM_DOMAINS.includes(h));
  if (!live.length) return undefined;
  let test = expected?.debug.find(isTestHost);
  if (!test) {
    const sub = live.map(appSubdomainOf).find((x): x is string => Boolean(x));
    test = sub ? appLinkHosts(sub).test : undefined;
  }
  return { live, test };
}

export function planFileFixes(project: Project, hosts: Partial<Record<'android' | 'ios', { live: string[]; test?: string }>>): { files: Plan; removals: Plan } {
  const pb = new PlanBuilder(project.root);
  const flutter = project.candidate.platform === 'flutter';
  const expo = project.candidate.platform === 'expo';
  if (!expo && project.android && hosts.android) {
    planAndroidLinks(pb, project.android, hosts.android, { flutter });
    try {
      planAndroidBackup(pb, project.android);
    } catch {
      // backup rules that can't be parsed stay a manual step
    }
  }
  if (!expo && project.ios && hosts.ios) {
    try {
      planIosLinks(pb, project.ios, hosts.ios, { flutter });
    } catch {
      // an entitlements file that isn't a valid plist: reported by the checks
    }
  }
  const files = pb.build();
  // Removals: test hosts and ?mode=developer in release entitlements (after the additions above are written).
  const rb = new PlanBuilder(project.root);
  if (!expo && project.ios) {
    const ios = project.ios;
    const after = new Map(changes(files).map((c) => [c.file, c.after]));
    const seen = new Set<string>();
    for (const c of ios.configs) {
      if (c.debug || !c.entitlements || seen.has(c.entitlements)) continue;
      seen.add(c.entitlements);
      const fileRel = rel(project.root, path.join(ios.srcRoot, c.entitlements));
      const text = after.get(fileRel) ?? readIfExists(path.join(project.root, fileRel));
      if (!text) continue;
      let out: string;
      try {
        out = editApplinks(text, { drop: (h) => isTestHost(h), plain: () => true });
      } catch {
        continue;
      }
      if (out !== text) rb.change(fileRel, out, `remove test hosts and ?mode=developer from the ${c.name} entitlements (release builds)`);
    }
  }
  return { files, removals: rb.build() };
}

/** API additions for one app: this computer's debug key / debug IDs, the local release key, the Play key, the Team ID. */
export function apiFix(s: ServerApp, project: Project, playKey?: string): ApiFix | undefined {
  const a = s.report.app ?? {};
  const { body, added } = reportsTestBuilds(a) ? testBuildAdditions(s.platform, a, s.local) : { body: {} as Record<string, unknown>, added: [] as string[] };
  if (s.platform === 'android') {
    const live = (a.sha256_cert_fingerprints ?? []).map((f) => f.toUpperCase());
    const add: string[] = [];
    const rk = s.releaseKey?.status === 'found' ? s.releaseKey.fingerprint.toUpperCase() : undefined;
    if (rk && !live.includes(rk) && rk !== s.local.debugKey?.toUpperCase()) {
      add.push(rk);
      added.push(`your release signing key (${shortKey(rk)}) to the live signing keys`);
    }
    const play = playKey ? normaliseFingerprint(playKey) : undefined;
    if (play && !live.includes(play) && !add.includes(play)) {
      add.push(play);
      added.push(`the Play app signing key (${shortKey(play)}) to the live signing keys`);
    }
    if (add.length) body.sha256_cert_fingerprints = [...(a.sha256_cert_fingerprints ?? []), ...add];
  } else {
    const team = project.iosTeamId?.toUpperCase();
    if (!a.team_id && team && /^[A-Z0-9]{10}$/.test(team)) {
      body.team_id = team;
      added.push(`Team ID ${team}`);
    }
  }
  return Object.keys(body).length ? { platform: s.platform, appId: s.app.id, body, added } : undefined;
}

/** Whether the Play app signing key should be asked for (no live key, or only the upload key). */
export function wantsPlayKey(checks: Check[]): boolean {
  return checks.some((c) => (c.id === 'clikgate.android.fingerprints' && c.status !== 'pass') || (c.id === 'android.play_app_signing' && c.status === 'warn'));
}

/** Marks the checks the plan fixes: `fixable` and `fix_command`. */
export function markFixable(checks: Check[], plan: FixPlan, fixCommand: string, opts: { playKeyPossible: boolean }): Check[] {
  const fileText = [...changes(plan.files), ...changes(plan.removals)].map((c) => c.summary).join(' ');
  const hasFiles = fileText.length > 0;
  const api = plan.api.flatMap((x) => x.added.map((a) => ({ platform: x.platform, a })));
  return checks.map((c) => {
    if (c.status === 'pass') return c;
    let fixable = false;
    if (FILE_FIX_IDS.test(c.id) && hasFiles) {
      if (c.id.startsWith('android.')) fixable = changes(plan.files).some((x) => x.file.endsWith('.xml'));
      else if (c.id.startsWith('ios.developer_mode.') || (c.id.startsWith('ios.entitlements.') && c.status === 'fail' && /release configuration/.test(c.title))) fixable = changes(plan.removals).length > 0;
      else fixable = changes(plan.files).some((x) => x.file.endsWith('.entitlements') || x.file.endsWith('.pbxproj'));
    } else if (c.id === 'clikgate.android.test_signing_key' && c.status === 'fail') fixable = api.some((x) => x.a.includes('debug signing key'));
    else if (/^clikgate\.(android|ios)\.test_identifiers$/.test(c.id)) fixable = api.some((x) => x.a.includes('test build IDs'));
    else if (c.id === 'clikgate.ios.team_id' || c.code === 'missing_team_id') fixable = api.some((x) => x.a.startsWith('Team ID'));
    else if (c.id === 'clikgate.android.fingerprints' || c.id === 'android.play_app_signing' || c.code === 'missing_fingerprints' || c.code === 'wrong_fingerprint') {
      fixable = api.some((x) => x.a.includes('live signing keys') || x.a.includes('test signing keys')) || (opts.playKeyPossible && !isTestCode(c));
    }
    return fixable ? { ...c, fixable: true, fix_command: fixCommand } : { ...c, fixable: false };
  });
}

function isTestCode(c: Check): boolean {
  return /\.dev\.ciz\.to\./.test(c.id);
}

export function fixCount(plan: FixPlan): number {
  return changes(plan.files).length + changes(plan.removals).length + plan.api.reduce((n, x) => n + x.added.length, 0);
}
