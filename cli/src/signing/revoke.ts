import { readVaultReference, signDocument, verifyDocument, writeRevocationNotice, type Signature } from '@clikgate/signing';
import type { Options } from '../args';
import { ApiClient, ApiError } from '../api/client';
import { API_KEY, API_KEY_ENV, DEFAULT_API_URL, EXIT, SIGNING_KEYGEN_PATH, SIGNING_PAGE, SIGNING_SETTINGS_FILE, maskApiKey } from '../constants';
import { Exit, type Deps } from '../setup';
import { paint } from '../ui';
import { keyIdOf, loadSigningKey, SLOT_ENV, type KeyLoading } from './credentials';
import { systemRunner } from './exec';
import { loadSettings, type LoadedSettings } from './settingsFile';

const fail = (message: string): never => {
  throw new Exit(EXIT.PROBLEMS, message);
};

/** The server API key from --api-key or CLIKGATE_API_KEY: checked, never printed. */
export function serverApiKey(opts: Options, env: Record<string, string | undefined>, mode: 'live' | 'test', why: string): { key: string; from: string } {
  const key = opts.apiKey ?? env[API_KEY_ENV]?.trim();
  const from = opts.apiKey ? '--api-key' : API_KEY_ENV;
  if (!key) fail(`${why} needs your ${mode} server API key (cg_${mode}_…, the one your server SDK uses): set ${API_KEY_ENV}.`);
  if (!API_KEY.test(key!)) fail(`${from} isn't a server API key (cg_live_… or cg_test_…).`);
  if (!key!.startsWith(`cg_${mode}_`)) fail(`${why} needs a ${mode} server API key (cg_${mode}_…); ${from} is a ${mode === 'live' ? 'test' : 'live'} key.`);
  return { key: key!, from };
}

function settingsOrNothing(opts: Options, env: Record<string, string | undefined>): LoadedSettings | undefined {
  try {
    return loadSettings(opts.cwd, opts.signing?.file, env);
  } catch (e) {
    return fail((e as Error).message);
  }
}

/**
 * `signing revoke --key live`: a revocation notice for the main key, signed with the backup key (from the
 * environment, the settings file or a key vault reference), sent to Clikgate with the live server API key after the
 * person types the key ID. Apps then refuse everything signed with the main key, and the backup key signs instead.
 */
export async function signingRevoke(opts: Options, deps: Deps): Promise<number> {
  const s = opts.signing!;
  const { ui } = deps;
  const env = deps.env ?? process.env;
  const runner = deps.runner ?? systemRunner;
  const loading: KeyLoading = { runner, fetch: deps.coreFetch, env, login: { awsProfile: s.profile, azureSubscription: s.subscription } };
  const settings = settingsOrNothing(opts, env);
  // --print-only sends nothing, but an API key in the environment still finds the organisation
  const api = s.printOnly ? (env[API_KEY_ENV]?.trim() || opts.apiKey ? serverApiKey(opts, env, 'live', 'Revoking') : undefined) : serverApiKey(opts, env, 'live', 'Revoking');
  const client = api ? new ApiClient({ baseUrl: opts.apiUrl ?? DEFAULT_API_URL, fetch: deps.fetch, sleep: deps.sleep, token: api.key }) : undefined;

  // The organisation, signed into the notice: given, in the settings file, or the API key's own
  let org = s.org ?? settings?.rules.organization ?? undefined;
  if (!org && client) {
    try {
      const me = await client.get<{ organization_id?: string; mode?: string }>('/v1/signing/whoami');
      if (me.mode && me.mode !== 'live') fail(`${api!.from} belongs to ${me.mode} mode; revoking needs a live server API key.`);
      org = me.organization_id;
      if (org) ui.out(`Organisation ${org} (from the API key).`);
    } catch (e) {
      if (e instanceof Exit) throw e;
      if (e instanceof ApiError && (e.status === 401 || e.status === 403)) fail(`Clikgate refused ${api!.from} (${e.code}). Use your live server API key (the one your server SDK uses).`);
      ui.debug(`whoami: ${(e as Error).message}`);
    }
  }
  if (!org && ui.interactive) org = (await ui.ask('Your organisation ID (org_…, in the dashboard):')).trim();
  if (!org || !/^[A-Za-z0-9_-]{1,64}$/.test(org)) fail(`Give your organisation ID with --org org_… (or "organization" in ${SIGNING_SETTINGS_FILE}).`);

  // The backup key, which signs the notice
  const backupSources: [string | undefined, string][] = [
    [s.backupKey, '--backup-key'],
    [env[SLOT_ENV.backup]?.trim() || undefined, SLOT_ENV.backup],
    [settings?.rules.keys?.backup[0], `the backup key in ${SIGNING_SETTINGS_FILE}`],
    [settings?.backupReference, `the backup key in ${SIGNING_SETTINGS_FILE}`],
  ];
  const [backupText, backupWhere] = backupSources.find(([v]) => v) ?? [];
  if (!backupText) {
    fail(
      `Revoking needs your backup key: set ${SLOT_ENV.backup} (the cgsk_backup_… key you saved, or its key vault reference), or run this where ${SIGNING_SETTINGS_FILE} lists it. Without the backup key, a new app release with new keys is the only way (${SIGNING_KEYGEN_PATH}).`
    );
  }
  const backup = await loadSigningKey(backupText!, 'backup', backupWhere!, loading).catch((e: Error) => fail(e.message));

  // The main key's ID: named, or found where the servers keep it
  let liveId: string | undefined;
  try {
    if (s.keyId) liveId = await keyIdOf(s.keyId, 'live', '--key-id', loading);
    else {
      const listed = (settings?.rules.publicKeys ?? []).filter((k) => k.role === 'live');
      if (listed.length > 1) fail(`${SIGNING_SETTINGS_FILE} lists ${listed.length} main keys (${listed.map((k) => k.keyId).join(', ')}): name the one to revoke with --key-id.`);
      if (listed.length === 1) liveId = listed[0].keyId;
      else if (env[SLOT_ENV.live]?.trim()) {
        const all = env[SLOT_ENV.live]!.split(/[\s,]+/).filter(Boolean);
        if (all.length > 1) fail(`${SLOT_ENV.live} holds ${all.length} keys: name the one to revoke with --key-id.`);
        liveId = await keyIdOf(all[0], 'live', SLOT_ENV.live, loading);
      } else if (settings?.rules.keys?.live[0]) liveId = await keyIdOf(settings.rules.keys.live[0], 'live', `the live key in ${SIGNING_SETTINGS_FILE}`, loading);
    }
  } catch (e) {
    if (e instanceof Exit) throw e;
    fail(`${(e as Error).message}. If the main key is lost, name it with --key-id <key ID or cgpk_live_…> (${SIGNING_PAGE} lists the key IDs).`);
  }
  if (!liveId) fail(`Name the main key to revoke with --key-id <key ID or cgpk_live_…>, or run this where ${SLOT_ENV.live} or ${SIGNING_SETTINGS_FILE} has it.`);
  if (liveId === backup.publicKey.keyId) fail("The backup key can't revoke itself: --key-id names the backup key.");
  if (settings && settings.rules.publicKeys.length > 0 && !settings.rules.publicKeys.some((k) => k.keyId === backup.publicKey.keyId)) {
    ui.out(paint(ui, 'yellow', 'Warning:') + ` the backup key ${backup.publicKey.keyId} isn't in "public_keys" of ${SIGNING_SETTINGS_FILE}. Clikgate accepts the notice only if it is your registered backup key.`);
  }

  ui.out(paint(ui, 'bold', `Revoke the main signing key ${liveId!}`));
  ui.out(`  - Your apps stop accepting anything signed with it, also messages they already have, and Clikgate refuses it.`);
  ui.out(`  - Your backup key ${backup.publicKey.keyId} (${backup.source}, from ${backupWhere}) becomes the signing key at once: no app release needed.`);
  ui.out(`  - Clikgate asks your signer to sign every live and scheduled message again with it.`);
  ui.out(`  - Your next app release needs a new pair of keys (a new main and a new backup key).`);
  ui.out(`  - This can't be undone.`);
  ui.out('');

  const signed = writeRevocationNotice(org!, liveId!, Math.floor((deps.now ?? Date.now)() / 1000));
  let signature: Signature;
  try {
    signature = await signDocument(backup, 'revocation', new TextEncoder().encode(signed));
  } catch (e) {
    return fail(`The backup key couldn't sign the notice: ${(e as Error).message}`);
  }
  if (!verifyDocument(backup.publicKey, 'revocation', new TextEncoder().encode(signed), signature)) fail("The backup key's signature doesn't verify.");
  const notice = { signed, signatures: [signature] };

  if (s.printOnly) {
    ui.out('The revocation notice (not sent). Send it with this command without --print-only, or POST it to /v1/signing/revocations with your live server API key:');
    ui.out(JSON.stringify(notice, null, 2));
    return EXIT.OK;
  }
  if (!ui.interactive) fail('Revoking asks you to type the key ID: run it in a terminal. (--print-only makes the notice without sending it.)');
  const typed = (await ui.ask(`Type the key ID to revoke (${liveId}) to confirm:`)).trim();
  if (typed !== liveId) {
    ui.out('Not the key ID: nothing was sent.');
    return EXIT.CANCELLED;
  }

  ui.out(`Sending the notice with the API key ${maskApiKey(api!.key)} (${api!.from})…`);
  let answer: { revoked_kid?: string; messages_signed_again?: number };
  try {
    answer = await client!.post('/v1/signing/revocations', notice);
  } catch (e) {
    if (e instanceof ApiError && e.status < 500) {
      return fail(`Clikgate refused the notice (${e.code}): ${e.message}${e.status === 401 || e.status === 403 ? ' Use your live server API key (the one your server SDK uses).' : ''}`);
    }
    throw e;
  }
  ui.out(paint(ui, 'green', `✓ Key ${answer.revoked_kid ?? liveId} is revoked.`) + (answer.messages_signed_again ? ` ${answer.messages_signed_again} live message(s) will be signed again with the backup key.` : ''));
  ui.out('');
  ui.out('The notice (keep a copy):');
  ui.out(JSON.stringify(notice));
  ui.out('');
  ui.out('Now, on every signing server:');
  const vault = readVaultReference(backupText!.trim());
  if (vault) {
    ui.out(`  - Put the backup key in the main key's place: in ${SIGNING_SETTINGS_FILE}, "keys: live:" becomes ${backupText!.trim()} (or set ${SLOT_ENV.live} to it).`);
    ui.out(`  - Let your signing servers sign with the backup key (they had no access to it). For example:`);
    ui.out(`      ${backupGrantHint(vault.vault)}`);
  } else {
    ui.out(`  - Set ${SLOT_ENV.live} to your backup key (the cgsk_backup_… key), and restart.`);
  }
  ui.out('  - Servers that already load the backup key switch to it by themselves.');
  ui.out(`Then, for your next app release, create a new pair of keys and build their public keys into the app.`);
  return EXIT.OK;
}

function backupGrantHint(vault: 'gcp-kms' | 'aws-kms' | 'azure-kv'): string {
  if (vault === 'gcp-kms') return 'gcloud kms keys add-iam-policy-binding backup --keyring … --location … --project … --member serviceAccount:<signer> --role roles/cloudkms.signer (and roles/cloudkms.publicKeyViewer)';
  if (vault === 'aws-kms') return 'aws kms create-grant --key-id <backup key ARN> --grantee-principal <signer role ARN> --operations Sign GetPublicKey --name clikgate-signer';
  return 'az role assignment create --assignee-object-id <signer> --assignee-principal-type ServicePrincipal --role "Key Vault Crypto User" --scope <vault ID>/keys/clikgate-signing-backup';
}

