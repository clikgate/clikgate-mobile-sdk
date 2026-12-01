#!/usr/bin/env node
// Size and startup check of @clikgate/react-native-engage.
//
// The add-on's own size (its JavaScript plus the native glue; the native Clikgate Engage add-ons it
// is built on have budgets of their own) may be at most 150 KB in an app. This script measures:
//
//   - the JavaScript as an app's release bundle gets it: every source file compiled and minified;
//   - the native glue, when the release build's files are given:
//       --android-classes <file>   the glue's classes after the app's shrinker (a .dex or .jar)
//       --ios-objects <file>       the glue's compiled code for arm64 (a .a or .o)
//     Without them the glue is not measured here, and the script says so (it never counts
//     an unmeasured part as fitting);
//   - startup: how long importing the package takes (nothing may run at import), in a plain
//     JavaScript engine with a stand-in for react-native.
//
// It fails when the JavaScript passes its own share (40 KB), when the measured total passes
// 150 KB, or when importing the package takes more than 5 ms.
//
// Usage: node scripts/check_size.mjs [--android-classes FILE] [--ios-objects FILE] [--json]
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

const runs = Array.from({ length: 25 }, () => importOnce(modules));
const times = runs.map((r) => r.ms).sort((a, b) => a - b);
const best = times[0];
const median = times[Math.floor(times.length / 2)];
const first = runs[0];

const parts = { android: option('--android-classes'), ios: option('--ios-objects') };
const sizes = Object.fromEntries(
  Object.entries(parts).map(([name, file]) => [name, file ? fs.statSync(file).size : null])
);

const problems = [];
if (js > LIMIT_JS) problems.push(`the JavaScript is ${(js / KB).toFixed(1)} KB: more than its share of ${LIMIT_JS / KB} KB`);
for (const [name, size] of Object.entries(sizes)) {
  if (size !== null && js + size > LIMIT_TOTAL) {
    problems.push(`${name}: JavaScript + native glue is ${((js + size) / KB).toFixed(1)} KB: more than ${LIMIT_TOTAL / KB} KB`);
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
  for (const [name, size] of Object.entries(sizes)) {
    line(
      `Native glue, ${name}`,
      size === null
        ? 'not measured here (give the release build\'s file)'
        : `${(size / KB).toFixed(1)} KB; with the JavaScript ${((js + size) / KB).toFixed(1)} KB of ${LIMIT_TOTAL / KB}`
    );
  }
  line('Importing the package', `${best.toFixed(2)} ms at best, ${median.toFixed(2)} ms median (limit ${LIMIT_IMPORT_MS} ms; ${first.loaded} files run)`);
  for (const problem of problems) process.stdout.write(`FAILED: ${problem}\n`);
  if (problems.length === 0) process.stdout.write('Size and startup check passed.\n');
}
process.exit(problems.length === 0 ? 0 : 1);
