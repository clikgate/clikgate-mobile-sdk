// The version in the code, the package and the native glue are always the same: the add-on is released with
// Clikgate Engage for React Native, in the same version, and needs exactly that version.
import fs from 'node:fs';
import path from 'node:path';

import { VERSION } from '../index';

const root = path.resolve(__dirname, '..', '..');
const read = (file: string) => fs.readFileSync(path.join(root, file), 'utf8');
const pkg = JSON.parse(read('package.json'));
const engagePkg = JSON.parse(read('../react-native-engage/package.json'));

test('VERSION is the package version', () => {
  expect(VERSION).toBe(pkg.version);
});

test('the add-on has the version of Clikgate Engage for React Native and needs exactly that version', () => {
  expect(pkg.version).toBe(engagePkg.version);
  expect(pkg.peerDependencies['@clikgate/react-native-engage']).toBe(
    engagePkg.version
  );
});

test('the native guidance add-on is the version of the native Clikgate Engage that Clikgate Engage for React Native uses', () => {
  const engageGradle = read('../react-native-engage/android/build.gradle');
  const engageAndroid = /clikgate\.engageVersion"\) \?: "([^"]+)"/.exec(
    engageGradle
  )?.[1];
  const guidanceGradle = read('android/build.gradle');
  expect(
    /clikgate\.engageVersion"\) \?: "([^"]+)"/.exec(guidanceGradle)?.[1]
  ).toBe(engageAndroid);
  expect(guidanceGradle).toContain(
    'com.clikgate:clikgate-engage-guidance:${clikgateEngageVersion}'
  );

  // CocoaPods: the guidance add-on is bundled in this package's pod (scripts/bundle_ios_sdk.py writes ios/BundledSDK;
  // its --check compares the copy with ios/Sources), on the Clikgate Engage of @clikgate/react-native-engage's pod.
  expect(read('ios/BundledSDK/VERSION')).toMatch(
    /^ClikgateGuidance \d+\.\d+\.\d+\n/
  );
  const guidancePod = read('clikgate-react-native-engage-guidance.podspec');
  expect(
    /dependency "clikgate-react-native-engage", "([\d.]+)"/.exec(
      guidancePod
    )?.[1]
  ).toBe(pkg.version);
});
