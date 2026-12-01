// Stand-ins for the three clouds: their command-line tools (gcloud, aws, az) and the key APIs the signing core's
// vault adapters call. Keys are real key pairs held in memory; nothing reaches a real cloud.
import { generateKeyPairSync, sign as cryptoSign, type KeyObject } from 'node:crypto';
import { formatSecretKey, makeSecretKey, type FetchLike, type KeyAlgorithm, type KeyRole } from '@clikgate/signing';
import type { RunResult, Runner } from '../src/signing/exec';

interface HeldKey {
  algorithm: KeyAlgorithm;
  privateKey: KeyObject;
  publicKey: KeyObject;
}

const ok = (stdout = '', stderr = ''): RunResult => ({ status: 0, stdout, stderr });
const err = (stderr: string, status = 1): RunResult => ({ status, stdout: '', stderr });
const json = (v: unknown) => ok(JSON.stringify(v));

function makeKey(algorithm: KeyAlgorithm): HeldKey {
  const pair = algorithm === 'ed25519' ? generateKeyPairSync('ed25519') : generateKeyPairSync('ec', { namedCurve: 'P-256' });
  return { algorithm, privateKey: pair.privateKey, publicKey: pair.publicKey };
}

/** The value after a flag (`--project p` or `--project=p`). */
function flag(args: string[], name: string): string | undefined {
  const i = args.indexOf(name);
  if (i >= 0) return args[i + 1];
  const inline = args.find((a) => a.startsWith(`${name}=`));
  return inline?.slice(name.length + 1);
}

export class FakeCloud implements Runner {
  readonly calls: string[][] = [];
  readonly tools = new Set(['gcloud', 'aws', 'az']);
  /** Clikgate's own API must never be called by init. */
  readonly restCalls: string[] = [];

  // Google Cloud
  gcpAccount = 'engineer@bank.example';
  gcpProject = 'bank-signing';
  readonly gcpApiOff = new Set<string>();
  readonly gcpRings = new Set<string>();
  readonly gcpKeys = new Map<string, HeldKey>();
  readonly gcpBindings: { key: string; member: string; role: string }[] = [];

  // AWS
  awsVersion = 'aws-cli/2.22.0 Python/3.12.6 Darwin/24.6.0';
  readonly awsProfiles: Record<string, { account: string; signedIn: boolean }> = { default: { account: '111111111111', signedIn: true }, backup: { account: '222222222222', signedIn: true } };
  awsRegion = 'eu-west-1';
  readonly awsKeys = new Map<string, HeldKey & { arn: string; keyId: string; policy: string; spec: string }>();
  readonly awsAliases = new Map<string, string>();
  readonly awsGrants: { arn: string; grantee: string; operations: string[] }[] = [];

  // Azure
  azSignedIn = true;
  readonly azVaults = new Map<string, { rbac: boolean; premium: boolean; purge: boolean; subscription: string }>();
  readonly azKeys = new Map<string, HeldKey & { kid: string; kty: string; ops: string[] }>();
  readonly azAssignments: { assignee: string; role: string; scope: string }[] = [];
  readonly azPolicies: { vault: string; objectId: string; permissions: string[] }[] = [];

  which(tool: string): string | undefined {
    return this.tools.has(tool) ? `/fake/bin/${tool}` : undefined;
  }

  run(tool: string, args: string[]): RunResult {
    this.calls.push([tool, ...args]);
    if (!this.tools.has(tool)) return err(`${tool}: not found`, 127);
    if (tool === 'gcloud') return this.gcloud(args);
    if (tool === 'aws') return this.aws(args);
    return this.az(args);
  }

  /** The commands run, as text, without the read-only ones. */
  changes(): string[] {
    return this.calls
      .map((c) => c.join(' '))
      .filter((c) => / (create|enable|add-iam-policy-binding|create-key|create-alias|create-grant|update|set-policy) /.test(` ${c} `) && !/ (describe|show|list|get-value|get-caller-identity) /.test(c));
  }

  // ----------------------------------------------------------------------------------------------- gcloud

  private gcloud(args: string[]): RunResult {
    const line = args.join(' ');
    if (line.startsWith('auth list')) return ok(this.gcpAccount ? `${this.gcpAccount}\n` : '');
    if (line === 'auth print-access-token') return this.gcpAccount ? ok('ya29.fake-token\n') : err('ERROR: (gcloud.auth.print-access-token) You do not currently have an active account selected.');
    if (line === 'config get-value project') return ok(`${this.gcpProject}\n`);
    const project = flag(args, '--project') ?? '';
    const location = flag(args, '--location') ?? '';
    if (args[0] === 'services' && args[1] === 'list') return ok(this.gcpApiOff.has(project) ? '' : 'cloudkms.googleapis.com\n');
    if (args[0] === 'services' && args[1] === 'enable') {
      this.gcpApiOff.delete(project);
      return ok();
    }
    if (args[0] !== 'kms') return err(`ERROR: unknown command ${line}`);
    if (this.gcpApiOff.has(project)) return err(`ERROR: (gcloud.kms) PERMISSION_DENIED: Cloud Key Management Service (KMS) API has not been used in project ${project} before or it is disabled.`);
    const ringName = args[1] === 'keyrings' ? args[3] : flag(args, '--keyring');
    const ring = `projects/${project}/locations/${location}/keyRings/${ringName}`;
    if (args[1] === 'keyrings' && args[2] === 'describe') return this.gcpRings.has(ring) ? ok(`${ring}\n`) : err(`ERROR: (gcloud.kms.keyrings.describe) NOT_FOUND: ${ring} not found.`);
    if (args[1] === 'keyrings' && args[2] === 'create') {
      this.gcpRings.add(ring);
      return ok();
    }
    const name = `${ring}/cryptoKeys/${args[3]}`;
    if (args[1] === 'keys' && args[2] === 'describe') {
      const key = this.gcpKeys.get(name);
      if (!key) return err(`ERROR: (gcloud.kms.keys.describe) NOT_FOUND: ${name} not found.`);
      return json({ name, purpose: 'ASYMMETRIC_SIGN', versionTemplate: { algorithm: key.algorithm === 'ed25519' ? 'EC_SIGN_ED25519' : 'EC_SIGN_P256_SHA256', protectionLevel: 'SOFTWARE' } });
    }
    if (args[1] === 'keys' && args[2] === 'create') {
      if (!this.gcpRings.has(ring)) return err(`ERROR: NOT_FOUND: ${ring}`);
      if (this.gcpKeys.has(name)) return err(`ERROR: (gcloud.kms.keys.create) ALREADY_EXISTS: ${name}`);
      if (flag(args, '--purpose') !== 'asymmetric-signing') return err('ERROR: wrong purpose');
      const algorithm = flag(args, '--default-algorithm') === 'ec-sign-ed25519' ? 'ed25519' : 'p256';
      this.gcpKeys.set(name, makeKey(algorithm));
      return ok();
    }
    if (args[1] === 'keys' && args[2] === 'add-iam-policy-binding') {
      if (!this.gcpKeys.has(name)) return err(`ERROR: NOT_FOUND: ${name}`);
      this.gcpBindings.push({ key: name, member: flag(args, '--member') ?? '', role: flag(args, '--role') ?? '' });
      return ok();
    }
    return err(`ERROR: unknown command ${line}`);
  }

  // ------------------------------------------------------------------------------------------------- aws

  private aws(args: string[]): RunResult {
    if (args[0] === '--version') return ok(this.awsVersion);
    const profile = flag(args, '--profile') ?? 'default';
    const who = this.awsProfiles[profile];
    if (!who) return err(`The config profile (${profile}) could not be found`, 255);
    if (args[0] === 'configure' && args[1] === 'get') return ok(`${this.awsRegion}\n`);
    if (!who.signedIn) return err('Unable to locate credentials. You can configure credentials by running "aws configure".', 255);
    if (args[0] === 'configure' && args[1] === 'export-credentials') return json({ Version: 1, AccessKeyId: `AKIA${who.account}`, SecretAccessKey: 'fake-secret', SessionToken: 'fake-session' });
    if (args[0] === 'sts') return json({ UserId: 'AIDA', Account: who.account, Arn: `arn:aws:iam::${who.account}:user/engineer` });
    const region = flag(args, '--region') ?? '';
    const keyArg = flag(args, '--key-id') ?? '';
    const find = (id: string) => {
      const viaAlias = this.awsAliases.get(`${who.account}:${region}:${id}`);
      return [...this.awsKeys.values()].find((k) => k.arn === (viaAlias ?? id) || k.keyId === id);
    };
    const meta = (k: { arn: string; keyId: string; spec: string }) => ({ KeyMetadata: { KeyId: k.keyId, Arn: k.arn, KeySpec: k.spec, KeyUsage: 'SIGN_VERIFY', KeyState: 'Enabled' } });
    if (args[1] === 'describe-key') {
      const k = find(keyArg);
      return k ? json(meta(k)) : err(`An error occurred (NotFoundException) when calling the DescribeKey operation: Alias ${keyArg} is not found.`, 254);
    }
    if (args[1] === 'create-key') {
      const spec = flag(args, '--key-spec') ?? '';
      const policy = flag(args, '--policy') ?? '';
      const keyId = `${(this.awsKeys.size + 1).toString(16).padStart(8, '0')}-1234-1234-1234-123456789abc`;
      const arn = `arn:aws:kms:${region}:${who.account}:key/${keyId}`;
      this.awsKeys.set(arn, { ...makeKey(spec === 'ECC_NIST_EDWARDS25519' ? 'ed25519' : 'p256'), arn, keyId, policy, spec });
      return json(meta(this.awsKeys.get(arn)!));
    }
    if (args[1] === 'create-alias') {
      const k = find(flag(args, '--target-key-id') ?? '');
      if (!k) return err('NotFoundException', 254);
      this.awsAliases.set(`${who.account}:${region}:${flag(args, '--alias-name')}`, k.arn);
      return ok();
    }
    if (args[1] === 'list-grants') {
      return json({ Grants: this.awsGrants.filter((g) => g.arn === keyArg).map((g) => ({ GranteePrincipal: g.grantee, Operations: g.operations })) });
    }
    if (args[1] === 'create-grant') {
      const i = args.indexOf('--operations');
      const operations: string[] = [];
      for (let j = i + 1; j < args.length && !args[j].startsWith('--'); j++) operations.push(args[j]);
      this.awsGrants.push({ arn: keyArg, grantee: flag(args, '--grantee-principal') ?? '', operations });
      return json({ GrantToken: 'token', GrantId: 'grant' });
    }
    return err(`unknown aws command ${args.join(' ')}`);
  }

  // -------------------------------------------------------------------------------------------------- az

  private az(args: string[]): RunResult {
    if (!this.azSignedIn) return err("ERROR: Please run 'az login' to setup account.");
    if (args[0] === 'account' && args[1] === 'show') return json({ id: '00000000-0000-0000-0000-00000000aaaa', tenantId: 't', user: { name: 'engineer@bank.example' } });
    if (args[0] === 'account' && args[1] === 'get-access-token') return json({ accessToken: 'fake-azure-token' });
    const vaultName = flag(args, '--vault-name') ?? flag(args, '--name') ?? '';
    const vault = this.azVaults.get(vaultName);
    const vaultId = `/subscriptions/${vault?.subscription}/resourceGroups/rg/providers/Microsoft.KeyVault/vaults/${vaultName}`;
    if (args[0] === 'keyvault' && args[1] === 'show') {
      if (!vault) return err(`ERROR: The Vault '${vaultName}' not found within subscription.`, 3);
      return json({ id: vaultId, properties: { enableRbacAuthorization: vault.rbac, enablePurgeProtection: vault.purge ? true : null, sku: { name: vault.premium ? 'premium' : 'standard' } } });
    }
    if (args[0] === 'keyvault' && args[1] === 'update') {
      vault!.purge = true;
      return ok();
    }
    if (args[0] === 'keyvault' && args[1] === 'set-policy') {
      const i = args.indexOf('--key-permissions');
      this.azPolicies.push({ vault: vaultName, objectId: flag(args, '--object-id') ?? '', permissions: args.slice(i + 1, args.indexOf('--output')) });
      return ok();
    }
    if (args[0] === 'keyvault' && args[1] === 'key') {
      const name = flag(args, '--name') ?? '';
      const id = `${vaultName}/${name}`;
      if (args[2] === 'show') {
        const k = this.azKeys.get(id);
        return k ? json({ key: { kid: k.kid, kty: k.kty, crv: 'P-256' } }) : err(`ERROR: (KeyNotFound) A key with (name/id) ${name} was not found in this key vault.`);
      }
      if (args[2] === 'create') {
        const i = args.indexOf('--ops');
        const ops = args.slice(i + 1, args.indexOf('--tags'));
        const version = Buffer.from(`${id}-v1`).toString('hex').slice(0, 32).padEnd(32, '0');
        const kid = `https://${vaultName}.vault.azure.net/keys/${name}/${version}`;
        this.azKeys.set(id, { ...makeKey('p256'), kid, kty: flag(args, '--kty') ?? '', ops });
        return json({ key: { kid } });
      }
    }
    if (args[0] === 'role' && args[1] === 'assignment') {
      this.azAssignments.push({ assignee: flag(args, '--assignee-object-id') ?? '', role: flag(args, '--role') ?? '', scope: flag(args, '--scope') ?? '' });
      return ok();
    }
    return err(`ERROR: unknown az command ${args.join(' ')}`);
  }

  // ------------------------------------------------------------------------------------- the key APIs

  /** The REST key APIs (Cloud KMS, AWS KMS, Key Vault), for the signing core's adapters. */
  readonly fetch: FetchLike = async (url, init) => {
    this.restCalls.push(`${init.method} ${url}`);
    const answer = (status: number, body: unknown) => ({ status, text: () => Promise.resolve(JSON.stringify(body)) });
    const spki = (k: HeldKey) => k.publicKey.export({ format: 'der', type: 'spki' }) as Buffer;
    if (url.startsWith('https://cloudkms.googleapis.com/v1/')) {
      if (init.headers.Authorization !== 'Bearer ya29.fake-token') return answer(401, { error: { status: 'UNAUTHENTICATED' } });
      const name = url.replace('https://cloudkms.googleapis.com/v1/', '').replace(/\/cryptoKeyVersions\/1(\/publicKey|:asymmetricSign)$/, '');
      const key = this.gcpKeys.get(name);
      if (!key) return answer(404, { error: { status: 'NOT_FOUND' } });
      if (url.endsWith('/publicKey')) return answer(200, { pem: key.publicKey.export({ format: 'pem', type: 'spki' }), algorithm: key.algorithm === 'ed25519' ? 'EC_SIGN_ED25519' : 'EC_SIGN_P256_SHA256' });
      const body = JSON.parse(init.body ?? '{}') as { data?: string };
      if (key.algorithm !== 'ed25519' || !body.data) return answer(400, { error: { status: 'INVALID_ARGUMENT' } });
      return answer(200, { signature: cryptoSign(null, Buffer.from(body.data, 'base64'), key.privateKey).toString('base64') });
    }
    if (/^https:\/\/kms\.[a-z0-9-]+\.amazonaws\.com\/$/.test(url)) {
      if (!/^AWS4-HMAC-SHA256 Credential=AKIA/.test(init.headers.authorization ?? '')) return answer(400, { __type: 'MissingAuthenticationTokenException' });
      const body = JSON.parse(init.body ?? '{}') as { KeyId?: string; Message?: string };
      const key = this.awsKeys.get(body.KeyId ?? '');
      if (!key) return answer(400, { __type: 'NotFoundException' });
      const target = init.headers['x-amz-target'];
      if (target === 'TrentService.GetPublicKey') return answer(200, { KeySpec: key.spec, KeyUsage: 'SIGN_VERIFY', PublicKey: spki(key).toString('base64') });
      if (target === 'TrentService.Sign' && key.algorithm === 'ed25519') return answer(200, { Signature: cryptoSign(null, Buffer.from(body.Message ?? '', 'base64'), key.privateKey).toString('base64') });
      return answer(400, { __type: 'UnsupportedOperationException' });
    }
    const az = /^https:\/\/([a-z0-9-]+)\.vault\.azure\.net\/keys\/([A-Za-z0-9-]+)\/([0-9a-f]{32})\?api-version=/.exec(url);
    if (az) {
      if (init.headers.Authorization !== 'Bearer fake-azure-token') return answer(401, { error: { code: 'Unauthorized' } });
      const key = this.azKeys.get(`${az[1]}/${az[2]}`);
      if (!key) return answer(404, { error: { code: 'KeyNotFound' } });
      const jwk = key.publicKey.export({ format: 'jwk' });
      return answer(200, { key: { kid: key.kid, kty: key.kty, crv: 'P-256', x: jwk.x, y: jwk.y } });
    }
    return answer(599, { error: { code: 'unexpected_address' } });
  };

  /** The `cgpk_…` text the vault key at this reference has (the signing core computes the same). */
  gcpKey(name: string): HeldKey | undefined {
    return this.gcpKeys.get(name);
  }
}

/** A secret key for tests (the dashboard makes these in the browser; no command does). */
export function testSecretKey(role: KeyRole, seed: number): string {
  return formatSecretKey(makeSecretKey(role, 'ed25519', new Uint8Array(32).fill(seed)));
}
