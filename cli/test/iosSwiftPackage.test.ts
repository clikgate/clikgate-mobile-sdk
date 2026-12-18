// Native iOS apps get the Clikgate SDK with Swift Package Manager only. CocoaPods' public pod repository stopped
// taking new versions, so it has the `Clikgate` pod only up to 2.1.7 and never had the in-app messages add-on: the
// setup command never writes a Clikgate pod, takes out the pods an earlier version of it wrote, and asks for the
// Swift package, also in apps that use CocoaPods.
import * as fs from 'node:fs';
import * as path from 'node:path';
import { describe, expect, it, vi } from 'vitest';
import type { DoctorReport } from '../src/doctor';
import { main } from '../src/index';
import { OFFLINE, ScriptedUI, addClikgateSwiftPackage, copyFixture, snapshotTree } from './helpers';

const SPM = 'https://github.com/clikgate/clikgate-ios-sdk';
const POD = /pod\s+['"]Clikgate/;

function podfile(dir: string): string {
  return fs.readFileSync(path.join(dir, 'Podfile'), 'utf8');
}

function writePodfile(dir: string, text: string): void {
  fs.writeFileSync(path.join(dir, 'Podfile'), text);
}

async function setup(dir: string, extra: string[] = []): Promise<ScriptedUI> {
  const ui = new ScriptedUI();
  expect(await main(['--cwd', dir, ...OFFLINE, ...extra], { ui }), ui.text).toBe(0);
  return ui;
}

describe('native iOS: Swift Package Manager only', () => {
  it('an app with a Podfile: the Podfile is left alone and the Swift package is asked for', async () => {
    const dir = copyFixture('ios-uikit');
    const before = podfile(dir);
    const ui = await setup(dir);
    expect(podfile(dir)).toBe(before);
    for (const [f, text] of snapshotTree(dir)) expect([f, POD.test(text)]).toEqual([f, false]);
    expect(ui.text).toContain('Add the Clikgate Swift package');
    expect(ui.text).toContain(`enter ${SPM}, choose "Up to Next Major Version" from 2.1.8`);
    expect(ui.text).toContain('Use Swift Package Manager even though the app uses CocoaPods');
    expect(ui.text).not.toContain('Remove the Clikgate pods');
  });

  it('an app without a Podfile: the Swift package is asked for, with no word of CocoaPods', async () => {
    const dir = copyFixture('ios-swiftui');
    const ui = await setup(dir);
    expect(ui.text).toContain('Add the Clikgate Swift package');
    expect(ui.text).toContain(SPM);
    expect(ui.text).not.toMatch(/CocoaPods|pod install|Podfile/);
  });

  it('the Swift package already in the project counts as done', async () => {
    const dir = copyFixture('ios-uikit');
    addClikgateSwiftPackage(path.join(dir, 'UIKitApp.xcodeproj', 'project.pbxproj'));
    const ui = await setup(dir);
    expect(ui.text).not.toContain('Add the Clikgate Swift package');
    expect(ui.text).toContain('Clikgate Swift package');
  });

  it('the pods an earlier setup wrote in its own block are taken out, and pod install is asked for', async () => {
    const dir = copyFixture('ios-uikit');
    const original = podfile(dir);
    const block = "  # clikgate-setup:start\n  pod 'Clikgate', '~> 2.1'\n  pod 'ClikgateEngage', '~> 1.0'\n  # clikgate-setup:end\n";
    writePodfile(dir, original.replace("target 'UIKitApp' do\n", `target 'UIKitApp' do\n${block}`));
    const ui = await setup(dir);
    expect(podfile(dir)).toBe(original);
    expect(ui.text).toContain('remove the Clikgate pods');
    expect(ui.text).toMatch(/Run `pod install` in \S* ?after removing the Clikgate pods/);
    expect(ui.text).toContain('Add the Clikgate Swift package');
    expect(ui.text).not.toContain('Remove the Clikgate pods');

    // Once taken out, a second run changes nothing
    const after = snapshotTree(dir);
    await setup(dir);
    for (const [f, text] of snapshotTree(dir)) if (!f.startsWith('.clikgate-setup-backup')) expect(text, f).toBe(after.get(f));
  });

  it("the app's own pod lines are never edited: a step says to remove them", async () => {
    const dir = copyFixture('ios-uikit');
    const own = podfile(dir).replace(
      '  # Pods for UIKitApp\n',
      "  # Pods for UIKitApp\n  pod 'Clikgate', '~> 2.1'\n  pod 'ClikgateNotificationService'\n"
    );
    writePodfile(dir, own);
    const ui = await setup(dir);
    expect(podfile(dir)).toBe(own);
    expect(ui.text).toContain('Remove the Clikgate pods');
    expect(ui.text).toContain("pod 'Clikgate', '~> 2.1'; pod 'ClikgateNotificationService'");
    expect(ui.text).toContain('remove these lines, run `pod install`, and add the Clikgate Swift package instead');
    expect(ui.text).toContain('Add the Clikgate Swift package');
  });

  it("a setup block that also holds another pod stays; the Clikgate line in it is the app's to remove", async () => {
    const dir = copyFixture('ios-uikit');
    const mixed = podfile(dir).replace(
      "target 'UIKitApp' do\n",
      "target 'UIKitApp' do\n  # clikgate-setup:start\n  pod 'Clikgate', '~> 2.1'\n  pod 'Alamofire'\n  # clikgate-setup:end\n"
    );
    writePodfile(dir, mixed);
    const ui = await setup(dir);
    expect(podfile(dir)).toBe(mixed);
    expect(ui.text).toContain('Remove the Clikgate pods');
    expect(ui.text).toContain("has pod 'Clikgate', '~> 2.1'. CocoaPods has the Clikgate SDK only up to 2.1.7");
    expect(ui.text).toContain('remove this line');
  });

  it('in-app messages: the add-on is asked for from the Swift package, never as a pod', async () => {
    const dir = copyFixture('ios-uikit');
    const before = podfile(dir);
    const ui = await setup(dir, ['--in-app-messages']);
    expect(podfile(dir)).toBe(before);
    expect(ui.text).toContain('Add ClikgateEngage');
    expect(ui.text).toContain(`from the Clikgate Swift package (${SPM}, from 2.1.8`);
    expect(ui.text).toContain('Swift Package Manager only, also in apps that use CocoaPods');
    expect(ui.text).not.toMatch(/pod 'ClikgateEngage'/);
  });
});

describe('doctor: native iOS dependency', () => {
  const check = async (dir: string, id: string) => {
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
  };

  it('no dependency: fails, and the fix is the Swift package also for an app with a Podfile', async () => {
    const dir = copyFixture('ios-uikit');
    const [dep] = await check(dir, 'sdk.dependency');
    expect(dep).toMatchObject({ status: 'fail' });
    expect(dep!.fix).toContain(`${SPM}, from 2.1.8`);
    expect(dep!.fix).toContain('also in apps that use CocoaPods');
  });

  it('the Clikgate pod without the Swift package: found, with a warning that CocoaPods stops at 2.1.7', async () => {
    const dir = copyFixture('ios-uikit');
    writePodfile(dir, podfile(dir).replace('  # Pods for UIKitApp\n', "  # Pods for UIKitApp\n  pod 'Clikgate', '~> 2.1'\n"));
    expect(await check(dir, 'sdk.dependency')).toMatchObject([{ status: 'pass' }]);
    const warn = await check(dir, 'sdk.version');
    expect(warn).toMatchObject([{ status: 'warn', title: 'Clikgate pod (CocoaPods)' }]);
    expect(warn[0]!.fix).toContain("Remove pod 'Clikgate' from the Podfile, run `pod install`");
    expect(warn[0]!.fix).toContain(SPM);
  });

  it('the Swift package: passes with no warning, with or without an old pod line', async () => {
    const dir = copyFixture('ios-uikit');
    addClikgateSwiftPackage(path.join(dir, 'UIKitApp.xcodeproj', 'project.pbxproj'));
    expect(await check(dir, 'sdk.dependency')).toMatchObject([{ status: 'pass' }]);
    expect(await check(dir, 'sdk.version')).toEqual([]);
  });
});
