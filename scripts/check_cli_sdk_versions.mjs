#!/usr/bin/env node
// The setup command (cli/) writes the SDK coordinates and versions from cli/src/constants.ts into
// app projects, and doctor uses the same versions as minimums. This check fails when they drift
// from the SDKs in this repository:
//
//   cli SDK.android   GROUP / POM_ARTIFACT_ID / VERSION_NAME     android/gradle.properties
//   cli SDK.ios       s.name / s.version                         ios/Clikgate.podspec
//                     podConstraint: exactly 2.1.7, the last Clikgate pod on CocoaPods, which takes no new versions
//                     (and ios/ClikgateNotificationService.podspec s.version equals it: same release zip)
//   cli SDK.flutter   name / version (constraint ^x.y.z)         flutter/pubspec.yaml
//   cli SDK.reactNative name / version (constraint ^x.y.z)       react-native/package.json
//   cli CLI_VERSION                                              cli/package.json version
//   cli CLI_VERSION   setupVersion   flutter/lib/src/setup_runner/setup_binaries.g.dart (dart run clikgate_flutter)
//   setupBinarySha256 / setupArchiveSha256 in that file   the binaries and .gz files in cli/dist/bin, when present
//                                    (scripts/build_setup_binaries.sh builds them and writes the file)
//   cli ENGAGE.*      the Clikgate Engage add-on (in-app messages), the same fields as SDK, against the Engage
//                     package's own manifest, found among the tracked files by its package name (a pubspec.yaml
//                     named clikgate_engage, a package.json named @clikgate/react-native-engage, a podspec named
//                     ClikgateEngage, a gradle.properties with POM_ARTIFACT_ID=clikgate-engage). ENGAGE.ios has no
//                     pod fields (CocoaPods has no pod of it): its product and module are those of ios/Package.swift. Until a package
//                     is in this repository it is reported as not checked, never as matching.
//   cli ENGAGE.*      the optional Question and Reveal blocks add-ons, which are always the version of their Engage
//                     and need exactly it: pod ClikgateEngageBlocks s.version = ENGAGE.ios.version;
//                     @clikgate/react-native-engage-blocks version and its @clikgate/react-native-engage peer =
//                     ENGAGE.reactNative.minimum, its pod's ClikgateEngageBlocks dependency = ENGAGE.ios.version and
//                     its android/build.gradle default add-on version = ENGAGE.android.version. (Android's
//                     clikgate-engage-blocks takes ENGAGE_VERSION_NAME from clikgate-messages, so it can't drift.)
//   cli ENGAGE.*      the guidance and rich push add-ons of Engage, always the version of their Engage: the
//                     clikgate_engage_guidance pubspec version and its clikgate_engage dependency = ENGAGE.flutter.minimum;
//                     @clikgate/react-native-engage-guidance and @clikgate/react-native-rich-push: version, Engage peer
//                     and pod dependency = ENGAGE.reactNative.minimum, android/build.gradle default = ENGAGE.android.version
//   bundled iOS SDK   the native iOS sources the Flutter and React Native pods carry (ios/BundledSDK/VERSION, written
//                     by scripts/bundle_ios_sdk.py): Clikgate = SDK.ios.version in flutter/ and react-native/,
//                     ClikgateEngage = ENGAGE.ios.version in react-native-engage/, ClikgateEngageBlocks =
//                     ENGAGE.ios.version in react-native-engage-blocks/, whose pod needs exactly
//                     @clikgate/react-native-engage's pod at ENGAGE.reactNative.minimum.
//   flutter/ios/clikgate_flutter/Package.swift   the Clikgate Swift package it needs from = SDK.ios.version (the plugin
//                     calls the native SDK of its own release; an older one may lack a product or a call)
//
// Usage: node scripts/check_cli_sdk_versions.mjs   (Node 18+, no dependencies)
// When an SDK version changes, update cli/src/constants.ts (and the CLI's snapshots, docs and
// CHANGELOG) in the same change. The AI guides in clikgate_sdks check their versions.json against
// the same constants.
import { execFileSync } from 'node:child_process';
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

// CocoaPods' public pod repository is read-only: this is the newest Clikgate pod an app can install, for good
const LAST_POD = '2.1.7';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const read = (rel) => fs.readFileSync(path.join(root, rel), 'utf8');
const errors = [];
const expect = (what, cli, sdk, where) => {
  if (cli !== sdk) errors.push(`${what}: cli/src/constants.ts has ${JSON.stringify(cli)}, ${where} has ${JSON.stringify(sdk)}`);
};
const match = (src, re, where) => {
  const m = re.exec(src);
  if (!m) throw new Error(`couldn't read ${re} from ${where}`);
  return m[1];
};

// cli/src/constants.ts: `export const SDK = { name: { key: 'value', ... }, ... } as const;`
const constants = read('cli/src/constants.ts');
const block = match(constants, /export const SDK = \{([\s\S]*?)\n\} as const;/, 'cli/src/constants.ts');
const sdk = {};
for (const line of block.split('\n')) {
  const m = /^\s*(\w+): \{(.*)\},?\s*$/.exec(line);
  if (!m) continue;
  sdk[m[1]] = Object.fromEntries([...m[2].matchAll(/(\w+): '([^']*)'/g)].map((x) => [x[1], x[2]]));
}
for (const k of ['android', 'ios', 'flutter', 'reactNative']) {
  if (!sdk[k]) errors.push(`cli/src/constants.ts: SDK.${k} not found (has the format changed? update this script)`);
}
const cliVersion = match(constants, /export const CLI_VERSION = '([^']+)'/, 'cli/src/constants.ts');
// cli/src/constants.ts: `export const ENGAGE = { ... } as const;`, the same format as SDK
const engageBlock = match(constants, /export const ENGAGE = \{([\s\S]*?)\n\} as const;/, 'cli/src/constants.ts');
const engage = {};
for (const line of engageBlock.split('\n')) {
  const m = /^\s*(\w+): \{(.*)\},?\s*$/.exec(line);
  if (!m) continue;
  engage[m[1]] = Object.fromEntries([...m[2].matchAll(/(\w+): '([^']*)'/g)].map((x) => [x[1], x[2]]));
}
for (const k of ['android', 'ios', 'flutter', 'reactNative']) {
  if (!engage[k]) errors.push(`cli/src/constants.ts: ENGAGE.${k} not found (has the format changed? update this script)`);
}

if (sdk.android) {
  const where = 'android/gradle.properties';
  const props = read(where);
  const prop = (k) => match(props, new RegExp(`^${k}=(.+)$`, 'm'), where).trim();
  expect('Android group', sdk.android.group, prop('GROUP'), `${where} GROUP`);
  expect('Android artifact', sdk.android.artifact, prop('POM_ARTIFACT_ID'), `${where} POM_ARTIFACT_ID`);
  expect('Android version', sdk.android.version, prop('VERSION_NAME'), `${where} VERSION_NAME`);
}
if (sdk.ios) {
  const where = 'ios/Clikgate.podspec';
  const spec = read(where);
  const name = match(spec, /^\s*s\.name\s*=\s*'([^']+)'/m, where);
  const version = match(spec, /^\s*s\.version\s*=\s*'([^']+)'/m, where);
  expect('iOS pod', sdk.ios.pod, name, `${where} s.name`);
  expect('iOS version', sdk.ios.version, version, `${where} s.version`);
  expect('iOS pod constraint', sdk.ios.podConstraint, LAST_POD, 'CocoaPods (its last Clikgate pod)');
  // The notification service helper ships in the Clikgate pod's release zip, so it always has its version
  const nse = 'ios/ClikgateNotificationService.podspec';
  if (fs.existsSync(path.join(root, nse))) {
    const nseVersion = match(read(nse), /^\s*s\.version\s*=\s*'([^']+)'/m, nse);
    if (nseVersion !== version) errors.push(`${nse} s.version is ${nseVersion}, ${where} s.version is ${version}: keep them equal`);
  }
}
if (sdk.flutter) {
  const where = 'flutter/pubspec.yaml';
  const pubspec = read(where);
  const name = match(pubspec, /^name:\s*(\S+)/m, where);
  const version = match(pubspec, /^version:\s*(\S+)/m, where);
  expect('Flutter package', sdk.flutter.package, name, `${where} name`);
  expect('Flutter minimum', sdk.flutter.minimum, version, `${where} version`);
  expect('Flutter constraint', sdk.flutter.constraint, `^${version}`, `${where} version (as ^x.y.z)`);
}
if (sdk.reactNative) {
  const where = 'react-native/package.json';
  const pkg = JSON.parse(read(where));
  expect('React Native package', sdk.reactNative.package, pkg.name, `${where} name`);
  expect('React Native minimum', sdk.reactNative.minimum, pkg.version, `${where} version`);
  expect('React Native constraint', sdk.reactNative.constraint, `^${pkg.version}`, `${where} version (as ^x.y.z)`);
}
// The Engage packages: located by name, wherever they live in the repository
let tracked = [];
try {
  tracked = execFileSync('git', ['ls-files'], { cwd: root, encoding: 'utf8' }).split('\n').filter((f) => f && !f.includes('node_modules/') && !f.startsWith('cli/test/fixtures/'));
} catch {
  errors.push('git ls-files failed: run this from a git checkout');
}
const find = (name, test) => tracked.filter((f) => path.basename(f) === name || (name.startsWith('*') && f.endsWith(name.slice(1)))).find((f) => test(read(f)));
const engageChecked = [];
const engageMissing = [];
if (engage.flutter) {
  const where = find('pubspec.yaml', (t) => new RegExp(`^name:\\s*${engage.flutter.package}\\s*$`, 'm').test(t));
  if (!where) engageMissing.push(engage.flutter.package);
  else {
    const version = match(read(where), /^version:\s*(\S+)/m, where);
    expect('Engage Flutter minimum', engage.flutter.minimum, version, `${where} version`);
    expect('Engage Flutter constraint', engage.flutter.constraint, `^${version}`, `${where} version (as ^x.y.z)`);
    engageChecked.push(`${engage.flutter.package} ${version}`);
  }
}
if (engage.reactNative) {
  const where = find('package.json', (t) => {
    try {
      return JSON.parse(t).name === engage.reactNative.package;
    } catch {
      return false;
    }
  });
  if (!where) engageMissing.push(engage.reactNative.package);
  else {
    const version = JSON.parse(read(where)).version;
    expect('Engage React Native minimum', engage.reactNative.minimum, version, `${where} version`);
    expect('Engage React Native constraint', engage.reactNative.constraint, `^${version}`, `${where} version (as ^x.y.z)`);
    engageChecked.push(`${engage.reactNative.package} ${version}`);
  }
}
if (engage.ios) {
  const where = find('*.podspec', (t) => new RegExp(`^\\s*s\\.name\\s*=\\s*'${engage.ios.product}'`, 'm').test(t));
  if (!where) engageMissing.push(engage.ios.product);
  else {
    const version = match(read(where), /^\s*s\.version\s*=\s*'([^']+)'/m, where);
    expect('Engage iOS version', engage.ios.version, version, `${where} s.version`);
    for (const k of ['pod', 'podConstraint']) {
      if (engage.ios[k] !== undefined) errors.push(`cli/src/constants.ts: ENGAGE.ios.${k} is set, but CocoaPods has no pod of ${engage.ios.product}: it installs with Swift Package Manager only`);
    }
    const spm = 'ios/Package.swift';
    expect('Engage iOS module', engage.ios.module, match(read(spm), new RegExp(`\\.library\\(name: "${engage.ios.product}", targets: \\["([^"]+)"\\]\\)`), spm), `${spm} library ${engage.ios.product}`);
    engageChecked.push(`${engage.ios.product} ${version}`);
  }
}
if (engage.android) {
  const where = find('gradle.properties', (t) => new RegExp(`^POM_ARTIFACT_ID=${engage.android.artifact}\\s*$`, 'm').test(t));
  if (!where) engageMissing.push(`${engage.android.group}:${engage.android.artifact}`);
  else {
    const props = read(where);
    const rootProps = read('android/gradle.properties');
    const prop = (k) => (new RegExp(`^${k}=(.+)$`, 'm').exec(props) ?? new RegExp(`^${k}=(.+)$`, 'm').exec(rootProps))?.[1]?.trim();
    expect('Engage Android group', engage.android.group, prop('GROUP'), `${where} GROUP (or android/gradle.properties)`);
    expect('Engage Android version', engage.android.version, prop('ENGAGE_VERSION_NAME'), `${where} ENGAGE_VERSION_NAME`);
    engageChecked.push(`${engage.android.artifact} ${prop('ENGAGE_VERSION_NAME')}`);
  }
}
// The Question and Reveal blocks add-ons: the version of their Engage, and exactly that one
const blocksChecked = [];
if (engage.ios) {
  const where = find('*.podspec', (t) => /^\s*s\.name\s*=\s*'ClikgateEngageBlocks'/m.test(t));
  if (where) {
    expect('Engage blocks iOS version', engage.ios.version, match(read(where), /^\s*s\.version\s*=\s*'([^']+)'/m, where), `${where} s.version`);
    blocksChecked.push(where);
  }
}
if (engage.reactNative) {
  const where = find('package.json', (t) => {
    try {
      return JSON.parse(t).name === '@clikgate/react-native-engage-blocks';
    } catch {
      return false;
    }
  });
  if (where) {
    const pkg = JSON.parse(read(where));
    expect('Engage blocks React Native version', engage.reactNative.minimum, pkg.version, `${where} version`);
    expect('Engage blocks React Native peer', engage.reactNative.minimum, pkg.peerDependencies?.[engage.reactNative.package], `${where} peerDependencies["${engage.reactNative.package}"]`);
    const dir = path.dirname(where);
    const spec = tracked.find((f) => path.dirname(f) === dir && f.endsWith('.podspec'));
    if (spec && engage.ios) {
      expect('Engage blocks React Native pod dependency', engage.reactNative.minimum, match(read(spec), /dependency\s+"clikgate-react-native-engage",\s*"([^"]+)"/, spec), `${spec} clikgate-react-native-engage dependency`);
    }
    const gradle = `${dir}/android/build.gradle`;
    if (tracked.includes(gradle) && engage.android) {
      expect('Engage blocks React Native Android add-on', engage.android.version, match(read(gradle), /clikgate\.engageVersion"\)\s*\?:\s*"([^"]+)"/, gradle), `${gradle} default clikgate.engageVersion`);
    }
    blocksChecked.push(where);
  }
}
// The guidance and rich push add-ons of Engage on Flutter and React Native: the version of their Engage, and exactly
// that one (the Flutter rich push plugin needs only the Clikgate SDK and has its own version)
const addonsChecked = [];
const engageAddon = (name, what) => {
  const where = find('package.json', (t) => {
    try {
      return JSON.parse(t).name === name;
    } catch {
      return false;
    }
  });
  if (!where || !engage.reactNative) return;
  const pkg = JSON.parse(read(where));
  expect(`${what} React Native version`, engage.reactNative.minimum, pkg.version, `${where} version`);
  expect(`${what} React Native peer`, engage.reactNative.minimum, pkg.peerDependencies?.[engage.reactNative.package], `${where} peerDependencies["${engage.reactNative.package}"]`);
  const dir = path.dirname(where);
  const spec = tracked.find((f) => path.dirname(f) === dir && f.endsWith('.podspec'));
  if (spec) {
    expect(`${what} React Native pod dependency`, engage.reactNative.minimum, match(read(spec), /dependency\s+"clikgate-react-native-engage",\s*"([^"]+)"/, spec), `${spec} clikgate-react-native-engage dependency`);
  }
  const gradle = `${dir}/android/build.gradle`;
  if (tracked.includes(gradle) && engage.android) {
    expect(`${what} React Native Android add-on`, engage.android.version, match(read(gradle), /clikgate\.engageVersion"\)\s*\?:\s*"([^"]+)"/, gradle), `${gradle} default clikgate.engageVersion`);
  }
  addonsChecked.push(where);
};
engageAddon('@clikgate/react-native-engage-guidance', 'Engage guidance');
engageAddon('@clikgate/react-native-rich-push', 'Rich push');
if (engage.flutter) {
  const where = find('pubspec.yaml', (t) => /^name: clikgate_engage_guidance$/m.test(t));
  if (where) {
    const spec = read(where);
    expect('Engage guidance Flutter version', engage.flutter.minimum, match(spec, /^version: (\S+)$/m, where), `${where} version`);
    expect('Engage guidance Flutter dependency', engage.flutter.minimum, match(spec, /^\s+clikgate_engage: (\S+)$/m, where), `${where} clikgate_engage`);
    addonsChecked.push(where);
  }
}
// The native iOS SDK bundled in the Flutter and React Native pods: the version each was copied from
const bundled = (dir, pod, version) => {
  const where = `${dir}/ios/BundledSDK/VERSION`;
  if (!tracked.includes(where) && !fs.existsSync(path.join(root, where))) {
    errors.push(`${where} is missing: run scripts/bundle_ios_sdk.py`);
    return;
  }
  expect(`Bundled ${pod} in ${dir}`, version, match(read(where), new RegExp(`^${pod} (\\S+)$`, 'm'), where), `${where} (run scripts/bundle_ios_sdk.py)`);
};
if (sdk.ios) {
  bundled('flutter', 'Clikgate', sdk.ios.version);
  const flutterSpm = 'flutter/ios/clikgate_flutter/Package.swift';
  expect('Clikgate Swift package of the Flutter plugin', sdk.ios.version, match(read(flutterSpm), /clikgate-ios-sdk\.git", from: "([^"]+)"/, flutterSpm), `${flutterSpm} from`);
  bundled('react-native', 'Clikgate', sdk.ios.version);
}
if (engage.ios) {
  bundled('react-native-engage', 'ClikgateEngage', engage.ios.version);
  bundled('react-native-engage-blocks', 'ClikgateEngageBlocks', engage.ios.version);
}
expect('CLI version', cliVersion, JSON.parse(read('cli/package.json')).version, 'cli/package.json version');

// `dart run clikgate_flutter` downloads the setup command binaries by version and checks them against the
// hashes the pub package carries.
const genRel = 'flutter/lib/src/setup_runner/setup_binaries.g.dart';
const gen = read(genRel);
const setupVersion = match(gen, /const String setupVersion = '([^']+)';/, genRel);
expect('Flutter setup command version', cliVersion, setupVersion, `${genRel} setupVersion (run scripts/build_setup_binaries.sh)`);
// Each map: `const Map<String, String> <name> = { 'platform': 'sha256', ... };`
const hashMap = (name) => {
  const body = match(gen, new RegExp(`const Map<String, String> ${name} = \\{([\\s\\S]*?)\\};`), genRel);
  return Object.fromEntries([...body.matchAll(/'([\w-]+)': '([0-9a-f]{64})'/g)].map((m) => [m[1], m[2]]));
};
const platforms = ['darwin-arm64', 'darwin-x64', 'linux-x64', 'linux-arm64', 'windows-x64'];
const binDir = path.join(root, 'cli/dist/bin');
let files = 0;
let entries = 0;
for (const [name, suffix] of [['setupBinarySha256', ''], ['setupArchiveSha256', '.gz']]) {
  const hashes = hashMap(name);
  entries += Object.keys(hashes).length;
  const missing = platforms.filter((p) => !hashes[p]);
  if (missing.length) errors.push(`${genRel} ${name}: no sha256 for ${missing.join(', ')} (run scripts/build_setup_binaries.sh without --only)`);
  for (const [platform, hash] of Object.entries(hashes)) {
    const asset = `clikgate-setup-${setupVersion}-${platform}${platform.startsWith('windows-') ? '.exe' : ''}${suffix}`;
    const file = path.join(binDir, asset);
    if (!fs.existsSync(file)) continue;
    files++;
    const actual = crypto.createHash('sha256').update(fs.readFileSync(file)).digest('hex');
    if (actual !== hash) errors.push(`${genRel} ${name}: sha256 for ${platform} is ${hash}, cli/dist/bin/${asset} is ${actual} (run scripts/build_setup_binaries.sh)`);
  }
}

if (errors.length) {
  console.error('The setup command and the SDKs have drifted apart:');
  for (const e of errors) console.error(`  - ${e}`);
  console.error('Update cli/src/constants.ts (then `cd cli && npm run test:update` and review the snapshots), or fix the SDK version.');
  process.exit(1);
}
console.log(
  `cli/src/constants.ts matches the SDKs: android ${sdk.android.version}, ios ${sdk.ios.version}, flutter ${sdk.flutter.minimum}, react-native ${sdk.reactNative.minimum} (cli ${cliVersion}).` +
    ` Flutter setup command ${setupVersion}: ${entries} checksums (binaries and .gz), ${files ? `${files} match cli/dist/bin` : 'binaries not built here (not checked)'}.` +
    ` Engage: ${engageChecked.length ? `${engageChecked.join(', ')} match` : 'none in this repository'}${engageMissing.length ? `; not in this repository yet, not checked: ${engageMissing.join(', ')}` : ''}.` +
    ` Blocks add-ons: ${blocksChecked.length ? `${blocksChecked.join(', ')} match their Engage` : 'none in this repository'}.` +
    ` Guidance and rich push add-ons: ${addonsChecked.length ? `${addonsChecked.join(', ')} match their Engage` : 'none in this repository'}.`,
);
