#!/usr/bin/env node
// Size and startup check of @clikgate/react-native-engage.
//
// The add-on's own size (its JavaScript plus the native glue; the native Clikgate Engage add-ons it
// is built on have budgets of their own) may be at most 150 KB in an app. This script measures:
//
//   - the JavaScript as an app's release build has it: every source file compiled and minified,
//     and the same files as Hermes bytecode, which is what a release build with Hermes ships. The
//     bytecode is the larger of the two, and the one counted in the total (the minified size is,
//     where the Hermes compiler isn't installed);
//   - the native glue, when its measured parts are given, each as a file or as a number of bytes:
//       --android-classes <file|bytes>  the glue's classes after the app's shrinker (a .dex)
//       --android-native <file|bytes>   what the glue's generated C++ adds to the app's own
//                                       native library for one ABI
//                                       (both from scripts/measure_glue_android.py)
//       --ios-native <file|bytes>       the glue and its generated code in the app's binary for
//                                       arm64 (scripts/measure_glue_ios.py)
//     A platform is measured when all of its parts are given;
//   - startup: how long importing the package takes (nothing may run at import), in a plain
//     JavaScript engine with a stand-in for react-native.
//
// It fails when the minified JavaScript passes its own share (40 KB), when a total passes
// 150 KB, when importing the package takes more than 5 ms, and when a platform it was asked to
// check wasn't measured: an unmeasured part is never counted as fitting. Which platforms it is
// asked to check:
//
//   (nothing)            both: every part of both must be given;
//   --platform android   Android only (a build machine that builds one platform); or ios;
//   --javascript-only    none: the JavaScript's own share and the startup check only. It says
//                        that the package's size in an app was not checked.
//
// --write-changelog (with both platforms measured and inside the limit) writes the sizes into
// CHANGELOG.md, in the line of the newest entry that begins "- Size in an app".
//
// Usage: node scripts/check_size.mjs [--android-classes N --android-native N] [--ios-native N]
//          [--platform android|ios | --javascript-only] [--write-changelog] [--json]
import { transformSync } from '@babel/core';
import { execFileSync } from 'node:child_process';
import fs from 'node:fs';
import { createRequire } from 'node:module';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import zlib from 'node:zlib';
import { minify } from 'terser';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const SRC = path.join(ROOT, 'src');
const KB = 1024;
const LIMIT_TOTAL = 150 * KB;
const LIMIT_JS = 40 * KB;
const LIMIT_IMPORT_MS = 5;

const args = process.argv.slice(2);
const option = (name) => {
  const at = args.indexOf(name);
  return at === -1 ? null : (args[at + 1] ?? null);
};
const require = createRequire(import.meta.url);

function sources(dir) {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const file = path.join(dir, entry.name);
    if (entry.isDirectory()) return entry.name === '__tests__' ? [] : sources(file);
    return /\.tsx?$/.test(entry.name) ? [file] : [];
  });
}

/** Each source file as CommonJS, minified: what Metro and Hermes are given, near enough. */
async function compile() {
  const modules = new Map();
  for (const file of sources(SRC)) {
    const { code } = transformSync(fs.readFileSync(file, 'utf8'), {
      filename: file,
      babelrc: false,
      configFile: false,
      presets: [[require.resolve('react-native-builder-bob/babel-preset'), { supportsStaticESM: false }]],
    });
    const small = await minify(code, { compress: { passes: 2 }, mangle: true, toplevel: false });
    modules.set(file, small.code);
  }
  return modules;
}

/**
 * The same files as Hermes bytecode, in bytes: each file a function, as in an app's bundle, less
 * what an empty bundle takes. Null where the Hermes compiler isn't installed or doesn't run.
 */
function bytecode(modules) {
  const folder = { darwin: 'osx-bin', linux: 'linux64-bin', win32: 'win64-bin' }[process.platform];
  const places = [
    () => path.join(path.dirname(require.resolve('hermes-compiler/package.json')), 'hermesc'),
    () => path.join(path.dirname(require.resolve('react-native/package.json')), 'sdks', 'hermesc'),
  ];
  let hermesc = null;
  for (const place of places) {
    try {
      const file = path.join(place(), folder ?? '', process.platform === 'win32' ? 'hermesc.exe' : 'hermesc');
      if (folder !== undefined && fs.existsSync(file)) {
        hermesc = file;
        break;
      }
    } catch {
      // Not installed in this form
    }
  }
  if (hermesc === null) return null;
  const work = fs.mkdtempSync(path.join(os.tmpdir(), 'clikgate-engage-size-'));
  try {
    const compiled = (name, program) => {
      const input = path.join(work, `${name}.js`);
      fs.writeFileSync(input, program);
      execFileSync(hermesc, ['-O', '-emit-binary', '-out', `${input}.hbc`, input], { stdio: 'ignore' });
      return fs.statSync(`${input}.hbc`).size;
    };
    const files = [...modules.values()].map((code) => `__m.push(function(exports,require,module){${code}\n});`);
    return compiled('addon', `var __m=[];\n${files.join('\n')}\n`) - compiled('empty', 'var __m=[];\n');
  } catch {
    return null;
  } finally {
    fs.rmSync(work, { recursive: true, force: true });
  }
}

/** Imports the package in a fresh JavaScript context with a stand-in for react-native. */
function importOnce(modules) {
  const loaded = new Map();
  const touched = [];
  const reactNative = new Proxy(
    { Platform: { OS: 'android' } },
    {
      get(target, name) {
        if (name in target) return target[name];
        touched.push(String(name));
        return undefined;
      },
    }
  );
  const context = vm.createContext({ console, globalThis: {}, __DEV__: false });
  const load = (file) => {
    if (loaded.has(file)) return loaded.get(file).exports;
    const module = { exports: {} };
    loaded.set(file, module);
    const requireFrom = (name) => {
      if (name === 'react-native') return reactNative;
      if (name === 'react') return { Component: class {}, createElement: () => null };
      if (name === 'react/jsx-runtime') return { jsx: () => null, jsxs: () => null };
      if (!name.startsWith('.')) throw new Error(`unexpected import at startup: ${name}`);
      const base = path.resolve(path.dirname(file), name);
      const found = ['.ts', '.tsx', '/index.ts'].map((ext) => base + ext).find((f) => modules.has(f));
      if (!found) throw new Error(`cannot find ${name} from ${file}`);
      return load(found);
    };
    vm.runInContext(`(function (exports, require, module) {${modules.get(file)}\n})`, context)(
      module.exports,
      requireFrom,
      module
    );
    return module.exports;
  };
  const started = process.hrtime.bigint();
  const api = load(path.join(SRC, 'index.ts'));
  const status = api.ClikgateMessages.status();
  const ms = Number(process.hrtime.bigint() - started) / 1e6;
  return { ms, status, touched, loaded: loaded.size };
}

const modules = await compile();
const js = [...modules.values()].reduce((sum, code) => sum + Buffer.byteLength(code), 0);
const gzip = zlib.gzipSync([...modules.values()].join('\n')).length;
const hermes = bytecode(modules);
/** The JavaScript as it counts in an app: the bytecode where it could be measured. */
const inApp = hermes === null ? js : Math.max(js, hermes);

const runs = Array.from({ length: 25 }, () => importOnce(modules));
const times = runs.map((r) => r.ms).sort((a, b) => a - b);
const best = times[0];
const median = times[Math.floor(times.length / 2)];
const first = runs[0];

const problems = [];
/** A part given as a file (its size) or as a number of bytes; null when it wasn't given. */
function given(name) {
  const value = option(name);
  if (value === null) return null;
  if (/^\d+$/.test(value)) return Number(value);
  if (fs.existsSync(value)) return fs.statSync(value).size;
  problems.push(`${name}: ${value} is neither a file nor a number of bytes`);
  return null;
}
const parts = {
  android: { '--android-classes': given('--android-classes'), '--android-native': given('--android-native') },
  ios: { '--ios-native': given('--ios-native') },
};
// Which platforms this run must have measured
const only = option('--platform');
if (only !== null && !(only in parts)) problems.push(`--platform: ${only} is not android or ios`);
const javascriptOnly = args.includes('--javascript-only');
const asked = javascriptOnly ? [] : Object.keys(parts).filter((name) => only === null || only === name);
// A platform's glue is measured when every part of it was given
const sizes = {};
for (const [name, values] of Object.entries(parts)) {
  const got = Object.values(values).filter((value) => value !== null);
  sizes[name] = got.length === Object.keys(values).length ? got.reduce((sum, value) => sum + value, 0) : null;
  if (sizes[name] === null && (got.length > 0 || asked.includes(name))) {
    problems.push(`${name}: not measured (give ${Object.keys(values).join(' and ')})`);
  }
}

if (js > LIMIT_JS) problems.push(`the JavaScript is ${(js / KB).toFixed(1)} KB: more than its share of ${LIMIT_JS / KB} KB`);
for (const [name, size] of Object.entries(sizes)) {
  if (size !== null && inApp + size > LIMIT_TOTAL) {
    problems.push(`${name}: JavaScript + native glue is ${((inApp + size) / KB).toFixed(1)} KB: more than ${LIMIT_TOTAL / KB} KB`);
  }
}
if (best > LIMIT_IMPORT_MS) problems.push(`importing the package takes ${best.toFixed(2)} ms: more than ${LIMIT_IMPORT_MS} ms`);
if (first.status.on !== false || first.status.reason !== 'not_configured') {
  problems.push(`after import the package must be off and not configured, it is ${JSON.stringify(first.status)}`);
}
// Importing may read the platform's name and nothing else of React Native
const touched = [...new Set(runs.flatMap((r) => r.touched))];
if (touched.length > 0) problems.push(`importing the package touches react-native's ${touched.join(', ')}`);

const report = {
  javascript_bytes: js,
  javascript_gzip_bytes: gzip,
  javascript_hermes_bytes: hermes,
  javascript_files: modules.size,
  android_glue_bytes: sizes.android,
  ios_glue_bytes: sizes.ios,
  import_ms_best: Number(best.toFixed(3)),
  import_ms_median: Number(median.toFixed(3)),
  modules_loaded_at_import: first.loaded,
  problems,
};

if (args.includes('--json')) {
  process.stdout.write(JSON.stringify(report, null, 2) + '\n');
} else {
  const line = (label, value) => process.stdout.write(`${label.padEnd(44)} ${value}\n`);
  line('JavaScript, compiled and minified', `${(js / KB).toFixed(1)} KB of ${LIMIT_JS / KB} (${(gzip / KB).toFixed(1)} KB gzipped, ${modules.size} files)`);
  line(
    'JavaScript, as Hermes bytecode',
    hermes === null ? 'not measured here (no Hermes compiler): the minified size counts' : `${(hermes / KB).toFixed(1)} KB (what counts in an app)`
  );
  for (const [name, size] of Object.entries(sizes)) {
    line(
      `Native glue, ${name}`,
      size === null
        ? 'not measured here (give its measured parts)'
        : `${(size / KB).toFixed(1)} KB; with the JavaScript ${((inApp + size) / KB).toFixed(1)} KB of ${LIMIT_TOTAL / KB}`
    );
  }
  line('Importing the package', `${best.toFixed(2)} ms at best, ${median.toFixed(2)} ms median (limit ${LIMIT_IMPORT_MS} ms; ${first.loaded} files run)`);
  for (const problem of problems) process.stdout.write(`FAILED: ${problem}\n`);
  if (problems.length === 0) {
    process.stdout.write(
      asked.length === 0
        ? "The JavaScript's own share and the startup check passed. The package's size in an app was not checked here.\n"
        : `Size and startup check passed (${asked.join(' and ')}).\n`
    );
  }
}

// The sizes as they were measured, in the changelog's own line: never written by hand
if (args.includes('--write-changelog')) {
  const kb = (bytes) => (bytes / KB).toFixed(1);
  if (problems.length > 0 || sizes.android === null || sizes.ios === null) {
    process.stdout.write('FAILED: the changelog is written only from a check of both platforms that passed.\n');
    process.exit(1);
  }
  const file = path.join(ROOT, 'CHANGELOG.md');
  const lines = fs.readFileSync(file, 'utf8').split('\n');
  const at = lines.findIndex((text) => text.startsWith('- Size in an app'));
  if (at === -1) {
    process.stdout.write('FAILED: CHANGELOG.md has no line that begins "- Size in an app".\n');
    process.exit(1);
  }
  let end = at + 1;
  while (end < lines.length && lines[end].startsWith('  ')) end++;
  lines.splice(
    at,
    end - at,
    '- Size in an app (this package\'s own JavaScript and native glue; the native add-ons are measured by themselves):',
    `  Android arm64 ${kb(inApp + sizes.android)} KB, iOS arm64 ${kb(inApp + sizes.ios)} KB; limit ${LIMIT_TOTAL / KB} KB. Of that the JavaScript is ${kb(inApp)} KB` +
      (hermes === null ? ' minified.' : ' as Hermes bytecode'),
    ...(hermes === null ? [] : [`  (${kb(js)} KB minified).`])
  );
  fs.writeFileSync(file, lines.join('\n'));
  process.stdout.write('CHANGELOG.md: the sizes were written.\n');
}
process.exit(problems.length === 0 ? 0 : 1);
