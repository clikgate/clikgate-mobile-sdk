import type { KeyRole } from '@clikgate/signing';
import { firstError, formatCommand, parseJson } from '../exec';
import { must, need, ROLES, stop, type VaultContext, type VaultSetup } from './types';

const REGION = /^[a-z]{2}(-[a-z]+)+-\d$/;
const PROFILE = /^[A-Za-z0-9_.-]{1,64}$/;
const PRINCIPAL = /^arn:(aws|aws-cn|aws-us-gov):iam::\d{12}:(role|user)\/[A-Za-z0-9+=,.@_\/-]{1,512}$/;
const GRANT_NAME = 'clikgate-signer';

interface Identity {
  account: string;
  partition: string;
  arn: string;
}

interface KeyMeta {
  KeyId: string;
  Arn: string;
  KeySpec?: string;
  KeyUsage?: string;
  KeyState?: string;
}

/**
 * AWS KMS through the `aws` CLI (version 2). Each key is a KMS key (`alias/clikgate-signing-<role>`): it never
 * leaves KMS, and its key policy refuses `kms:ScheduleKeyDeletion` to everyone, so deleting it first needs a logged
 * change of the policy. The signer gets a grant on the live and test keys for `Sign` and `GetPublicKey` only.
 */
export async function awsSetup(ctx: VaultContext): Promise<VaultSetup> {
  const { runner, opts, ui } = ctx;
  if (!runner.which('aws')) stop('The AWS CLI version 2 is needed: install it (https://aws.amazon.com/cli/), then sign in with `aws sso login` or `aws configure`.');
  const version = runner.run('aws', ['--version']);
  if (!/aws-cli\/2\./.test(version.stdout + version.stderr)) stop('The AWS CLI version 2 is needed (`aws --version` shows aws-cli/2.x). Update it: https://aws.amazon.com/cli/');
  const profileArgs = (p?: string) => (p ? ['--profile', p] : []);
  const identity = (p?: string): Identity => {
    const r = runner.run('aws', ['sts', 'get-caller-identity', '--output', 'json', ...profileArgs(p)]);
    const id = parseJson<{ Account?: string; Arn?: string }>(r.stdout);
    if (r.status !== 0 || !id?.Account || !id.Arn) stop(`The AWS CLI isn't signed in${p ? ` for the profile ${p}` : ''} (${firstError(r)}). Run \`aws sso login${p ? ` --profile ${p}` : ''}\` or \`aws configure\`, then run this again.`);
    return { account: id.Account, partition: id.Arn.split(':')[1] ?? 'aws', arn: id.Arn };
  };
  if (opts.profile && !PROFILE.test(opts.profile)) stop(`--profile: "${opts.profile}" isn't a profile name`);
  const main = identity(opts.profile);
  const configured = runner.run('aws', ['configure', 'get', 'region', ...profileArgs(opts.profile)]).stdout.trim();
  const region = await need(ctx, opts.region ?? (REGION.test(configured) ? configured : undefined), '--region', 'AWS region for the keys (for example eu-west-1)', REGION);
  let backupProfile = opts.backupProfile;
  if (backupProfile === undefined && ui.interactive) {
    backupProfile =
      (await ui.ask(`AWS CLI profile of the account for the backup key: another account with stricter access is safer (Enter for the same account, ${main.account}):`)).trim() || undefined;
  }
  if (backupProfile !== undefined && !PROFILE.test(backupProfile)) stop(`--backup-profile: "${backupProfile}" isn't a profile name`);
  const backup = backupProfile === undefined ? main : identity(backupProfile);
  const signer = await need(ctx, opts.signer, '--signer', "Your signing servers' IAM role ARN", PRINCIPAL);
  const spec = ctx.algorithm === 'ed25519' ? 'ECC_NIST_EDWARDS25519' : 'ECC_NIST_P256';

  const profileOf = (role: KeyRole) => (role === 'backup' ? backupProfile ?? opts.profile : opts.profile);
  const at = (role: KeyRole) => ['--region', region, ...profileArgs(profileOf(role))];
  const alias = (role: KeyRole) => `alias/clikgate-signing-${role}`;
  const existing = new Map<KeyRole, KeyMeta>();
  for (const role of ROLES) {
    const r = runner.run('aws', ['kms', 'describe-key', '--key-id', alias(role), '--output', 'json', ...at(role)]);
    if (r.status !== 0) {
      if (/NotFoundException/.test(r.stderr)) continue;
      stop(`Reading ${alias(role)} failed: ${firstError(r)}`);
    }
    const meta = parseJson<{ KeyMetadata?: KeyMeta }>(r.stdout)?.KeyMetadata;
    if (!meta?.Arn) stop(`Reading ${alias(role)} failed: no key in the answer`);
    if (meta.KeySpec !== spec || meta.KeyUsage !== 'SIGN_VERIFY') stop(`${alias(role)} already exists and isn't an ${spec} signing key. Remove the alias or choose another --region.`);
    if (meta.KeyState !== 'Enabled') stop(`${alias(role)} already exists and is ${meta.KeyState}: enable it, or remove the alias.`);
    existing.set(role, meta);
  }
  const policy = (id: Identity) =>
    JSON.stringify({
      Version: '2012-10-17',
      Id: 'clikgate-signing',
      Statement: [
        { Sid: 'AccountAdministration', Effect: 'Allow', Principal: { AWS: `arn:${id.partition}:iam::${id.account}:root` }, Action: 'kms:*', Resource: '*' },
        // Deleting the key first needs a (logged) change of this policy
        { Sid: 'NoDeletion', Effect: 'Deny', Principal: { AWS: '*' }, Action: 'kms:ScheduleKeyDeletion', Resource: '*' },
      ],
    });
  const grantArgs = (role: KeyRole, keyArn: string) => [
    'kms',
    'create-grant',
    '--key-id',
    keyArn,
    '--grantee-principal',
    signer,
    '--operations',
    'Sign',
    'GetPublicKey',
    '--name',
    GRANT_NAME,
    '--output',
    'json',
    ...at(role),
  ];
  const hasGrant = (role: KeyRole, keyArn: string) => {
    const r = runner.run('aws', ['kms', 'list-grants', '--key-id', keyArn, '--output', 'json', ...at(role)]);
    const grants = parseJson<{ Grants?: { GranteePrincipal?: string; Operations?: string[] }[] }>(r.stdout)?.Grants ?? [];
    return grants.some((g) => g.GranteePrincipal === signer && g.Operations?.includes('Sign'));
  };
  const keys = new Map<KeyRole, KeyMeta>(existing);

  return {
    signer: signer,
    label: 'AWS KMS',
    backupApart: backup.account !== main.account,
    plan: () => [
      `Signed in to AWS as ${main.arn}${backupProfile ? `; the backup account (profile ${backupProfile}) as ${backup.arn}` : ''}.`,
      ...ROLES.map((role) => {
        const account = role === 'backup' ? backup.account : main.account;
        return existing.has(role)
          ? `Use the existing ${role} key ${alias(role)} in account ${account} (${region}).`
          : `Create the ${role} key ${alias(role)} in account ${account} (${region}): ${spec}, never exported, and its key policy refuses deletion.`;
      }),
      `Give ${signer} a grant on the live and test keys for Sign and GetPublicKey only.`,
      `The backup key gets no access for your servers: it's used only to revoke the main key.`,
    ],
    apply(log) {
      for (const role of ROLES) {
        if (keys.has(role)) continue;
        const id = role === 'backup' ? backup : main;
        const r = must(
          runner,
          log,
          'aws',
          ['kms', 'create-key', '--key-spec', spec, '--key-usage', 'SIGN_VERIFY', '--description', `Clikgate message signing: ${role} key`, '--policy', policy(id), '--tags', 'TagKey=purpose,TagValue=clikgate-signing', '--output', 'json', ...at(role)],
          `Creating the ${role} key`
        );
        const meta = parseJson<{ KeyMetadata?: KeyMeta }>(r.stdout)?.KeyMetadata;
        if (!meta?.Arn) stop(`Creating the ${role} key: AWS answered without the key`);
        must(runner, log, 'aws', ['kms', 'create-alias', '--alias-name', alias(role), '--target-key-id', meta.KeyId, ...at(role)], `Naming the ${role} key`);
        keys.set(role, meta);
      }
      for (const role of ['live', 'test'] as const) {
        const arn = keys.get(role)!.Arn;
        if (!hasGrant(role, arn)) must(runner, log, 'aws', grantArgs(role, arn), `Letting the signer use the ${role} key`);
      }
      return { live: `aws-kms://${keys.get('live')!.Arn}`, backup: `aws-kms://${keys.get('backup')!.Arn}`, test: `aws-kms://${keys.get('test')!.Arn}` };
    },
    login: (role) => ({ awsProfile: profileOf(role) }),
    backupGrant: () => [formatCommand('aws', grantArgs('backup', keys.get('backup')?.Arn ?? alias('backup')))],
  };
}
