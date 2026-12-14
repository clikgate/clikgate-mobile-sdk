import * as path from 'node:path';
import type { Options } from './args';
import { setupCommand, setupSubcommand } from './command';
import { API_KEY_ENV, API_KEY_PATH, API_KEYS_PAGE, APPS_MANAGE_LABEL, APPS_READ_LABEL, APPS_READ_SCOPE, APPS_SCOPE, DEFAULT_API_URL, EXIT, apiKeyProblem, maskApiKey } from './constants';
import { ApiClient, ApiError } from './api/client';
import { Clikgate as ClikgateClient } from './api/clikgate';
import { Exit } from './setup';
import { runLocalChecksWithFacts, serverChecks, summarise, waitForFirstEvent, type Check, type DoctorReport, type ExpectedHosts } from './doctor';
import { apiFix, fixCount, hostsFor, markFixable, planFileFixes, wantsPlayKey, type FixPlan, type ServerApp } from './doctorFix';
import { loadProject, needsPlatforms, type Project } from './project/load';
import { chooseProject, connect, goServerOnly, printGoServer, type Deps, PLATFORM_LABEL } from './setup';
import { describeGoServer, detectGoServer, GO_DOCS_URL, goNextSteps, goServerNote, type GoServer } from './goServer';
import { paint, type UI } from './ui';
import type { App, Clikgate } from './api/clikgate';
import type { Candidate } from './detect';
import { applyPlan } from './apply';
import { backupFiles, treeState } from './git';
import { guideFor } from './guides';
import { debugFingerprint, defaultDebugKeystore, normaliseFingerprint } from './keytool';
import { changes, renderDiffs } from './plan';
import { CELLS, CELL_LABEL, deriveReadiness, printReadiness, requirementMet, tag, type AppPlatform, type Cell, type Readiness, type Usage } from './readiness';
import { releaseFingerprint } from './releaseSigning';
import { debugAppIds, type LocalBuild } from './testBuilds';
import { appleCdnChecks, googleVerdictChecks, playSigningCheck, PLAY_SIGNING_PATH } from './verify';
import { rel } from './fsutil';

/**
 * `npx @clikgate/setup doctor`: checks, then the readiness certificate (which links open which builds).
 *
 * `--fix` (or "Fix these problems now?" in a terminal) fixes what it safely can: app links in the project files with
 * the setup command's editors (removals from release entitlements are asked separately), and keys, debug app IDs and
 * the Team ID in Clikgate (adds only). Then it checks again. Anything left gets numbered steps. Exit 1 when a check
 * fails, or, with `--require`, when a required readiness cell isn't ready.
 */

interface Evaluation {
  checks: Check[];
  next: { message: string; doc_url: string | null }[];
  servers: ServerApp[];
  platforms: AppPlatform[];
  usage: Usage;
  liveHosts: string[];
  expectedHosts: Partial<Record<AppPlatform, ExpectedHosts>>;
}

/** A check for an API key Clikgate refused (401) or that lacks the scope (403); other errors are thrown. */
export function apiKeyCheck(e: unknown, masked: string): Check | undefined {
  if (!(e instanceof ApiError) || (e.status !== 401 && e.status !== 403)) return undefined;
  const refused = e.status === 401;
  return {
    id: 'clikgate.api_key',
    group: 'clikgate',
    status: 'fail',
    title: refused ? `Clikgate refused the API key ${masked}` : `The API key ${masked} can't read your apps: it needs the ${APPS_READ_SCOPE} scope`,
    detail: refused ? 'revoked, mistyped, or from another organisation' : `${e.code}: ${e.message}`,
    fix: `Create a key in the dashboard: ${API_KEY_PATH} (${APPS_READ_SCOPE}, read-only), and give it to doctor as ${API_KEY_ENV}.`,
    steps: [
      `In the dashboard open ${API_KEYS_PAGE}; under Scopes tick "${APPS_READ_LABEL}" (${APPS_READ_SCOPE}). It can't change anything. Live or test mode both work.`,
      `Only if CI also runs doctor --fix: tick "${APPS_MANAGE_LABEL}" (${APPS_SCOPE}) instead, which can also change apps.`,
      `Save the key as a CI secret and pass it as the ${API_KEY_ENV} environment variable (avoid --api-key in shared logs or shell history).`,
      'Run doctor again: the apps list and setup check then answer.',
    ],
  };
}

async function evaluate(opts: Options, deps: Deps, candidate: Candidate, project: Project, clikgate: Clikgate | undefined, justChanged: Set<string>, keyMask?: string): Promise<Evaluation> {
  const servers: ServerApp[] = [];
  const pre: Check[] = [];
  try {
    await collect();
  } catch (e) {
    const c = keyMask ? apiKeyCheck(e, keyMask) : undefined;
    if (!c) throw e;
    servers.length = 0;
    pre.length = 0;
    pre.push(c);
  }
  async function collect(): Promise<void> {
  if (clikgate) {
    const all = await clikgate.listApps();
    for (const platform of needsPlatforms(project)) {
      const id = platform === 'android' ? project.androidAppId : project.iosBundleId;
      const app: App | undefined = opts.app
        ? all.find((a) => a.id === opts.app && a.platform === platform)
        : all.find((a) => a.platform === platform && (platform === 'android' ? a.package_name : a.bundle_id)?.toLowerCase() === id?.toLowerCase());
      if (!app) {
        pre.push({ id: `clikgate.${platform}.app`, group: 'clikgate', status: 'fail', title: `No Clikgate ${platform === 'ios' ? 'iOS' : 'Android'} app uses ${id ?? 'this project'}`, fix: 'Run `' + setupCommand() + '` to create or pick it.' });
        continue;
      }
      const local: LocalBuild = {
        debugKey: platform === 'android' && project.android ? (deps.debugFingerprint ?? debugFingerprint)(project.android.debugKeystore ?? defaultDebugKeystore()) : undefined,
        debugKeyApplies: platform !== 'android' || Boolean(project.android),
        debugIds: debugAppIds(platform, project, (platform === 'android' ? app.package_name : app.bundle_id) ?? id),
      };
      const report = await clikgate.setupCheck(app.id);
      const releaseKey = platform === 'android' && project.android ? (deps.releaseFingerprint ?? releaseFingerprint)(project.android) : undefined;
      servers.push({ platform, app, report, local, releaseKey });
    }
  }
  }
  const expectedHosts: Partial<Record<AppPlatform, ExpectedHosts>> = {};
  for (const s of servers) {
    const d = s.report.app_link_domains;
    if (d && (d.release.length || d.debug.length)) expectedHosts[s.platform] = { release: d.release, debug: d.debug };
  }
  const local = runLocalChecksWithFacts({
    root: project.root,
    platform: candidate.platform,
    android: project.android,
    ios: project.ios,
    expectedLiveDomains: opts.domains,
    expectedHosts,
    appConfig: candidate.appConfig,
  });
  const checks: Check[] = [...local.checks, ...pre];
  const next: Evaluation['next'] = [];
  if (!clikgate) {
    checks.push({
      id: 'clikgate.signed_in',
      group: 'clikgate',
      status: 'skip',
      title: 'Clikgate checks skipped (not signed in)',
      detail: 'run `' + setupSubcommand('doctor') + '` in a terminal and sign in to check app-links files and events',
    });
  }
  const fetchImpl = deps.fetch ?? fetch;
  for (const s of servers) {
    const r = serverChecks({ id: s.app.id, platform: s.platform }, s.report, s.local);
    checks.push(...r.checks);
    next.push(...r.next);
    if (s.platform === 'android') {
      checks.push(playSigningCheck(s.report, s.releaseKey));
      const skip = justChanged.has(s.app.id) ? 'the test keys or IDs just changed; Google re-reads the file within a few minutes, so run doctor again then' : undefined;
      checks.push(...(await googleVerdictChecks(s.report, s.local, fetchImpl, { testHostSkip: skip })));
    } else {
      checks.push(...(await appleCdnChecks(s.report, fetchImpl)));
    }
  }
  const usage: Usage = {};
  const platforms = needsPlatforms(project);
  for (const p of platforms) {
    if (p === 'android') {
      const s = servers.find((x) => x.platform === 'android');
      const live = new Set((s?.report.app?.sha256_cert_fingerprints ?? []).map((f) => f.toUpperCase()));
      const debugKeys = [s?.local.debugKey, ...(s?.report.app?.test_sha256_cert_fingerprints ?? [])].filter((k): k is string => Boolean(k)).map((k) => k.toUpperCase());
      usage.android = { liveDebug: Boolean(s) && !s!.local.debugIds.length && debugKeys.some((k) => live.has(k)), testRelease: local.facts.android?.releaseTestHost ?? false };
    } else {
      usage.ios = { liveDebug: local.facts.ios?.debugOpensLive ?? false, testRelease: local.facts.ios?.releaseTestHost ?? false };
    }
  }
  return { checks, next, servers, platforms, usage, liveHosts: [...local.liveHostsFound], expectedHosts };
}

/** Tags, steps and fix commands; then the certificate. */
function finish(ev: Evaluation, project: Project, plan: FixPlan | undefined, opts: Options, canFix: boolean): { checks: Check[]; readiness: Readiness } {
  const fixCommand = setupSubcommand('doctor') + ' --fix';
  let checks = ev.checks.map(tag);
  if (plan) checks = markFixable(checks, plan, fixCommand, { playKeyPossible: canFix || Boolean(opts.playSigningSha256) });
  const androidPackage = ev.servers.find((s) => s.platform === 'android')?.app.package_name ?? project.androidAppId;
  checks = checks.map((c) => {
    const steps = guideFor(c, { platform: project.candidate.platform, androidPackage: androidPackage ?? undefined });
    const fixCmd = c.fix_command ?? (/^(sdk\.dependency|startup\.code|expo\.plugin|clikgate\.(android|ios)\.app)$/.test(c.id) && c.status !== 'pass' ? setupCommand() : undefined);
    return { ...c, ...(steps ? { steps } : {}), ...(fixCmd ? { fix_command: fixCmd } : {}) };
  });
  return { checks, readiness: deriveReadiness(checks, ev.platforms, ev.usage) };
}

function buildPlan(project: Project, ev: Evaluation, opts: Options, playKey?: string): FixPlan {
  const fallback = opts.domains?.length ? opts.domains : ev.liveHosts;
  const hosts = {
    android: hostsFor(ev.expectedHosts.android, fallback),
    ios: hostsFor(ev.expectedHosts.ios, fallback),
  };
  const { files, removals } = planFileFixes(project, hosts);
  const api = ev.servers.map((s) => apiFix(s, project, playKey ?? opts.playSigningSha256)).filter((x): x is NonNullable<typeof x> => Boolean(x));
  return { files, removals, api };
}

function printDoctorChecks(ui: UI, checks: Check[]): void {
  for (const c of checks) {
    const mark = c.status === 'pass' ? paint(ui, 'green', '✓') : c.status === 'fail' ? paint(ui, 'red', '✗') : c.status === 'warn' ? paint(ui, 'yellow', '!') : paint(ui, 'dim', '-');
    ui.out(`  ${mark} ${c.title}${c.detail ? paint(ui, 'dim', `  (${c.detail})`) : ''}`);
    if (c.status === 'pass') continue;
    if (c.fix) ui.out(`      ${c.fix}`);
    if (c.steps) c.steps.forEach((s, i) => ui.out(`      ${paint(ui, 'dim', `${i + 1}.`)} ${s}`));
  }
}

function describePlan(ui: UI, plan: FixPlan): void {
  for (const c of changes(plan.files)) ui.out(`  ${paint(ui, 'cyan', c.before === null ? '+ new file' : '+ change  ')}  ${c.file}  (${c.summary})`);
  for (const c of changes(plan.removals)) ui.out(`  ${paint(ui, 'yellow', '- remove  ')}  ${c.file}  (${c.summary})`);
  for (const a of plan.api) for (const x of a.added) ui.out(`  ${paint(ui, 'cyan', '+ Clikgate')}  ${a.platform === 'ios' ? 'iOS' : 'Android'} app: add ${x}`);
}

/** Applies the plan. Returns what changed in Clikgate (for the summary) and the app IDs whose details changed. */
async function applyFixes(ui: UI, deps: Deps, opts: Options, project: Project, plan: FixPlan, clikgate: Clikgate | undefined, keyMask?: string): Promise<{ api: string[]; files: string[]; changedApps: Set<string> }> {
  const tree = treeState(project.root);
  const files: string[] = [];
  const write = async (p: typeof plan.files, label: string) => {
    const list = changes(p);
    if (!list.length) return;
    ui.out(paint(ui, 'bold', label));
    renderDiffs(ui, p);
    if (!tree.isRepo) ui.out(`Backed up the files to ${rel(project.root, backupFiles(project.root, list.map((c) => c.file)))}/`);
    const r = await applyPlan(ui, p, { yes: true }, deps.apply);
    if (!r.ok) throw new Error(r.failure);
    files.push(...r.written, ...r.created);
  };
  const filesAllowed = ui.interactive || opts.yes;
  if (!filesAllowed && (changes(plan.files).length || changes(plan.removals).length)) {
    ui.out(paint(ui, 'yellow', `Project files not changed (they need a terminal or --yes): ${[...changes(plan.files), ...changes(plan.removals)].map((c) => c.file).join(', ')}`));
  } else await write(plan.files, 'Project file changes:');
  if (filesAllowed && changes(plan.removals).length) {
    const ok = opts.yes || (ui.interactive && (await ui.confirm(`Remove ${changes(plan.removals).map((c) => c.summary).join('; ')}?`, true)));
    if (ok) await write(plan.removals, 'Removals:');
    else ui.out(paint(ui, 'yellow', `Not removed (doctor asks first in a terminal; --yes allows it): ${changes(plan.removals).map((c) => c.file).join(', ')}`));
  }
  const api: string[] = [];
  const changedApps = new Set<string>();
  if (clikgate) {
    for (const a of plan.api) {
      try {
        await clikgate.updateApp(a.appId, a.body);
      } catch (e) {
        if (!(e instanceof ApiError) || e.status !== 403) throw e;
        ui.out(paint(ui, 'yellow', `Clikgate not changed: ${keyMask ? `the API key ${keyMask} can't change apps (--fix needs the ${APPS_SCOPE} scope: ${API_KEYS_PAGE} › Scopes › ${APPS_MANAGE_LABEL})` : `${e.code}: ${e.message}`}.`));
        continue;
      }
      changedApps.add(a.appId);
      for (const x of a.added) api.push(`${a.platform === 'ios' ? 'iOS' : 'Android'} app: added ${x}`);
    }
  }
  return { api, files, changedApps };
}

async function askPlayKey(ui: UI): Promise<string | undefined> {
  ui.out(`Play installs are signed with Play's app signing key. Copy its SHA-256 from ${PLAY_SIGNING_PATH}.`);
  for (let i = 0; i < 3; i++) {
    const a = await ui.ask('Paste the app signing key SHA-256 (or press Enter to skip):');
    if (!a) return undefined;
    const fp = normaliseFingerprint(a);
    if (fp) return fp;
    ui.out("That isn't a SHA-256 fingerprint (32 bytes, like AB:CD:…). Try again, or press Enter to skip.");
  }
  return undefined;
}

/** "What's left": open problems, each under the first readiness cell it unblocks. */
export function printWhatsLeft(ui: UI, checks: Check[], r: Readiness): void {
  const open = checks.filter((c) => c.status === 'fail' || c.status === 'warn' || (c.status === 'skip' && !c.optional && (c.cells?.length ?? 0) > 0));
  if (!open.length) return;
  const used = new Set(r.cells.filter((c) => c.status !== 'not_used').map((c) => c.cell));
  const order: Cell[] = CELLS.filter((c) => used.has(c));
  const groups = new Map<string, Check[]>();
  for (const c of open) {
    const blocks = c.status === 'fail' || c.blocking || c.status === 'skip';
    const cell = blocks ? order.find((x) => c.cells?.includes(x)) : undefined;
    const key = cell ? CELL_LABEL[cell] : 'warnings';
    groups.set(key, [...(groups.get(key) ?? []), c]);
  }
  ui.out('');
  ui.out(paint(ui, 'bold', "What's left"));
  const keys = [...order.map((c) => CELL_LABEL[c]), 'warnings'].filter((k) => groups.has(k));
  for (const k of keys) {
    ui.out(`  ${k === 'warnings' ? 'Warnings' : `Unblocks ${k}`}:`);
    for (const c of groups.get(k)!) ui.out(`    • ${c.title}${c.fixable ? paint(ui, 'dim', ` (fix: ${c.fix_command})`) : c.steps?.length ? paint(ui, 'dim', ' (steps above)') : ''}`);
  }
}

/**
 * A Go server project (go.mod, no app project): one passing check and the Go SDK's install and quick start.
 * Nothing to check, fix or certify, and nothing in the project is changed.
 */
function goServerDoctor(opts: Options, ui: UI, go: GoServer): { code: number; report: DoctorReport } {
  const cwd = path.resolve(opts.cwd);
  const check: Check = {
    id: 'project.go_server',
    group: 'project',
    status: 'pass',
    title: `Found ${describeGoServer(cwd, go)}`,
    detail: 'doctor checks app projects; a Go server has nothing to check or fix here',
    doc_url: GO_DOCS_URL,
  };
  const report = summarise(go.root, null, [check], goNextSteps());
  const requireFails = Boolean(opts.require);
  if (opts.json) {
    process.stdout.write(JSON.stringify(report, null, 2) + '\n');
  } else {
    ui.out('Clikgate doctor: Go server project');
    printGoServer(ui, opts, go);
    if (opts.fix) ui.out('--fix: nothing to fix in a Go server project.');
    if (requireFails) ui.out(paint(ui, 'red', `--require: ${opts.require!.map((c) => CELL_LABEL[c]).join(', ')} not ready: readiness is for app builds, and this folder has no app project.`));
  }
  return { code: requireFails ? EXIT.PROBLEMS : EXIT.OK, report };
}

export async function runDoctor(opts: Options, deps: Deps): Promise<{ code: number; report: DoctorReport }> {
  const { ui } = deps;
  const goOnly = goServerOnly(opts);
  if (goOnly) return goServerDoctor(opts, ui, goOnly);
  const goAlso = detectGoServer(path.resolve(opts.cwd));
  const candidate = await chooseProject(opts, ui);
  let project = await loadProject(ui, candidate);

  // Clikgate's side needs sign-in: in a terminal when the person agrees, or because they asked for --fix.
  // CI: a secret API key (CLIKGATE_API_KEY or --api-key) instead of signing in, also with --json.
  const envKey = process.env[API_KEY_ENV]?.trim();
  if (!opts.apiKey && envKey && !opts.sdkKey) {
    const problem = apiKeyProblem(envKey, API_KEY_ENV);
    if (problem) throw new Exit(EXIT.PROBLEMS, problem);
  }
  const apiKey = opts.apiKey ?? (opts.sdkKey ? undefined : envKey || undefined);
  const keyMask = apiKey ? maskApiKey(apiKey) : undefined;
  const canSignIn = (ui.interactive || opts.fix) && !opts.json && !opts.sdkKey;
  let clikgate: Clikgate | undefined;
  if (apiKey) {
    clikgate = new ClikgateClient(new ApiClient({ baseUrl: opts.apiUrl ?? DEFAULT_API_URL, fetch: deps.fetch, sleep: deps.sleep, token: apiKey }));
    if (!opts.json) ui.out(`Using the API key ${keyMask} (${opts.apiKey ? '--api-key' : API_KEY_ENV}).`);
  } else if (canSignIn && (opts.fix || (await ui.confirm("Sign in to Clikgate to also check your app's links on Clikgate's side?", true)))) {
    clikgate = (await connect(opts, deps, project)).clikgate;
  }
  const canFix = !opts.json && (opts.fix || ui.interactive);
  let ev = await evaluate(opts, deps, candidate, project, clikgate, new Set(), keyMask);
  let plan = buildPlan(project, ev, opts);
  let done = finish(ev, project, plan, opts, canFix);

  if (!opts.json) {
    ui.out(`Clikgate doctor: ${PLATFORM_LABEL[candidate.platform]} project`);
    if (goAlso) ui.out(goServerNote(path.resolve(opts.cwd), goAlso));
  }
  let fixed: { api: string[]; files: string[]; changedApps: Set<string> } | undefined;
  let printed = false;
  if (canFix) {
    const playWanted = Boolean(clikgate) && !opts.playSigningSha256 && ui.interactive && wantsPlayKey(done.checks);
    const n = fixCount(plan);
    if (n > 0 || (opts.fix && playWanted)) {
      if (!opts.fix) {
        printDoctorChecks(ui, done.checks);
        printed = true;
      }
      ui.out('');
      if (n > 0) {
        ui.out(paint(ui, 'bold', `doctor can fix ${n} problem${n === 1 ? '' : 's'}:`));
        describePlan(ui, plan);
      }
      const go = opts.fix || (n > 0 && (await ui.confirm(`Fix ${n === 1 ? 'this problem' : `these ${n} problems`} now?`, true)));
      if (go) {
        if (playWanted) {
          const play = await askPlayKey(ui);
          if (play) plan = buildPlan(project, ev, opts, play);
        }
        fixed = await applyFixes(ui, deps, opts, project, plan, clikgate, keyMask);
      }
    }
    if (opts.fix && clikgate) {
      if (fixed?.api.length) {
        ui.out(paint(ui, 'bold', 'Changed in Clikgate (--fix adds only, never removes):'));
        for (const c of fixed.api) ui.out(`  ${paint(ui, 'green', '✓')} ${c}`);
        ui.out(paint(ui, 'dim', "  Your hosts' app-links files list them within a few minutes."));
      } else ui.out('--fix: nothing to add to Clikgate.');
    }
    if (fixed && (fixed.api.length || fixed.files.length)) {
      project = await loadProject(quiet(ui), candidate);
      ev = await evaluate(opts, deps, candidate, project, clikgate, fixed.changedApps, keyMask);
      plan = buildPlan(project, ev, opts);
      done = finish(ev, project, plan, opts, canFix);
      ui.out('');
      ui.out(paint(ui, 'bold', 'After fixing:'));
      printed = false;
    }
  }

  // The first-event wait, once, after any fix.
  let checks = done.checks;
  let readiness = done.readiness;
  if (clikgate && opts.wait && ev.servers.length) {
    if (!opts.json) ui.out('Waiting for the first event from your app… (up to 5 minutes, press Enter to skip)');
    const ac = new AbortController();
    const live = await waitForFirstEvent(clikgate, ev.servers.map((s) => ({ id: s.app.id, platform: s.platform })), deps.liveWaitMs ?? 5 * 60_000, { sleep: deps.sleep, now: deps.now, skip: ui.waitForEnter(ac.signal) });
    ac.abort();
    const t = tag(live);
    const steps = guideFor(t, { platform: candidate.platform });
    checks = [...checks, { ...t, ...(steps ? { steps } : {}) }];
    readiness = deriveReadiness(checks, ev.platforms, ev.usage);
  }

  const report = summarise(project.root, candidate.platform, checks, goAlso ? [...ev.next, goNextSteps()[0]] : ev.next);
  report.readiness = readiness;
  const required = opts.require ? requirementMet(readiness, opts.require, opts.strict) : undefined;
  if (opts.json) {
    process.stdout.write(JSON.stringify(report, null, 2) + '\n');
  } else {
    if (!printed) printDoctorChecks(ui, checks);
    else if (checks.length > done.checks.length) printDoctorChecks(ui, checks.slice(done.checks.length));
    for (const n of ev.next) ui.out(`  • ${n.message}${n.doc_url ? ` (${n.doc_url})` : ''}`);
    ui.out('');
    const s = report.summary;
    ui.out(
      report.ok
        ? paint(ui, 'green', `No problems found (${s.passed} passed, ${s.warnings} warning${s.warnings === 1 ? '' : 's'}).`)
        : paint(ui, 'red', `${s.failed} problem${s.failed === 1 ? '' : 's'} found (${s.passed} passed, ${s.warnings} warning${s.warnings === 1 ? '' : 's'}).`)
    );
    printReadiness(ui, readiness, ev.platforms);
    printWhatsLeft(ui, checks, readiness);
    if (required) {
      ui.out(
        required.ok
          ? paint(ui, 'green', `--require: ${opts.require!.map((c) => CELL_LABEL[c]).join(', ')} ready.`)
          : paint(ui, 'red', `--require: ${required.missing.map((c) => `${CELL_LABEL[c.cell]} is ${c.status.replace(/_/g, ' ')}`).join('; ')}.`)
      );
    }
  }
  const code = required ? (required.ok ? EXIT.OK : EXIT.PROBLEMS) : report.ok ? EXIT.OK : EXIT.PROBLEMS;
  return { code, report };
}

function quiet(ui: UI): UI {
  return { ...ui, out: () => undefined, choose: async (_q, _o, o) => o?.defaults ?? [0], confirm: ui.confirm.bind(ui), ask: ui.ask.bind(ui), waitForEnter: ui.waitForEnter.bind(ui), err: ui.err.bind(ui), debug: ui.debug.bind(ui), interactive: false, color: ui.color, verbose: ui.verbose };
}
