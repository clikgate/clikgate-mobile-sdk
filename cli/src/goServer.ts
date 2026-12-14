import * as path from 'node:path';
import { API_KEY_ENV, SERVER_SDK } from './constants';
import { readIfExists, rel, walk } from './fsutil';

/**
 * Go server projects (`go.mod`). The setup command sets up app projects and websites; for a Go server it only
 * recognises the project and shows how to add the Clikgate Go SDK. It never changes a file in a Go project.
 */

export const GO_DOCS_URL = 'https://clikgate.com/docs/sdks/go';
export const GO_MIN_VERSION = '1.22';
export const GO_INSTALL = `go get ${SERVER_SDK.go}`;
export const GO_QUICK_START = [
  'client, err := clikgate.New()',
  'err = client.Goal(ctx, "account_opened", clikgate.GoalOptions{Reference: "APP-55231"})',
  'defer client.Close(ctx)',
] as const;

export interface GoServer {
  /** The folder that holds go.mod. */
  root: string;
  /** The module path from go.mod's `module` line, when it has one. */
  module?: string;
}

/** Folders a Go project's own go.mod is never in (vendored and test copies of other modules). */
const GO_SKIP = new Set(['vendor', 'testdata', 'third_party']);

function goModIn(dir: string): GoServer | undefined {
  const text = readIfExists(path.join(dir, 'go.mod'));
  if (text === undefined) return undefined;
  const m = /^\s*module\s+("?)([^\s"]+)\1\s*(?:\/\/.*)?$/m.exec(text);
  return { root: dir, ...(m ? { module: m[2] } : {}) };
}

/** go.mod in the folder; when it isn't there, the nearest one a few folders down (monorepos: backend/, services/api…). */
export function detectGoServer(cwd: string, maxDepth = 3): GoServer | undefined {
  const here = goModIn(cwd);
  if (here) return here;
  let found: GoServer | undefined;
  walk(cwd, maxDepth, (dir) => {
    if (found || dir === cwd) return;
    if (rel(cwd, dir).split('/').some((n) => GO_SKIP.has(n))) return;
    found = goModIn(dir);
  });
  return found;
}

function where(cwd: string, go: GoServer): string {
  const r = rel(cwd, go.root);
  return r ? `${r}/go.mod` : 'go.mod';
}

/** "a Go server project (go.mod, module example.com/api)". */
export function describeGoServer(cwd: string, go: GoServer): string {
  return `a Go server project (${where(cwd, go)}${go.module ? `, module ${go.module}` : ''})`;
}

/** The install, quick start, key and docs lines, shown for a Go server project. */
export function goGuideLines(): string[] {
  return [
    `Install the Clikgate Go SDK (Go ${GO_MIN_VERSION} or later):`,
    `  ${GO_INSTALL}`,
    '',
    `Quick start (import "${SERVER_SDK.go}"):`,
    ...GO_QUICK_START.map((l) => `  ${l}`),
    '',
    `clikgate.New() reads the API key from the ${API_KEY_ENV} environment variable. Use a server API key (cg_live_… or cg_test_…, from Developers › API keys & clients) and keep it on your server only: never in an app, a web page or your code.`,
    `Docs: ${GO_DOCS_URL}`,
  ];
}

/** One line for a monorepo whose app was set up and that also has a Go server. */
export function goServerNote(cwd: string, go: GoServer): string {
  return `Also found ${describeGoServer(cwd, go)}: add the Clikgate Go SDK there with \`${GO_INSTALL}\` (${GO_DOCS_URL}); the setup command doesn't change it.`;
}

/** The same guidance as doctor --json next steps. */
export function goNextSteps(): { message: string; doc_url: string | null }[] {
  return [
    { message: `Install the Clikgate Go SDK (Go ${GO_MIN_VERSION} or later): ${GO_INSTALL}`, doc_url: GO_DOCS_URL },
    { message: `Quick start (import "${SERVER_SDK.go}"): ${GO_QUICK_START.join('; ')}`, doc_url: GO_DOCS_URL },
    { message: `Keep the server API key (cg_live_… or cg_test_…) in the ${API_KEY_ENV} environment variable on your server only; clikgate.New() reads it from there.`, doc_url: GO_DOCS_URL },
  ];
}
