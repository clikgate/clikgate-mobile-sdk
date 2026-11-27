import * as fs from 'node:fs';
import * as path from 'node:path';
import { afterEach, describe, expect, it } from 'vitest';
import { UsageError, parseArgs } from '../src/args';
import { serverChecks } from '../src/doctor';
import { main } from '../src/index';
import type { IosProject } from '../src/project/ios';
import { androidDebugAppId, iosDebugBundleIds, teamTestingChecks, testBuildAdditions } from '../src/testBuilds';
import { ScriptedUI, copyFixture } from './helpers';
import { startMockServer, type MockApp, type MockServer } from './mockServer';

const FP = 'AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99';
const PLAY = '11:22:33:44:55:66:77:88:99:00:AA:BB:CC:DD:EE:FF:11:22:33:44:55:66:77:88:99:00:AA:BB:CC:DD:EE:FF';
const SETTINGS = { shared_domain_app_links: false, test_domain_app_links: true };

let server: MockServer | undefined;
afterEach(async () => {
  await server?.close();
  server = undefined;
});

function fakeClock() {
  let t = 0;
  return { now: () => t, sleep: async (ms: number) => void (t += ms) };
}

/** The android-compose fixture with a debug build type that adds `.debug` to the application ID. */
function composeWithDebugSuffix(): string {
  const dir = copyFixture('android-compose');
  const f = path.join(dir, 'app', 'build.gradle.kts');
  fs.writeFileSync(f, fs.readFileSync(f, 'utf8').replace('    buildTypes {\n', '    buildTypes {\n        getByName("debug") {\n            applicationIdSuffix = ".debug"\n        }\n'));
  return dir;
}

function androidApp(extra: Partial<MockApp> = {}): MockApp {
  return { id: 'app_a', platform: 'android', name: 'A', package_name: 'com.example.myapplication', sha256_cert_fingerprints: [PLAY], sdk_key_test: 'cg_sdk_test_x', sdk_settings: SETTINGS, link_subdomain: 'myapp', link_subdomain_confirmed: true, ...extra };
}

describe('debug app IDs', () => {
  it('reads applicationIdSuffix / applicationId from the debug build type (Groovy and Kotlin DSL)', () => {
    const groovy = `android {\n  defaultConfig { applicationId "com.acme.app" }\n  signingConfigs { debug { storeFile file('debug.keystore') } }\n  buildTypes {\n    debug {\n      applicationIdSuffix ".debug"\n    }\n    release { minifyEnabled true }\n  }\n}`;
    expect(androidDebugAppId(groovy, 'com.acme.app')).toBe('com.acme.app.debug');
    const kts = `android {\n  buildTypes {\n    getByName("debug") {\n      applicationIdSuffix = "dev"\n    }\n  }\n}`;
    expect(androidDebugAppId(kts, 'com.acme.app')).toBe('com.acme.app.dev');
    const own = `android { buildTypes { debug { applicationId = "com.acme.app.internal" } } }`;
    expect(androidDebugAppId(own, 'com.acme.app')).toBe('com.acme.app.internal');
    // A suffix in a flavour or signing config isn't the debug build type.
    expect(androidDebugAppId(`android { signingConfigs { debug { applicationIdSuffix ".x" } } buildTypes { release {} } }`, 'com.acme.app')).toBeUndefined();
    expect(androidDebugAppId(`android { buildTypes { debug { signingConfig signingConfigs.debug } } }`, 'com.acme.app')).toBeUndefined();
  });

  it('iOS: Debug configurations whose bundle ID differs from release', () => {
    const ios = { configs: [
      { id: '1', name: 'Debug', debug: true, bundleId: 'com.acme.app.dev' },
      { id: '2', name: 'Release', debug: false, bundleId: 'com.acme.app' },
      { id: '3', name: 'Profile', debug: false, bundleId: 'com.acme.app' },
    ] } as unknown as IosProject;
    expect(iosDebugBundleIds(ios, 'com.acme.app')).toEqual(['com.acme.app.dev']);
    const same = { configs: [{ id: '1', name: 'Debug', debug: true, bundleId: 'com.acme.app' }, { id: '2', name: 'Release', debug: false, bundleId: 'com.acme.app' }] } as unknown as IosProject;
    expect(iosDebugBundleIds(same, 'com.acme.app')).toEqual([]);
  });
});

describe('team-testing checks', () => {
  const ids = (cs: { id: string; status: string }[]) => cs.map((c) => [c.id, c.status]);
  it('debug key in the test keys passes; only in the live list warns; missing fails', () => {
    expect(ids(teamTestingChecks('android', { test_sha256_cert_fingerprints: [FP], test_build_url: 'https://appdistribution.firebase.dev/i/x' }, { debugKey: FP, debugIds: [] }))).toEqual([
      ['clikgate.android.test_signing_key', 'pass'],
      ['clikgate.android.test_build_url', 'pass'],
    ]);
    const live = teamTestingChecks('android', { sha256_cert_fingerprints: [FP], test_sha256_cert_fingerprints: [] }, { debugKey: FP, debugIds: [] });
    expect(live[0]).toMatchObject({ status: 'warn', title: 'Android: your debug key is published on your live domains; it belongs in the test keys' });
    expect(live[0].fix).toContain('Connect › Apps › your app › Test builds › Test signing keys (SHA-256)');
    expect(live[0].fix).toContain('doctor --fix');
    const missing = teamTestingChecks('android', { test_sha256_cert_fingerprints: [PLAY] }, { debugKey: FP, debugIds: [] });
    expect(missing[0]).toMatchObject({ status: 'fail', title: "Android: this computer's debug key isn't in Clikgate" });
    expect(teamTestingChecks('android', {}, { debugIds: [] })[0]).toMatchObject({ status: 'skip' });
    expect(teamTestingChecks('android', {}, { debugKeyApplies: false, debugIds: [] }).map((c) => c.id)).toEqual(['clikgate.android.test_build_url']);
  });

  it('a debug app ID missing from the test build IDs fails; no test build link warns', () => {
    const r = teamTestingChecks('ios', { test_identifiers: [], test_build_url: null }, { debugIds: ['com.acme.app.dev'] });
    expect(r[0]).toMatchObject({ id: 'clikgate.ios.test_identifiers', status: 'fail' });
    expect(r[0].fix).toContain('Connect › Apps › your app › Test builds › Test build IDs');
    expect(r[1]).toMatchObject({ id: 'clikgate.ios.test_build_url', status: 'warn', title: 'iOS: teammates without the app go to the store; add a test build link' });
    expect(r[1].fix).toContain('Connect › Apps › your app › Test builds › Test build link');
    expect(teamTestingChecks('ios', { test_identifiers: ['COM.ACME.APP.DEV'] }, { debugIds: ['com.acme.app.dev'] })[0].status).toBe('pass');
  });

  it('additions: only what is missing, never removing anything', () => {
    expect(testBuildAdditions('android', { test_sha256_cert_fingerprints: [PLAY], test_identifiers: ['com.acme.x'] }, { debugKey: FP, debugIds: ['com.acme.app.debug', 'com.acme.x'] }).body).toEqual({
      test_sha256_cert_fingerprints: [PLAY, FP],
      test_identifiers: ['com.acme.x', 'com.acme.app.debug'],
    });
    expect(testBuildAdditions('android', { test_sha256_cert_fingerprints: [FP] }, { debugKey: FP, debugIds: [] }).body).toEqual({});
    expect(testBuildAdditions('ios', {}, { debugKey: FP, debugIds: [] }).body).toEqual({});
  });

  it('serverChecks: test-host fixes name the test keys; live-host fixes the release key; test keys alone warn', () => {
    const app = { id: 'app_1', platform: 'android' as const };
    const other = { applies: false, served: true, contains_app: false, problem: null };
    const r = serverChecks(app, {
      app: { fingerprints_present: false, test_sha256_cert_fingerprints: [FP] },
      domains: [
        { hostname: 'acme.dev.ciz.to', mode: 'test', aasa: other, assetlinks: { applies: true, served: true, contains_app: false, problem: 'wrong_fingerprint' } },
        { hostname: 'acme.ciz.to', mode: 'live', aasa: other, assetlinks: { applies: true, served: true, contains_app: false, problem: 'missing_fingerprints' } },
      ],
    }, { debugKey: FP, debugIds: [] });
    expect(r.checks.find((c) => c.id === 'clikgate.android.fingerprints')?.status).toBe('warn');
    expect(r.checks.find((c) => c.id === 'clikgate.domain.acme.dev.ciz.to.assetlinks')?.fix).toMatch(/test keys.*doctor --fix/);
    expect(r.checks.find((c) => c.id === 'clikgate.domain.acme.ciz.to.assetlinks')?.fix).toMatch(/Play App Signing.*Debug keys go in the test keys/);
    expect(r.checks.find((c) => c.id === 'clikgate.android.test_signing_key')?.status).toBe('pass');
    // Without local details, or from a server that doesn't report test builds: no team-testing checks.
    expect(serverChecks(app, { app: { fingerprints_present: true, test_build_url: null } }).checks.map((c) => c.id)).toEqual(['clikgate.android.fingerprints']);
    expect(serverChecks(app, { app: { fingerprints_present: true } }, { debugKey: FP, debugIds: [] }).checks.map((c) => c.id)).toEqual(['clikgate.android.fingerprints']);
  });
});

describe('flags', () => {
  it('--fix is for doctor (not with --json); --test-build-url takes https links, for every app or per platform', () => {
    expect(parseArgs(['doctor', '--fix']).fix).toBe(true);
    expect(() => parseArgs(['--fix'])).toThrow(UsageError);
    expect(() => parseArgs(['doctor', '--fix', '--json'])).toThrow(/--json never does/);
    expect(parseArgs(['--test-build-url', 'https://testflight.apple.com/join/abc']).testBuildUrl).toEqual({ all: 'https://testflight.apple.com/join/abc' });
    expect(parseArgs(['--test-build-url=android=https://appdistribution.firebase.dev/i/x,ios=https://testflight.apple.com/join/abc']).testBuildUrl).toEqual({
      android: 'https://appdistribution.firebase.dev/i/x',
      ios: 'https://testflight.apple.com/join/abc',
    });
    expect(() => parseArgs(['--test-build-url', 'http://example.com/x'])).toThrow(/isn't an https link/);
    expect(() => parseArgs(['doctor', '--test-build-url', 'https://example.com/x'])).toThrow(/setup only/);
    expect(() => parseArgs(['--test-build-url', 'https://example.com/x', '--sdk-key', 'cg_sdk_test_x', '--domain', 'a.ciz.to'])).toThrow(/offline/);
  });
});

describe('setup: test builds', () => {
  it('sends the debug key as a test key, the debug app ID as a test build ID and --test-build-url; flags a debug key on live domains', async () => {
    server = await startMockServer({ apps: [androidApp({ sha256_cert_fingerprints: [PLAY, FP] })] });
    const dir = composeWithDebugSuffix();
    const clock = fakeClock();
    const ui = new ScriptedUI();
    const url = 'https://appdistribution.firebase.dev/i/abc';
    const code = await main(['--cwd', dir, '--api-url', server.url, '--no-install', '--no-wait', '--yes', '--test-build-url', url], { ui, ...clock, openBrowser: () => undefined, debugFingerprint: () => FP });
    expect(code, ui.text).toBe(0);
    const patches = server.requests.filter((r) => r.method === 'PATCH' && r.path === '/v1/apps/app_a').map((r) => r.body);
    expect(patches).toContainEqual({ test_sha256_cert_fingerprints: [FP], test_identifiers: ['com.example.myapplication.debug'], test_build_url: url });
    // The live list is never sent the debug key, and nothing is removed from it.
    expect(patches.some((b) => (b as { sha256_cert_fingerprints?: string[] }).sha256_cert_fingerprints)).toBe(false);
    expect(server.apps[0].sha256_cert_fingerprints).toEqual([PLAY, FP]);
    expect(ui.text).toContain("✓ Added this computer's debug signing key (AA:BB:CC…88:99) to the test signing keys");
    expect(ui.text).toContain('✓ Added com.example.myapplication.debug to the test build IDs');
    expect(ui.text).toContain(`✓ Android test build link: ${url}`);
    expect(ui.text).toContain('Debug key on live domains');
    expect(ui.text).toContain('Android: your debug key is published on your live domains; it belongs in the test keys');
    expect(ui.text).toContain('Android: debug build ID com.example.myapplication.debug is in the test build IDs');
  });

  it('a new Android app is created with the debug key as its only (test) key', async () => {
    server = await startMockServer();
    const dir = copyFixture('android-compose');
    const clock = fakeClock();
    const ui = new ScriptedUI([[/Create "/, true], [/Where do teammates get your Android test build/, 'not a link'], [/Show full diff/, false], [/^Apply\?/, true]]);
    const code = await main(['--cwd', dir, '--api-url', server.url, '--no-install', '--no-wait'], { ui, ...clock, openBrowser: () => undefined, debugFingerprint: () => FP });
    expect(code, ui.text).toBe(0);
    const create = server.requests.find((r) => r.method === 'POST' && r.path === '/v1/apps')!.body as Record<string, unknown>;
    expect(create.test_sha256_cert_fingerprints).toEqual([FP]);
    expect(create.sha256_cert_fingerprints).toBeUndefined();
    expect(ui.text).toContain("That isn't an https link.");
    expect(ui.asked.filter((q) => q.startsWith('Where do teammates get your Android test build')).length).toBe(3);
  });
});

describe('doctor --fix', () => {
  it('adds only the missing test key and debug app ID, prints what changed, and the checks then pass', async () => {
    server = await startMockServer({ apps: [androidApp({ test_sha256_cert_fingerprints: [PLAY] })] });
    const dir = composeWithDebugSuffix();
    const clock = fakeClock();
    const ui = new ScriptedUI();
    await main(['doctor', '--fix', '--no-wait', '--cwd', dir, '--api-url', server.url], { ui, ...clock, openBrowser: () => undefined, debugFingerprint: () => FP });
    const patches = server.requests.filter((r) => r.method === 'PATCH').map((r) => r.body);
    expect(patches).toEqual([{ test_sha256_cert_fingerprints: [PLAY, FP], test_identifiers: ['com.example.myapplication.debug'] }]);
    expect(server.apps[0].sha256_cert_fingerprints).toEqual([PLAY]);
    expect(ui.asked.some((q) => q.startsWith('Sign in to Clikgate'))).toBe(false);
    expect(ui.text).toContain('Changed in Clikgate (--fix adds only, never removes):');
    expect(ui.text).toContain("✓ Android app: added this computer's debug signing key (AA:BB:CC…88:99) to the test signing keys");
    expect(ui.text).toContain('✓ Android app: added com.example.myapplication.debug to the test build IDs');
    expect(ui.text).toContain("✓ Android: this computer's debug key is in the test signing keys");
    expect(ui.text).toContain('! Android: teammates without the app go to the store; add a test build link');

    // Run again: nothing to add.
    const ui2 = new ScriptedUI();
    await main(['doctor', '--fix', '--no-wait', '--cwd', dir, '--api-url', server.url], { ui: ui2, ...clock, openBrowser: () => undefined, debugFingerprint: () => FP });
    expect(server.requests.filter((r) => r.method === 'PATCH').length).toBe(1);
    expect(ui2.text).toContain('--fix: nothing to add to Clikgate.');
  });

  it('without --fix, doctor reports the missing debug key and debug app ID and changes nothing', async () => {
    server = await startMockServer({ apps: [androidApp()] });
    const dir = composeWithDebugSuffix();
    const clock = fakeClock();
    const ui = new ScriptedUI([[/^Fix /, false]]);
    expect(await main(['doctor', '--no-wait', '--cwd', dir, '--api-url', server.url], { ui, ...clock, openBrowser: () => undefined, debugFingerprint: () => FP })).toBe(1);
    expect(server.requests.some((r) => r.method === 'PATCH')).toBe(false);
    expect(ui.text).toContain("✗ Android: this computer's debug key isn't in Clikgate");
    expect(ui.text).toContain('✗ Android: debug builds use com.example.myapplication.debug, not in the test build IDs');
  });
});
