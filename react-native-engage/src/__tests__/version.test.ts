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
