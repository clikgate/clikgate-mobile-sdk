import { spawnSync } from 'node:child_process';
import * as os from 'node:os';
import * as path from 'node:path';
import { blocks } from './edit/gradle';
import { exists, read, readIfExists } from './fsutil';
import { keytoolBinary, normaliseFingerprint } from './keytool';
import type { AndroidModule } from './project/android';

/**
 * The release build's signing key, read the way Gradle would for the common setups: `signingConfigs { release { … } }`
 * with literals, `key.properties` (Flutter) or Gradle properties (React Native's `MYAPP_UPLOAD_*`), or environment
 * variables. Passwords are passed to keytool through its environment, never on the command line, and never printed.
 */

export type ReleaseKey =
  | { status: 'found'; fingerprint: string; keystore: string }
  /** Release builds are signed with the debug key (the Flutter and React Native templates do this). */
  | { status: 'debug' }
  | { status: 'unreadable'; reason: string };

/** The text of `<parent> { <child> { … } }` (Groovy `release {`, Kotlin `create("release") {` / `getByName("release") {`). */
export function childBlockText(text: string, parent: string, child: string): string | undefined {
  const all = blocks(text);
  for (const p of all.filter((b) => b.name === parent && b.close > 0)) {
    for (const b of all) {
      if (b.depth !== p.depth + 1 || b.open < p.open || b.close > p.close || b.close < 0) continue;
      const head = text.slice(Math.max(p.open + 1, b.open - 80), b.open);
      const named = b.name === child || (/^(getByName|named|maybeCreate|create|register)$/.test(b.name) && new RegExp(`\\(\\s*["']${child}["']\\s*\\)\\s*$`).test(head));
      if (named) return text.slice(b.open + 1, b.close);
    }
  }
  return undefined;
}

export function parseProperties(text: string): Record<string, string> {
  const out: Record<string, string> = {};
  for (const raw of text.split(/\r?\n/)) {
    const line = raw.trim();
    if (!line || line.startsWith('#') || line.startsWith('!')) continue;
    const m = /^([^=:\s]+)\s*[=:]\s*(.*)$/.exec(line);
    if (m) out[m[1]] = m[2].trim();
  }
  return out;
}

interface Sources {
  /** Properties files the build file loads (key.properties…). */
  files: Record<string, string>;
  gradle: Record<string, string>;
  env: NodeJS.ProcessEnv;
}

/** Evaluates a simple Gradle expression to a string; undefined when it can't. */
export function evaluate(expr: string, s: Sources): string | undefined {
  let e = expr.trim().replace(/[;,]$/, '').trim();
  e = e.split('?:')[0].trim();
  e = e.replace(/\s+as\s+String\??$/, '').replace(/\.toString\(\)$/, '').replace(/^\((.*)\)$/, '$1').trim();
  const lit = /^["']([^"'$]*)["']$/.exec(e);
  if (lit) return lit[1];
  const prop = /^\w+(?:\[\s*["']([\w.-]+)["']\s*\]|\.getProperty\(\s*["']([\w.-]+)["']\s*\)|\.get\(\s*["']([\w.-]+)["']\s*\))$/.exec(e);
  if (prop) {
    const key = prop[1] ?? prop[2] ?? prop[3];
    if (key in s.files) return s.files[key];
  }
  const gp = /^(?:project\.)?(?:property|findProperty)\(\s*["']([\w.-]+)["']\s*\)$|^providers\.gradleProperty\(\s*["']([\w.-]+)["']\s*\)(?:\.get\(\)|\.orNull)?$/.exec(e);
  if (gp) return s.gradle[gp[1] ?? gp[2]];
  const env = /^System\.getenv\(\s*["']([\w.-]+)["']\s*\)$/.exec(e);
  if (env) return s.env[env[1]];
  const bare = /^(?:project\.|rootProject\.)?([A-Za-z_][\w]*)$/.exec(e);
  if (bare && bare[1] in s.gradle) return s.gradle[bare[1]];
  return undefined;
}

function valueOf(block: string, name: string): string | undefined {
  return new RegExp(`\\b${name}\\s*(?:=\\s*)?(.+)$`, 'm').exec(block)?.[1];
}

/** The keystore path of `storeFile …`: `file("x")`, `rootProject.file(...)`, `file(expr)` or an expression. */
function storeFileOf(expr: string, mod: AndroidModule, s: Sources): string | undefined {
  // `file(x)`, `rootProject.file(x)`, also inside `cond ? file(x) : null` (Flutter's template)
  const at = /(rootProject\.)?\bfile\(/.exec(expr);
  if (at) {
    let depth = 0;
    let end = -1;
    for (let i = at.index + at[0].length - 1; i < expr.length; i++) {
      if (expr[i] === '(') depth++;
      else if (expr[i] === ')' && --depth === 0) {
        end = i;
        break;
      }
    }
    const v = end > 0 ? evaluate(expr.slice(at.index + at[0].length, end), s) : undefined;
    if (!v) return undefined;
    return path.isAbsolute(v) ? v : path.join(at[1] ? mod.gradleRoot : mod.moduleDir, v);
  }
  const v = evaluate(expr, s);
  return v ? (path.isAbsolute(v) ? v : path.join(mod.moduleDir, v)) : undefined;
}

/** Where the release build's signing details are, without running keytool. */
export function releaseSigning(mod: AndroidModule, env: NodeJS.ProcessEnv = process.env, home = os.homedir()): { keystore: string; alias?: string; storePassword: string } | ReleaseKey {
  const text = read(mod.buildFile);
  const releaseType = childBlockText(text, 'buildTypes', 'release');
  const ref = releaseType && /\bsigningConfig\s*(?:=\s*)?signingConfigs\.(?:getByName\(\s*["'](\w+)["']\s*\)|(\w+))/.exec(releaseType);
  if (!ref) return { status: 'unreadable', reason: 'the release build type has no signingConfig in the build file (signed elsewhere, e.g. by CI)' };
  const name = ref[1] ?? ref[2];
  if (name === 'debug') return { status: 'debug' };
  const block = childBlockText(text, 'signingConfigs', name);
  if (!block) return { status: 'unreadable', reason: `signingConfigs.${name} wasn't found` };
  const files: Record<string, string> = {};
  for (const m of text.matchAll(/["']([\w./-]+\.properties)["']/g)) {
    if (path.basename(m[1]) === 'gradle.properties' || path.basename(m[1]) === 'local.properties') continue;
    for (const dir of [mod.gradleRoot, mod.moduleDir]) {
      const t = readIfExists(path.resolve(dir, m[1]));
      if (t !== undefined) {
        Object.assign(files, parseProperties(t));
        break;
      }
    }
  }
  const gradle = {
    ...parseProperties(readIfExists(path.join(home, '.gradle', 'gradle.properties')) ?? ''),
    ...parseProperties(readIfExists(path.join(mod.gradleRoot, 'gradle.properties')) ?? ''),
  };
  const s: Sources = { files, gradle, env };
  const storeExpr = valueOf(block, 'storeFile');
  const keystore = storeExpr ? storeFileOf(storeExpr, mod, s) : undefined;
  if (!keystore) return { status: 'unreadable', reason: `storeFile of signingConfigs.${name} couldn't be read` };
  if (!exists(keystore)) return { status: 'unreadable', reason: `the release keystore (${path.basename(keystore)}) isn't on this computer` };
  const passExpr = valueOf(block, 'storePassword');
  const storePassword = passExpr ? evaluate(passExpr, s) : undefined;
  if (!storePassword) return { status: 'unreadable', reason: `storePassword of signingConfigs.${name} couldn't be read` };
  const aliasExpr = valueOf(block, 'keyAlias');
  const alias = aliasExpr ? evaluate(aliasExpr, s) : undefined;
  return { keystore, alias, storePassword };
}

/** SHA-256 of the release signing certificate, or why it can't be read. */
export function releaseFingerprint(mod: AndroidModule): ReleaseKey {
  const found = releaseSigning(mod);
  if ('status' in found) return found;
  const args = ['-list', '-v', '-keystore', found.keystore, '-storepass:env', 'CLIKGATE_SETUP_STOREPASS'];
  if (found.alias) args.push('-alias', found.alias);
  const r = spawnSync(keytoolBinary(), args, {
    encoding: 'utf8',
    timeout: 20_000,
    env: { ...process.env, JAVA_TOOL_OPTIONS: '', CLIKGATE_SETUP_STOREPASS: found.storePassword },
  });
  if (r.error) return { status: 'unreadable', reason: "keytool wasn't found (install a JDK or set JAVA_HOME)" };
  if (r.status !== 0) return { status: 'unreadable', reason: 'keytool couldn\'t open the release keystore with the configured password and alias' };
  const m = /SHA-?256:\s*([0-9A-Fa-f:]{95})/.exec(r.stdout);
  const fp = m ? normaliseFingerprint(m[1]) : undefined;
  return fp ? { status: 'found', fingerprint: fp, keystore: found.keystore } : { status: 'unreadable', reason: "keytool didn't print a SHA-256 fingerprint" };
}
