// In-app messages on iOS come with Swift Package Manager only, and the Clikgate pod stays at the last version CocoaPods
// has. The add-on brings the Clikgate SDK of its own package, so an app never gets a step that leaves it with both.
import * as fs from 'node:fs';
import * as path from 'node:path';
import { describe, expect, it, vi } from 'vitest';
import type { DoctorReport } from '../src/doctor';
import { main } from '../src/index';
import { OFFLINE, ScriptedUI, addClikgateSwiftPackage, copyFixture } from './helpers';

const SPM = 'https://github.com/clikgate/clikgate-ios-sdk';
const podfile = (dir: string) => fs.readFileSync(path.join(dir, 'Podfile'), 'utf8');
const pbxproj = (dir: string) => path.join(dir, 'UIKitApp.xcodeproj', 'project.pbxproj');

function withPod(line: string): string {
  const dir = copyFixture('ios-uikit');
  fs.writeFileSync(path.join(dir, 'Podfile'), podfile(dir).replace('  # Pods for UIKitApp\n', `  # Pods for UIKitApp\n  ${line}\n`));
  expect(podfile(dir)).toContain(line);
  return dir;
}

async function setup(dir: string, extra: string[] = []): Promise<string> {
  const ui = new ScriptedUI();
  expect(await main(['--cwd', dir, ...OFFLINE, ...extra], { ui }), ui.text).toBe(0);
  return ui.text;
}

async function doctorChecks(dir: string, id: string) {
  let out = '';
  const spy = vi.spyOn(process.stdout, 'write').mockImplementation((chunk: string | Uint8Array) => {
    out += chunk.toString();
    return true;
  });
  try {
    await main(['doctor', '--json', '--cwd', dir], { ui: new ScriptedUI([], false) });
  } finally {
    spy.mockRestore();
  }
  return (JSON.parse(out) as DoctorReport).checks.filter((c) => c.id === id);
}

describe('in-app messages in an iOS app with a Podfile', () => {
  it("the app's own Clikgate pod line is named in the step and not edited", async () => {
    const dir = withPod("pod 'Clikgate', '~> 2.1'");
    const before = podfile(dir);
    const text = await setup(dir, ['--in-app-messages']);
    expect(podfile(dir)).toBe(before);
    expect(text).toContain("1. Remove pod 'Clikgate', '~> 2.1' from Podfile and run `pod install`. 2. In Xcode");
    expect(text).toContain(`enter ${SPM}, choose "Up to Next Major Version" from 2.2.0, and add the Clikgate and ClikgateEngage libraries to the UIKitApp target`);
  });

  it('with the Swift package in the project: only the product is asked for, and no pod is written', async () => {
    const dir = copyFixture('ios-uikit');
    addClikgateSwiftPackage(pbxproj(dir));
    const before = podfile(dir);
    const text = await setup(dir, ['--in-app-messages']);
    expect(podfile(dir)).toBe(before);
    expect(text).toContain(`add the ClikgateEngage library from the Clikgate package (${SPM}, from 2.2.0)`);
    expect(text).not.toMatch(/Remove (the Clikgate pod|pod 'Clikgate)/);
  });

  it('with the product in the project: done, nothing asked', async () => {
    const dir = copyFixture('ios-uikit');
    addClikgateSwiftPackage(pbxproj(dir));
    fs.writeFileSync(pbxproj(dir), fs.readFileSync(pbxproj(dir), 'utf8').replace('/* End XCBuildConfiguration section */', '/* End XCBuildConfiguration section */\n\t\tC1 /* ClikgateEngage */ = {\n\t\t\tisa = XCSwiftPackageProductDependency;\n\t\t\tproductName = ClikgateEngage;\n\t\t};'));
    expect(fs.readFileSync(pbxproj(dir), 'utf8')).toContain('productName = ClikgateEngage;');
    const text = await setup(dir); // no flag: the project has it, so its steps show without a question
    expect(text).toContain('ClikgateEngage Swift package product');
    expect(text).not.toContain('Add ClikgateEngage');
  });
});

describe('the Clikgate pod', () => {
  it('next to the Swift package is a step to remove it', async () => {
    const dir = withPod("pod 'Clikgate', '2.1.7'");
    addClikgateSwiftPackage(pbxproj(dir));
    const before = podfile(dir);
    const text = await setup(dir);
    expect(podfile(dir)).toBe(before);
    expect(text).toContain('Remove the Clikgate pod');
    expect(text).toContain("Podfile still has pod 'Clikgate', '2.1.7'. Remove that from Podfile and run `pod install`");
  });

  it('doctor takes 2.1.7 as up to date, warns below it, and never asks for a pod CocoaPods does not have', async () => {
    let dir = withPod("pod 'Clikgate', '2.1.7'");
    expect(await doctorChecks(dir, 'sdk.dependency')).toMatchObject([{ status: 'pass', detail: '2.1.7' }]);
    expect(await doctorChecks(dir, 'sdk.version')).toEqual([]);
    dir = withPod("pod 'Clikgate', '2.1.6'");
    const old = await doctorChecks(dir, 'sdk.version');
    expect(old).toMatchObject([{ status: 'warn', detail: 'below the minimum 2.1.7' }]);
    expect(old[0]!.fix).toContain('Update the Clikgate pod to 2.1.7, the last version on CocoaPods.');
  });
});
