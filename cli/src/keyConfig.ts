import * as path from 'node:path';
import { SDK_KEY_ANY, maskKey } from './constants';
import { parseJsonc } from './edit/json';
import { exists, findFiles, read, readIfExists, rel } from './fsutil';

/**
 * SDK keys kept outside the start-up code: `--dart-define-from-file` JSON, `.env` files (react-native-config, Expo),
 * xcconfig and properties files. Doctor reads which build each file feeds, from its name (`prod`, `release`, `live`
 * against `dev`, `debug`, `staging`, ...) and, when the name doesn't say, from how the project's scripts use it
 * (Makefile, package.json, VS Code launch configurations, CI files): `flutter build …` is a release build, `flutter run`
 * a debug one. Keys are never printed in full.
 */
export type KeyBuild = 'release' | 'debug';

export interface ConfigKeys {
  /** Path from the project root. */
  file: string;
  build?: KeyBuild;
  /** Why doctor thinks so: "its name", or the script line that uses it. */
  reason?: string;
  live: string[];
  test: string[];
}

const CONFIG_FILE = /^\.env(\..+)?$|\.(json|env|xcconfig|properties|ya?ml)$/i;
const NOT_CONFIG = /^(package(-lock)?|tsconfig|app|eas|pubspec|composer|google-services)\.(json|ya?ml|lock)$|\.lock$/i;
const RELEASE_NAME = /(^|[^a-z])(prod|production|release|live|store)([^a-z]|$)/i;
const DEBUG_NAME = /(^|[^a-z])(dev|debug|development|staging|stage|local|test|qa|sandbox)([^a-z]|$)/i;
const MAX_BYTES = 200_000;

function nameBuild(file: string): KeyBuild | undefined {
  const name = path.basename(file).replace(/\.(json|env|xcconfig|properties|ya?ml)$/i, '');
  const release = RELEASE_NAME.test(name);
  const debug = DEBUG_NAME.test(name);
  if (release === debug) return undefined;
  return release ? 'release' : 'debug';
}

/** Build type of one script line that passes a config file (`flutter build/run`, `ENVFILE=… react-native run-*`). */
function lineBuild(line: string): KeyBuild | undefined {
  if (/--release\b/.test(line)) return 'release';
  if (/--debug\b/.test(line)) return 'debug';
  if (/\bbuild\s+(appbundle|apk|aab|ipa|ios|macos|web)\b/.test(line) || /\b(assembleRelease|bundleRelease)\b/.test(line)) return 'release';
  if (/\brun\b/.test(line) && !/--profile\b/.test(line)) return 'debug';
  return undefined;
}

const USES_FILE = /(?:--dart-define-from-file|ENVFILE)[= ]["']?([^\s"'$)]+)/g;

/** Where each config file is used, from the project's scripts. */
function scriptUses(root: string): Map<string, { build: KeyBuild; reason: string }[]> {
  const uses = new Map<string, { build: KeyBuild; reason: string }[]>();
  const note = (file: string, build: KeyBuild | undefined, reason: string) => {
    if (!build) return;
    const key = path.normalize(file);
    uses.set(key, [...(uses.get(key) ?? []), { build, reason }]);
  };
  const scripts = ['Makefile', 'makefile', 'package.json', 'codemagic.yaml', 'bitrise.yml', 'fastlane/Fastfile', 'justfile']
    .map((f) => path.join(root, f))
    .concat(findFiles(path.join(root, '.github', 'workflows'), /\.ya?ml$/, 1));
  for (const f of scripts) {
    for (const line of (readIfExists(f) ?? '').split('\n')) {
      for (const m of line.matchAll(USES_FILE)) note(m[1], lineBuild(line), `${rel(root, f)}: ${line.trim().slice(0, 120)}`);
    }
  }
  // VS Code: each launch configuration's flutterMode (debug unless it says release or profile)
  const launch = readIfExists(path.join(root, '.vscode', 'launch.json'));
  if (launch) {
    try {
      const json = parseJsonc<{ configurations?: { name?: string; flutterMode?: string; args?: unknown[]; toolArgs?: unknown[] }[] }>(launch);
      for (const cfg of json.configurations ?? []) {
        const args = [...(cfg.args ?? []), ...(cfg.toolArgs ?? [])].map(String).join(' ');
        const mode = cfg.flutterMode === 'release' ? 'release' : cfg.flutterMode === 'profile' ? undefined : 'debug';
        for (const m of args.matchAll(USES_FILE)) note(m[1], mode, `.vscode/launch.json: "${cfg.name ?? 'launch'}" (${cfg.flutterMode ?? 'debug'} mode)`);
      }
    } catch {
      // not JSON: no evidence from it
    }
  }
  return uses;
}

/** Config files holding a Clikgate SDK key, with the build each one feeds when doctor can tell. */
export function configKeys(root: string): ConfigKeys[] {
  const uses = scriptUses(root);
  const out: ConfigKeys[] = [];
  for (const f of findFiles(root, CONFIG_FILE, 4)) {
    if (NOT_CONFIG.test(path.basename(f)) || !exists(f)) continue;
    const text = read(f);
    if (text.length > MAX_BYTES) continue;
    const keys = [...text.matchAll(new RegExp(SDK_KEY_ANY.source, 'g'))].map((m) => m[0]);
    if (!keys.length) continue;
    const file = rel(root, f);
    let build = nameBuild(file);
    let reason = build ? 'its name' : undefined;
    if (!build) {
      const seen = uses.get(path.normalize(file)) ?? [];
      const kinds = new Set(seen.map((s) => s.build));
      if (kinds.size === 1) {
        build = seen[0].build;
        reason = seen[0].reason;
      }
    }
    out.push({ file, build, reason, live: unique(keys.filter((k) => k.startsWith('cg_sdk_live_'))), test: unique(keys.filter((k) => k.startsWith('cg_sdk_test_'))) });
  }
  return out;
}

function unique(xs: string[]): string[] {
  return [...new Set(xs)];
}

const masked = (keys: string[]) => keys.map(maskKey).join(', ');

export interface KeyCheck {
  id: 'sdk.key' | 'sdk.key.release' | 'sdk.key.debug';
  status: 'pass' | 'warn';
  blocking?: boolean;
  title: string;
  detail: string;
  fix?: string;
  cells: ('live-release' | 'test-debug')[];
}

/** Checks from config files; empty when no config file holds a key (doctor then says it can't see the key). */
export function configKeyChecks(found: ConfigKeys[]): KeyCheck[] {
  if (!found.length) return [];
  const checks: KeyCheck[] = [];
  const release = found.filter((c) => c.build === 'release');
  const debug = found.filter((c) => c.build === 'debug');
  const unknown = found.filter((c) => !c.build);
  const wrongRelease = release.filter((c) => c.test.length && !c.live.length);
  const wrongDebug = debug.filter((c) => c.live.length && !c.test.length);
  if (wrongRelease.length) {
    checks.push({
      id: 'sdk.key.release',
      status: 'warn',
      blocking: true,
      title: 'Release builds use the test SDK key',
      detail: wrongRelease.map((c) => `${c.file} (release, from ${c.reason}) has ${masked(c.test)}`).join('; '),
      fix: `Put the live key (cg_sdk_live_…) in ${wrongRelease.map((c) => c.file).join(' and ')}.`,
      cells: ['live-release'],
    });
  }
  if (wrongDebug.length) {
    checks.push({
      id: 'sdk.key.debug',
      status: 'warn',
      blocking: true,
      title: 'Debug builds use the live SDK key',
      detail: wrongDebug.map((c) => `${c.file} (debug, from ${c.reason}) has ${masked(c.live)}`).join('; '),
      fix: `Put the test key (cg_sdk_test_…) in ${wrongDebug.map((c) => c.file).join(' and ')}.`,
      cells: ['test-debug'],
    });
  }
  if (wrongRelease.length || wrongDebug.length) return checks;
  const goodRelease = release.filter((c) => c.live.length);
  const goodDebug = debug.filter((c) => c.test.length);
  if (goodRelease.length && goodDebug.length && !unknown.length) {
    checks.push({
      id: 'sdk.key',
      status: 'pass',
      title: 'SDK keys: live key in release builds, test key in debug builds',
      detail: `${goodRelease.map((c) => `${c.file}: ${masked(c.live)}`).join(', ')}; ${goodDebug.map((c) => `${c.file}: ${masked(c.test)}`).join(', ')}`,
      cells: ['live-release', 'test-debug'],
    });
    return checks;
  }
  const all = found.map((c) => `${c.file}${c.build ? ` (${c.build})` : ''}: ${masked([...c.live, ...c.test])}`).join('; ');
  const noLive = !found.some((c) => c.live.length);
  checks.push({
    id: 'sdk.key',
    status: 'warn',
    title: noLive ? 'SDK keys: only test keys found, so release builds would count as test' : "SDK keys found in config files, but doctor can't tell which build uses each",
    detail: all,
    fix: noLive
      ? 'Give release builds the live key (cg_sdk_live_…) in their own config file.'
      : 'Name the files by build (e.g. config_prod.json, config_dev.json) or pass them from build scripts doctor can read (Makefile, package.json).',
    cells: ['live-release', 'test-debug'],
  });
  return checks;
}
