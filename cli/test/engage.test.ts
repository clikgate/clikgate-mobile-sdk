import * as fs from 'node:fs';
import * as path from 'node:path';
import { describe, expect, it } from 'vitest';
import { parseArgs, UsageError } from '../src/args';
import { ENGAGE } from '../src/constants';
import { main } from '../src/index';
import { FIXTURE_NAMES, OFFLINE, ScriptedUI, copyFixture, snapshotTree } from './helpers';

const ENGAGE_NAMES = /clikgate_engage|react-native-engage|clikgate-engage|ClikgateEngage/;

function projectRoot(fixture: string, dir: string): string {
  return fixture === 'monorepo' ? path.join(dir, 'apps', 'mobile') : dir;
}

/** The text of every project file whose name matches. */
function filesNamed(root: string, name: RegExp): string[] {
  return [...snapshotTree(root).entries()].filter(([f]) => name.test(path.basename(f))).map(([, text]) => text);
}

describe.each(FIXTURE_NAMES)('in-app messages on %s', (fixture) => {
  it('--in-app-messages adds the Clikgate Engage package next to the Clikgate SDK, once', async () => {
    const dir = copyFixture(fixture);
    const ui = new ScriptedUI();
    expect(await main(['--cwd', dir, ...OFFLINE, '--in-app-messages'], { ui }), ui.text).toBe(0);
    const root = projectRoot(fixture, dir);
    if (fixture === 'flutter') {
      expect(fs.readFileSync(path.join(root, 'pubspec.yaml'), 'utf8')).toMatch(/^\s+clikgate_engage: \^3\.0\.1$/m);
    } else if (fixture.startsWith('android-')) {
      const builds = filesNamed(root, /^build\.gradle(\.kts)?$/).filter((t) => t.includes('com.clikgate:clikgate-'));
      expect(builds.some((t) => t.includes(`${ENGAGE.android.group}:${ENGAGE.android.artifact}:${ENGAGE.android.version}`))).toBe(true);
    } else if (fixture === 'ios-uikit') {
      // The add-on has no pod: the Podfile gets the Clikgate pod only, and the Swift package is a step
      expect(fs.readFileSync(path.join(root, 'Podfile'), 'utf8')).toMatch(/# clikgate-setup:start\n\s+pod 'Clikgate', '2\.1\.7'\n\s+# clikgate-setup:end/);
      for (const [f, text] of snapshotTree(root)) expect([f, /pod\s+['"]ClikgateEngage/.test(text)]).toEqual([f, false]);
      expect(ui.text).toContain('Add ClikgateEngage');
      expect(ui.text).toContain("1. Remove pod 'Clikgate', '2.1.7' from Podfile and run `pod install`. 2. In Xcode: File › Add Package Dependencies…");
      expect(ui.text).toContain('add the Clikgate and ClikgateEngage libraries to the UIKitApp target. Its Swift module is ClikgateMessages.');
    } else if (fixture === 'ios-swiftui') {
      expect(ui.text).toContain('Add ClikgateEngage');
      expect(ui.text).toContain('Its Swift module is ClikgateMessages.');
    } else {
      const pkg = JSON.parse(fs.readFileSync(path.join(root, 'package.json'), 'utf8')) as { dependencies: Record<string, string> };
      expect(pkg.dependencies[ENGAGE.reactNative.package]).toBe('^3.0.0');
      expect(pkg.dependencies['@clikgate/react-native']).toBeTruthy();
    }
    expect(ui.text).toContain('In-app messages: your signing keys');
    expect(ui.text).toContain('Settings › In-app messages › Signing › Create signing keys');
    if (fixture.startsWith('ios-')) expect(ui.text).toContain('import ClikgateMessages');
    if (fixture.startsWith('android-')) expect(ui.text).toContain('ClikgateMessages.setSigningKeys(listOf(');

    // Running again changes nothing and doesn't ask: the package is there
    const after = snapshotTree(dir);
    const again = new ScriptedUI([[/Do you want in-app messages/, false]]);
    expect(await main(['--cwd', dir, ...OFFLINE], { ui: again }), again.text).toBe(0);
    expect(again.asked.some((q) => /in-app messages/.test(q))).toBe(false);
    for (const [f, text] of snapshotTree(dir)) if (!f.startsWith('.clikgate-setup-backup')) expect(text, f).toBe(after.get(f));
  });

  it('without a yes, nothing of Engage is added', async () => {
    const dir = copyFixture(fixture);
    const ui = new ScriptedUI();
    expect(await main(['--cwd', dir, ...OFFLINE], { ui }), ui.text).toBe(0);
    for (const [f, text] of snapshotTree(dir)) expect(ENGAGE_NAMES.test(text), f).toBe(false);
    expect(ui.text).not.toContain('In-app messages: your signing keys');
  });
});

describe('the in-app messages question', () => {
  const offline = OFFLINE.filter((a) => a !== '--yes');

  it('is asked in a terminal, and yes adds the package', async () => {
    const dir = copyFixture('flutter');
    const ui = new ScriptedUI([
      [/Do you want in-app messages/, true],
      [/Apply\?/, true],
    ]);
    expect(await main(['--cwd', dir, ...offline], { ui }), ui.text).toBe(0);
    expect(ui.asked.filter((q) => /Do you want in-app messages/.test(q))).toHaveLength(1);
    expect(fs.readFileSync(path.join(dir, 'pubspec.yaml'), 'utf8')).toContain('clikgate_engage: ^3.0.1');
  });

  it('no keeps the project without it; --no-in-app-messages and --yes never ask', async () => {
    let dir = copyFixture('react-native');
    let ui = new ScriptedUI([
      [/Do you want in-app messages/, false],
      [/Apply\?/, true],
    ]);
    expect(await main(['--cwd', dir, ...offline], { ui }), ui.text).toBe(0);
    expect(fs.readFileSync(path.join(dir, 'package.json'), 'utf8')).not.toContain(ENGAGE.reactNative.package);
    dir = copyFixture('react-native');
    ui = new ScriptedUI([[/Apply\?/, true]]);
    expect(await main(['--cwd', dir, ...offline, '--no-in-app-messages'], { ui }), ui.text).toBe(0);
    expect(ui.asked.some((q) => /in-app messages/.test(q))).toBe(false);
  });

  it('the flags work with setup only', () => {
    expect(() => parseArgs(['doctor', '--in-app-messages'])).toThrow(UsageError);
    expect(() => parseArgs(['signing', 'check', '--no-in-app-messages'])).toThrow(UsageError);
    expect(parseArgs(['--in-app-messages']).inAppMessages).toBe(true);
    expect(parseArgs(['--no-in-app-messages']).inAppMessages).toBe(false);
  });
});
