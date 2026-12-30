// The version in the code, the package, the pod and the native glue are always the same.
import fs from 'node:fs';
import path from 'node:path';

import { VERSION } from '../index';

const root = path.resolve(__dirname, '..', '..');
const read = (file: string) => fs.readFileSync(path.join(root, file), 'utf8');
const pkg = JSON.parse(read('package.json'));

test('VERSION is the package version', () => {
  expect(VERSION).toBe(pkg.version);
});

test('the native rich push add-ons are the version of this package', () => {
  const gradle = read('android/build.gradle');
  expect(/clikgate\.richPushVersion"\) \?: "([^"]+)"/.exec(gradle)?.[1]).toBe(
    pkg.version
  );
  expect(gradle).toContain(
    'com.clikgate:clikgate-rich-push:${clikgateRichPushVersion}'
  );
  const pod = read('clikgate-react-native-rich-push.podspec');
  expect(pod).toContain('package["version"]');
});

test('the peer range takes the Clikgate SDK for React Native next to it', () => {
  const core = JSON.parse(read('../react-native/package.json'));
  const [low] = /^>=([\d.]+)/.exec(pkg.peerDependencies['@clikgate/react-native'])!.slice(1);
  const num = (v: string) => v.split('.').map(Number);
  const [a, b, c] = num(core.version);
  const [x, y, z] = num(low!);
  expect(a! * 1e6 + b! * 1e3 + c!).toBeGreaterThanOrEqual(x! * 1e6 + y! * 1e3 + z!);
});
