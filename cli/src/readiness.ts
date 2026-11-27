import type { Check } from './doctor';
import { isTestHost } from './constants';
import { paint, type UI } from './ui';

/**
 * The readiness certificate: which kinds of links open which builds.
 *
 * - live links: the app's live hosts (`yourapp.ciz.to`, custom domains); test links: the test host (`yourapp.dev.ciz.to`).
 * - release: release-signed builds (Play, App Store, TestFlight, shared release builds); debug: debug builds.
 *
 * Every check is tagged with the cells it affects. A cell is Ready when its checks pass, Ready with warnings when some
 * only warn, Not ready when one fails (or a warning marked `blocking` stops links from opening), Not checked when a
 * needed check was skipped (never certified without Clikgate's side), and Not used when the project doesn't use that
 * combination (debug builds open test links; release builds open live links).
 */

export const CELLS = ['live-release', 'test-debug', 'test-release', 'live-debug'] as const;
export type Cell = (typeof CELLS)[number];
export const ALL_CELLS: Cell[] = [...CELLS];
export type CellStatus = 'ready' | 'ready_with_warnings' | 'not_ready' | 'not_checked' | 'not_used';
export type AppPlatform = 'android' | 'ios';

export const CELL_LABEL: Record<Cell, string> = {
  'live-release': 'live·release',
  'test-debug': 'test·debug',
  'test-release': 'test·release',
  'live-debug': 'live·debug',
};
export const STATUS_LABEL: Record<CellStatus, string> = {
  ready: 'Ready',
  ready_with_warnings: 'Ready with warnings',
  not_ready: 'Not ready',
  not_checked: 'Not checked',
  not_used: 'Not used',
};
const NOT_USED_NOTE: Partial<Record<Cell, string>> = {
  'live-debug': 'debug builds open test links',
  'test-release': 'release builds open live links',
};

export interface CellReadiness {
  cell: Cell;
  links: 'live' | 'test';
  build: 'release' | 'debug';
  status: CellStatus;
  /** Per platform, for projects with an Android and an iOS app. */
  platforms: Partial<Record<AppPlatform, CellStatus>>;
  /** Titles of the checks that fail (or block) this cell. */
  failing: string[];
  /** Titles of the needed checks that were skipped. */
  not_checked: string[];
  warnings: string[];
  note?: string;
}

export interface Readiness {
  /** true when every used cell is Ready. */
  certified: boolean;
  headline: string;
  cells: CellReadiness[];
}

/** Whether the project uses the off-diagonal combinations, per platform. */
export type Usage = Partial<Record<AppPlatform, { liveDebug: boolean; testRelease: boolean }>>;

const LR: Cell = 'live-release';
const TD: Cell = 'test-debug';
const TR: Cell = 'test-release';
const LD: Cell = 'live-debug';

function platformOf(id: string): AppPlatform | undefined {
  if (/^(android|google)\./.test(id) || id.startsWith('clikgate.android.')) return 'android';
  if (/^(ios|apple)\./.test(id) || id.startsWith('clikgate.ios.')) return 'ios';
  if (id.startsWith('clikgate.domain.')) return id.endsWith('.aasa') ? 'ios' : id.endsWith('.assetlinks') ? 'android' : undefined;
  return undefined;
}

/** Hosts of `clikgate.domain.<host>.<file>`, `google.assetlinks.<host>` and `apple.cdn.<host>` checks. */
function hostOf(id: string): string | undefined {
  const m = /^clikgate\.domain\.(.+)\.(aasa|assetlinks)$/.exec(id) ?? /^(?:google\.assetlinks|apple\.cdn)\.(.+)$/.exec(id);
  return m?.[1];
}

/** The cells (and platform, and whether a warning blocks) of a check, from its id. Checks that set them keep theirs. */
export function tag(c: Check): Check {
  const out: Check = { ...c };
  out.platform ??= platformOf(c.id);
  if (out.cells) return out;
  const id = c.id;
  const host = hostOf(id);
  const set = (cells: Cell[], blocking = false) => {
    out.cells = cells;
    if (blocking && c.status === 'warn') out.blocking = true;
  };
  if (id === 'project.detected' || id.startsWith('ios.push.')) set([]);
  else if (['sdk.dependency', 'sdk.version', 'startup.code', 'android.backup_rules', 'clikgate.signed_in', 'clikgate.setup_check'].includes(id)) set(ALL_CELLS);
  else if (/^clikgate\.(android|ios)\.(app|link_subdomain|team_id)$/.test(id)) set(ALL_CELLS);
  else if (id === 'android.release_no_test_domain') set([LR, TR]);
  else if (id === 'android.debug_test_domain') set([TD], true);
  else if (id.endsWith('.shared_domains')) set([LR, TD]);
  else if (id.endsWith('.release_domains')) set([LR], true);
  else if (id.startsWith('ios.developer_mode.')) set([LR]);
  else if (id === 'expo.plugin') set([LR, TD], c.detail?.includes('linkDomains: none') ?? false);
  else if (id === 'clikgate.android.fingerprints') set([LR], true);
  else if (id === 'clikgate.android.test_signing_key') set(c.status === 'warn' ? [TD, LD] : [TD]);
  else if (/^clikgate\.(android|ios)\.(test_identifiers|test_build_url)$/.test(id)) set([TD]);
  else if (id.startsWith('clikgate.sdk.') || id === 'live.first_event') set([TD]);
  else if (host) set(isTestHost(host) ? [TD, TR] : id.startsWith('apple.cdn.') ? [LR] : [LR, LD]);
  else if (id === 'android.play_app_signing') set([LR]);
  else set(ALL_CELLS);
  if (c.status === 'skip' && (id === 'live.first_event' || id === 'android.play_app_signing')) out.optional = true;
  return out;
}

const RANK: Record<CellStatus, number> = { not_ready: 4, not_checked: 3, ready_with_warnings: 2, ready: 1, not_used: 0 };

function cellFor(cell: Cell, checks: Check[], platform: AppPlatform | undefined, usage: Usage): { status: CellStatus; failing: Check[]; skipped: Check[]; warnings: Check[] } {
  const used = cell === LD ? usage[platform!]?.liveDebug : cell === TR ? usage[platform!]?.testRelease : true;
  if (!used) return { status: 'not_used', failing: [], skipped: [], warnings: [] };
  const relevant = checks.filter((c) => c.cells?.includes(cell) && (!c.platform || !platform || c.platform === platform));
  const failing = relevant.filter((c) => c.status === 'fail' || (c.status === 'warn' && c.blocking));
  const skipped = relevant.filter((c) => c.status === 'skip' && !c.optional);
  const warnings = relevant.filter((c) => c.status === 'warn' && !c.blocking);
  if (failing.length) return { status: 'not_ready', failing, skipped, warnings };
  if (skipped.length) return { status: 'not_checked', failing, skipped, warnings };
  if (!relevant.some((c) => c.group !== 'project')) {
    const pseudo: Check = { id: 'clikgate.not_checked', group: 'clikgate', status: 'skip', title: "Clikgate's side wasn't checked" };
    return { status: 'not_checked', failing, skipped: [pseudo], warnings };
  }
  return { status: warnings.length ? 'ready_with_warnings' : 'ready', failing, skipped, warnings };
}

const uniqTitles = (cs: Check[]) => [...new Set(cs.map((c) => c.title))];

/** The certificate for the project's platforms. */
export function deriveReadiness(checks: Check[], platforms: AppPlatform[], usage: Usage): Readiness {
  const plats: (AppPlatform | undefined)[] = platforms.length ? platforms : [undefined];
  const cells: CellReadiness[] = CELLS.map((cell) => {
    const per = plats.map((p) => ({ p, r: cellFor(cell, checks, p, usage) }));
    const usedOnes = per.filter((x) => x.r.status !== 'not_used');
    const status = usedOnes.length ? usedOnes.reduce<CellStatus>((acc, x) => (RANK[x.r.status] > RANK[acc] ? x.r.status : acc), 'ready') : 'not_used';
    const platformsOut: Partial<Record<AppPlatform, CellStatus>> = {};
    for (const x of per) if (x.p) platformsOut[x.p] = x.r.status;
    return {
      cell,
      links: cell.startsWith('live') ? 'live' : 'test',
      build: cell.endsWith('release') ? 'release' : 'debug',
      status,
      platforms: platformsOut,
      failing: uniqTitles(usedOnes.flatMap((x) => x.r.failing)),
      not_checked: uniqTitles(usedOnes.flatMap((x) => x.r.skipped)),
      warnings: uniqTitles(usedOnes.flatMap((x) => x.r.warnings)),
      ...(status === 'not_used' ? { note: `Not used: ${NOT_USED_NOTE[cell]}` } : {}),
    };
  });
  const used = cells.filter((c) => c.status !== 'not_used');
  const certified = used.length > 0 && used.every((c) => c.status === 'ready');
  return { certified, headline: headline(cells, checks), cells };
}

/** "live and test links in debug and release builds", or the used cells in words. */
export function scopeText(cells: CellReadiness[]): string {
  const used = cells.filter((c) => c.status !== 'not_used');
  if (used.length === 4) return 'live and test links in debug and release builds';
  const parts = (['live', 'test'] as const)
    .map((links) => {
      const builds = used.filter((c) => c.links === links).map((c) => c.build);
      return builds.length ? `${links} links in ${builds.join(' and ')} builds` : '';
    })
    .filter(Boolean);
  return parts.join(' and ');
}

function headline(cells: CellReadiness[], checks: Check[]): string {
  const used = cells.filter((c) => c.status !== 'not_used');
  const scope = scopeText(cells);
  const names = (s: CellStatus) => used.filter((c) => c.status === s).map((c) => CELL_LABEL[c.cell]).join(', ');
  if (used.every((c) => c.status === 'ready')) return `Certified: ready for ${scope}.`;
  if (used.every((c) => c.status === 'ready' || c.status === 'ready_with_warnings')) return `Ready with warnings for ${scope}: fix the warnings to certify.`;
  if (used.some((c) => c.status === 'not_ready')) return `Not certified: ${names('not_ready')} not ready.`;
  const signedOut = checks.some((c) => c.id === 'clikgate.signed_in' && c.status === 'skip');
  return `Not certified: ${names('not_checked')} not checked${signedOut ? " (sign in so doctor can check Clikgate's side)" : ' (some checks couldn\'t run)'}.`;
}

/** The small table and headline at the end of the human output. */
export function printReadiness(ui: UI, r: Readiness, platforms: AppPlatform[]): void {
  ui.out('');
  ui.out(paint(ui, 'bold', 'Readiness'));
  const color = (s: CellStatus): 'green' | 'yellow' | 'red' | 'dim' => (s === 'ready' ? 'green' : s === 'ready_with_warnings' ? 'yellow' : s === 'not_ready' ? 'red' : 'dim');
  const two = platforms.length > 1;
  const cellText = (c: CellReadiness, s: CellStatus) => (s === 'not_used' && c.note ? c.note : STATUS_LABEL[s]);
  if (two) ui.out(paint(ui, 'dim', `  ${''.padEnd(14)}${'Android'.padEnd(24)}iOS`));
  for (const c of r.cells) {
    const label = CELL_LABEL[c.cell].padEnd(14);
    if (two) {
      const a = c.platforms.android ?? 'not_used';
      const i = c.platforms.ios ?? 'not_used';
      const at = a === 'not_used' ? 'Not used' : STATUS_LABEL[a];
      ui.out(`  ${label}${paint(ui, color(a), at.padEnd(24))}${paint(ui, color(i), i === 'not_used' ? 'Not used' : STATUS_LABEL[i])}`);
    } else {
      ui.out(`  ${label}${paint(ui, color(c.status), cellText(c, c.status))}`);
    }
  }
  const notes = r.cells.filter((c) => c.note && (two || c.status !== 'not_used'));
  for (const c of notes) ui.out(paint(ui, 'dim', `  ${CELL_LABEL[c.cell]} ${c.note!.replace(/^Not used/, 'not used')}`));
  for (const c of r.cells) {
    if (c.status === 'not_ready') ui.out(`  ${paint(ui, 'red', '✗')} ${CELL_LABEL[c.cell]}: ${c.failing.join('; ')}`);
    else if (c.status === 'not_checked') ui.out(`  ${paint(ui, 'dim', '-')} ${CELL_LABEL[c.cell]}: not checked: ${c.not_checked.join('; ')}`);
  }
  ui.out(paint(ui, r.certified ? 'green' : r.cells.some((c) => c.status === 'not_ready') ? 'red' : 'yellow', r.headline));
}

/** Parses `--require live-release,test-debug` (also `live·release`, `all`). */
export function parseCells(value: string): Cell[] | string {
  const out: Cell[] = [];
  for (const raw of value.split(',').map((x) => x.trim().toLowerCase()).filter(Boolean)) {
    if (raw === 'all') {
      out.push(...CELLS);
      continue;
    }
    const v = raw.replace(/[·._ ]/g, '-') as Cell;
    if (!CELLS.includes(v)) return raw;
    out.push(v);
  }
  return [...new Set(out)];
}

/** true when every required cell is Ready (or Ready with warnings, unless strict). */
export function requirementMet(r: Readiness, cells: Cell[], strict: boolean): { ok: boolean; missing: CellReadiness[] } {
  const missing = r.cells.filter((c) => cells.includes(c.cell) && !(c.status === 'ready' || (!strict && c.status === 'ready_with_warnings')));
  return { ok: missing.length === 0, missing };
}
