import * as fs from 'node:fs';
import * as os from 'node:os';
import * as path from 'node:path';
import {
  canonicalize,
  parsePublicKey,
  parseRules,
  parseSecretKey,
  publicKeyOf,
  readRevocationNotice,
  verifyDocument,
  type FetchLike,
} from '@clikgate/signing';
import { afterEach, describe, expect, it, vi } from 'vitest';
import { parseArgs, UsageError } from '../src/args';
import { main } from '../src/index';
import { STARTER } from '../src/signing/settingsFile';
import { ScriptedUI } from './helpers';
import { FakeCloud, testSecretKey } from './signingFakes';

const ORG = 'org_01JE0000000000000000000000';
const LIVE_API_KEY = 'cg_live_signingtest0001';
const TEST_API_KEY = 'cg_test_signingtest0001';
const LIVE = testSecretKey('live', 1);
const BACKUP = testSecretKey('backup', 2);
const TEST = testSecretKey('test', 3);
const kid = (secret: string) => publicKeyOf(parseSecretKey(secret)).keyId;
const pub = (secret: string) => publicKeyOf(parseSecretKey(secret));
const SA = 'clikgate-signer@bank-signing.iam.gserviceaccount.com';

function tmp(): string {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'clikgate-signing-'));
}

/** A fetch that fails the test if anything reaches Clikgate. */
function noClikgate(): typeof fetch & { calls: string[] } {
  const calls: string[] = [];
  const f = (async (input: string | URL | Request) => {
    calls.push(String(input));
    throw new Error('nothing may be sent to Clikgate');
  }) as unknown as typeof fetch & { calls: string[] };
  f.calls = calls;
  return f;
}

async function run(argv: string[], deps: Parameters<typeof main>[1] & { ui: ScriptedUI }): Promise<{ code: number; text: string }> {
  const code = await main(argv, { env: {}, sleep: async () => undefined, ...deps });
  return { code, text: deps.ui.text };
}

afterEach(() => {
  vi.restoreAllMocks();
});

describe('signing: arguments', () => {
  it('reads the signing command and its flags, with the general ones', () => {
    const o = parseArgs(['signing', 'init', '--vault', 'gcp', '--project=bank-signing', '--location', 'europe-west1', '--signer', SA, '--yes', '--cwd', '/x']);
    expect(o.command).toBe('signing');
    expect(o.signing).toMatchObject({ action: 'init', vault: 'gcp', project: 'bank-signing', location: 'europe-west1', signer: SA });
    expect(o.yes).toBe(true);
    expect(o.cwd).toBe('/x');
  });

  it('refuses flags of another action, a key other than live, and secret keys on the command line', () => {
    expect(() => parseArgs(['signing', 'dev', '--vault', 'gcp'])).toThrow(/--vault doesn't work with signing dev/);
    expect(() => parseArgs(['signing', 'revoke'])).toThrow(/needs --key live/);
    expect(() => parseArgs(['signing', 'revoke', '--key', 'backup'])).toThrow(/Only the main key can be revoked/);
    expect(() => parseArgs(['signing', 'revoke', '--key', 'live', '--backup-key', BACKUP])).toThrow(/Never put a secret key on the command line/);
    expect(() => parseArgs(['signing', 'revoke', '--key', 'live', '--key-id', LIVE])).toThrow(/never a secret key/);
    expect(() => parseArgs(['signing', 'init', '--vault', 'oracle'])).toThrow(UsageError);
    expect(() => parseArgs(['signing', 'check', '--platform', 'ios'])).toThrow(UsageError);
    expect(() => parseArgs(['signing', 'dev', '--dry-run'])).toThrow(/--dry-run works with signing init/);
    expect(() => parseArgs(['signing', 'check', '--api-key', LIVE_API_KEY])).toThrow(/--api-key works with signing revoke and signing dev/);
  });

  it('no command creates secret keys: it points to the dashboard', async () => {
    for (const argv of [['signing', 'keygen'], ['signing', 'create-keys'], ['signing', 'generate'], ['signing', 'init', '--secret']]) {
      let err = '';
      vi.spyOn(process.stderr, 'write').mockImplementation((chunk: string | Uint8Array) => {
        err += chunk.toString();
        return true;
      });
      const code = await main(argv, { ui: new ScriptedUI([], false) });
      vi.restoreAllMocks();
      expect(code).toBe(1);
      expect(err).toContain('No command creates secret signing keys.');
      expect(err).toContain('Settings › In-app messages › Signing › Create signing keys');
    }
  });

  it('signing --help prints the signing usage', async () => {
    let out = '';
    vi.spyOn(process.stdout, 'write').mockImplementation((chunk: string | Uint8Array) => {
      out += chunk.toString();
      return true;
    });
    expect(await main(['signing', '--help'], { ui: new ScriptedUI() })).toBe(0);
    expect(out).toContain('npx @clikgate/setup signing init --vault <gcp|aws|azure>');
    expect(out).toContain('No command creates secret keys');
  });
});

describe('signing init (no key vault)', () => {
  it('points to the dashboard and writes the commented starter file, which the core accepts', async () => {
    const dir = tmp();
    const ui = new ScriptedUI([], false);
    const r = await run(['signing', 'init', '--cwd', dir, '--org', ORG, '--yes'], { ui, fetch: noClikgate() });
    expect(r.code).toBe(0);
    expect(r.text).toContain('Settings › In-app messages › Signing › Create signing keys');
    const text = fs.readFileSync(path.join(dir, 'clikgate-signing.yaml'), 'utf8');
    expect(text).toContain(`organization: ${ORG}`);
    expect(parseRules(text).organization).toBe(ORG);
    expect(text).not.toMatch(/cgsk_/);
  });

  it('leaves an existing file alone', async () => {
    const dir = tmp();
    fs.writeFileSync(path.join(dir, 'clikgate-signing.yaml'), 'version: 1\n');
    const r = await run(['signing', 'init', '--cwd', dir, '--yes'], { ui: new ScriptedUI([], false) });
    expect(r.code).toBe(0);
    expect(r.text).toContain('already exists');
    expect(fs.readFileSync(path.join(dir, 'clikgate-signing.yaml'), 'utf8')).toBe('version: 1\n');
  });
});

describe('signing init --vault gcp', () => {
  const args = (dir: string, extra: string[] = []) => ['signing', 'init', '--vault', 'gcp', '--cwd', dir, '--location', 'europe-west1', '--signer', SA, '--org', ORG, ...extra];

  it('creates the three keys (backup in its own project), lets only the signer sign with live and test, writes references and public keys', async () => {
    const cloud = new FakeCloud();
    const dir = tmp();
    const ui = new ScriptedUI([], false);
    const clikgate = noClikgate();
    const r = await run(args(dir, ['--backup-project', 'bank-signing-backup', '--yes']), { ui, runner: cloud, coreFetch: cloud.fetch, fetch: clikgate });
    expect(r.code, r.text).toBe(0);

    const ring = 'projects/bank-signing/locations/europe-west1/keyRings/clikgate';
    const backupRing = 'projects/bank-signing-backup/locations/europe-west1/keyRings/clikgate';
    expect([...cloud.gcpKeys.keys()].sort()).toEqual([`${backupRing}/cryptoKeys/backup`, `${ring}/cryptoKeys/live`, `${ring}/cryptoKeys/test`].sort());
    const creates = cloud.calls.filter((c) => c[1] === 'kms' && c[2] === 'keys' && c[3] === 'create').map((c) => c.join(' '));
    for (const c of creates) {
      expect(c).toContain('--purpose asymmetric-signing --default-algorithm ec-sign-ed25519 --protection-level software --destroy-scheduled-duration 120d');
    }
    // Sign and read the public half, on the live and test keys only
    expect(cloud.gcpBindings.map((b) => `${b.key.split('/').pop()} ${b.role} ${b.member}`).sort()).toEqual([
      `live roles/cloudkms.publicKeyViewer serviceAccount:${SA}`,
      `live roles/cloudkms.signer serviceAccount:${SA}`,
      `test roles/cloudkms.publicKeyViewer serviceAccount:${SA}`,
      `test roles/cloudkms.signer serviceAccount:${SA}`,
    ]);

    const text = fs.readFileSync(path.join(dir, 'clikgate-signing.yaml'), 'utf8');
    const rules = parseRules(text);
    expect(rules.organization).toBe(ORG);
    expect(rules.keys).toEqual({
      live: [`gcp-kms://${ring}/cryptoKeys/live/cryptoKeyVersions/1`],
      backup: [],
      test: [`gcp-kms://${ring}/cryptoKeys/test/cryptoKeyVersions/1`],
    });
    expect(text).toContain(`# backup key, kept apart: gcp-kms://${backupRing}/cryptoKeys/backup/cryptoKeyVersions/1`);
    expect(rules.publicKeys.map((k) => k.role)).toEqual(['live', 'backup', 'test']);
    // The public keys in the file are the vault's own
    const spki = (name: string) => (cloud.gcpKeys.get(name)!.publicKey.export({ format: 'jwk' }).x as string);
    expect(Buffer.from(rules.publicKeys[0].bytes).toString('base64url')).toBe(spki(`${ring}/cryptoKeys/live`));
    expect(Buffer.from(rules.publicKeys[1].bytes).toString('base64url')).toBe(spki(`${backupRing}/cryptoKeys/backup`));
    // The rest of the file is the starter's rules
    expect(text).toContain('mode: rules');
    expect(text).not.toMatch(/cgsk_|PRIVATE KEY/);

    for (const k of rules.publicKeys) expect(r.text).toContain(k.text);
    expect(r.text).toContain(`ClikgateMessages.configure(signingKeys: ["${rules.publicKeys[0].text}", "${rules.publicKeys[1].text}", "${rules.publicKeys[2].text}"])`);
    expect(r.text).toContain('iOS (ClikgateEngage):\n    import ClikgateMessages\n    ClikgateMessages.configure(signingKeys: [');
    expect(r.text).toContain(`Android (com.clikgate:clikgate-engage):\n    ClikgateMessages.setSigningKeys(listOf("${rules.publicKeys[0].text}"`);
    expect(r.text).toContain('Nothing is sent to Clikgate.');
    expect(r.text).toContain('Settings › In-app messages › Signing › Key vault');
    // Nothing went to Clikgate; the vault calls only read public keys
    expect(clikgate.calls).toEqual([]);
    expect(cloud.restCalls.every((c) => c.startsWith('GET https://cloudkms.googleapis.com/') && c.endsWith('/publicKey'))).toBe(true);
    expect(r.text).not.toContain('ya29.fake-token');
  });

  it('--dry-run checks and shows the plan, and creates nothing', async () => {
    const cloud = new FakeCloud();
    cloud.gcpApiOff.add('bank-signing');
    const dir = tmp();
    const r = await run(args(dir, ['--dry-run']), { ui: new ScriptedUI([], false), runner: cloud, coreFetch: cloud.fetch });
    expect(r.code).toBe(0);
    expect(r.text).toContain('Turn on the Cloud KMS API in bank-signing.');
    expect(r.text).toContain('Create the live key: bank-signing/europe-west1/clikgate/live, EC_SIGN_ED25519, SOFTWARE');
    expect(r.text).toContain('Warning: the backup key would be kept with the main key');
    expect(r.text).toContain('Dry run: nothing was created.');
    expect(cloud.changes()).toEqual([]);
    expect(fs.existsSync(path.join(dir, 'clikgate-signing.yaml'))).toBe(false);
  });

  it('asks before keeping the backup with the main key, and stops on no', async () => {
    const cloud = new FakeCloud();
    const ui = new ScriptedUI([
      [/Project for the backup key/, ''],
      [/Keep the backup key with the main key anyway/, false],
    ]);
    const r = await run(args(tmp()), { ui, runner: cloud, coreFetch: cloud.fetch });
    expect(r.code).toBe(2);
    expect(r.text).toContain('Run it again with --backup-project.');
    expect(cloud.changes()).toEqual([]);
  });

  it('asks for confirmation in a terminal, and with HSM protection', async () => {
    const cloud = new FakeCloud();
    const ui = new ScriptedUI([
      [/Project for the backup key/, 'bank-signing-backup'],
      [/Create the keys in Google Cloud KMS/, true],
    ]);
    const r = await run(args(tmp(), ['--hsm']), { ui, runner: cloud, coreFetch: cloud.fetch });
    expect(r.code, r.text).toBe(0);
    expect(cloud.calls.filter((c) => c[3] === 'create' && c[2] === 'keys').every((c) => c.join(' ').includes('--protection-level hsm'))).toBe(true);
  });

  it('a second run uses the keys the first one made', async () => {
    const cloud = new FakeCloud();
    const first = tmp();
    await run(args(first, ['--backup-project', 'bank-signing-backup', '--yes']), { ui: new ScriptedUI([], false), runner: cloud, coreFetch: cloud.fetch });
    const created = cloud.gcpKeys.size;
    const second = tmp();
    const r = await run(args(second, ['--backup-project', 'bank-signing-backup', '--yes']), { ui: new ScriptedUI([], false), runner: cloud, coreFetch: cloud.fetch });
    expect(r.code, r.text).toBe(0);
    expect(cloud.gcpKeys.size).toBe(created);
    expect(r.text).toContain('Use the existing live key');
    expect(fs.readFileSync(path.join(second, 'clikgate-signing.yaml'), 'utf8')).toBe(fs.readFileSync(path.join(first, 'clikgate-signing.yaml'), 'utf8'));
  });

  it('adds the keys to an existing settings file without keys, and only prints them when it has keys', async () => {
    const cloud = new FakeCloud();
    const dir = tmp();
    const file = path.join(dir, 'clikgate-signing.yaml');
    fs.writeFileSync(file, 'version: 1\nmode: rules\n');
    let r = await run(args(dir, ['--backup-project', 'bank-signing-backup', '--yes']), { ui: new ScriptedUI([], false), runner: cloud, coreFetch: cloud.fetch });
    expect(r.code, r.text).toBe(0);
    const added = fs.readFileSync(file, 'utf8');
    expect(added.startsWith('version: 1\nmode: rules\n')).toBe(true);
    expect(parseRules(added).publicKeys).toHaveLength(3);
    r = await run(args(dir, ['--backup-project', 'bank-signing-backup', '--yes']), { ui: new ScriptedUI([], false), runner: cloud, coreFetch: cloud.fetch });
    expect(r.code).toBe(0);
    expect(r.text).toContain('already lists keys. Put this in it');
    expect(fs.readFileSync(file, 'utf8')).toBe(added);
  });

  it('checks the prerequisites: gcloud installed and signed in, a project, a location', async () => {
    const missing = new FakeCloud();
    missing.tools.delete('gcloud');
    let r = await run(args(tmp(), ['--yes']), { ui: new ScriptedUI([], false), runner: missing });
    expect(r.code).toBe(1);
    expect(r.text).toContain('The Google Cloud CLI (gcloud) is needed');

    const signedOut = new FakeCloud();
    signedOut.gcpAccount = '';
    r = await run(args(tmp(), ['--yes']), { ui: new ScriptedUI([], false), runner: signedOut });
    expect(r.text).toContain('gcloud auth login');

    const noLocation = new FakeCloud();
    r = await run(['signing', 'init', '--vault', 'gcp', '--cwd', tmp(), '--signer', SA, '--yes'], { ui: new ScriptedUI([], false), runner: noLocation });
    expect(r.code).toBe(1);
    expect(r.text).toContain('--location is needed');

    const badSigner = new FakeCloud();
    r = await run(['signing', 'init', '--vault', 'gcp', '--cwd', tmp(), '--location', 'global', '--signer', 'arn:aws:iam::1:role/x', '--yes'], { ui: new ScriptedUI([], false), runner: badSigner });
    expect(r.text).toContain(`--signer: "arn:aws:iam::1:role/x" isn't valid`);
    expect(noLocation.changes()).toEqual([]);
  });

  it('stops without --yes outside a terminal', async () => {
    const cloud = new FakeCloud();
    const r = await run(args(tmp(), ['--backup-project', 'bank-signing-backup']), { ui: new ScriptedUI([], false), runner: cloud, coreFetch: cloud.fetch });
    expect(r.code).toBe(1);
    expect(r.text).toContain('Run this in a terminal to confirm, or add --yes.');
    expect(cloud.changes()).toEqual([]);
  });
});

describe('signing init --vault aws', () => {
  const ROLE = 'arn:aws:iam::111111111111:role/signing-service';

  it('creates the keys with a policy that refuses deletion, the backup in the backup account, and grants Sign only', async () => {
    const cloud = new FakeCloud();
    const dir = tmp();
    const r = await run(['signing', 'init', '--vault', 'aws', '--cwd', dir, '--signer', ROLE, '--backup-profile', 'backup', '--yes'], {
      ui: new ScriptedUI([], false),
      runner: cloud,
      coreFetch: cloud.fetch,
      fetch: noClikgate(),
    });
    expect(r.code, r.text).toBe(0);
    const keys = [...cloud.awsKeys.values()];
    expect(keys).toHaveLength(3);
    expect(keys.map((k) => k.spec)).toEqual(['ECC_NIST_EDWARDS25519', 'ECC_NIST_EDWARDS25519', 'ECC_NIST_EDWARDS25519']);
    const accounts = keys.map((k) => k.arn.split(':')[4]);
    expect(accounts).toEqual(['111111111111', '222222222222', '111111111111']);
    for (const k of keys) {
      const policy = JSON.parse(k.policy) as { Statement: { Effect: string; Action: string | string[]; Principal: { AWS: string } }[] };
      expect(policy.Statement).toContainEqual(expect.objectContaining({ Effect: 'Deny', Action: 'kms:ScheduleKeyDeletion', Principal: { AWS: '*' } }));
      // The account administers its own key: no one else is named in the policy
      expect(policy.Statement.filter((s) => s.Effect === 'Allow').map((s) => s.Principal.AWS)).toEqual([`arn:aws:iam::${k.arn.split(':')[4]}:root`]);
    }
    expect(cloud.awsGrants).toEqual([
      { arn: keys[0].arn, grantee: ROLE, operations: ['Sign', 'GetPublicKey'] },
      { arn: keys[2].arn, grantee: ROLE, operations: ['Sign', 'GetPublicKey'] },
    ]);
    const rules = parseRules(fs.readFileSync(path.join(dir, 'clikgate-signing.yaml'), 'utf8'));
    expect(rules.keys?.live).toEqual([`aws-kms://${keys[0].arn}`]);
    expect(rules.keys?.test).toEqual([`aws-kms://${keys[2].arn}`]);
    expect(rules.publicKeys).toHaveLength(3);
    // The backup key's public key was read with the backup account's login
    expect(cloud.calls.some((c) => c.join(' ') === 'aws configure export-credentials --format process --profile backup')).toBe(true);
    expect(r.text).not.toContain('fake-secret');
  });

  it('needs AWS CLI version 2 and a sign-in', async () => {
    const old = new FakeCloud();
    old.awsVersion = 'aws-cli/1.33.0 Python/3.9';
    let r = await run(['signing', 'init', '--vault', 'aws', '--cwd', tmp(), '--signer', ROLE, '--yes'], { ui: new ScriptedUI([], false), runner: old });
    expect(r.text).toContain('The AWS CLI version 2 is needed');
    const out = new FakeCloud();
    out.awsProfiles.default.signedIn = false;
    r = await run(['signing', 'init', '--vault', 'aws', '--cwd', tmp(), '--signer', ROLE, '--yes'], { ui: new ScriptedUI([], false), runner: out });
    expect(r.text).toContain("The AWS CLI isn't signed in");
    expect(r.code).toBe(1);
  });
});

describe('signing init --vault azure', () => {
  const PRINCIPAL = '0f0f0f0f-1111-2222-3333-444444444444';

  it('turns on purge protection, creates sign-only P-256 keys, and gives the signer the live and test keys only', async () => {
    const cloud = new FakeCloud();
    cloud.azVaults.set('bank-signing', { rbac: true, premium: true, purge: false, subscription: 's1' });
    cloud.azVaults.set('bank-signing-bk', { rbac: true, premium: true, purge: true, subscription: 's1' });
    const dir = tmp();
    const r = await run(['signing', 'init', '--vault', 'azure', '--cwd', dir, '--vault-name', 'bank-signing', '--backup-vault-name', 'bank-signing-bk', '--signer', PRINCIPAL, '--yes'], {
      ui: new ScriptedUI([], false),
      runner: cloud,
      coreFetch: cloud.fetch,
    });
    expect(r.code, r.text).toBe(0);
    expect(r.text).toContain("Turn on purge protection for the key vault bank-signing (it can't be turned off again)");
    expect(cloud.azVaults.get('bank-signing')!.purge).toBe(true);
    expect([...cloud.azKeys.entries()].map(([id, k]) => `${id} ${k.kty} ${k.ops.join(',')}`).sort()).toEqual([
      'bank-signing-bk/clikgate-signing-backup EC-HSM sign,verify',
      'bank-signing/clikgate-signing-live EC-HSM sign,verify',
      'bank-signing/clikgate-signing-test EC-HSM sign,verify',
    ]);
    expect(cloud.calls.some((c) => c.includes('--exportable'))).toBe(false);
    expect(cloud.azAssignments.map((a) => `${a.role} ${a.scope.split('/').slice(-3).join('/')}`)).toEqual([
      'Key Vault Crypto User bank-signing/keys/clikgate-signing-live',
      'Key Vault Crypto User bank-signing/keys/clikgate-signing-test',
    ]);
    const rules = parseRules(fs.readFileSync(path.join(dir, 'clikgate-signing.yaml'), 'utf8'));
    expect(rules.keys?.live[0]).toMatch(/^azure-kv:\/\/bank-signing\.vault\.azure\.net\/keys\/clikgate-signing-live\/[0-9a-f]{32}$/);
    expect(rules.publicKeys.map((k) => k.algorithm)).toEqual(['p256', 'p256', 'p256']);
  });

  it('has no Ed25519, and an access-policy vault gets get and sign only', async () => {
    const cloud = new FakeCloud();
    cloud.azVaults.set('bank-signing', { rbac: false, premium: false, purge: true, subscription: 's1' });
    cloud.azVaults.set('bank-signing-bk', { rbac: false, premium: false, purge: true, subscription: 's1' });
    let r = await run(['signing', 'init', '--vault', 'azure', '--algorithm', 'ed25519', '--cwd', tmp(), '--vault-name', 'bank-signing', '--signer', PRINCIPAL, '--yes'], { ui: new ScriptedUI([], false), runner: cloud });
    expect(r.text).toContain('Azure Key Vault has no Ed25519 keys');
    r = await run(['signing', 'init', '--vault', 'azure', '--cwd', tmp(), '--vault-name', 'bank-signing', '--backup-vault-name', 'bank-signing-bk', '--signer', PRINCIPAL, '--yes'], {
      ui: new ScriptedUI([], false),
      runner: cloud,
      coreFetch: cloud.fetch,
    });
    expect(r.code, r.text).toBe(0);
    expect(cloud.azPolicies).toEqual([{ vault: 'bank-signing', objectId: PRINCIPAL, permissions: ['get', 'sign'] }]);
    expect([...cloud.azKeys.values()].every((k) => k.kty === 'EC')).toBe(true);
  });
});

/** Clikgate's API for revoke: records what it was sent. */
function clikgateApi(answer: (url: string, body: unknown) => { status: number; body: unknown }) {
  const sent: { url: string; auth: string | null; body: unknown }[] = [];
  const f = (async (input: string | URL | Request, init?: RequestInit) => {
    const url = String(input);
    const body = init?.body ? JSON.parse(String(init.body)) : undefined;
    sent.push({ url, auth: new Headers(init?.headers).get('authorization'), body });
    const a = answer(url, body);
    return new Response(JSON.stringify(a.body), { status: a.status, headers: { 'Content-Type': 'application/json' } });
  }) as typeof fetch;
  return { fetch: f, sent };
}

describe('signing revoke --key live', () => {
  const env = { CLIKGATE_SIGNING_KEY: LIVE, CLIKGATE_SIGNING_BACKUP_KEY: BACKUP, CLIKGATE_API_KEY: LIVE_API_KEY };
  const accepted = () => clikgateApi(() => ({ status: 201, body: { object: 'inapp_signing_revocation', revoked_kid: kid(LIVE), messages_signed_again: 4 } }));

  it('signs the notice with the backup key and sends it after the key ID is typed', async () => {
    const api = accepted();
    const ui = new ScriptedUI([[/Type the key ID to revoke/, kid(LIVE)]]);
    const r = await run(['signing', 'revoke', '--key', 'live', '--org', ORG, '--cwd', tmp()], { ui, env, fetch: api.fetch, now: () => 1_796_083_200_000 });
    expect(r.code, r.text).toBe(0);
    expect(api.sent).toHaveLength(1);
    expect(api.sent[0].url).toBe('https://api.clikgate.com/v1/signing/revocations');
    expect(api.sent[0].auth).toBe(`Bearer ${LIVE_API_KEY}`);
    const notice = api.sent[0].body as { signed: string; signatures: { kid: string; sig: string }[] };
    expect(notice.signed).toBe(canonicalize({ v: 1, type: 'revocation', org: ORG, revoked_kid: kid(LIVE), issued_at: 1_796_083_200 }));
    const read = readRevocationNotice(notice.signed);
    expect(read.ok && read.document.revoked_kid).toBe(kid(LIVE));
    expect(notice.signatures).toHaveLength(1);
    expect(verifyDocument(pub(BACKUP), 'revocation', new TextEncoder().encode(notice.signed), notice.signatures[0])).toBe(true);
    expect(r.text).toContain(`Key ${kid(LIVE)} is revoked. 4 live message(s) will be signed again with the backup key.`);
    expect(r.text).toContain("This can't be undone.");
    expect(r.text).toContain('Set CLIKGATE_SIGNING_KEY to your backup key');
    expect(r.text).not.toContain(BACKUP);
    expect(r.text).not.toContain(LIVE);
    expect(r.text).not.toContain(LIVE_API_KEY);
  });

  it('without --org or a settings file, takes the organisation from the API key', async () => {
    const api = clikgateApi((url) =>
      url.endsWith('/whoami') ? { status: 200, body: { organization_id: ORG, mode: 'live' } } : { status: 201, body: { revoked_kid: kid(LIVE), messages_signed_again: 0 } }
    );
    const r = await run(['signing', 'revoke', '--key', 'live', '--cwd', tmp()], { ui: new ScriptedUI([[/Type the key ID/, kid(LIVE)]]), env, fetch: api.fetch });
    expect(r.code, r.text).toBe(0);
    expect(api.sent.map((c) => c.url)).toEqual(['https://api.clikgate.com/v1/signing/whoami', 'https://api.clikgate.com/v1/signing/revocations']);
    expect(api.sent[0].auth).toBe(`Bearer ${LIVE_API_KEY}`);
    expect(JSON.parse((api.sent[1].body as { signed: string }).signed).org).toBe(ORG);
    expect(r.text).toContain(`Organisation ${ORG} (from the API key).`);
  });

  it('--org wins over the API key, which is then not asked', async () => {
    const api = accepted();
    const r = await run(['signing', 'revoke', '--key', 'live', '--org', ORG, '--cwd', tmp()], { ui: new ScriptedUI([[/Type the key ID/, kid(LIVE)]]), env, fetch: api.fetch });
    expect(r.code, r.text).toBe(0);
    expect(api.sent.map((c) => c.url)).toEqual(['https://api.clikgate.com/v1/signing/revocations']);
  });

  it('sends nothing unless the key ID is typed, and never outside a terminal', async () => {
    const api = accepted();
    let r = await run(['signing', 'revoke', '--key', 'live', '--org', ORG, '--cwd', tmp()], { ui: new ScriptedUI([[/Type the key ID/, 'yes']]), env, fetch: api.fetch });
    expect(r.code).toBe(2);
    expect(r.text).toContain('nothing was sent');
    r = await run(['signing', 'revoke', '--key', 'live', '--org', ORG, '--cwd', tmp(), '--yes'], { ui: new ScriptedUI([], false), env, fetch: api.fetch });
    expect(r.code).toBe(1);
    expect(r.text).toContain('run it in a terminal');
    expect(api.sent).toEqual([]);
  });

  it('--print-only makes the notice without an API key and sends nothing', async () => {
    const api = accepted();
    const r = await run(['signing', 'revoke', '--key', 'live', '--org', ORG, '--print-only', '--cwd', tmp()], {
      ui: new ScriptedUI([], false),
      env: { CLIKGATE_SIGNING_BACKUP_KEY: BACKUP },
      fetch: api.fetch,
      // the main key is lost: named by its public key
    }).catch((e) => ({ code: -1, text: String(e) }));
    expect(r.code).toBe(1);
    expect(r.text).toContain('Name the main key to revoke with --key-id');
    const r2 = await run(['signing', 'revoke', '--key', 'live', '--org', ORG, '--print-only', '--key-id', pub(LIVE).text, '--cwd', tmp()], {
      ui: new ScriptedUI([], false),
      env: { CLIKGATE_SIGNING_BACKUP_KEY: BACKUP },
      fetch: api.fetch,
    });
    expect(r2.code, r2.text).toBe(0);
    const json = JSON.parse(r2.text.slice(r2.text.indexOf('{'))) as { signed: string; signatures: { kid: string; sig: string }[] };
    expect(verifyDocument(pub(BACKUP), 'revocation', new TextEncoder().encode(json.signed), json.signatures[0])).toBe(true);
    expect(api.sent).toEqual([]);
  });

  it('needs the live server API key and the backup key', async () => {
    let r = await run(['signing', 'revoke', '--key', 'live', '--org', ORG, '--cwd', tmp()], { ui: new ScriptedUI(), env: { ...env, CLIKGATE_API_KEY: TEST_API_KEY } });
    expect(r.text).toContain('Revoking needs a live server API key');
    r = await run(['signing', 'revoke', '--key', 'live', '--org', ORG, '--cwd', tmp()], { ui: new ScriptedUI(), env: { CLIKGATE_SIGNING_KEY: LIVE, CLIKGATE_API_KEY: LIVE_API_KEY } });
    expect(r.text).toContain('Revoking needs your backup key');
    r = await run(['signing', 'revoke', '--key', 'live', '--org', ORG, '--cwd', tmp()], { ui: new ScriptedUI(), env: { ...env, CLIKGATE_SIGNING_BACKUP_KEY: TEST } });
    expect(r.text).toContain('holds a test key');
    expect(r.text).not.toContain(TEST);
  });

  it('shows why Clikgate refused the notice', async () => {
    const api = clikgateApi(() => ({ status: 400, body: { error: { type: 'invalid_request_error', code: 'invalid_revocation', message: 'The notice must be signed by one of your registered backup keys.' } } }));
    const r = await run(['signing', 'revoke', '--key', 'live', '--org', ORG, '--cwd', tmp()], { ui: new ScriptedUI([[/Type the key ID/, kid(LIVE)]]), env, fetch: api.fetch });
    expect(r.code).toBe(1);
    expect(r.text).toContain('Clikgate refused the notice (invalid_revocation): The notice must be signed by one of your registered backup keys.');
  });

  it('with a key vault: the backup key and the organisation come from the settings file init wrote', async () => {
    const cloud = new FakeCloud();
    const dir = tmp();
    await run(['signing', 'init', '--vault', 'gcp', '--cwd', dir, '--location', 'europe-west1', '--signer', SA, '--org', ORG, '--backup-project', 'bank-signing-backup', '--yes'], {
      ui: new ScriptedUI([], false),
      runner: cloud,
      coreFetch: cloud.fetch,
    });
    const rules = parseRules(fs.readFileSync(path.join(dir, 'clikgate-signing.yaml'), 'utf8'));
    const [live, backup] = rules.publicKeys;
    const api = accepted();
    const r = await run(['signing', 'revoke', '--key', 'live', '--cwd', dir], {
      ui: new ScriptedUI([[/Type the key ID/, live.keyId]]),
      env: { CLIKGATE_API_KEY: LIVE_API_KEY },
      runner: cloud,
      coreFetch: cloud.fetch,
      fetch: api.fetch,
    });
    expect(r.code, r.text).toBe(0);
    const notice = api.sent[0].body as { signed: string; signatures: { kid: string; sig: string }[] };
    expect(JSON.parse(notice.signed)).toMatchObject({ org: ORG, revoked_kid: live.keyId });
    expect(notice.signatures[0].kid).toBe(backup.keyId);
    expect(verifyDocument(parsePublicKey(backup.text), 'revocation', new TextEncoder().encode(notice.signed), notice.signatures[0])).toBe(true);
    // Signed inside the backup project's KMS, with the engineer's own gcloud login
    expect(cloud.restCalls).toContain('POST https://cloudkms.googleapis.com/v1/projects/bank-signing-backup/locations/europe-west1/keyRings/clikgate/cryptoKeys/backup/cryptoKeyVersions/1:asymmetricSign');
    expect(r.text).toContain('Let your signing servers sign with the backup key');
  });
});

/** Clikgate's signing connection for `signing dev`: one setup-check request, then nothing. */
function signingConnection(stop: AbortController, now: number) {
  const leases: Record<string, unknown>[] = [];
  const results: { url: string; body: { lease_id: string; response: Record<string, unknown> } }[] = [];
  let given = false;
  const document = canonicalize({ v: 1, type: 'setup_check', org: ORG, mode: 'test', nonce: 'nonce_0123456789abcdef' });
  const fetch: FetchLike = async (url, init) => {
    const reply = (status: number, body: unknown) => ({ status, text: () => Promise.resolve(JSON.stringify(body)) });
    if (init.headers.Authorization !== `Bearer ${TEST_API_KEY}`) return reply(401, { error: { code: 'invalid_api_key' } });
    if (url === 'https://api.clikgate.com/v1/signing/requests/lease') {
      leases.push(JSON.parse(init.body ?? '{}'));
      if (given) return reply(200, { requests: [], revoked_key_ids: [] });
      given = true;
      const request = {
        protocol: 1,
        id: 'sgr_01JE0000000000000000000001',
        purpose: 'setup_check',
        organization_id: ORG,
        mode: 'test',
        created_at: now,
        expires_at: now + 900,
        publisher: { type: 'user', id: 'usr_1', email: 'ada@bank.example', role: 'admin' },
        approver: null,
        documents: [document],
        info: {},
        approvals: [],
        signer_state: null,
      };
      return reply(200, { requests: [{ lease_id: 'lease_1', lease_seconds: 30, request }], revoked_key_ids: [] });
    }
    if (url.endsWith('/result')) {
      results.push({ url, body: JSON.parse(init.body ?? '{}') });
      stop.abort();
      return reply(200, { status: 'accepted' });
    }
    return reply(404, {});
  };
  return { fetch, leases, results, document };
}

describe('signing dev', () => {
  it('connects with the test API key, signs Test requests with the test key only, and prints each decision', async () => {
    const stop = new AbortController();
    const now = Math.floor(Date.now() / 1000);
    const conn = signingConnection(stop, now);
    const ui = new ScriptedUI([], false);
    const r = await run(['signing', 'dev', '--cwd', tmp()], {
      ui,
      env: { CLIKGATE_API_KEY: TEST_API_KEY, CLIKGATE_SIGNING_TEST_KEY: TEST, CLIKGATE_SIGNING_KEY: LIVE },
      coreFetch: conn.fetch,
      stop: stop.signal,
    });
    expect(r.code, r.text).toBe(0);
    expect(conn.leases[0]).toMatchObject({ modes: ['test'], keys: [{ kid: kid(TEST), role: 'test' }] });
    const response = conn.results[0].body.response as { status: string; signatures: { kid: string; sig: string }[][] };
    expect(response.status).toBe('signed');
    expect(response.signatures[0].map((s) => s.kid)).toEqual([kid(TEST)]);
    expect(verifyDocument(pub(TEST), 'setup-check', new TextEncoder().encode(conn.document), response.signatures[0][0])).toBe(true);
    expect(r.text).toContain(`Clikgate signing is on: no live key, no backup key, test key ${kid(TEST)} (secret key); keys from code; rules built-in; mode rules; outgoing connection`);
    expect(r.text).toContain('Left out: CLIKGATE_SIGNING_KEY. The local test signer signs with the test key only.');
    expect(r.text).toMatch(/setup_check sgr_01JE0000000000000000000001 from ada@bank\.example: signed/);
    expect(r.text).toContain('Stopped. 1 request decided.');
    expect(r.text).not.toContain(TEST);
  });

  it('refuses a live API key, a missing test key and a live key in the test slot', async () => {
    let r = await run(['signing', 'dev', '--cwd', tmp()], { ui: new ScriptedUI([], false), env: { CLIKGATE_API_KEY: LIVE_API_KEY, CLIKGATE_SIGNING_TEST_KEY: TEST } });
    expect(r.text).toContain('The local test signer needs a test server API key (cg_test_…)');
    r = await run(['signing', 'dev', '--cwd', tmp()], { ui: new ScriptedUI([], false), env: { CLIKGATE_API_KEY: TEST_API_KEY } });
    expect(r.text).toContain('The local test signer needs your test key');
    r = await run(['signing', 'dev', '--cwd', tmp()], { ui: new ScriptedUI([], false), env: { CLIKGATE_API_KEY: TEST_API_KEY, CLIKGATE_SIGNING_TEST_KEY: LIVE } });
    expect(r.code).toBe(1);
    expect(r.text).toContain('CLIKGATE_SIGNING_TEST_KEY holds a live key');
    expect(r.text).not.toContain(LIVE);
  });
});

describe('signing check', () => {
  it('loads the keys as the server SDK would and prints the start-up line and public keys', async () => {
    const r = await run(['signing', 'check', '--cwd', tmp()], { ui: new ScriptedUI([], false), env: { CLIKGATE_SIGNING_KEY: LIVE, CLIKGATE_SIGNING_BACKUP_KEY: BACKUP, CLIKGATE_SIGNING_TEST_KEY: TEST } });
    expect(r.code, r.text).toBe(0);
    expect(r.text).toContain(`Clikgate signing is on: live key ${kid(LIVE)} (secret key), backup key ${kid(BACKUP)} (secret key), test key ${kid(TEST)} (secret key); keys from the environment; rules built-in; mode rules`);
    expect(r.text).toContain(pub(BACKUP).text);
    for (const secret of [LIVE, BACKUP, TEST]) expect(r.text).not.toContain(secret);
  });

  it('fails when signing would be off or a key is in the wrong slot', async () => {
    let r = await run(['signing', 'check', '--cwd', tmp()], { ui: new ScriptedUI([], false), env: {} });
    expect(r.code).toBe(1);
    expect(r.text).toContain('Signing would be off here: no keys found.');
    r = await run(['signing', 'check', '--cwd', tmp()], { ui: new ScriptedUI([], false), env: { CLIKGATE_SIGNING_KEY: TEST } });
    expect(r.code).toBe(1);
    expect(r.text).toContain('signing.key holds a test key');
  });

  it('reads key vault keys from the settings file with the cloud login', async () => {
    const cloud = new FakeCloud();
    const dir = tmp();
    await run(['signing', 'init', '--vault', 'gcp', '--cwd', dir, '--location', 'global', '--signer', SA, '--backup-project', 'bank-signing-backup', '--yes'], { ui: new ScriptedUI([], false), runner: cloud, coreFetch: cloud.fetch });
    const r = await run(['signing', 'check', '--cwd', dir], { ui: new ScriptedUI([], false), runner: cloud, coreFetch: cloud.fetch });
    expect(r.code, r.text).toBe(0);
    expect(r.text).toMatch(/live key [a-z2-7]{16} \(gcp-kms\), no backup key, test key [a-z2-7]{16} \(gcp-kms\); keys from the settings file; rules .*clikgate-signing\.yaml; mode rules/);
  });
});

describe('the settings file', () => {
  it('the starter is the core’s built-in rules written out', () => {
    expect(parseRules(STARTER).mode).toBe('rules');
    expect(STARTER).toContain('# organization: org_...');
  });
});
