import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import { describe, expect, it, vi } from 'vitest';
import type { DoctorReport } from '../src/doctor';
import { main } from '../src/index';
import { configKeyChecks, configKeys } from '../src/keyConfig';
import { ScriptedUI, copyFixture } from './helpers';

const TEST = 'cg_sdk_test_DEVsecret123';
const LIVE = 'cg_sdk_live_PRODsecret456';

function project(files: Record<string, string>): string {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'clikgate-keys-'));
  for (const [f, text] of Object.entries(files)) {
    fs.mkdirSync(path.dirname(path.join(dir, f)), { recursive: true });
    fs.writeFileSync(path.join(dir, f), text);
  }
  return dir;
}

const config = (key: string) => JSON.stringify({ API_URL: 'https://api.example.com', CLIKGATE_ANDROID_SDK_KEY: key, CLIKGATE_IOS_SDK_KEY: key });
const MAKEFILE = [
  'run:\n\tfvm flutter run --dart-define-from-file=assets/secrets/app_config.json',
  'apk-dev:\n\tfvm flutter build apk --dart-define-from-file=assets/secrets/app_config_dev.json',
  'aab:\n\tfvm flutter build appbundle --release --dart-define-from-file=assets/secrets/app_config_prod.json',
].join('\n');

describe('SDK keys in config files (--dart-define-from-file, .env)', () => {
  it('a prod config with the test key: release builds use the test key, naming the file, key masked', () => {
    const dir = project({ 'assets/secrets/app_config_dev.json': config(TEST), 'assets/secrets/app_config_prod.json': config(TEST), Makefile: MAKEFILE });
    const checks = configKeyChecks(configKeys(dir));
    expect(checks).toHaveLength(1);
    expect(checks[0]).toMatchObject({ id: 'sdk.key.release', status: 'warn', blocking: true, cells: ['live-release'] });
    expect(checks[0].detail).toContain('assets/secrets/app_config_prod.json (release, from its name) has cg_sdk_test_DEVs…');
    expect(checks[0].fix).toBe('Put the live key (cg_sdk_live_…) in assets/secrets/app_config_prod.json.');
    expect(JSON.stringify(checks)).not.toContain('secret123');
  });

  it('live key in the prod file and test key in the dev file passes', () => {
    const dir = project({ 'assets/secrets/app_config_dev.json': config(TEST), 'assets/secrets/app_config_prod.json': config(LIVE) });
    const [c] = configKeyChecks(configKeys(dir));
    expect(c).toMatchObject({ id: 'sdk.key', status: 'pass', title: 'SDK keys: live key in release builds, test key in debug builds' });
    expect(c.detail).not.toMatch(/secret(123|456)/);
  });

  it('a dev .env with the live key: debug builds use the live key', () => {
    const dir = project({ '.env.development': `CLIKGATE_SDK_KEY=${LIVE}\n`, '.env.production': `CLIKGATE_SDK_KEY=${LIVE}\n` });
    const checks = configKeyChecks(configKeys(dir));
    expect(checks.map((c) => c.id)).toEqual(['sdk.key.debug']);
    expect(checks[0].fix).toBe('Put the test key (cg_sdk_test_…) in .env.development.');
  });

  it('a file whose name says nothing gets its build from the scripts and VS Code launch configurations', () => {
    const dir = project({
      'clikgate.json': config(TEST),
      'keys/local.json': config(TEST),
      Makefile: 'store:\n\tflutter build appbundle --dart-define-from-file=clikgate.json\n',
      '.vscode/launch.json': '{ // comments are fine\n "configurations": [{ "name": "App", "flutterMode": "debug", "args": ["--dart-define-from-file=keys/local.json"] }] }',
    });
    const found = configKeys(dir);
    expect(found.find((c) => c.file === 'clikgate.json')).toMatchObject({ build: 'release', reason: expect.stringContaining('Makefile: flutter build appbundle') });
    expect(found.find((c) => c.file === 'keys/local.json')).toMatchObject({ build: 'debug', reason: 'its name' });
    expect(configKeyChecks(found)[0]).toMatchObject({ id: 'sdk.key.release' });
    const launchOnly = project({ 'settings.json': config(LIVE), '.vscode/launch.json': '{"configurations":[{"name":"Store","flutterMode":"release","toolArgs":["--dart-define-from-file","settings.json"]}]}' });
    expect(configKeys(launchOnly)[0]).toMatchObject({ build: 'release', reason: '.vscode/launch.json: "Store" (release mode)' });
  });

  it("files doctor can't place, or only test keys, are a warning; no keys at all is no check", () => {
    const dir = project({ 'clikgate.json': config(TEST), 'other.json': config(LIVE) });
    expect(configKeyChecks(configKeys(dir))[0]).toMatchObject({ id: 'sdk.key', status: 'warn', title: "SDK keys found in config files, but doctor can't tell which build uses each" });
    const onlyTest = project({ 'config_dev.json': config(TEST) });
    expect(configKeyChecks(configKeys(onlyTest))[0].title).toBe('SDK keys: only test keys found, so release builds would count as test');
    expect(configKeyChecks(configKeys(project({ 'package.json': `{"x":"${TEST}"}`, 'a.json': '{}' })))).toEqual([]);
  });

  it('doctor reports it for a Flutter app that reads its key from --dart-define', async () => {
    const dir = copyFixture('flutter');
    fs.appendFileSync(path.join(dir, 'pubspec.yaml'), '');
    const pubspec = fs.readFileSync(path.join(dir, 'pubspec.yaml'), 'utf8');
    if (!/clikgate_flutter/.test(pubspec)) fs.writeFileSync(path.join(dir, 'pubspec.yaml'), pubspec.replace(/dependencies:\n/, 'dependencies:\n  clikgate_flutter: ^2.1.8\n'));
    const mainDart = path.join(dir, 'lib/main.dart');
    fs.writeFileSync(
      mainDart,
      fs.readFileSync(mainDart, 'utf8').replace(
        'void main() {',
        "void main() {\n  Clikgate.configure(sdkKey: const String.fromEnvironment('CLIKGATE_ANDROID_SDK_KEY'));",
      ),
    );
    fs.mkdirSync(path.join(dir, 'assets/secrets'), { recursive: true });
    fs.writeFileSync(path.join(dir, 'assets/secrets/app_config_dev.json'), config(TEST));
    fs.writeFileSync(path.join(dir, 'assets/secrets/app_config_prod.json'), config(TEST));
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
    const report = JSON.parse(out) as DoctorReport;
    const key = report.checks.find((c) => c.id === 'sdk.key.release')!;
    expect(key).toMatchObject({ status: 'warn', blocking: true, title: 'Release builds use the test SDK key' });
    expect(key.steps![1]).toBe("Put the live key (cg_sdk_live_…) in assets/secrets/app_config_prod.json. Keep the test key in the debug build's file.");
    expect(report.readiness!.cells[0]).toMatchObject({ cell: 'live-release', status: 'not_ready' });
    expect(out).not.toContain('secret123');
  });
});
