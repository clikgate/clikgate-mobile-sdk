import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import Ajv2020 from 'ajv/dist/2020';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { UsageError, parseArgs } from '../src/args';
import type { Check, DoctorReport } from '../src/doctor';
import { editApplinks, applinksEntries } from '../src/edit/plistEdit';
import { guideFor } from '../src/guides';
import { main } from '../src/index';
import { deriveReadiness, parseCells, requirementMet, tag, type Usage } from '../src/readiness';
import { evaluate, releaseSigning } from '../src/releaseSigning';
import type { AndroidModule } from '../src/project/android';
import { appleCdnChecks, googleVerdictChecks, playSigningCheck } from '../src/verify';
import { OFFLINE, ScriptedUI, copyFixture } from './helpers';
import { startMockServer, type MockApp, type MockServer } from './mockServer';
import { appleCdnFiles, assetLinksVerdicts } from './setup';

const schema = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'schema', 'doctor-report.schema.json'), 'utf8'));
const validate = new Ajv2020({ strict: true, allErrors: true }).compile(schema);

const DEBUG = 'AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99:AA:BB:CC:DD:EE:FF:00:11:22:33:44:55:66:77:88:99';
const PLAY = '11:22:33:44:55:66:77:88:99:00:AA:BB:CC:DD:EE:FF:11:22:33:44:55:66:77:88:99:00:AA:BB:CC:DD:EE:FF';
const UPLOAD = '22:22:22:22:22:22:22:22:22:22:22:22:22:22:22:22:22:22:22:22:22:22:22:22:22:22:22:22:22:22:22:22';
const PKG = 'com.example.myapplication';
const SETTINGS = { shared_domain_app_links: false, test_domain_app_links: true };

let server: MockServer | undefined;
afterEach(async () => {
  await server?.close();
  server = undefined;
  assetLinksVerdicts.clear();
  appleCdnFiles.clear();
});

const clock = () => {
  let t = 0;
  return { now: () => t, sleep: async (ms: number) => void (t += ms) };
};

function androidApp(extra: Partial<MockApp> = {}): MockApp {
  return { id: 'app_a', platform: 'android', name: 'A', package_name: PKG, sha256_cert_fingerprints: [PLAY, UPLOAD], test_sha256_cert_fingerprints: [DEBUG], test_build_url: 'https://appdistribution.firebase.dev/i/abc', sdk_key_test: 'cg_sdk_test_x', sdk_settings: SETTINGS, link_subdomain: 'myapp', link_subdomain_confirmed: true, ...extra };
}

function iosApp(extra: Partial<MockApp> = {}): MockApp {
  return { id: 'app_i', platform: 'ios', name: 'I', bundle_id: 'com.example.MyApp', team_id: 'ABCDE12345', sha256_cert_fingerprints: [], test_build_url: 'https://testflight.apple.com/join/abc', sdk_key_test: 'cg_sdk_test_i', sdk_settings: SETTINGS, link_subdomain: 'myapp', link_subdomain_confirmed: true, ...extra };
}

/** Google says linked for every host and key the app has. */
function googleLinksAll(app: MockApp, hosts = ['myapp.ciz.to', 'go.acme.com']): void {
  for (const h of hosts) for (const fp of app.sha256_cert_fingerprints) assetLinksVerdicts.set(`${h} ${PKG} ${fp}`, true);
  for (const fp of app.test_sha256_cert_fingerprints ?? []) assetLinksVerdicts.set(`myapp.dev.ciz.to ${PKG} ${fp}`, true);
}

/** Sets up android-compose against the mock server; then the start-up code picks the key by build type. */
async function composeProject(keysPerBuild = true): Promise<string> {
  const dir = copyFixture('android-compose');
  const ui = new ScriptedUI([[/Show full diff/, false], [/^Apply\?/, true], [/Paste it now/, '']]);
  expect(await main(['--cwd', dir, '--api-url', server!.url, '--no-install', '--no-wait'], { ui, ...clock(), openBrowser: () => undefined, debugFingerprint: () => DEBUG })).toBe(0);
  if (keysPerBuild) {
    const f = path.join(dir, 'app/src/main/java/com/example/myapplication/ClikgateApplication.kt');
    fs.writeFileSync(f, fs.readFileSync(f, 'utf8').replace('"cg_sdk_test_x"', 'if (BuildConfig.DEBUG) "cg_sdk_test_x" else "cg_sdk_live_y"'));
  }
  return dir;
}

async function doctor(dir: string, args: string[] = [], answers: [RegExp, boolean | string][] = [[/^Fix /, false]], extra: Record<string, unknown> = {}) {
  const ui = new ScriptedUI(answers);
  const code = await main(['doctor', '--no-wait', '--cwd', dir, '--api-url', server!.url, ...args], {
    ui,
    ...clock(),
    openBrowser: () => undefined,
    debugFingerprint: () => DEBUG,
    releaseFingerprint: () => ({ status: 'found', fingerprint: UPLOAD, keystore: '/k/upload.jks' }),
    ...extra,
  });
  return { code, ui };
}

async function doctorJson(dir: string, extra: string[] = []): Promise<{ code: number; report: DoctorReport }> {
  let out = '';
  const spy = vi.spyOn(process.stdout, 'write').mockImplementation((chunk: string | Uint8Array) => {
    out += chunk.toString();
    return true;
  });
  try {
    const code = await main(['doctor', '--json', '--cwd', dir, ...extra], { ui: new ScriptedUI([], false) });
    return { code, report: JSON.parse(out) as DoctorReport };
  } finally {
    spy.mockRestore();
  }
}

const c = (id: string, status: Check['status'], extra: Partial<Check> = {}): Check => tag({ id, group: id.startsWith('clikgate.') || id.startsWith('google.') ? 'clikgate' : 'project', status, title: id, ...extra });

describe('readiness matrix', () => {
  const usage: Usage = { android: { liveDebug: false, testRelease: false } };
  const base = () => [c('sdk.dependency', 'pass'), c('clikgate.android.link_subdomain', 'pass'), c('clikgate.domain.acme.ciz.to.assetlinks', 'pass'), c('clikgate.domain.acme.dev.ciz.to.assetlinks', 'pass')];

  it('certifies when every used cell is ready; the off-diagonal cells are not used', () => {
    const r = deriveReadiness(base(), ['android'], usage);
    expect(r.certified).toBe(true);
    expect(r.headline).toBe('Certified: ready for live links in release builds and test links in debug builds.');
    expect(r.cells.map((x) => [x.cell, x.status])).toEqual([
      ['live-release', 'ready'],
      ['test-debug', 'ready'],
      ['test-release', 'not_used'],
      ['live-debug', 'not_used'],
    ]);
    expect(r.cells.find((x) => x.cell === 'live-debug')?.note).toBe('Not used: debug builds open test links');
  });

  it('a failure makes its cells not ready and lists the check; a blocking warning too; plain warnings only warn', () => {
    const r = deriveReadiness([...base(), c('clikgate.domain.acme.ciz.to.assetlinks', 'fail', { title: 'acme.ciz.to: assetlinks.json not served' }), c('android.debug_test_domain', 'warn', { title: 'debug host missing' }), c('clikgate.android.test_build_url', 'warn')], ['android'], usage);
    const lr = r.cells.find((x) => x.cell === 'live-release')!;
    expect(lr.status).toBe('not_ready');
    expect(lr.failing).toEqual(['acme.ciz.to: assetlinks.json not served']);
    const td = r.cells.find((x) => x.cell === 'test-debug')!;
    expect(td.status).toBe('not_ready');
    expect(td.failing).toEqual(['debug host missing']);
    expect(r.certified).toBe(false);
    expect(r.headline).toBe('Not certified: live·release, test·debug not ready.');
    const warnOnly = deriveReadiness([...base(), c('clikgate.android.test_build_url', 'warn')], ['android'], usage);
    expect(warnOnly.cells.find((x) => x.cell === 'test-debug')?.status).toBe('ready_with_warnings');
    expect(warnOnly.headline).toMatch(/^Ready with warnings for/);
  });

  it('never certifies without Clikgate: signed out is not checked; a skipped Google check too, an optional skip is not', () => {
    const out = deriveReadiness([c('sdk.dependency', 'pass'), c('clikgate.signed_in', 'skip')], ['android'], usage);
    expect(out.cells.filter((x) => x.status !== 'not_used').every((x) => x.status === 'not_checked')).toBe(true);
    expect(out.headline).toContain('sign in');
    const local = deriveReadiness([c('sdk.dependency', 'pass')], ['android'], usage);
    expect(local.cells[0]).toMatchObject({ status: 'not_checked', not_checked: ["Clikgate's side wasn't checked"] });
    const google = deriveReadiness([...base(), c('google.assetlinks.acme.ciz.to', 'skip'), c('android.play_app_signing', 'skip')], ['android'], usage);
    expect(google.cells.find((x) => x.cell === 'live-release')?.status).toBe('not_checked');
    expect(google.cells.find((x) => x.cell === 'test-debug')?.status).toBe('ready');
  });

  it('evaluates live·debug when the app uses it, per platform', () => {
    const checks = [...base(), c('clikgate.ios.team_id', 'pass'), c('clikgate.domain.acme.ciz.to.aasa', 'pass'), c('clikgate.domain.acme.dev.ciz.to.aasa', 'pass')];
    const r = deriveReadiness(checks, ['android', 'ios'], { android: { liveDebug: false, testRelease: false }, ios: { liveDebug: true, testRelease: false } });
    const ld = r.cells.find((x) => x.cell === 'live-debug')!;
    expect(ld).toMatchObject({ status: 'ready', platforms: { android: 'not_used', ios: 'ready' } });
    expect(r.headline).toBe('Certified: ready for live links in release and debug builds and test links in debug builds.');
  });

  it('--require: cells, all, strict', () => {
    expect(parseCells('live-release,test·debug')).toEqual(['live-release', 'test-debug']);
    expect(parseCells('all')).toHaveLength(4);
    expect(parseCells('prod')).toBe('prod');
    expect(parseArgs(['doctor', '--require', 'live-release', '--strict']).require).toEqual(['live-release']);
    expect(() => parseArgs(['doctor', '--require', 'prod'])).toThrow(UsageError);
    expect(() => parseArgs(['doctor', '--strict'])).toThrow(/--require/);
    expect(() => parseArgs(['--require', 'all'])).toThrow(/doctor only/);
    expect(() => parseArgs(['doctor', '--play-signing-sha256', PLAY])).toThrow(/doctor --fix/);
    expect(() => parseArgs(['doctor', '--fix', '--play-signing-sha256', 'nope'])).toThrow(/SHA-256/);
    const r = deriveReadiness([c('sdk.dependency', 'pass'), c('clikgate.android.link_subdomain', 'pass'), c('clikgate.android.test_build_url', 'warn'), c('clikgate.domain.acme.dev.ciz.to.assetlinks', 'pass'), c('clikgate.domain.acme.ciz.to.assetlinks', 'pass')], ['android'], { android: { liveDebug: false, testRelease: false } });
    expect(requirementMet(r, ['test-debug'], false).ok).toBe(true);
    expect(requirementMet(r, ['test-debug'], true).ok).toBe(false);
    expect(requirementMet(r, ['live-debug'], false).missing.map((x) => x.status)).toEqual(['not_used']);
  });
});

describe('doctor readiness: JSON', () => {
  it('adds readiness (schema_version 1) and tags every check; signed out, --require exits 1', async () => {
    const dir = copyFixture('android-compose');
    expect(await main(['--cwd', dir, ...OFFLINE], { ui: new ScriptedUI() })).toBe(0);
    const { code, report } = await doctorJson(dir, ['--domain', 'acme.ciz.to,go.acme.com']);
    expect(validate(report), JSON.stringify(validate.errors)).toBe(true);
    expect(report.schema_version).toBe(1);
    expect(code).toBe(0);
    expect(report.readiness!.certified).toBe(false);
    expect(report.readiness!.cells.map((x) => [x.cell, x.status])).toEqual([
      ['live-release', 'not_ready'],
      ['test-debug', 'not_checked'],
      ['test-release', 'not_used'],
      ['live-debug', 'not_used'],
    ]);
    expect(report.readiness!.cells[0].failing).toEqual(['Release builds use the test SDK key']);
    expect(report.checks.every((x) => Array.isArray(x.cells))).toBe(true);
    const key = report.checks.find((x) => x.id === 'sdk.key.release')!;
    expect(key).toMatchObject({ status: 'warn', blocking: true, cells: ['live-release'] });
    expect(key.steps![0]).toContain('Developers › SDKs › your app › SDK key');
    expect(report.checks.find((x) => x.id === 'clikgate.signed_in')?.steps?.[1]).toContain('Sign in to Clikgate');
    expect((await doctorJson(dir, ['--require', 'test-debug'])).code).toBe(1);
  });
});

describe('doctor readiness: signed in', () => {
  it('all ready: prints the table and the certificate', async () => {
    const app = androidApp();
    server = await startMockServer({ apps: [app] });
    const dir = await composeProject();
    googleLinksAll(app);
    const { code, ui } = await doctor(dir, ['--require', 'live-release,test-debug', '--strict']);
    expect(ui.text).toContain('✓ SDK keys: live key in release builds, test key in debug builds');
    expect(ui.text).toContain('✓ Google confirms myapp.ciz.to opens com.example.myapplication');
    expect(ui.text).toContain('✓ Android: your release key and 1 other key are registered');
    expect(ui.text).toMatch(/live·release {2}Ready\n {2}test·debug {4}Ready\n {2}test·release {2}Not used: release builds open live links\n {2}live·debug {4}Not used: debug builds open test links/);
    expect(ui.text).toContain('Certified: ready for live links in release builds and test links in debug builds.');
    expect(ui.text).not.toContain("What's left");
    expect(code).toBe(0);
  });

  it('not ready: Play key missing, Google says no on the test host; What\'s left by cell; --require exits 1', async () => {
    const app = androidApp({ sha256_cert_fingerprints: [UPLOAD] });
    server = await startMockServer({ apps: [app] });
    const dir = await composeProject();
    googleLinksAll(app);
    assetLinksVerdicts.set(`myapp.dev.ciz.to ${PKG} ${DEBUG}`, false);
    const { code, ui } = await doctor(dir, ['--require', 'test-debug']);
    expect(ui.text).toContain('! Android: the Play app signing key is probably missing (only your upload key is registered)');
    expect(ui.text).toContain("Play Console › your app › App integrity › App signing (in older menus: Setup › App signing) › App signing key certificate › SHA-256 (or search Play Console for 'App signing')");
    expect(ui.text).toContain("✗ Google doesn't link myapp.dev.ciz.to to com.example.myapplication");
    expect(ui.text).toContain('adb shell pm verify-app-links --re-verify com.example.myapplication');
    expect(ui.text).toContain("✗ test·debug: Google doesn't link myapp.dev.ciz.to to com.example.myapplication");
    expect(ui.text).toContain('Not certified: test·debug not ready.');
    expect(ui.text).toMatch(/What's left\n {2}Unblocks test·debug:\n {4}• Google doesn't link/);
    expect(ui.text).toContain('--require: test·debug is not ready.');
    expect(code).toBe(1);
  });

  it('a network error at Google is "not checked", never a failure', async () => {
    server = await startMockServer({ apps: [androidApp()] });
    const dir = await composeProject();
    const { code, ui } = await doctor(dir);
    expect(ui.text).toContain("- Google: myapp.ciz.to not checked  (Google's Digital Asset Links API didn't answer (fetch failed))");
    expect(ui.text).toContain('Not certified: live·release, test·debug not checked');
    expect(code).toBe(0);
  });

  it('iOS: Apple CDN out of date warns; ?mode=developer in Release fails; live·debug evaluated (Debug opens live links)', async () => {
    server = await startMockServer({ apps: [iosApp()] });
    const dir = copyFixture('ios-swiftui');
    const ui0 = new ScriptedUI([[/Show full diff/, false], [/^Apply\?/, true]]);
    expect(await main(['--cwd', dir, '--api-url', server.url, '--no-install', '--no-wait'], { ui: ui0, ...clock(), openBrowser: () => undefined })).toBe(0);
    appleCdnFiles.set('myapp.ciz.to', { applinks: { details: [{ appIDs: ['ABCDE12345.com.example.MyApp'], components: [] }] } });
    appleCdnFiles.set('go.acme.com', { applinks: { details: [] } });
    const ent = path.join(dir, 'MyApp/MyApp.entitlements');
    fs.writeFileSync(ent, fs.readFileSync(ent, 'utf8').replace('applinks:go.acme.com', 'applinks:go.acme.com?mode=developer'));
    const { ui } = await doctor(dir);
    expect(ui.text).toContain("✓ Apple's CDN lists ABCDE12345.com.example.MyApp for myapp.ciz.to");
    expect(ui.text).toContain("! Apple's copy of go.acme.com's file is out of date");
    expect(ui.text).toContain('delete the app and reinstall it from TestFlight or the App Store');
    expect(ui.text).toContain('✗ iOS Release: applinks:go.acme.com?mode=developer in a release configuration');
    expect(ui.text).toMatch(/live·debug {4}(Ready|Not ready|Ready with warnings)/);
  });
});

describe('doctor fixes', () => {
  it('--fix restores app links in project files and adds the release and Play keys; then the table reflects it', async () => {
    const app = androidApp({ sha256_cert_fingerprints: [] });
    server = await startMockServer({ apps: [app] });
    const dir = await composeProject();
    fs.rmSync(path.join(dir, 'app/src/debug/AndroidManifest.xml'));
    const { ui } = await doctor(dir, ['--fix', '--play-signing-sha256', PLAY.toLowerCase().replace(/:/g, '')]);
    expect(ui.text).toContain('doctor can fix');
    expect(ui.text).toMatch(/\+ new file {2}app\/src\/debug\/AndroidManifest\.xml/);
    expect(ui.text).toContain('+ Clikgate  Android app: add your release signing key (22:22:22…22:22) to the live signing keys');
    expect(ui.text).toContain('+ Clikgate  Android app: add the Play app signing key (11:22:33…EE:FF) to the live signing keys');
    expect(fs.readFileSync(path.join(dir, 'app/src/debug/AndroidManifest.xml'), 'utf8')).toContain('android:host="myapp.dev.ciz.to"');
    const patch = server.requests.find((r) => r.method === 'PATCH' && (r.body as Record<string, unknown>).sha256_cert_fingerprints);
    expect((patch!.body as { sha256_cert_fingerprints: string[] }).sha256_cert_fingerprints).toEqual([UPLOAD, PLAY]);
    expect(ui.text).toContain('After fixing:');
    expect(ui.text).toContain('✓ Android: myapp.dev.ciz.to in debug builds');
    expect(ui.text).toContain('✓ Android: your release key and 1 other key are registered');
  });

  it('offers "Fix these problems now?" in a terminal and asks for the Play key', async () => {
    const app = androidApp({ sha256_cert_fingerprints: [UPLOAD] });
    server = await startMockServer({ apps: [app] });
    const dir = await composeProject();
    fs.rmSync(path.join(dir, 'app/src/debug/AndroidManifest.xml'));
    const { ui } = await doctor(dir, [], [[/^Fix this problem now\?/, true], [/^Paste the app signing key/, PLAY]]);
    expect(ui.asked).toContain('Fix this problem now?');
    expect(ui.text).toContain("Play installs are signed with Play's app signing key.");
    expect(server.apps[0].sha256_cert_fingerprints).toEqual([UPLOAD, PLAY]);
    expect(ui.text).toContain('✓ Android: myapp.dev.ciz.to in debug builds');
  });

  it('declining changes nothing', async () => {
    server = await startMockServer({ apps: [androidApp()] });
    const dir = await composeProject();
    fs.rmSync(path.join(dir, 'app/src/debug/AndroidManifest.xml'));
    const patches = server.requests.filter((r) => r.method === 'PATCH').length;
    const { ui } = await doctor(dir, [], [[/^Fix /, false]]);
    expect(fs.existsSync(path.join(dir, 'app/src/debug/AndroidManifest.xml'))).toBe(false);
    expect(server.requests.filter((r) => r.method === 'PATCH').length).toBe(patches);
    expect(ui.text).toContain('(fix: npx @clikgate/setup doctor --fix)');
  });

  it('removing ?mode=developer and a test host from Release entitlements asks first', async () => {
    server = await startMockServer({ apps: [iosApp()] });
    const dir = copyFixture('ios-swiftui');
    const ui0 = new ScriptedUI([[/Show full diff/, false], [/^Apply\?/, true]]);
    await main(['--cwd', dir, '--api-url', server.url, '--no-install', '--no-wait'], { ui: ui0, ...clock(), openBrowser: () => undefined });
    const ent = path.join(dir, 'MyApp/MyApp.entitlements');
    const before = fs.readFileSync(ent, 'utf8');
    fs.writeFileSync(ent, before.replace('applinks:go.acme.com', 'applinks:go.acme.com?mode=developer').replace('</array>', '\t<string>applinks:myapp.dev.ciz.to</string>\n\t</array>'));
    let { ui } = await doctor(dir, ['--fix'], [[/^Remove /, false]]);
    expect(ui.asked.some((q) => q.startsWith('Remove remove test hosts and ?mode=developer from the Release entitlements'))).toBe(true);
    expect(fs.readFileSync(ent, 'utf8')).toContain('?mode=developer');
    ({ ui } = await doctor(dir, ['--fix'], [[/^Remove /, true]]));
    expect(applinksEntries(fs.readFileSync(ent, 'utf8'))).toEqual([{ host: 'myapp.ciz.to' }, { host: 'go.acme.com' }]);
    expect(ui.text).toContain('After fixing:');
  });
});

describe('platform verdicts', () => {
  const report = (extra: Record<string, unknown> = {}) => ({
    app: { package_name: PKG, bundle_id: 'com.example.MyApp', team_id: 'ABCDE12345', sha256_cert_fingerprints: [PLAY], test_sha256_cert_fingerprints: [DEBUG], ...extra },
    domains: [
      { hostname: 'acme.ciz.to', mode: 'live', aasa: { applies: true, served: true, contains_app: true }, assetlinks: { applies: true, served: true, contains_app: true } },
      { hostname: 'acme.dev.ciz.to', mode: 'test', aasa: { applies: true, served: true, contains_app: true }, assetlinks: { applies: true, served: true, contains_app: true } },
      { hostname: 'broken.acme.com', mode: 'live', assetlinks: { applies: true, served: false, contains_app: false } },
    ],
  });
  const answer = (fn: (url: URL) => Response | Promise<Response>) => (async (input: string | URL | Request) => fn(new URL(String(input)))) as typeof fetch;

  it('Google: release keys on live hosts, test keys on the test host for the debug app ID; hosts Clikgate found broken are skipped', async () => {
    const seen: string[] = [];
    const checks = await googleVerdictChecks(report() as never, { debugIds: ['com.example.myapplication.debug'] }, answer((u) => {
      seen.push(`${u.searchParams.get('source.web.site')} ${u.searchParams.get('target.android_app.package_name')} ${u.searchParams.get('target.android_app.certificate.sha256_fingerprint')}`);
      return Response.json(u.searchParams.get('source.web.site')!.includes('dev') ? {} : { linked: true });
    }));
    expect(seen).toEqual([`https://acme.ciz.to ${PKG} ${PLAY}`, `https://acme.dev.ciz.to com.example.myapplication.debug ${DEBUG}`]);
    expect(checks.map((x) => [x.id, x.status])).toEqual([
      ['google.assetlinks.acme.ciz.to', 'pass'],
      ['google.assetlinks.acme.dev.ciz.to', 'fail'],
    ]);
    const err = await googleVerdictChecks(report() as never, { debugIds: [] }, answer(() => new Response('quota', { status: 429 })));
    expect(err.map((x) => x.status)).toEqual(['skip', 'skip']);
    expect(err[0].detail).toContain('HTTP 429');
    const skipped = await googleVerdictChecks(report() as never, { debugIds: [] }, answer(() => Response.json({ linked: true })), { testHostSkip: 'just changed' });
    expect(skipped[1]).toMatchObject({ status: 'skip', detail: 'just changed' });
  });

  it('Apple CDN: lists the app → pass; missing or 404 → out of date; network error → skip; the test host is not checked', async () => {
    const appId = 'ABCDE12345.com.example.MyApp';
    expect((await appleCdnChecks(report() as never, answer(() => Response.json({ applinks: { details: [{ appIDs: [appId] }] } }))))[0]).toMatchObject({ id: 'apple.cdn.acme.ciz.to', status: 'pass' });
    expect((await appleCdnChecks(report() as never, answer(() => Response.json({ applinks: { details: [{ appID: 'X.other' }] } }))))[0].status).toBe('warn');
    expect((await appleCdnChecks(report() as never, answer(() => new Response('', { status: 404 }))))[0].detail).toBe("Apple hasn't fetched it yet");
    const net = await appleCdnChecks(report() as never, answer(() => Promise.reject(new TypeError('fetch failed'))));
    expect(net).toHaveLength(1);
    expect(net[0]).toMatchObject({ status: 'skip', detail: 'fetch failed' });
  });

  it('Play app signing: only the upload key → warn; both → pass; not readable → optional skip; debug-signed release → warn', () => {
    const only = playSigningCheck({ app: { sha256_cert_fingerprints: [UPLOAD] } }, { status: 'found', fingerprint: UPLOAD, keystore: 'k' });
    expect(only).toMatchObject({ status: 'warn', title: 'Android: the Play app signing key is probably missing (only your upload key is registered)' });
    expect(playSigningCheck({ app: { sha256_cert_fingerprints: [UPLOAD, PLAY] } }, { status: 'found', fingerprint: UPLOAD, keystore: 'k' }).status).toBe('pass');
    expect(playSigningCheck({ app: { sha256_cert_fingerprints: [PLAY] } }, { status: 'found', fingerprint: UPLOAD, keystore: 'k' }).title).toBe("Android: your release signing key isn't in Clikgate");
    expect(playSigningCheck({ app: { sha256_cert_fingerprints: [PLAY] } }, { status: 'unreadable', reason: 'no keystore' })).toMatchObject({ status: 'skip', optional: true, detail: 'no keystore' });
    expect(playSigningCheck({ app: { sha256_cert_fingerprints: [PLAY] } }, { status: 'debug' }).title).toBe('Android: release builds are signed with the debug key');
  });
});

describe('release signing', () => {
  const mod = (files: Record<string, string>): AndroidModule => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), 'clikgate-signing-'));
    for (const [f, t] of Object.entries(files)) {
      fs.mkdirSync(path.dirname(path.join(root, f)), { recursive: true });
      fs.writeFileSync(path.join(root, f), t);
    }
    return { gradleRoot: root, moduleDir: path.join(root, 'app'), buildFile: path.join(root, 'app', 'build.gradle'), kotlinDsl: false, applicationIds: [], flavors: false, mainManifest: '', sourceSetManifests: [] };
  };

  it("Flutter's key.properties", () => {
    const m = mod({
      'key.properties': 'storePassword=s3cret\nkeyPassword=s3cret\nkeyAlias=upload\nstoreFile=upload.jks\n',
      'app/upload.jks': 'x',
      'app/build.gradle': `def keystoreProperties = new Properties()
def keystorePropertiesFile = rootProject.file('key.properties')
android {
    signingConfigs {
        release {
            keyAlias keystoreProperties['keyAlias']
            keyPassword keystoreProperties['keyPassword']
            storeFile keystoreProperties['storeFile'] ? file(keystoreProperties['storeFile']) : null
            storePassword keystoreProperties['storePassword']
        }
    }
    buildTypes {
        release {
            signingConfig signingConfigs.release
        }
    }
}`,
    });
    expect(releaseSigning(m, {}, '/nonexistent')).toEqual({ keystore: path.join(m.moduleDir, 'upload.jks'), alias: 'upload', storePassword: 's3cret' });
  });

  it("React Native's gradle.properties, Kotlin DSL getByName, debug signing, nothing configured", () => {
    const rn = mod({
      'gradle.properties': 'MYAPP_UPLOAD_STORE_FILE=my-upload.keystore\nMYAPP_UPLOAD_KEY_ALIAS=my-key\nMYAPP_UPLOAD_STORE_PASSWORD=pw\n',
      'app/my-upload.keystore': 'x',
      'app/build.gradle': `android {
    signingConfigs {
        create("release") {
            storeFile = file(project.property("MYAPP_UPLOAD_STORE_FILE") as String)
            storePassword = findProperty("MYAPP_UPLOAD_STORE_PASSWORD") as String
            keyAlias = MYAPP_UPLOAD_KEY_ALIAS
        }
    }
    buildTypes {
        getByName("release") {
            signingConfig = signingConfigs.getByName("release")
        }
    }
}`,
    });
    expect(releaseSigning(rn, {}, '/nonexistent')).toMatchObject({ alias: 'my-key', storePassword: 'pw' });
    expect(releaseSigning(mod({ 'app/build.gradle': 'android { buildTypes { release { signingConfig signingConfigs.debug } } }' }))).toEqual({ status: 'debug' });
    expect(releaseSigning(mod({ 'app/build.gradle': 'android { buildTypes { release { minifyEnabled true } } }' }))).toMatchObject({ status: 'unreadable' });
    expect(evaluate('System.getenv("KS_PASS")', { files: {}, gradle: {}, env: { KS_PASS: 'e' } })).toBe('e');
  });
});

describe('fix helpers and steps', () => {
  it('editApplinks drops test hosts and ?mode=developer, keeping the rest', () => {
    const t = `<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
\t<key>com.apple.developer.associated-domains</key>
\t<array>
\t\t<string>applinks:acme.ciz.to?mode=developer</string>
\t\t<string>applinks:acme.dev.ciz.to</string>
\t\t<string>webcredentials:acme.com</string>
\t</array>
</dict>
</plist>
`;
    const out = editApplinks(t, { drop: (h) => h.endsWith('.dev.ciz.to'), plain: () => true });
    expect(out).toContain('<string>applinks:acme.ciz.to</string>');
    expect(out).not.toContain('dev.ciz.to');
    expect(out).toContain('webcredentials:acme.com');
  });

  it('every failing check has steps with exact paths and a way to confirm', () => {
    const ctx = { platform: 'flutter' as const, androidPackage: PKG };
    expect(guideFor(c('clikgate.ios.team_id', 'fail'), ctx)).toEqual(expect.arrayContaining([expect.stringContaining('Connect › Apps › your app › Identifiers and store links › Apple Team ID')]));
    expect(guideFor(c('clikgate.domain.go.acme.com.assetlinks', 'fail', { code: 'domain_not_active' }), ctx)![0]).toBe('In the dashboard open Connect › Branded domains › go.acme.com.');
    expect(guideFor(c('sdk.key.release', 'warn'), ctx)![1]).toContain("kReleaseMode ? 'cg_sdk_live_…' : 'cg_sdk_test_…'");
    expect(guideFor(c('clikgate.android.test_build_url', 'warn'), ctx)![0]).toContain('Connect › Apps › your app › Test builds › Test build link');
    expect(guideFor(c('sdk.dependency', 'pass'), ctx)).toBeUndefined();
    for (const id of ['sdk.dependency', 'android.release_no_test_domain', 'clikgate.android.fingerprints', 'clikgate.android.link_subdomain', 'apple.cdn.acme.ciz.to', 'google.assetlinks.acme.ciz.to', 'live.first_event']) {
      const steps = guideFor(c(id, id === 'live.first_event' || id.startsWith('apple') ? 'warn' : 'fail'), ctx)!;
      expect(steps.length, id).toBeGreaterThan(1);
      expect(steps.join(' '), id).toMatch(/doctor/);
    }
  });
});

describe('doctor in CI with an API key', () => {
  const KEY = 'cg_live_SECRETkey123456';

  async function json(dir: string, args: string[]): Promise<{ code: number; report: DoctorReport; out: string }> {
    let out = '';
    const spy = vi.spyOn(process.stdout, 'write').mockImplementation((chunk: string | Uint8Array) => {
      out += chunk.toString();
      return true;
    });
    try {
      const code = await main(['doctor', '--json', '--no-wait', '--cwd', dir, '--api-url', server!.url, ...args], { ui: new ScriptedUI([], false), releaseFingerprint: () => ({ status: 'found', fingerprint: UPLOAD, keystore: 'k' }), debugFingerprint: () => DEBUG });
      return { code, report: JSON.parse(out) as DoctorReport, out };
    } finally {
      spy.mockRestore();
    }
  }
  afterEach(() => vi.unstubAllEnvs());

  it('--api-key / CLIKGATE_API_KEY: SDK keys and sign-in tokens are refused without echoing them; doctor only', () => {
    expect(parseArgs(['doctor', '--api-key', KEY]).apiKey).toBe(KEY);
    expect(() => parseArgs(['doctor', '--api-key', 'cg_sdk_test_abc123'])).toThrow(/SDK key.*apps:read.*Developers › API keys & clients/);
    try {
      parseArgs(['doctor', '--api-key', 'cg_sdk_test_abc123']);
    } catch (e) {
      expect((e as Error).message).not.toContain('abc123');
    }
    expect(() => parseArgs(['--api-key', KEY])).toThrow(/doctor only/);
  });

  it('--json with CLIKGATE_API_KEY checks Clikgate, certifies, and --require passes; the key is never printed', async () => {
    const app = androidApp();
    server = await startMockServer({ apps: [app], apiKeys: { [KEY]: ['apps:read'] } });
    const dir = await composeProject();
    googleLinksAll(app);
    vi.stubEnv('CLIKGATE_API_KEY', KEY);
    const before = server.requests.length;
    const { code, report, out } = await json(dir, ['--require', 'live-release,test-debug']);
    expect(validate(report), JSON.stringify(validate.errors)).toBe(true);
    expect(report.checks.some((x) => x.id === 'clikgate.signed_in')).toBe(false);
    expect(report.readiness).toMatchObject({ certified: true, headline: 'Certified: ready for live links in release builds and test links in debug builds.' });
    expect(code).toBe(0);
    expect(out).not.toContain('SECRETkey');
    expect(server.requests.slice(before).filter((r) => r.path.startsWith('/v1/cli/setup-check')).length).toBeGreaterThan(0);
    expect(server.requests.slice(before).filter((r) => r.path.startsWith('/v1/cli/setup-check')).every((r) => r.auth === `Bearer ${KEY}`)).toBe(true);
  });

  it('a key without apps:read, or a refused key, is a failing check with the scope and where to create one', async () => {
    server = await startMockServer({ apps: [androidApp()], apiKeys: { [KEY]: ['links:write'] } });
    const dir = await composeProject();
    let r = await json(dir, ['--api-key', KEY, '--require', 'live-release']);
    const c = r.report.checks.find((x) => x.id === 'clikgate.api_key')!;
    expect(c).toMatchObject({ status: 'fail', title: "The API key cg_live_SECR… can't read your apps: it needs the apps:read scope" });
    expect(c.steps![0]).toContain('Developers › API keys & clients › Create API key');
    expect(c.steps![0]).toContain('"View apps" (apps:read)');
    expect(c.steps![1]).toContain('Manage apps and SDK keys');
    expect(r.report.readiness!.cells[0].failing).toContain(c.title);
    expect(r.code).toBe(1);
    expect(r.out).not.toContain('SECRETkey');
    r = await json(dir, ['--api-key', 'cg_live_unknownkey99']);
    expect(r.report.checks.find((x) => x.id === 'clikgate.api_key')?.title).toBe('Clikgate refused the API key cg_live_unkn…');
    vi.stubEnv('CLIKGATE_API_KEY', 'cg_sdk_test_zzz');
    const ui = new ScriptedUI([], false);
    expect(await main(['doctor', '--no-wait', '--cwd', dir, '--api-url', server.url], { ui })).toBe(1);
    expect(ui.text).toContain('CLIKGATE_API_KEY is an SDK key');
  });

  it('--fix with an API key outside a terminal updates Clikgate but leaves project files alone (they need --yes)', async () => {
    server = await startMockServer({ apps: [androidApp({ sha256_cert_fingerprints: [PLAY] })], apiKeys: { [KEY]: ['apps:manage'] } });
    const dir = await composeProject();
    fs.rmSync(path.join(dir, 'app/src/debug/AndroidManifest.xml'));
    const ui = new ScriptedUI([], false);
    await main(['doctor', '--fix', '--no-wait', '--cwd', dir, '--api-url', server.url, '--api-key', KEY], { ui, releaseFingerprint: () => ({ status: 'found', fingerprint: UPLOAD, keystore: 'k' }), debugFingerprint: () => DEBUG });
    expect(ui.text).toContain('Using the API key cg_live_SECR… (--api-key).');
    expect(ui.text).toContain('Project files not changed (they need a terminal or --yes): app/src/debug/AndroidManifest.xml');
    expect(fs.existsSync(path.join(dir, 'app/src/debug/AndroidManifest.xml'))).toBe(false);
    expect(server.apps[0].sha256_cert_fingerprints).toEqual([PLAY, UPLOAD]);
    expect(ui.text).not.toContain('SECRETkey');
    const ui2 = new ScriptedUI([], false);
    await main(['doctor', '--fix', '--yes', '--no-wait', '--cwd', dir, '--api-url', server.url, '--api-key', KEY], { ui: ui2, releaseFingerprint: () => ({ status: 'found', fingerprint: UPLOAD, keystore: 'k' }), debugFingerprint: () => DEBUG });
    expect(fs.existsSync(path.join(dir, 'app/src/debug/AndroidManifest.xml'))).toBe(true);
  });

  it('--fix with a read-only key (apps:read) checks but leaves Clikgate unchanged, naming the scope --fix needs', async () => {
    server = await startMockServer({ apps: [androidApp({ sha256_cert_fingerprints: [PLAY] })], apiKeys: { [KEY]: ['apps:read'] } });
    const dir = await composeProject();
    const ui = new ScriptedUI([], false);
    await main(['doctor', '--fix', '--no-wait', '--cwd', dir, '--api-url', server.url, '--api-key', KEY], { ui, releaseFingerprint: () => ({ status: 'found', fingerprint: UPLOAD, keystore: 'k' }), debugFingerprint: () => DEBUG });
    expect(ui.text).toContain("can't change apps (--fix needs the apps:manage scope: Developers › API keys & clients › Create API key › Scopes › Manage apps and SDK keys)");
    expect(server.apps[0].sha256_cert_fingerprints).toEqual([PLAY]);
    expect(ui.text).not.toContain('SECRETkey');
  });
});
