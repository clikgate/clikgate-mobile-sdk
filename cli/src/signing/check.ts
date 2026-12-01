import { AUTOMATIC_WARNING, SigningConfigurationError, createSigner, vaultResolver } from '@clikgate/signing';
import type { Options } from '../args';
import { EXIT, SIGNING_KEYGEN_PATH, SIGNING_SETTINGS_FILE } from '../constants';
import { Exit, type Deps } from '../setup';
import { paint } from '../ui';
import { cloudVaultOptions } from './credentials';
import { uiLogger } from './dev';
import { systemRunner } from './exec';
import { loadSettings } from './settingsFile';

/**
 * `signing check`: loads the keys and the rules exactly as a server SDK would (code aside: the settings file's keys,
 * then the environment), reading vault keys with the engineer's own cloud login, and prints the start-up line and
 * the public keys. Signs nothing and sends nothing to Clikgate.
 */
export async function signingCheck(opts: Options, deps: Deps): Promise<number> {
  const s = opts.signing!;
  const { ui } = deps;
  const env = deps.env ?? process.env;
  const runner = deps.runner ?? systemRunner;
  let settings;
  try {
    settings = loadSettings(opts.cwd, s.file, env);
  } catch (e) {
    throw new Exit(EXIT.PROBLEMS, (e as Error).message);
  }
  const login = { awsProfile: s.profile, azureSubscription: s.subscription };
  let signer;
  try {
    signer = await createSigner({
      ...(settings ? { rules: settings.path } : {}),
      env,
      logger: { ...uiLogger(ui), info: () => undefined },
      vault: (reference, role) => vaultResolver({ ...cloudVaultOptions(reference, runner, login), ...(deps.coreFetch ? { fetch: deps.coreFetch } : {}), env })(reference, role),
    });
  } catch (e) {
    if (e instanceof SigningConfigurationError) {
      ui.err(paint(ui, 'red', `✗ ${e.message}`));
      return EXIT.PROBLEMS;
    }
    throw e;
  }
  if (!signer) {
    ui.err(paint(ui, 'red', '✗ Signing would be off here: no keys found.'));
    ui.out(`Set CLIKGATE_SIGNING_KEY, CLIKGATE_SIGNING_BACKUP_KEY and CLIKGATE_SIGNING_TEST_KEY (from ${SIGNING_KEYGEN_PATH}), or list key vault keys in ${SIGNING_SETTINGS_FILE}.`);
    return EXIT.PROBLEMS;
  }
  ui.out(paint(ui, 'green', '✓ ') + signer.startupLine());
  if (signer.status().mode === 'automatic') ui.out(paint(ui, 'yellow', AUTOMATIC_WARNING));
  ui.out('');
  ui.out('Public keys (not secret; the same ones go into your app):');
  for (const key of signer.publicKeys()) ui.out(`  ${key.role.padEnd(7)}${key.text}`);
  const status = signer.status();
  const roles = new Set(status.keys.map((k) => k.role));
  if (!roles.has('live')) ui.out(paint(ui, 'yellow', 'Note:') + ' no main (live) key: Live messages are signed with the backup key, or not at all.');
  if (!roles.has('test')) ui.out(paint(ui, 'yellow', 'Note:') + ' no test key: Test messages, phone previews and Show now are refused.');
  return EXIT.OK;
}
