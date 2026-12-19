// `handlePushOpened` and `setPushOptOut` are in the Swift package's ClikgatePush product, and in no pod on CocoaPods.
import * as fs from 'node:fs';
import * as path from 'node:path';
import { describe, expect, it } from 'vitest';
import { main } from '../src/index';
import { OFFLINE, ScriptedUI, addClikgateSwiftPackage, copyFixture, snapshotTree } from './helpers';

const SPM = 'https://github.com/clikgate/clikgate-ios-sdk';

async function setup(dir: string): Promise<string> {
  const ui = new ScriptedUI();
  expect(await main(['--cwd', dir, ...OFFLINE], { ui }), ui.text).toBe(0);
  return ui.text;
}

function appThatCalls(call: string): { dir: string; pbxproj: string } {
  const dir = copyFixture('ios-uikit');
  const delegate = [...snapshotTree(dir).keys()].find((f) => f.endsWith('AppDelegate.swift'))!;
  fs.appendFileSync(path.join(dir, delegate), `\nfunc pushCall(_ info: [AnyHashable: Any]) { ${call} }\n`);
  return { dir, pbxproj: path.join(dir, 'UIKitApp.xcodeproj', 'project.pbxproj') };
}

describe('the ClikgatePush product', () => {
  it('is named in the Swift package step, with no step of its own for an app without the push calls', async () => {
    const text = await setup(copyFixture('ios-swiftui'));
    expect(text).toContain('If Clikgate sends pushes for your flows, add the ClikgatePush library too');
    expect(text).not.toContain('Add ClikgatePush');
    expect(await setup(copyFixture('ios-uikit'))).not.toContain('ClikgatePush');
  });

  it.each(['Clikgate.shared.handlePushOpened(info)', 'Clikgate.shared.setPushOptOut(true)'])('an app that calls %s is asked for it until the project has it', async (call) => {
    const { dir, pbxproj } = appThatCalls(call);
    addClikgateSwiftPackage(pbxproj);
    let text = await setup(dir);
    expect(text).toContain('Add ClikgatePush');
    expect(text).toContain(`add the ClikgatePush library from the Clikgate package (${SPM}`);
    expect(text).toContain('`import ClikgatePush` in the files that call them');

    fs.writeFileSync(pbxproj, fs.readFileSync(pbxproj, 'utf8').replace('/* End XCBuildConfiguration section */', '/* End XCBuildConfiguration section */\n\t\tC1 /* ClikgatePush */ = {\n\t\t\tisa = XCSwiftPackageProductDependency;\n\t\t\tproductName = ClikgatePush;\n\t\t};'));
    expect(fs.readFileSync(pbxproj, 'utf8')).toContain('productName = ClikgatePush;');
    text = await setup(dir);
    expect(text).not.toContain('Add ClikgatePush');
    expect(text).toContain('ClikgatePush Swift package product');
  });

  it('an app on the Clikgate pod that makes the calls is told to move to the Swift package, never to have both', async () => {
    const { dir } = appThatCalls('Clikgate.shared.setPushOptOut(true)');
    const text = await setup(dir);
    expect(text).toContain("1. Remove pod 'Clikgate', '2.1.7' from Podfile and run `pod install`. 2. In Xcode");
    expect(text).toContain('add the Clikgate and ClikgatePush libraries to the UIKitApp target');
  });
});
