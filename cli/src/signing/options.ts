import { setupSubcommand } from '../command';
import { SIGNING_KEYGEN_PATH, SIGNING_SETTINGS_FILE } from '../constants';

export type SigningAction = 'init' | 'revoke' | 'dev' | 'check' | 'help';
export type VaultName = 'gcp' | 'aws' | 'azure';
export const VAULTS: VaultName[] = ['gcp', 'aws', 'azure'];

/** `signing …` options. Secret keys are never taken on the command line (shell history); only from the environment. */
export interface SigningOptions {
  action: SigningAction;
  /** init: where the keys are made. */
  vault?: VaultName;
  /** init: the identity of the signing servers, given permission to sign (and nothing else). */
  signer?: string;
  algorithm?: 'ed25519' | 'p256';
  /** Your organisation ID (org_…): written into the settings file by init, signed into a revocation notice. */
  org?: string;
  /** The settings file (default ./clikgate-signing.yaml). */
  file?: string;
  // Google Cloud
  project?: string;
  location?: string;
  keyRing?: string;
  backupProject?: string;
  hsm: boolean;
  // AWS
  region?: string;
  profile?: string;
  backupProfile?: string;
  // Azure
  vaultName?: string;
  backupVaultName?: string;
  subscription?: string;
  backupSubscription?: string;
  // revoke
  key?: string;
  keyId?: string;
  backupKey?: string;
  printOnly: boolean;
}

/** Words people may try for making secret keys. No command makes them: the dashboard does, in the browser. */
export const KEYGEN_WORDS = ['keygen', 'generate', 'create', 'create-keys', 'new-keys', 'keys', 'new'];

export class KeygenRequested extends Error {}

export function keygenMessage(): string {
  return [
    'No command creates secret signing keys.',
    `Create them in the dashboard: ${SIGNING_KEYGEN_PATH}. They are made in your own browser, and only the public keys`,
    'are sent to Clikgate.',
    `To keep the keys in your own key vault instead (AWS KMS, Google Cloud KMS, Azure Key Vault), run:`,
    `  ${setupSubcommand('signing')} init --vault gcp|aws|azure`,
  ].join('\n');
}

const VALUE_FLAGS: Record<string, keyof SigningOptions> = {
  '--vault': 'vault',
  '--signer': 'signer',
  '--algorithm': 'algorithm',
  '--org': 'org',
  '--file': 'file',
  '--project': 'project',
  '--location': 'location',
  '--key-ring': 'keyRing',
  '--backup-project': 'backupProject',
  '--region': 'region',
  '--profile': 'profile',
  '--backup-profile': 'backupProfile',
  '--vault-name': 'vaultName',
  '--backup-vault-name': 'backupVaultName',
  '--subscription': 'subscription',
  '--backup-subscription': 'backupSubscription',
  '--key': 'key',
  '--key-id': 'keyId',
  '--backup-key': 'backupKey',
};

/** Which flags each action takes (besides the general ones). */
const ACTION_FLAGS: Record<Exclude<SigningAction, 'help'>, string[]> = {
  init: ['--vault', '--signer', '--algorithm', '--org', '--file', '--project', '--location', '--key-ring', '--backup-project', '--hsm', '--region', '--profile', '--backup-profile', '--vault-name', '--backup-vault-name', '--subscription', '--backup-subscription'],
  revoke: ['--key', '--key-id', '--backup-key', '--org', '--file', '--print-only', '--profile', '--subscription'],
  dev: ['--file', '--profile', '--subscription'],
  check: ['--file', '--profile', '--subscription'],
};

/** Reads the words after `signing`. `general` handles the flags every command has (returns false if not one). */
export function parseSigning(
  words: Iterable<{ arg: string; inline?: string; next: () => string | undefined }>,
  general: (arg: string, inline: string | undefined, next: () => string | undefined) => boolean,
  fail: (message: string) => never
): SigningOptions {
  const o: SigningOptions = { action: 'help', hsm: false, printOnly: false };
  const seen: string[] = [];
  let sawAction = false;
  for (const w of words) {
    const { arg, inline } = w;
    if (!arg.startsWith('-')) {
      if (sawAction) fail(`Unexpected "${arg}"`);
      if (KEYGEN_WORDS.includes(arg)) throw new KeygenRequested();
      if (!['init', 'revoke', 'dev', 'check'].includes(arg)) fail(`Unknown signing command "${arg}". Use init, revoke, dev or check.`);
      o.action = arg as SigningAction;
      sawAction = true;
      continue;
    }
    if (arg === '--hsm' || arg === '--print-only') {
      if (inline !== undefined) fail(`${arg} takes no value`);
      if (arg === '--hsm') o.hsm = true;
      else o.printOnly = true;
      seen.push(arg);
      continue;
    }
    if (arg === '--secret' || arg === '--secret-keys' || arg === '--local') throw new KeygenRequested();
    if (arg in VALUE_FLAGS) {
      const value = (inline ?? w.next())?.trim();
      if (value === undefined || value === '' || (inline === undefined && value.startsWith('--'))) fail(`${arg} needs a value`);
      (o as unknown as Record<string, unknown>)[VALUE_FLAGS[arg]] = value;
      seen.push(arg);
      continue;
    }
    if (general(arg, inline, w.next)) continue;
    fail(`Unknown option ${arg}`);
  }
  if (o.action !== 'help') {
    const allowed = ACTION_FLAGS[o.action];
    const bad = seen.find((f) => !allowed.includes(f));
    if (bad) fail(`${bad} doesn't work with signing ${o.action}`);
  }
  if (o.vault !== undefined && !VAULTS.includes(o.vault)) fail(`--vault must be one of ${VAULTS.join(', ')}`);
  if (o.algorithm !== undefined && o.algorithm !== 'ed25519' && o.algorithm !== 'p256') fail('--algorithm must be ed25519 or p256');
  if (o.key !== undefined && o.key !== 'live') {
    fail(
      o.key === 'backup' || o.key === 'test'
        ? `Only the main key can be revoked (--key live). A lost backup key, or a test key, is replaced in the next app release: create a new set of keys for it.`
        : '--key must be live'
    );
  }
  if (o.action === 'revoke' && o.key === undefined) fail('signing revoke needs --key live');
  if (o.org !== undefined && !/^[A-Za-z0-9_-]{1,64}$/.test(o.org)) fail('--org must be your organisation ID (org_…, in the dashboard)');
  if (o.backupKey?.startsWith('cgsk_')) fail('Never put a secret key on the command line (it stays in your shell history). Set CLIKGATE_SIGNING_BACKUP_KEY instead.');
  if (o.keyId?.startsWith('cgsk_')) fail('--key-id takes the key ID or the public key (cgpk_live_…), never a secret key.');
  return o;
}

export function signingHelpText(env: NodeJS.ProcessEnv = process.env): string {
  const cmd = setupSubcommand('signing', env);
  return `Message signing: your own server signs every in-app message, so only messages you signed appear in your app.

Usage
  ${cmd} init --vault <gcp|aws|azure> --signer <identity> [options]
      create a main, a backup and a test key in your own key vault (with your cloud login), let your
      signing servers sign with them, and write ${SIGNING_SETTINGS_FILE} (key references and public keys only)
  ${cmd} init
      write the commented ${SIGNING_SETTINGS_FILE}; secret keys are created in the dashboard
  ${cmd} revoke --key live
      stop trusting your main key: a notice signed with your backup key, sent to Clikgate
  ${cmd} dev
      a local test signer for your own computer (test API key and test key only)
  ${cmd} check
      load the keys and rules as your server SDK would, and print what it finds; signs nothing

No command creates secret keys: ${SIGNING_KEYGEN_PATH}.

init --vault
  --signer <identity>   who signs: a Google service account e-mail, an AWS role ARN or an Azure
                        principal (object) ID. It gets permission to sign, not to read, export or delete
  --algorithm <ed25519|p256>   default ed25519 (Google, AWS); Azure has p256 only
  --org <org_…>         your organisation ID, so the signer refuses requests for anyone else
  --file <path>         the settings file to write (default ./${SIGNING_SETTINGS_FILE})
  Google Cloud KMS: --project <id> --location <region|global> [--key-ring clikgate]
                    [--backup-project <id>] [--hsm]
  AWS KMS:          --region <region> [--profile <name>] [--backup-profile <name of the backup account's profile>]
  Azure Key Vault:  --vault-name <name> [--subscription <id>] [--backup-vault-name <name>]
                    [--backup-subscription <id>]
  Keep the backup key in another project, account or vault, with stricter access.

revoke --key live
  Needs your backup key: CLIKGATE_SIGNING_BACKUP_KEY (a secret key or a key vault reference), or the
  backup key in ${SIGNING_SETTINGS_FILE}, or --backup-key <key vault reference>. Sends the notice with your
  live server API key (CLIKGATE_API_KEY, or --api-key). Asks you to type the key ID first.
  --key-id <key ID|cgpk_live_…>   the main key, when it isn't in the settings file or CLIKGATE_SIGNING_KEY
  --org <org_…>        the organisation (default: "organization" in the settings file, else the API key's own)
  --print-only         make and print the notice, send nothing
  --profile <name> / --subscription <id>   the AWS profile or Azure subscription that can use the backup key

dev
  Needs a test server API key (CLIKGATE_API_KEY=cg_test_…) and your test key
  (CLIKGATE_SIGNING_TEST_KEY, or the test key in ${SIGNING_SETTINGS_FILE}). Runs until Ctrl-C.

Also: --cwd <path>, --dry-run (init: show the plan, change nothing), --yes, --api-url, --no-color, --verbose.
Docs: https://clikgate.com/docs/in-app-messages/signing`;
}
