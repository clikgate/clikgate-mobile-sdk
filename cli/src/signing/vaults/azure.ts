import type { KeyRole } from '@clikgate/signing';
import { firstError, formatCommand, parseJson } from '../exec';
import { must, need, ROLES, stop, type VaultContext, type VaultSetup } from './types';

const VAULT = /^[A-Za-z][A-Za-z0-9-]{1,22}[A-Za-z0-9]$/;
const GUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const SIGNER_ROLE = 'Key Vault Crypto User';

interface VaultInfo {
  name: string;
  subscription?: string;
  id: string;
  rbac: boolean;
  premium: boolean;
  purgeProtection: boolean;
}

/**
 * Azure Key Vault through `az`: EC P-256 keys `clikgate-signing-<role>` (EC-HSM in a Premium vault) that can only
 * sign and verify and are never exportable; the vault's purge protection is turned on, so a deleted key can be
 * recovered and never purged early. The signer gets "Key Vault Crypto User" on the live and test keys only (the
 * keys allow nothing but sign and verify), or `get` and `sign` in a vault that uses access policies.
 */
export async function azureSetup(ctx: VaultContext): Promise<VaultSetup> {
  const { runner, opts, ui } = ctx;
  if (ctx.algorithm !== 'p256') stop('Azure Key Vault has no Ed25519 keys: use --algorithm p256 (the default for Azure).');
  if (!runner.which('az')) stop('The Azure CLI (az) is needed: install it (https://learn.microsoft.com/cli/azure/install-azure-cli), then sign in with `az login`.');
  const sub = (s?: string) => (s ? ['--subscription', s] : []);
  for (const s of [opts.subscription, opts.backupSubscription]) if (s !== undefined && !GUID.test(s) && !/^[\w .-]{1,64}$/.test(s)) stop(`"${s}" isn't a subscription`);
  const account = runner.run('az', ['account', 'show', '--output', 'json', ...sub(opts.subscription)]);
  const who = parseJson<{ user?: { name?: string }; id?: string }>(account.stdout);
  if (account.status !== 0 || !who?.id) stop(`The Azure CLI isn't signed in (${firstError(account)}). Run \`az login\`, then run this again.`);
  const vaultName = await need(ctx, opts.vaultName, '--vault-name', 'Key vault for the main and test keys', VAULT);
  let backupVaultName = opts.backupVaultName;
  if (backupVaultName === undefined && ui.interactive) {
    backupVaultName = (await ui.ask(`Key vault for the backup key: another vault with stricter access is safer (Enter for the same vault, ${vaultName}):`)).trim() || undefined;
  }
  if (backupVaultName !== undefined && !VAULT.test(backupVaultName)) stop(`--backup-vault-name: "${backupVaultName}" isn't a key vault name`);
  const signer = (await need(ctx, opts.signer, '--signer', "Your signing servers' principal (object) ID", GUID)).toLowerCase();

  const vaultInfo = (name: string, subscription?: string): VaultInfo => {
    const r = runner.run('az', ['keyvault', 'show', '--name', name, '--output', 'json', ...sub(subscription)]);
    const v = parseJson<{ id?: string; properties?: { enableRbacAuthorization?: boolean; enablePurgeProtection?: boolean | null; sku?: { name?: string } } }>(r.stdout);
    if (r.status !== 0 || !v?.id) stop(`The key vault ${name} can't be read (${firstError(r)}). Create it first, or check --vault-name and --subscription.`);
    return {
      name,
      subscription,
      id: v.id,
      rbac: v.properties?.enableRbacAuthorization === true,
      premium: (v.properties?.sku?.name ?? '').toLowerCase() === 'premium',
      purgeProtection: v.properties?.enablePurgeProtection === true,
    };
  };
  const main = vaultInfo(vaultName, opts.subscription);
  const backupSubscription = opts.backupSubscription ?? opts.subscription;
  const backup = backupVaultName === undefined ? main : vaultInfo(backupVaultName, backupSubscription);
  const vaults = backup === main ? [main] : [main, backup];
  const vaultOf = (role: KeyRole) => (role === 'backup' ? backup : main);
  const keyName = (role: KeyRole) => `clikgate-signing-${role}`;
  const existing = new Map<KeyRole, string>();
  for (const role of ROLES) {
    const v = vaultOf(role);
    const r = runner.run('az', ['keyvault', 'key', 'show', '--vault-name', v.name, '--name', keyName(role), '--output', 'json', ...sub(v.subscription)]);
    if (r.status !== 0) continue;
    const key = parseJson<{ key?: { kid?: string; kty?: string; crv?: string } }>(r.stdout)?.key;
    if (!key?.kid || !/^EC/.test(key.kty ?? '') || key.crv !== 'P-256') stop(`${keyName(role)} already exists in ${v.name} and isn't an EC P-256 key. Remove it, or use another vault.`);
    existing.set(role, key.kid);
  }
  const kids = new Map(existing);
  const grant = (role: KeyRole): [string, string[]] => {
    const v = vaultOf(role);
    return v.rbac
      ? ['az', ['role', 'assignment', 'create', '--assignee-object-id', signer, '--assignee-principal-type', 'ServicePrincipal', '--role', SIGNER_ROLE, '--scope', `${v.id}/keys/${keyName(role)}`, '--output', 'none', ...sub(v.subscription)]]
      : ['az', ['keyvault', 'set-policy', '--name', v.name, '--object-id', signer, '--key-permissions', 'get', 'sign', '--output', 'none', ...sub(v.subscription)]];
  };
  const reference = (kid: string) => {
    const m = /^https:\/\/([a-z0-9.-]+)\/keys\/([A-Za-z0-9-]+)\/([0-9a-f]{32})$/i.exec(kid);
    if (!m) stop(`Azure answered a key ID that can't be read: ${kid}`);
    return `azure-kv://${m[1].toLowerCase()}/keys/${m[2]}/${m[3].toLowerCase()}`;
  };

  return {
    signer: signer,
    label: 'Azure Key Vault',
    backupApart: backup !== main,
    plan: () => [
      `Signed in to Azure as ${who.user?.name ?? 'you'}.`,
      ...vaults.filter((v) => !v.purgeProtection).map((v) => `Turn on purge protection for the key vault ${v.name} (it can't be turned off again): deleted keys can then always be recovered.`),
      ...ROLES.map((role) => {
        const v = vaultOf(role);
        return existing.has(role)
          ? `Use the existing ${role} key ${keyName(role)} in ${v.name}.`
          : `Create the ${role} key ${keyName(role)} in ${v.name}: EC P-256${v.premium ? ' (HSM)' : ''}, sign and verify only, never exported.`;
      }),
      main.rbac
        ? `Give ${signer} the role "${SIGNER_ROLE}" on the live and test keys only (they allow nothing but sign and verify).`
        : `Give ${signer} the key permissions get and sign in ${main.name} (this vault uses access policies, which apply to every key in it).`,
      `The backup key gets no access for your servers: it's used only to revoke the main key.`,
      ...(backup === main && !main.rbac ? [`Warning: with the backup key in the same access-policy vault, your servers could sign with it too. Use --backup-vault-name.`] : []),
    ],
    apply(log) {
      for (const v of vaults.filter((x) => !x.purgeProtection)) {
        must(runner, log, 'az', ['keyvault', 'update', '--name', v.name, '--enable-purge-protection', 'true', '--output', 'none', ...sub(v.subscription)], `Turning on purge protection for ${v.name}`);
      }
      for (const role of ROLES) {
        if (kids.has(role)) continue;
        const v = vaultOf(role);
        const r = must(
          runner,
          log,
          'az',
          ['keyvault', 'key', 'create', '--vault-name', v.name, '--name', keyName(role), '--kty', v.premium ? 'EC-HSM' : 'EC', '--curve', 'P-256', '--ops', 'sign', 'verify', '--tags', 'purpose=clikgate-signing', '--output', 'json', ...sub(v.subscription)],
          `Creating the ${role} key`
        );
        const kid = parseJson<{ key?: { kid?: string } }>(r.stdout)?.key?.kid;
        if (!kid) stop(`Creating the ${role} key: Azure answered without the key`);
        kids.set(role, kid);
      }
      const granted = new Set<string>();
      for (const role of ['live', 'test'] as const) {
        const [tool, args] = grant(role);
        const once = args.join(' ');
        if (granted.has(once)) continue;
        granted.add(once);
        log(`  $ ${formatCommand(tool, args)}`);
        const r = runner.run(tool, args);
        // An earlier run already gave it
        if (r.status !== 0 && !/RoleAssignmentExists|already exists/i.test(r.stderr)) stop(`Letting the signer use the ${role} key failed: ${firstError(r)}`);
      }
      return { live: reference(kids.get('live')!), backup: reference(kids.get('backup')!), test: reference(kids.get('test')!) };
    },
    login: (role) => ({ azureSubscription: role === 'backup' ? backupSubscription : opts.subscription }),
    backupGrant: () => [formatCommand(...grant('backup'))],
  };
}
