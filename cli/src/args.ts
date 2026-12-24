import { setupCommand, setupSubcommand } from './command';
import { isHttpsUrl } from './testBuilds';
import { normaliseFingerprint } from './keytool';
import { API_KEY, API_KEY_ENV, PLAY_SIGNING_PATH, apiKeyProblem } from './constants';
import { parseCells, type Cell } from './readiness';
import { parseSigning, type SigningOptions } from './signing/options';

export type Platform = 'flutter' | 'react-native' | 'expo' | 'android' | 'ios';
export const PLATFORMS: Platform[] = ['flutter', 'react-native', 'expo', 'android', 'ios'];

/** Website servers the `website` command recognises. */
export type WebsiteServer = 'nextjs' | 'express' | 'laravel' | 'django' | 'spring-boot' | 'aspnet-core' | 'go' | 'wordpress' | 'shopify';
export const WEBSITE_SERVERS: WebsiteServer[] = ['nextjs', 'express', 'laravel', 'django', 'spring-boot', 'aspnet-core', 'go', 'wordpress', 'shopify'];

export interface Options {
  command: 'setup' | 'doctor' | 'website' | 'signing';
  dryRun: boolean;
  yes: boolean;
  cwd: string;
  platform?: Platform;
  app?: string;
  sdkKey?: string;
  domains?: string[];
  json: boolean;
  apiUrl?: string;
  /** website: the server framework (`none`: no server of its own), instead of detecting or asking. */
  websiteServer?: WebsiteServer | 'none';
  /** website: the publishable web key (`cgw_test_…` / `cgw_live_…`) for a new script tag. */
  webKey?: string;
  color?: boolean;
  verbose: boolean;
  version: boolean;
  help: boolean;
  /** Extra (documented) flags: skip the package install / the doctor live-event wait. */
  install: boolean;
  wait: boolean;
  /** doctor: apply the safe additions (this computer's debug key and debug app IDs) to Clikgate. */
  fix: boolean;
  /** setup: where teammates get the test build, for every app (`all`) or per platform. */
  testBuildUrl?: { all?: string; android?: string; ios?: string };
  /** doctor: exit 1 unless these readiness cells are ready. */
  require?: Cell[];
  /** doctor --require: warnings count as not ready. */
  strict: boolean;
  /** doctor --fix: the Play app signing key's SHA-256, added to the app's live signing keys. */
  playSigningSha256?: string;
  /** doctor: a secret API key instead of signing in (CI); signing revoke and dev: the server API key. Never printed. */
  apiKey?: string;
  /** The `signing` command's own options. */
  signing?: SigningOptions;
  /** setup: add (true) or leave out (false) the Clikgate Engage package with in-app messages, instead of asking. */
  inAppMessages?: boolean;
}

export class UsageError extends Error {}

const BOOLEAN: Record<string, keyof Options> = {
  '--dry-run': 'dryRun',
  '--yes': 'yes',
  '-y': 'yes',
  '--json': 'json',
  '--verbose': 'verbose',
  '--version': 'version',
  '-v': 'version',
  '--help': 'help',
  '-h': 'help',
  '--fix': 'fix',
  '--strict': 'strict',
};
const VALUE = new Set(['--cwd', '--platform', '--app', '--sdk-key', '--domain', '--api-url', '--website-server', '--web-key', '--test-build-url', '--require', '--play-signing-sha256', '--api-key']);

export function parseArgs(argv: string[], cwd = process.cwd()): Options {
  const o: Options = {
    command: 'setup',
    dryRun: false,
    yes: false,
    cwd,
    json: false,
    verbose: false,
    version: false,
    help: false,
    install: true,
    wait: true,
    fix: false,
    strict: false,
  };
  let sawCommand = false;
  for (let i = 0; i < argv.length; i++) {
    let arg = argv[i];
    let inline: string | undefined;
    const eq = arg.indexOf('=');
    if (arg.startsWith('--') && eq > 0) {
      inline = arg.slice(eq + 1);
      arg = arg.slice(0, eq);
    }
    if (arg in BOOLEAN && inline === undefined) {
      (o as unknown as Record<string, unknown>)[BOOLEAN[arg]] = true;
      continue;
    }
    if (arg === '--no-color') { o.color = false; continue; }
    if (arg === '--no-install') { o.install = false; continue; }
    if (arg === '--no-wait') { o.wait = false; continue; }
    if (arg === '--in-app-messages' && inline === undefined) { o.inAppMessages = true; continue; }
    if (arg === '--no-in-app-messages') { o.inAppMessages = false; continue; }
    if (VALUE.has(arg)) {
      const value = inline ?? argv[++i];
      if (value === undefined || (inline === undefined && value.startsWith('--'))) {
        throw new UsageError(`${arg} needs a value`);
      }
      switch (arg) {
        case '--cwd': o.cwd = value; break;
        case '--platform':
          if (!PLATFORMS.includes(value as Platform)) {
            throw new UsageError(`--platform must be one of ${PLATFORMS.join(', ')}`);
          }
          o.platform = value as Platform;
          break;
        case '--app': o.app = value; break;
        case '--sdk-key': o.sdkKey = value.trim(); break;
        case '--domain':
          o.domains = [...(o.domains ?? []), ...value.split(',').map(normaliseHost).filter(Boolean)];
          break;
        case '--api-url': o.apiUrl = checkedApiUrl(value); break;
        case '--website-server': {
          const v = value.trim().toLowerCase();
          if (v !== 'none' && !WEBSITE_SERVERS.includes(v as WebsiteServer)) {
            throw new UsageError(`--website-server must be one of ${WEBSITE_SERVERS.join(', ')}, none`);
          }
          o.websiteServer = v as WebsiteServer | 'none';
          break;
        }
        case '--web-key': o.webKey = value.trim(); break;
        case '--test-build-url': o.testBuildUrl = { ...o.testBuildUrl, ...parseTestBuildUrl(value) }; break;
        case '--api-key': {
          const problem = apiKeyProblem(value.trim(), '--api-key');
          if (problem) throw new UsageError(problem);
          o.apiKey = value.trim();
          break;
        }
        case '--require': {
          const cells = parseCells(value);
          if (typeof cells === 'string') throw new UsageError(`--require: "${cells}" isn't a readiness cell (live-release, test-debug, test-release, live-debug or all)`);
          o.require = [...(o.require ?? []), ...cells];
          break;
        }
        case '--play-signing-sha256': {
          const fp = normaliseFingerprint(value);
          if (!fp) throw new UsageError('--play-signing-sha256 needs a SHA-256 fingerprint (32 bytes, like AB:CD:…), from ' + PLAY_SIGNING_PATH);
          o.playSigningSha256 = fp;
          break;
        }
      }
      continue;
    }
    if (!arg.startsWith('-') && !sawCommand && arg === 'signing') {
      o.command = 'signing';
      o.signing = parseSigningWords(argv.slice(i + 1), o);
      break;
    }
    if (!arg.startsWith('-') && !sawCommand) {
      if (arg === 'doctor' || arg === 'setup' || arg === 'website') {
        o.command = arg;
        sawCommand = true;
        continue;
      }
      throw new UsageError(`Unknown command "${arg}". Use "doctor", "website", "signing" or no command.`);
    }
    throw new UsageError(`Unknown option ${arg}`);
  }
  if (o.json && o.command !== 'doctor') throw new UsageError('--json works with doctor only');
  if (o.fix && o.command !== 'doctor') throw new UsageError('--fix works with doctor only');
  if (o.command === 'signing') {
    if (o.inAppMessages !== undefined || o.platform || o.app || o.sdkKey !== undefined || o.domains || o.json || o.fix || o.require || o.strict || o.testBuildUrl || o.websiteServer || o.webKey !== undefined || o.playSigningSha256 || !o.install || !o.wait) {
      throw new UsageError('signing works on your signing keys, not an app project: --platform, --app, --sdk-key, --domain, --json, --fix and the other setup and doctor options don\'t apply');
    }
    if (o.dryRun && o.signing?.action !== 'init') throw new UsageError('--dry-run works with signing init');
    if (o.apiKey && o.signing?.action !== 'revoke' && o.signing?.action !== 'dev') throw new UsageError('--api-key works with signing revoke and signing dev');
    return o;
  }
  if (o.apiKey && o.command !== 'doctor') throw new UsageError(`--api-key works with doctor only (setup signs in through your browser)`);
  if (o.apiKey && o.sdkKey !== undefined) throw new UsageError('--api-key and --sdk-key: pick one');
  if (o.fix && o.json) throw new UsageError("--fix changes things and asks questions, which --json never does: run doctor --fix without --json");
  if ((o.require || o.strict) && o.command !== 'doctor') throw new UsageError('--require and --strict work with doctor only');
  if (o.strict && !o.require) throw new UsageError('--strict is used with --require <cells>');
  if (o.playSigningSha256 && !(o.command === 'doctor' && o.fix)) throw new UsageError('--play-signing-sha256 works with doctor --fix');
  if (o.inAppMessages !== undefined && o.command !== 'setup') throw new UsageError('--in-app-messages and --no-in-app-messages work with setup only');
  if (o.testBuildUrl && o.command !== 'setup') throw new UsageError('--test-build-url works with setup only');
  if (o.testBuildUrl && o.sdkKey !== undefined) throw new UsageError('--test-build-url needs sign-in; offline mode (--sdk-key) sends nothing to Clikgate');
  if ((o.websiteServer || o.webKey !== undefined) && o.command !== 'website') throw new UsageError('--website-server and --web-key work with the website command only (' + setupSubcommand('website') + ')');
  if (o.command === 'website' && (o.platform || o.sdkKey !== undefined || o.domains || o.app)) {
    throw new UsageError('--platform, --app, --sdk-key and --domain are for app projects, not the website command');
  }
  if (o.domains && !o.sdkKey && o.command === 'setup') throw new UsageError('--domain is used with --sdk-key (offline mode)');
  if (o.domains) {
    const bad = o.domains.find((d) => !/^[a-z0-9-]+(\.[a-z0-9-]+)+$/.test(d));
    if (bad) throw new UsageError(`"${bad}" isn't a host name (expected e.g. yourapp.ciz.to or go.acme.com)`);
  }
  return o;
}

/** The words after `signing`: its own options, plus the ones every command has. */
function parseSigningWords(argv: string[], o: Options): SigningOptions {
  let k = 0;
  const iterate = function* () {
    for (; k < argv.length; k++) {
      let arg = argv[k];
      let inline: string | undefined;
      const eq = arg.indexOf('=');
      if (arg.startsWith('--') && eq > 0) {
        inline = arg.slice(eq + 1);
        arg = arg.slice(0, eq);
      }
      yield { arg, inline, next: () => argv[++k] };
    }
  };
  const general = (arg: string, inline: string | undefined, next: () => string | undefined): boolean => {
    if (arg in BOOLEAN && inline === undefined && ['dryRun', 'yes', 'verbose', 'version', 'help'].includes(BOOLEAN[arg])) {
      (o as unknown as Record<string, unknown>)[BOOLEAN[arg]] = true;
      return true;
    }
    if (arg === '--no-color') {
      o.color = false;
      return true;
    }
    if (arg === '--cwd' || arg === '--api-url' || arg === '--api-key') {
      const value = inline ?? next();
      if (value === undefined || (inline === undefined && value.startsWith('--'))) throw new UsageError(`${arg} needs a value`);
      if (arg === '--cwd') o.cwd = value;
      else if (arg === '--api-url') o.apiUrl = checkedApiUrl(value);
      else {
        if (!API_KEY.test(value.trim())) throw new UsageError('--api-key must be your server API key (cg_live_… or cg_test_…), the one your server SDK uses');
        o.apiKey = value.trim();
      }
      return true;
    }
    return false;
  };
  // Read lazily: a flag's `next()` moves the cursor, so its value is never read as a word of its own
  return parseSigning(iterate(), general, (message) => {
    throw new UsageError(message);
  });
}

/** `<url>` for every app, or `android=<url>,ios=<url>` per platform. */
function parseTestBuildUrl(value: string): { all?: string; android?: string; ios?: string } {
  const out: { all?: string; android?: string; ios?: string } = {};
  for (const part of value.split(',').map((p) => p.trim()).filter(Boolean)) {
    const m = /^(android|ios)=(.+)$/i.exec(part);
    const url = (m ? m[2] : part).trim();
    if (!isHttpsUrl(url)) throw new UsageError(`--test-build-url: "${url}" isn't an https link (e.g. a TestFlight public link, Firebase App Distribution or Play internal app sharing)`);
    if (m) out[m[1].toLowerCase() as 'android' | 'ios'] = url;
    else out.all = url;
  }
  return out;
}

/** --api-url: https only, so the sign-in and its token never travel in clear text; plain http only to this computer. */
export function checkedApiUrl(value: string): string {
  let url: URL | undefined;
  try {
    url = new URL(value);
  } catch {
    // reported below
  }
  const local = url !== undefined && ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname);
  if (!url || url.username || url.password || !(url.protocol === 'https:' || (url.protocol === 'http:' && local))) {
    throw new UsageError('--api-url must be an https address (http only for localhost)');
  }
  return value.replace(/\/+$/, '');
}

export function normaliseHost(d: string): string {
  return d
    .trim()
    .replace(/^https?:\/\//i, '')
    .replace(/^applinks:/i, '')
    .replace(/\/.*$/, '')
    .toLowerCase();
}

/** --help, with the usage lines in the command the person typed (src/command.ts). */
export function helpText(env: NodeJS.ProcessEnv = process.env): string {
  const usage = [
    [`${setupCommand(env)} [options]`, 'interactive setup'],
    [`${setupSubcommand('doctor', env)} [options]`, 'checks and certifies readiness; --fix fixes what it safely can'],
    [`${setupSubcommand('website', env)} [options]`, 'add the web script (and, with your own server, the /cg/keep route)'],
    [`${setupSubcommand('signing', env)} <command>`, 'in-app message signing: init, revoke, dev, check (signing --help)'],
  ];
  const width = Math.max(...usage.map(([c]) => c.length)) + 2;
  return `Set up Clikgate in this app project.

Usage
${usage.map(([c, what]) => `  ${c.padEnd(width)}${what}`).join('\n')}

Options
  --dry-run          show the plan and diffs, change nothing
  --yes              apply without the confirmation prompt (diffs are still printed)
  --cwd <path>       project folder (default: current)
  --platform <flutter|react-native|expo|android|ios>   skip detection
  --app <app_id>     use this Clikgate app
  --sdk-key <cg_sdk_test_…> --domain <host>[,<host>]   offline mode: no sign-in. Hosts: your app's
                     link subdomain (yourapp.ciz.to, or yourapp.ciz.ng on the Free plan; debug
                     builds get yourapp.dev.ciz.to) and custom domains, never a shared domain
                     (ciz.to, ciz.ng, dev.ciz.to)
  --json             machine-readable output (doctor only)
  --fix              doctor: fix what it safely can: app links in your project files, and your
                     keys, debug app IDs and Team ID in Clikgate (adds; asks before removing)
  --play-signing-sha256 <SHA-256>   doctor --fix: add Play's app signing key to the live keys
  --api-key <cg_live_…|cg_test_…>   doctor without signing in (CI): a secret API key with the
                     apps:read scope (apps:manage for --fix); prefer the ${API_KEY_ENV} environment variable
  --require <cells>  doctor: exit 1 unless these readiness cells are ready (live-release,
                     test-debug, test-release, live-debug or all); with --strict, no warnings
  --test-build-url <https url> | android=<url>,ios=<url>
                     setup: where teammates get your test build (TestFlight public link, Firebase
                     App Distribution, Play internal app sharing); test links go there without the app
  --in-app-messages, --no-in-app-messages
                     setup: add the Clikgate Engage package (in-app messages), or not, without asking
  --api-url <url>    for Clikgate's own development
  --no-install       don't run the package manager (you run it yourself)
  --no-wait          doctor: don't wait for the first event from your app
  --website-server <nextjs|express|laravel|django|spring-boot|aspnet-core|go|wordpress|shopify|none>
                     website: skip detection and the "own server" question (none: no route)
  --web-key <cgw_test_…>   website: the publishable web key for a new script tag
  --no-color, --verbose, --version, --help

Exit codes: 0 success, 1 problems found or a step failed, 2 cancelled, 3 sign-in failed.
Docs: https://clikgate.com/docs/setup-command`;
}
