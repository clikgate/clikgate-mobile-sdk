/**
 * The versions this package names, in every file that names one, say the same thing.
 */
import { readFileSync } from 'fs';
import { join } from 'path';

import { sdkProblem } from '../internal/compat';
import { CLIKGATE_SDK_BELOW, CLIKGATE_SDK_MIN, VERSION } from '../version';

const ROOT = join(__dirname, '..', '..');
const pkg = JSON.parse(readFileSync(join(ROOT, 'package.json'), 'utf8'));

it('VERSION matches package.json', () => {
  expect(VERSION).toBe(pkg.version);
});

it('the peer dependency on the Clikgate SDK is the range the run-time check enforces', () => {
  expect(pkg.peerDependencies['@clikgate/react-native']).toBe(
    `>=${CLIKGATE_SDK_MIN} <${CLIKGATE_SDK_BELOW}`
  );
  expect(pkg.dependencies ?? {}).toEqual({});
});

it('the Clikgate SDK in this repository is one this release works with, and says its version', () => {
  const sdk = JSON.parse(
    readFileSync(join(ROOT, '..', 'react-native', 'package.json'), 'utf8')
  );
  expect(sdk.name).toBe('@clikgate/react-native');
  expect(sdkProblem(sdk.version)).toBeNull();
  const index = readFileSync(
    join(ROOT, '..', 'react-native', 'src', 'index.ts'),
    'utf8'
  );
  expect(index).toMatch(/export \{ VERSION \} from '.\/version';/);
  const version = readFileSync(
    join(ROOT, '..', 'react-native', 'src', 'version.ts'),
    'utf8'
  );
  expect(version).toContain(`export const VERSION = '${sdk.version}';`);
});

it('the package has no dependency of its own', () => {
  expect(Object.keys(pkg.dependencies ?? {})).toEqual([]);
  expect(Object.keys(pkg.peerDependencies).sort()).toEqual([
    '@clikgate/react-native',
    'expo',
    'react',
    'react-native',
  ]);
});

describe('the changelog', () => {
  const changelog = readFileSync(join(ROOT, 'CHANGELOG.md'), 'utf8');
  const lines = changelog.split('\n');

  it('begins with the entry of this version', () => {
    const first = lines.find((line) => line.startsWith('## '));
    expect(first).toMatch(
      new RegExp(`^## ${VERSION.replace(/\./g, '\\.')}( \\(unreleased\\))?$`)
    );
  });

  it('gives the package’s size in an app in the one line the size check writes, inside the limit', () => {
    // scripts/check_size.mjs --write-changelog finds the line by how it begins, and writes the
    // sizes as it measured them: the line is never written by hand, and never in another form
    const at = lines.findIndex((line) => line.startsWith('- Size in an app'));
    expect(at).toBeGreaterThan(0);
    expect(
      lines.filter((line) => line.startsWith('- Size in an app'))
    ).toHaveLength(1);
    expect(lines[at]).toBe(
      "- Size in an app (this package's own JavaScript and native glue; the native add-ons are measured by themselves):"
    );
    const sizes =
      /^ {2}Android arm64 (\d+\.\d) KB, iOS arm64 (\d+\.\d) KB; limit 150 KB\. Of that the JavaScript is (\d+\.\d) KB( as Hermes bytecode| minified\.)$/.exec(
        lines[at + 1]!
      );
    expect(sizes).not.toBeNull();
    const [android, ios, javascript] = sizes!.slice(1, 4).map(Number);
    expect(android).toBeLessThanOrEqual(150);
    expect(ios).toBeLessThanOrEqual(150);
    // The JavaScript is in both, so neither can be smaller than it
    expect(javascript).toBeLessThan(Math.min(android!, ios!));
    if (sizes![4] === ' as Hermes bytecode') {
      expect(lines[at + 2]).toMatch(/^ {2}\(\d+\.\d KB minified\)\.$/);
    }
    // The script that writes it looks for the same beginning
    const script = readFileSync(
      join(ROOT, 'scripts', 'check_size.mjs'),
      'utf8'
    );
    expect(script).toContain("text.startsWith('- Size in an app')");
  });
});

it('installs wherever the oldest React Native it works with does', () => {
  // React Native 0.76 runs on Node 18: a higher floor here would make a package manager that
  // enforces it refuse the install there
  expect(pkg.peerDependencies['react-native']).toBe('>=0.76.0');
  expect(pkg.engines).toEqual({ node: '>= 18' });
  const lock = JSON.parse(
    readFileSync(join(ROOT, 'package-lock.json'), 'utf8')
  );
  expect(lock.packages[''].engines).toEqual(pkg.engines);
});
