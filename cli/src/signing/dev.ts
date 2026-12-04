import { SigningConfigurationError, SigningWorker, createApi, createSigner, type SigningLogger } from '@clikgate/signing';
import type { Options } from '../args';
import { CLI_VERSION, DEFAULT_API_URL, EXIT, SIGNING_KEYGEN_PATH, SIGNING_SETTINGS_FILE, maskApiKey } from '../constants';
import { userAgent } from '../api/client';
import { Exit, type Deps } from '../setup';
import { paint, type UI } from '../ui';
import { loadSigningKey, SLOT_ENV } from './credentials';
import { systemRunner } from './exec';
import { serverApiKey } from './revoke';
import { loadSettings } from './settingsFile';

const fail = (message: string): never => {
  throw new Exit(EXIT.PROBLEMS, message);
};

export function uiLogger(ui: UI): SigningLogger {
  return {
    info: (message) => ui.out(message),
    warn: (message) => ui.out(paint(ui, 'yellow', message)),
    error: (message) => ui.err(paint(ui, 'red', message)),
    debug: (message) => ui.debug(message),
  };
}

const time = (ms: number) => new Date(ms).toISOString().slice(11, 19);

/**
 * `signing dev`: a test signer on a developer's own computer. It connects out to Clikgate with a test server API
 * key, like a server SDK in automatic mode, and signs Test requests (previews, Show now, Test messages) with the
 * test key only, under the same rules. Prints each request and its decision. Runs until Ctrl-C.
 */
export async function signingDev(opts: Options, deps: Deps): Promise<number> {
  const s = opts.signing!;
  const { ui } = deps;
  const env = deps.env ?? process.env;
  const runner = deps.runner ?? systemRunner;
  const api = serverApiKey(opts, env, 'test', 'The local test signer');
  let settings;
  try {
    settings = loadSettings(opts.cwd, s.file, env);
  } catch (e) {
    return fail((e as Error).message);
  }
  const fromEnv = env[SLOT_ENV.test]?.trim();
  const [text, where] = fromEnv ? [fromEnv, SLOT_ENV.test] : [settings?.rules.keys?.test[0], `the test key in ${SIGNING_SETTINGS_FILE}`];
  if (!text) fail(`The local test signer needs your test key: set ${SLOT_ENV.test} (cgsk_test_…, from ${SIGNING_KEYGEN_PATH}), or list it in ${SIGNING_SETTINGS_FILE}.`);
  if (text!.split(/[\s,]+/).filter(Boolean).length > 1) fail(`${where} holds more than one key: give the one test key for this computer.`);
  const ignored = (['live', 'backup'] as const).map((r) => SLOT_ENV[r]).filter((name) => env[name]);
  const testKey = await loadSigningKey(text!, 'test', where, { runner, fetch: deps.coreFetch, env, login: { awsProfile: s.profile, azureSubscription: s.subscription } }).catch((e: Error) => fail(e.message));

  const logger = uiLogger(ui);
  let decided = 0;
  let signer;
  try {
    signer = await createSigner({
      testKey,
      ...(settings ? { rules: settings.path } : {}),
      env,
      logger,
      sdk: `clikgate-setup/${CLI_VERSION} (signing dev)`,
      onDecision: (d) => {
        decided++;
        const who = d.publisher ? ` from ${d.publisher}` : '';
        const what = d.status === 'signed' ? paint(ui, 'green', 'signed') : d.status === 'refused' ? paint(ui, 'red', `refused (${d.reason_codes.join(', ')})`) : paint(ui, 'yellow', 'held for approval');
        ui.out(`${time((deps.now ?? Date.now)())}  ${d.purpose || 'request'} ${d.request_id}${who}: ${what}`);
      },
    });
  } catch (e) {
    if (e instanceof SigningConfigurationError) return fail(e.message);
    throw e;
  }
  if (!signer) return fail('Signing is switched off.');

  ui.out(`Using the API key ${maskApiKey(api.key)} (${api.from}): Test requests only.`);
  if (ignored.length) ui.out(`Left out: ${ignored.join(', ')}. The local test signer signs with the test key only.`);
  signer.announce('outgoing connection');
  const worker = new SigningWorker(signer, createApi({ apiKey: api.key, baseUrl: opts.apiUrl ?? DEFAULT_API_URL, ...(deps.coreFetch ? { fetch: deps.coreFetch } : {}), userAgent: userAgent() }), {
    logger,
    sdk: `clikgate-setup/${CLI_VERSION} (signing dev)`,
  });
  ui.out('Waiting for Test signing requests (Test messages, Preview on my phone, Show now). Press Ctrl-C to stop.');

  const stop = deps.stop ?? interrupted();
  // The connection never keeps a process alive by itself: this does, until stopped
  const alive = setInterval(() => undefined, 60_000);
  worker.start();
  await new Promise<void>((resolve) => (stop.aborted ? resolve() : stop.addEventListener('abort', () => resolve(), { once: true })));
  clearInterval(alive);
  await worker.stop();
  ui.out('');
  ui.out(`Stopped. ${decided} request${decided === 1 ? '' : 's'} decided.`);
  return EXIT.OK;
}

function interrupted(): AbortSignal {
  const controller = new AbortController();
  process.once('SIGINT', () => controller.abort());
  process.once('SIGTERM', () => controller.abort());
  return controller.signal;
}
