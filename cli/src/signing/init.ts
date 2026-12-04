import * as fs from 'node:fs';
import * as path from 'node:path';
import { RulesError, type KeyRole, type SigningKey } from '@clikgate/signing';
import type { Options } from '../args';
import { EXIT, SIGNING_KEYGEN_PATH, SIGNING_PAGE, SIGNING_SETTINGS_FILE, signingKeysSnippets } from '../constants';
import { Exit, type Deps } from '../setup';
import { paint } from '../ui';
import { loadSigningKey } from './credentials';
import { systemRunner } from './exec';
import { checkSettings, keysBlock, settingsText, type VaultKeys } from './settingsFile';
import { awsSetup } from './vaults/aws';
import { azureSetup } from './vaults/azure';
import { gcpSetup } from './vaults/gcp';
import { ROLES, type VaultContext, type VaultSetup } from './vaults/types';

const BACKUP_FLAG = { gcp: '--backup-project', aws: '--backup-profile', azure: '--backup-vault-name' } as const;

/**
 * `signing init`: with `--vault`, creates the keys in the organisation's own key vault with the engineer's own cloud
 * login and writes the settings file with references and public keys only. Without, explains that secret keys are
 * made in the dashboard and writes the commented settings file. Sends nothing to Clikgate either way.
 */
export async function signingInit(opts: Options, deps: Deps): Promise<number> {
  const s = opts.signing!;
  const { ui } = deps;
  const file = path.resolve(opts.cwd, s.file ?? SIGNING_SETTINGS_FILE);
  const shown = path.relative(opts.cwd, file) || file;
  const exists = fs.existsSync(file);

  if (!s.vault) {
    ui.out('Secret signing keys are created in the dashboard, not by a command:');
    ui.out(`  ${SIGNING_KEYGEN_PATH}`);
    ui.out('They are made in your own browser and shown once; only the public keys are sent to Clikgate.');
    ui.out('To keep the keys in your own key vault instead (AWS KMS, Google Cloud KMS, Azure Key Vault): add --vault gcp|aws|azure.');
    ui.out('');
    if (exists) {
      ui.out(`${shown} already exists: nothing to write.`);
      return EXIT.OK;
    }
    if (opts.dryRun) {
      ui.out(`Would write ${shown}: the built-in rules, with comments, for you to change.`);
      return EXIT.OK;
    }
    if (!opts.yes && !(await ui.confirm(`Write ${shown} with the built-in rules, commented, for you to change?`, true))) {
      ui.out(`Nothing written.${ui.interactive ? '' : ' Add --yes to write it.'}`);
      return ui.interactive ? EXIT.CANCELLED : EXIT.OK;
    }
    fs.writeFileSync(file, settingsText({ org: s.org }));
    ui.out(`Wrote ${shown}. Your server SDK reads it with CLIKGATE_SIGNING_RULES=${shown} (or the rules option).`);
    return EXIT.OK;
  }

  const runner = deps.runner ?? systemRunner;
  const algorithm = s.algorithm ?? (s.vault === 'azure' ? 'p256' : 'ed25519');
  const ctx: VaultContext = { ui, runner, opts: s, algorithm, dryRun: opts.dryRun };
  const setup: VaultSetup = s.vault === 'gcp' ? await gcpSetup(ctx) : s.vault === 'aws' ? await awsSetup(ctx) : await azureSetup(ctx);

  // What happens to the settings file
  let existingHasKeys = false;
  if (exists) {
    try {
      const rules = checkSettings(fs.readFileSync(file, 'utf8'));
      existingHasKeys = rules.keys !== null || rules.publicKeys.length > 0;
    } catch (e) {
      throw new Exit(EXIT.PROBLEMS, `${shown}: ${e instanceof RulesError ? e.message : (e as Error).message}. Fix it, or name another file with --file.`);
    }
  }
  ui.out(paint(ui, 'bold', `Signing keys in ${setup.label}`));
  const steps = [
    ...setup.plan(),
    'Read back the three public keys.',
    !exists
      ? `Write ${shown}: the key references and public keys (never a private key) and the built-in rules, commented.`
      : existingHasKeys
        ? `${shown} already lists keys: print the new keys block for you to put in it.`
        : `Add the key references and public keys to the end of ${shown}.`,
    'Nothing is sent to Clikgate.',
  ];
  steps.forEach((line, i) => ui.out(`  ${i + 1}. ${line}`));
  ui.out('');
  if (!setup.backupApart) {
    ui.out(
      paint(ui, 'yellow', 'Warning:') +
        ` the backup key would be kept with the main key. The backup is your way out if the main key is lost or exposed, so keep it in another ${s.vault === 'aws' ? 'account' : s.vault === 'gcp' ? 'project' : 'vault'} with stricter access (${BACKUP_FLAG[s.vault]}).`
    );
  }
  ui.out('If both the main and the backup key are lost, only a new app release can replace them.');
  if (opts.dryRun) {
    ui.out('');
    ui.out('Dry run: nothing was created.');
    return EXIT.OK;
  }
  if (!opts.yes) {
    if (!ui.interactive) throw new Exit(EXIT.PROBLEMS, 'Run this in a terminal to confirm, or add --yes.');
    if (!setup.backupApart && !(await ui.confirm('Keep the backup key with the main key anyway?', false))) {
      ui.out(`Cancelled. Run it again with ${BACKUP_FLAG[s.vault]}.`);
      return EXIT.CANCELLED;
    }
    if (!(await ui.confirm(`Create the keys in ${setup.label}?`, true))) {
      ui.out('Cancelled: nothing was created.');
      return EXIT.CANCELLED;
    }
  }

  ui.out('');
  const references = setup.apply((line) => ui.out(paint(ui, 'dim', line)));

  // Read the public keys back through the signing core's own vault adapters, as the servers will
  const sleep = deps.sleep ?? ((ms: number) => new Promise<void>((r) => setTimeout(r, ms)));
  const keys = {} as Record<KeyRole, SigningKey>;
  for (const role of ROLES) {
    for (let attempt = 0; ; attempt++) {
      try {
        keys[role] = await loadSigningKey(references[role], role, `The ${role} key`, { runner, fetch: deps.coreFetch, env: deps.env, login: setup.login(role) });
        break;
      } catch (e) {
        // A new key can take a few seconds to be ready (an HSM key is generated in the background)
        if (attempt >= 4) throw new Exit(EXIT.PROBLEMS, `${(e as Error).message}. The keys were created; run this again to read them.`);
        await sleep(2000 * (attempt + 1));
      }
    }
  }
  const ids = new Set(ROLES.map((r) => keys[r].publicKey.keyId));
  if (ids.size !== 3) throw new Exit(EXIT.PROBLEMS, 'Two of the references point to the same key: the main, backup and test keys must be three different keys.');

  const vaultKeys: VaultKeys = { references, publicKeys: ROLES.map((r) => keys[r].publicKey.text) };
  let wrote: 'new' | 'added' | 'printed';
  if (!exists || !existingHasKeys) {
    const text = exists ? `${fs.readFileSync(file, 'utf8').trimEnd()}\n\n${keysBlock(vaultKeys)}` : settingsText({ org: s.org, keys: vaultKeys });
    checkSettings(text);
    fs.writeFileSync(file, text);
    wrote = exists ? 'added' : 'new';
  } else {
    wrote = 'printed';
  }

  ui.out('');
  ui.out(paint(ui, 'green', `✓ Signing keys ready in ${setup.label}.`));
  ui.out('');
  ui.out('Public keys (not secret):');
  for (const role of ROLES) ui.out(`  ${role.padEnd(7)}${keys[role].publicKey.text}   (key ID ${keys[role].publicKey.keyId})`);
  ui.out('');
  ui.out('In your app, with the Clikgate Engage package (in-app messages), all three keys:');
  for (const snippet of signingKeysSnippets(vaultKeys.publicKeys)) {
    ui.out(`  ${snippet.label}:`);
    for (const line of snippet.lines) ui.out(`    ${line}`);
  }
  ui.out('');
  ui.out(`In Clikgate: ${SIGNING_PAGE} › Key vault: enter the three public keys.`);
  if (wrote === 'printed') {
    ui.out('');
    ui.out(`${shown} already lists keys. Put this in it in place of its "keys" and "public_keys":`);
    ui.out(keysBlock(vaultKeys).replace(/\n$/, ''));
  } else {
    ui.out(`${wrote === 'new' ? 'Wrote' : 'Added the keys to'} ${shown}: key references and public keys only.`);
  }
  ui.out(`On your signing servers (running as ${setup.signer}): set CLIKGATE_SIGNING_RULES=${shown}, or pass it as the rules option. No secret key is needed.`);
  ui.out('Keep the backup key apart: your servers have no access to it. Only revoking the main key uses it.');
  return EXIT.OK;
}
