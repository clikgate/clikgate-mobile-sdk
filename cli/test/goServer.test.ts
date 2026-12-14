import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import Ajv2020 from 'ajv/dist/2020';
import { describe, expect, it, vi } from 'vitest';
import type { DoctorReport } from '../src/doctor';
import { detect } from '../src/detect';
import { detectGoServer, GO_DOCS_URL, GO_INSTALL, GO_QUICK_START } from '../src/goServer';
import { main } from '../src/index';
import { detectWebsiteIn } from '../src/website';
import { OFFLINE, ScriptedUI, copyFixture, snapshotTree } from './helpers';

const schema = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'schema', 'doctor-report.schema.json'), 'utf8'));
const validate = new Ajv2020({ strict: true, allErrors: true }).compile(schema);

const GO_MOD = 'module example.com/acme-api\n\ngo 1.22\n';
const MAIN_GO = 'package main\n\nimport "net/http"\n\nfunc main() {\n\tmux := http.NewServeMux()\n\thttp.ListenAndServe(":8080", mux)\n}\n';

function project(files: Record<string, string>): string {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'clikgate-go-'));
  for (const [f, text] of Object.entries(files)) {
    fs.mkdirSync(path.dirname(path.join(dir, f)), { recursive: true });
    fs.writeFileSync(path.join(dir, f), text);
  }
  return dir;
}

function goProject(): string {
  return project({ 'go.mod': GO_MOD, 'main.go': MAIN_GO, 'templates/base.html': '<html>\n  <head>\n  </head>\n</html>\n' });
}

function expectGoGuide(text: string): void {
  expect(text).toContain('Found a Go server project (go.mod, module example.com/acme-api).');
  expect(text).toContain(`  ${GO_INSTALL}`);
  expect(text).toContain('go get github.com/clikgate/clikgate-go');
  expect(text).toContain('Go 1.22 or later');
  expect(text).toContain('import "github.com/clikgate/clikgate-go"');
  for (const l of GO_QUICK_START) expect(text).toContain(`  ${l}`);
  expect(text).toContain('  client, err := clikgate.New()');
  expect(text).toContain('  err = client.Goal(ctx, "account_opened", clikgate.GoalOptions{Reference: "APP-55231"})');
  expect(text).toContain('  defer client.Close(ctx)');
  // the same order as the Go README: New, defer Close, then Goal
  expect(text.indexOf('  defer client.Close(ctx)')).toBeLessThan(text.indexOf('  err = client.Goal('));
  expect(text.indexOf('  client, err := clikgate.New()')).toBeLessThan(text.indexOf('  defer client.Close(ctx)'));
  expect(text).toContain('CLIKGATE_API_KEY');
  expect(text).toContain('cg_live_… or cg_test_…');
  expect(text).toContain('Docs: https://clikgate.com/docs/sdks/go');
  expect(text).not.toContain('No app project found');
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

describe('Go server detection', () => {
  it('go.mod in the folder, with its module path', () => {
    const dir = goProject();
    expect(detectGoServer(dir)).toEqual({ root: dir, module: 'example.com/acme-api' });
    expect(detect(dir)).toEqual([]); // not an app project
  });
  it('a quoted module path and a go.mod without one', () => {
    expect(detectGoServer(project({ 'go.mod': 'module "example.com/quoted" // the API\n' }))?.module).toBe('example.com/quoted');
    const bare = project({ 'go.mod': 'go 1.22\n' });
    expect(detectGoServer(bare)).toEqual({ root: bare });
  });
  it('a few folders down (monorepos), never in vendor/ or testdata/', () => {
    const dir = project({ 'README.md': '# acme\n', 'services/api/go.mod': GO_MOD });
    expect(detectGoServer(dir)?.root).toBe(path.join(dir, 'services', 'api'));
    expect(detectGoServer(project({ 'vendor/example.com/lib/go.mod': GO_MOD, 'pkg/testdata/go.mod': GO_MOD }))).toBeUndefined();
    expect(detectGoServer(project({ 'main.go': MAIN_GO }))).toBeUndefined();
  });
  it('the website command recognises a Go server', () => {
    expect(detectWebsiteIn(goProject()).map((c) => [c.server, c.evidence])).toEqual([['go', 'go.mod']]);
  });
});

describe('doctor in a Go server project', () => {
  it('shows the Go install, quick start and docs; exit 0; no file changed', async () => {
    const dir = goProject();
    const before = snapshotTree(dir);
    const ui = new ScriptedUI([], false);
    expect(await main(['doctor', '--cwd', dir], { ui })).toBe(0);
    expect(ui.text).toContain('Clikgate doctor: Go server project');
    expectGoGuide(ui.text);
    expect(ui.text).toContain('The setup command sets up Flutter, React Native, Expo, Android and iOS app projects and websites. In a Go server project it changes nothing');
    expect(snapshotTree(dir)).toEqual(before);
  });
  it('in a terminal: asks nothing, never signs in, changes nothing (also with --fix)', async () => {
    const dir = goProject();
    const before = snapshotTree(dir);
    const ui = new ScriptedUI([], true);
    expect(await main(['doctor', '--cwd', dir, '--fix'], { ui })).toBe(0);
    expect(ui.asked).toEqual([]);
    expect(ui.text).toContain('--fix: nothing to fix in a Go server project.');
    expectGoGuide(ui.text);
    expect(snapshotTree(dir)).toEqual(before);
  });
  it('--json: a valid report with the Go server check and the install and quick start as next steps', async () => {
    const dir = goProject();
    const { code, report } = await doctorJson(dir);
    expect(code).toBe(0);
    expect(validate(report)).toBe(true);
    expect(report.project).toEqual({ path: dir, platform: null });
    expect(report.ok).toBe(true);
    expect(report.checks).toEqual([expect.objectContaining({ id: 'project.go_server', group: 'project', status: 'pass', doc_url: GO_DOCS_URL })]);
    const steps = report.next_steps.map((n) => n.message).join('\n');
    expect(steps).toContain(GO_INSTALL);
    for (const l of GO_QUICK_START) expect(steps).toContain(l);
    expect(steps).toContain('CLIKGATE_API_KEY');
    expect(report.next_steps.every((n) => n.doc_url === GO_DOCS_URL)).toBe(true);
  });
  it('--require: no readiness cell is ready without an app project (exit 1)', async () => {
    const ui = new ScriptedUI([], false);
    expect(await main(['doctor', '--cwd', goProject(), '--require', 'live-release'], { ui })).toBe(1);
    expect(ui.text).toContain('this folder has no app project');
  });
  it('--platform skips the Go guidance: the folder is checked as that app project', async () => {
    const ui = new ScriptedUI([], false);
    await main(['doctor', '--cwd', goProject(), '--platform', 'flutter'], { ui });
    expect(ui.text).not.toContain('Found a Go server project');
  });
  it('an app and go.mod in the same folder: the app is checked, with the Go note', async () => {
    const dir = copyFixture('flutter');
    fs.writeFileSync(path.join(dir, 'go.mod'), GO_MOD);
    expect(await main(['--cwd', dir, ...OFFLINE], { ui: new ScriptedUI() })).toBe(0);
    const ui = new ScriptedUI([], false);
    await main(['doctor', '--cwd', dir], { ui });
    expect(ui.text).toContain('Clikgate doctor: Flutter project');
    expect(ui.text).toContain('Also found a Go server project (go.mod, module example.com/acme-api)');
    expect(fs.readFileSync(path.join(dir, 'go.mod'), 'utf8')).toBe(GO_MOD);
  });
});

describe('setup in a Go server project', () => {
  it('shows the same guidance instead of "No app project found" and writes nothing', async () => {
    for (const [extra, interactive] of [[['--yes'], false], [[], true], [OFFLINE, false]] as const) {
      const dir = goProject();
      const before = snapshotTree(dir);
      const ui = new ScriptedUI([], interactive);
      expect(await main(['--cwd', dir, ...extra], { ui })).toBe(0);
      expectGoGuide(ui.text);
      expect(ui.text).toContain('npx @clikgate/setup website');
      expect(ui.asked).toEqual([]);
      expect(snapshotTree(dir)).toEqual(before);
      expect(fs.existsSync(path.join(dir, '.clikgate-setup-backup'))).toBe(false);
    }
  });
  it('a folder with neither an app nor go.mod still fails as before', async () => {
    const ui = new ScriptedUI();
    expect(await main(['--cwd', project({ 'README.md': '# notes\n' }), ...OFFLINE], { ui })).toBe(1);
    expect(ui.text).toContain('No app project found');
  });
});

describe('monorepo with an app and a Go server', () => {
  function monorepo(): string {
    const dir = copyFixture('monorepo');
    fs.mkdirSync(path.join(dir, 'services', 'api'), { recursive: true });
    fs.writeFileSync(path.join(dir, 'services', 'api', 'go.mod'), GO_MOD);
    fs.writeFileSync(path.join(dir, 'services', 'api', 'main.go'), MAIN_GO);
    return dir;
  }
  it('setup sets up the app, adds a one-line Go note and leaves the Go server alone', async () => {
    const dir = monorepo();
    const goBefore = snapshotTree(path.join(dir, 'services'));
    const appBefore = snapshotTree(path.join(dir, 'apps', 'mobile'));
    const ui = new ScriptedUI();
    expect(await main(['--cwd', dir, ...OFFLINE], { ui })).toBe(0);
    expect(ui.text).toContain('Found a React Native project in apps/mobile.');
    const notes = ui.lines.filter((l) => l.includes('Go server project'));
    expect(notes).toEqual([
      `Also found a Go server project (services/api/go.mod, module example.com/acme-api): add the Clikgate Go SDK there with \`${GO_INSTALL}\` (${GO_DOCS_URL}); the setup command doesn't change it.`,
    ]);
    expect(snapshotTree(path.join(dir, 'apps', 'mobile'))).not.toEqual(appBefore);
    expect(snapshotTree(path.join(dir, 'services'))).toEqual(goBefore);
  });
  it('doctor checks the app and notes the Go server; --json keeps the app report', async () => {
    const dir = monorepo();
    expect(await main(['--cwd', dir, ...OFFLINE], { ui: new ScriptedUI() })).toBe(0);
    const ui = new ScriptedUI([], false);
    await main(['doctor', '--cwd', dir], { ui });
    expect(ui.text).toContain('Clikgate doctor: React Native project');
    expect(ui.text).toContain('Also found a Go server project (services/api/go.mod');
    const { report } = await doctorJson(dir);
    expect(validate(report)).toBe(true);
    expect(report.project.platform).toBe('react-native');
    expect(report.checks.some((c) => c.id === 'project.go_server')).toBe(false);
    expect(report.next_steps.some((n) => n.message.includes(GO_INSTALL))).toBe(true);
  });
});

describe('website command in a Go server project', () => {
  it('prints the go get line, the keep handler and the tag; changes no files', async () => {
    const dir = goProject();
    const before = snapshotTree(dir);
    const ui = new ScriptedUI([], false);
    expect(await main(['website', '--cwd', dir, '--web-key', 'cgw_test_abc123', '--yes'], { ui })).toBe(0);
    expect(ui.text).toContain('Found a Go website (go.mod).');
    expect(ui.text).toContain('go get github.com/clikgate/clikgate-go');
    expect(ui.text).toContain('client.ClickIDs.KeepHandler(clikgate.KeepOptions{})');
    expect(ui.text).toContain('mux.Handle("/cg/keep", keep)');
    expect(ui.text).toContain('data-web-key="cgw_test_abc123"');
    expect(snapshotTree(dir)).toEqual(before);
  });
  it('in a terminal it doesn\'t ask whether the route exists, and still changes nothing', async () => {
    const dir = goProject();
    fs.writeFileSync(path.join(dir, 'templates', 'base.html'), '<html>\n  <head>\n    <script src="https://sdk.clikgate.com/v1/static/clikgate.js" data-web-key="cgw_test_abc123" async></script>\n  </head>\n</html>\n');
    const before = snapshotTree(dir);
    const ui = new ScriptedUI([[/already got/, true], [/Apply\?/, true]], true);
    expect(await main(['website', '--cwd', dir], { ui })).toBe(0);
    expect(ui.asked.some((q) => /already got/.test(q))).toBe(false);
    expect(ui.text).toContain('add data-server-endpoint="/cg/keep" to the Clikgate script tag');
    expect(snapshotTree(dir)).toEqual(before);
  });
  it('--website-server go is accepted', async () => {
    const ui = new ScriptedUI([], false);
    expect(await main(['website', '--cwd', project({ 'index.html': '<html><head></head></html>\n' }), '--website-server', 'go', '--web-key', 'cgw_test_abc123', '--dry-run'], { ui })).toBe(0);
    expect(ui.text).toContain('KeepHandler');
  });
});
