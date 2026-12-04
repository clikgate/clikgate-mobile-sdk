import {
  KeyError,
  localSigningKey,
  parsePublicKey,
  parseSecretKey,
  publicKeyOf,
  readVaultReference,
  vaultResolver,
  type FetchLike,
  type KeyRole,
  type SigningKey,
  type VaultOptions,
} from '@clikgate/signing';
import { firstError, parseJson, type Runner } from './exec';

/** Which cloud login to use for a key: an AWS profile, an Azure subscription. */
export interface CloudLogin {
  awsProfile?: string;
  azureSubscription?: string;
}

const once = <T>(load: () => T): (() => Promise<T>) => {
  let held: { value: T; at: number } | undefined;
  return () => {
    // Tokens from the cloud tools last an hour or more; ask again after 30 minutes
    if (!held || Date.now() - held.at > 30 * 60_000) held = { value: load(), at: Date.now() };
    return Promise.resolve(held.value);
  };
};

/**
 * Credentials for the signing core's key vault adapters, taken from the engineer's own cloud login through the
 * cloud's command-line tool. When the tool isn't installed, the adapter uses what the process runs as (service
 * account file, environment, metadata server). Tokens are never printed.
 */
export function cloudVaultOptions(reference: string, runner: Runner, login: CloudLogin = {}): Partial<VaultOptions> {
  const ref = readVaultReference(reference);
  if (!ref) return {};
  if (ref.vault === 'gcp-kms' && runner.which('gcloud')) {
    return {
      gcpAccessToken: once(() => {
        const r = runner.run('gcloud', ['auth', 'print-access-token']);
        const token = r.stdout.trim();
        if (r.status !== 0 || token === '') throw new Error(`gcloud gave no access token (${firstError(r)}). Sign in with: gcloud auth login`);
        return token;
      }),
    };
  }
  if (ref.vault === 'aws-kms' && runner.which('aws')) {
    return {
      awsCredentials: once(() => {
        const r = runner.run('aws', ['configure', 'export-credentials', '--format', 'process', ...(login.awsProfile ? ['--profile', login.awsProfile] : [])]);
        const c = parseJson<{ AccessKeyId?: string; SecretAccessKey?: string; SessionToken?: string }>(r.stdout);
        if (r.status !== 0 || !c?.AccessKeyId || !c.SecretAccessKey) {
          throw new Error(`the AWS CLI gave no credentials (${firstError(r)}). Sign in (aws sso login, or aws configure); AWS CLI version 2 is needed`);
        }
        return { accessKeyId: c.AccessKeyId, secretAccessKey: c.SecretAccessKey, ...(c.SessionToken ? { sessionToken: c.SessionToken } : {}) };
      }),
    };
  }
  if (ref.vault === 'azure-kv' && runner.which('az')) {
    const resource = ref.managedHsm ? 'https://managedhsm.azure.net' : 'https://vault.azure.net';
    return {
      azureAccessToken: once(() => {
        const r = runner.run('az', ['account', 'get-access-token', '--resource', resource, '--output', 'json', ...(login.azureSubscription ? ['--subscription', login.azureSubscription] : [])]);
        const token = parseJson<{ accessToken?: string }>(r.stdout)?.accessToken;
        if (r.status !== 0 || !token) throw new Error(`the Azure CLI gave no access token (${firstError(r)}). Sign in with: az login`);
        return token;
      }),
    };
  }
  return {};
}

export interface KeyLoading {
  runner: Runner;
  fetch?: FetchLike;
  env?: Record<string, string | undefined>;
  login?: CloudLogin;
}

export const SLOT_ENV: Record<KeyRole, string> = {
  live: 'CLIKGATE_SIGNING_KEY',
  backup: 'CLIKGATE_SIGNING_BACKUP_KEY',
  test: 'CLIKGATE_SIGNING_TEST_KEY',
};

/**
 * A key that can sign: a secret key (`cgsk_<role>_…`) or a key vault reference, read with the engineer's own
 * cloud login. `where` names where the text came from, for messages; a message never contains the key.
 */
export async function loadSigningKey(text: string, role: KeyRole, where: string, loading: KeyLoading): Promise<SigningKey> {
  const value = text.trim();
  if (readVaultReference(value)) {
    try {
      const resolve = vaultResolver({ ...cloudVaultOptions(value, loading.runner, loading.login), ...(loading.fetch ? { fetch: loading.fetch } : {}), ...(loading.env ? { env: loading.env } : {}) });
      return await resolve(value, role);
    } catch (e) {
      throw new Error(`${where}: the key vault key can't be used: ${(e as Error).message}`);
    }
  }
  if (/^(gcp-kms|aws-kms|azure-kv):\/\//.test(value)) throw new Error(`${where} isn't a key vault reference the signing core can read (gcp-kms://projects/…/cryptoKeys/…, aws-kms://<key ARN>, azure-kv://<vault>/keys/<name>/<version>)`);
  let secret;
  try {
    secret = parseSecretKey(value);
  } catch (e) {
    throw new Error(`${where}: ${e instanceof KeyError ? e.message : 'not a signing key'}`);
  }
  if (secret.role !== role) throw new Error(`${where} holds a ${secret.role} key (cgsk_${secret.role}_…); it needs the ${role} key (cgsk_${role}_…)`);
  return localSigningKey(secret);
}

/** The key ID of a key given as a key ID, a public key, a secret key or a key vault reference. */
export async function keyIdOf(text: string, role: KeyRole, where: string, loading: KeyLoading): Promise<string> {
  const value = text.trim();
  if (/^[a-z2-7]{16}$/.test(value)) return value;
  if (value.startsWith('cgpk_')) {
    let key;
    try {
      key = parsePublicKey(value);
    } catch (e) {
      throw new Error(`${where}: ${e instanceof KeyError ? e.message : 'not a public key'}`);
    }
    if (key.role !== role) throw new Error(`${where} is a ${key.role} public key; it needs the ${role} key`);
    return key.keyId;
  }
  if (value.startsWith('cgsk_')) {
    try {
      const secret = parseSecretKey(value);
      if (secret.role !== role) throw new Error(`${where} holds a ${secret.role} key; it needs the ${role} key`);
      return publicKeyOf(secret).keyId;
    } catch (e) {
      throw new Error(`${where}: ${e instanceof KeyError ? e.message : (e as Error).message}`);
    }
  }
  return (await loadSigningKey(value, role, where, loading)).publicKey.keyId;
}
