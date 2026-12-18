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

test('the native blocks add-ons are the version of the native Clikgate Engage that Clikgate Engage for React Native uses', () => {
  const engageGradle = read('../react-native-engage/android/build.gradle');
  const engageAndroid = /clikgate\.engageVersion"\) \?: "([^"]+)"/.exec(
    engageGradle
  )?.[1];
  const blocksGradle = read('android/build.gradle');
  expect(
    /clikgate\.engageVersion"\) \?: "([^"]+)"/.exec(blocksGradle)?.[1]
  ).toBe(engageAndroid);
  expect(blocksGradle).toContain(
    'com.clikgate:clikgate-engage-blocks:${clikgateEngageVersion}'
  );

  // CocoaPods: both add-ons are bundled in the packages' pods (scripts/bundle_ios_sdk.py writes ios/BundledSDK)
  const engageIos = /^ClikgateEngage ([\d.]+)$/m.exec(
    read('../react-native-engage/ios/BundledSDK/VERSION')
  )?.[1];
  expect(engageIos).toBeDefined();
  expect(
    /^ClikgateEngageBlocks ([\d.]+)$/m.exec(read('ios/BundledSDK/VERSION'))?.[1]
  ).toBe(engageIos);
  const blocksPod = read('clikgate-react-native-engage-blocks.podspec');
  expect(
    /dependency "clikgate-react-native-engage", "([\d.]+)"/.exec(blocksPod)?.[1]
  ).toBe(pkg.version);
});
