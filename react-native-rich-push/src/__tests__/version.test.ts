// The version in the code, the package and the native glue are always the same: the add-on is released with
// Clikgate Engage for React Native, in the same version, and needs exactly that version (on Android the native rich
// push add-on is an add-on to the native Clikgate Engage).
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
  expect(
    /dependency "clikgate-react-native-engage", "([\d.]+)"/.exec(
      read('clikgate-react-native-rich-push.podspec')
    )?.[1]
  ).toBe(pkg.version);
});

test('the native Android add-on is the version of the native Clikgate Engage that Clikgate Engage for React Native uses', () => {
  const engageVersion = (gradle: string) =>
    /clikgate\.engageVersion"\) \?: "([^"]+)"/.exec(gradle)?.[1];
  const gradle = read('android/build.gradle');
  expect(engageVersion(gradle)).toBe(
    engageVersion(read('../react-native-engage/android/build.gradle'))
  );
  expect(gradle).toContain(
    'com.clikgate:clikgate-engage-rich-push:${clikgateEngageVersion}'
  );
});

test("the pod carries the rich push add-on's app part (scripts/bundle_ios_sdk.py writes ios/BundledSDK)", () => {
  expect(read('ios/BundledSDK/VERSION')).toMatch(
    /^ClikgateRichPush \d+\.\d+\.\d+\n/
  );
  expect(read('ios/ClikgateRichPushRN.swift')).toContain(
    '#if !CLIKGATE_BUNDLED_SDK'
  );
  expect(read('clikgate-react-native-rich-push.podspec')).toContain(
    'CLIKGATE_BUNDLED_SDK'
  );
});
