import type { KeyRole } from '@clikgate/signing';
import { formatCommand, parseJson } from '../exec';
import { must, need, ROLES, stop, type VaultContext, type VaultSetup } from './types';

const PROJECT = /^[a-z][a-z0-9-]{4,28}[a-z0-9]$/;
const LOCATION = /^[a-z0-9-]{2,40}$/;
const KEY_RING = /^[A-Za-z0-9_-]{1,63}$/;
const SERVICE_ACCOUNT = /^(serviceAccount:)?[a-z0-9-]+@[a-z0-9.-]+\.gserviceaccount\.com$/;
/** Keys can't be deleted in Cloud KMS; a version's destruction waits this long (the longest allowed) and can be cancelled. */
const DESTROY_WAIT = '120d';

interface KeyPlace {
  project: string;
  name: KeyRole;
  exists: boolean;
}

/**
 * Google Cloud KMS through `gcloud`: a key ring `clikgate` holding the keys `live`, `test` and (in the backup
 * project) `backup`. Cloud KMS keys never leave KMS; a key can't be deleted, and destroying a version waits 120 days.
 * The signer's service account gets `roles/cloudkms.signer` (sign) and `roles/cloudkms.publicKeyViewer` (read the
 * public half) on the live and test keys only.
 */
export async function gcpSetup(ctx: VaultContext): Promise<VaultSetup> {
  const { runner, opts, ui } = ctx;
  if (!runner.which('gcloud')) {
    stop('The Google Cloud CLI (gcloud) is needed: install it (https://cloud.google.com/sdk/docs/install), then sign in with `gcloud auth login`.');
  }
  const account = runner.run('gcloud', ['auth', 'list', '--filter=status:ACTIVE', '--format=value(account)']).stdout.trim().split('\n')[0];
  if (!account) stop('gcloud isn\'t signed in: run `gcloud auth login`, then run this again.');
  const configured = runner.run('gcloud', ['config', 'get-value', 'project']).stdout.trim();
  const project = await need(ctx, opts.project ?? (PROJECT.test(configured) ? configured : undefined), '--project', 'Google Cloud project for the main and test keys', PROJECT);
  const location = await need(ctx, opts.location, '--location', 'Location of the keys (a region such as europe-west1, or global)', LOCATION);
  const keyRing = await need(ctx, opts.keyRing, '--key-ring', 'Key ring', KEY_RING, 'clikgate');
  let backupProject = opts.backupProject;
  if (backupProject === undefined && ui.interactive) {
    backupProject = (await ui.ask(`Project for the backup key: another project with stricter access is safer (Enter for the same project, ${project}):`)).trim() || project;
  }
  backupProject ??= project;
  if (!PROJECT.test(backupProject)) stop(`--backup-project: "${backupProject}" isn't a project ID`);
  const signerText = await need(ctx, opts.signer, '--signer', "Your signing servers' service account (e-mail)", SERVICE_ACCOUNT);
  const member = signerText.startsWith('serviceAccount:') ? signerText : `serviceAccount:${signerText}`;
  const algorithm = ctx.algorithm === 'ed25519' ? 'ec-sign-ed25519' : 'ec-sign-p256-sha256';
  const kmsAlgorithm = ctx.algorithm === 'ed25519' ? 'EC_SIGN_ED25519' : 'EC_SIGN_P256_SHA256';
  const protection = opts.hsm ? 'hsm' : 'software';

  const where = (p: string) => ['--keyring', keyRing, '--location', location, '--project', p];
  const projects = [...new Set([project, backupProject])];
  const apiOff = projects.filter((p) => {
    const r = runner.run('gcloud', ['services', 'list', '--enabled', '--project', p, '--filter=config.name=cloudkms.googleapis.com', '--format=value(config.name)']);
    return r.status === 0 && r.stdout.trim() === '';
  });
  const ringMissing = projects.filter((p) => runner.run('gcloud', ['kms', 'keyrings', 'describe', keyRing, '--location', location, '--project', p, '--format=value(name)']).status !== 0);
  const places: KeyPlace[] = ROLES.map((name) => {
    const p = name === 'backup' ? backupProject! : project;
    if (ringMissing.includes(p) || apiOff.includes(p)) return { project: p, name, exists: false };
    const r = runner.run('gcloud', ['kms', 'keys', 'describe', name, ...where(p), '--format=json']);
    if (r.status !== 0) return { project: p, name, exists: false };
    const key = parseJson<{ purpose?: string; versionTemplate?: { algorithm?: string } }>(r.stdout);
    if (key?.purpose !== 'ASYMMETRIC_SIGN' || key.versionTemplate?.algorithm !== kmsAlgorithm) {
      stop(`The key ${name} already exists in ${p}/${location}/${keyRing} and isn't an ${kmsAlgorithm} signing key. Use another --key-ring.`);
    }
    return { project: p, name, exists: true };
  });
  const reference = (k: KeyPlace) => `gcp-kms://projects/${k.project}/locations/${location}/keyRings/${keyRing}/cryptoKeys/${k.name}/cryptoKeyVersions/1`;
  const grant = (k: KeyPlace, role: string): [string, string[]] => [
    'gcloud',
    ['kms', 'keys', 'add-iam-policy-binding', k.name, ...where(k.project), '--member', member, '--role', role, '--format=none'],
  ];
  const signerRoles = ['roles/cloudkms.signer', 'roles/cloudkms.publicKeyViewer'];

  return {
    signer: signerText,
    label: 'Google Cloud KMS',
    backupApart: backupProject !== project,
    plan: () => [
      `Signed in to gcloud as ${account}.`,
      ...apiOff.map((p) => `Turn on the Cloud KMS API in ${p}.`),
      ...ringMissing.map((p) => `Create the key ring ${keyRing} in ${p} (${location}).`),
      ...places.map(
        (k) =>
          `${k.exists ? 'Use the existing' : 'Create the'} ${k.name} key: ${k.project}/${location}/${keyRing}/${k.name}, ${kmsAlgorithm}, ${protection.toUpperCase()}` +
          `${k.exists ? '' : `, never exported, destruction delayed ${DESTROY_WAIT.replace('d', ' days')}`}.`
      ),
      `Let ${member.replace('serviceAccount:', '')} sign with the live and test keys (roles/cloudkms.signer, and roles/cloudkms.publicKeyViewer to read their public keys). Nothing else.`,
      `The backup key gets no access for your servers: it's used only to revoke the main key.`,
    ],
    apply(log) {
      for (const p of apiOff) must(runner, log, 'gcloud', ['services', 'enable', 'cloudkms.googleapis.com', '--project', p], `Turning on the Cloud KMS API in ${p}`);
      for (const p of ringMissing) must(runner, log, 'gcloud', ['kms', 'keyrings', 'create', keyRing, '--location', location, '--project', p], `Creating the key ring in ${p}`);
      for (const k of places) {
        if (k.exists) continue;
        must(
          runner,
          log,
          'gcloud',
          ['kms', 'keys', 'create', k.name, ...where(k.project), '--purpose', 'asymmetric-signing', '--default-algorithm', algorithm, '--protection-level', protection, '--destroy-scheduled-duration', DESTROY_WAIT, '--labels', 'purpose=clikgate-signing'],
          `Creating the ${k.name} key`
        );
      }
      for (const k of places.filter((p) => p.name !== 'backup')) {
        for (const role of signerRoles) {
          const [tool, args] = grant(k, role);
          must(runner, log, tool, args, `Letting the signer use the ${k.name} key`);
        }
      }
      return { live: reference(places[0]), backup: reference(places[1]), test: reference(places[2]) };
    },
    login: () => ({}),
    backupGrant: () => signerRoles.map((role) => formatCommand(...grant(places[1], role))),
  };
}
