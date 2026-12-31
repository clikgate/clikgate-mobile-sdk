#!/usr/bin/env node
// Size and startup check of @clikgate/react-native-engage-guidance.
//
// The package's own size in an app (its JavaScript plus its native glue; the native guidance add-ons it brings have
// limits of their own: Android 70 KB, iOS 110 KB) may be at most 8 KB. This script measures:
//
//   - the JavaScript as an app's release build has it: every source file compiled and minified;
//   - the native glue, when its measured parts are given, each as a file or as a number of bytes:
//       --android-classes <file|bytes>  the glue's classes after the app's shrinker (a .dex)
//       --android-native <file|bytes>   what the glue's generated C++ adds to the app's own native library for
//                                       one ABI
//       --ios-native <file|bytes>       the glue and its generated code in the app's binary for arm64
//     measured the way @clikgate/react-native-engage measures its own glue (its scripts/measure_glue_*.py), from
//     an example build with this package and one without it. A platform is measured when all of its parts are
//     given;
//   - startup: importing the package runs nothing native and takes at most 2 ms, in a plain JavaScript engine with
//     stand-ins for react and react-native.
//
// It fails when the minified JavaScript passes its own share (2 KB), when a platform's total passes 8 KB, when
// importing takes too long or touches React or React Native, and when a platform it was asked to check wasn't measured: an
// unmeasured part is never counted as fitting.
//
//   (nothing)            both platforms: every part of both must be given;
//   --platform android   Android only; or ios;
//   --javascript-only    the JavaScript's own share and the startup check only. It says that the package's size in
//                        an app was not checked.
//
// Usage: node scripts/check_size.mjs [--android-classes N --android-native N] [--ios-native N]
//          [--platform android|ios | --javascript-only] [--json]
import { transformSync } from '@babel/core';
import fs from 'node:fs';
import { createRequire } from 'node:module';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import zlib from 'node:zlib';
import { minify } from 'terser';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const SRC = path.join(ROOT, 'src');
const KB = 1024;
const LIMIT_TOTAL = 8 * KB;
const LIMIT_JS = 2 * KB;
const LIMIT_IMPORT_MS = 2;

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

/** Imports the package in a fresh JavaScript context with a stand-in for react-native that records every use. */
function importOnce(modules) {
  const loaded = new Map();
  const touched = [];
  const reactNative = new Proxy(
    {},
    {
      get(_, name) {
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
      if (name === 'react-native' || name === 'react') return reactNative;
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
  const ms = Number(process.hrtime.bigint() - started) / 1e6;
  return { ms, api, touched, loaded: loaded.size };
}

const modules = await compile();
const js = [...modules.values()].reduce((sum, code) => sum + Buffer.byteLength(code), 0);
const gzip = zlib.gzipSync([...modules.values()].join('\n')).length;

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
const only = option('--platform');
if (only !== null && !(only in parts)) problems.push(`--platform: ${only} is not android or ios`);
const javascriptOnly = args.includes('--javascript-only');
const asked = javascriptOnly ? [] : Object.keys(parts).filter((name) => only === null || only === name);
const sizes = {};
for (const [name, values] of Object.entries(parts)) {
  const got = Object.values(values).filter((value) => value !== null);
  sizes[name] = got.length === Object.keys(values).length ? got.reduce((sum, value) => sum + value, 0) : null;
  if (sizes[name] === null && (got.length > 0 || asked.includes(name))) {
    problems.push(`${name}: not measured (give ${Object.keys(values).join(' and ')})`);
  }
}

if (js > LIMIT_JS) problems.push(`the JavaScript is ${js} bytes: more than its share of ${LIMIT_JS} bytes`);
for (const [name, size] of Object.entries(sizes)) {
  if (size !== null && js + size > LIMIT_TOTAL) {
    problems.push(`${name}: JavaScript + native glue is ${js + size} bytes: more than ${LIMIT_TOTAL} bytes`);
  }
}
if (best > LIMIT_IMPORT_MS) problems.push(`importing the package takes ${best.toFixed(2)} ms: more than ${LIMIT_IMPORT_MS} ms`);
for (const name of ['installGuidance', 'ClikgateAnchor']) {
  if (typeof first.api[name] !== 'function') problems.push(`the package does not export ${name}`);
}
// Importing may not touch React or React Native at all: they are looked up where first used
const touched = [...new Set(runs.flatMap((r) => r.touched))];
if (touched.length > 0) problems.push(`importing the package touches react or react-native: ${touched.join(', ')}`);
if (first.loaded !== 1) problems.push(`importing the package runs ${first.loaded} files: only its index may run`);

const report = {
  javascript_bytes: js,
  javascript_gzip_bytes: gzip,
  javascript_files: modules.size,
  android_glue_bytes: sizes.android,
  ios_glue_bytes: sizes.ios,
  import_ms_best: Number(best.toFixed(3)),
  import_ms_median: Number(median.toFixed(3)),
  problems,
};

if (args.includes('--json')) {
  process.stdout.write(JSON.stringify(report, null, 2) + '\n');
} else {
  const line = (label, value) => process.stdout.write(`${label.padEnd(44)} ${value}\n`);
  line('JavaScript, compiled and minified', `${js} bytes of ${LIMIT_JS} (${gzip} gzipped, ${modules.size} files)`);
  for (const [name, size] of Object.entries(sizes)) {
    line(
      `Native glue, ${name}`,
      size === null
        ? 'not measured here (give its measured parts)'
        : `${size} bytes; with the JavaScript ${js + size} bytes of ${LIMIT_TOTAL}`
    );
  }
  line('Importing the package', `${best.toFixed(3)} ms at best, ${median.toFixed(3)} ms median (limit ${LIMIT_IMPORT_MS} ms)`);
  for (const problem of problems) process.stdout.write(`FAILED: ${problem}\n`);
  if (problems.length === 0) {
    process.stdout.write(
      asked.length === 0
        ? "The JavaScript's own share and the startup check passed. The package's size in an app was not checked here.\n"
        : `Size and startup check passed (${asked.join(' and ')}).\n`
    );
  }
}
process.exit(problems.length === 0 ? 0 : 1);
