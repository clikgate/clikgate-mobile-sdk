import * as fs from 'node:fs';
import * as path from 'node:path';
import { parseRules, RulesError, type KeyRole, type Rules } from '@clikgate/signing';
// The signing core's starter settings file: its built-in rules written out, with comments (bundled as text)
import STARTER from '../../node_modules/@clikgate/signing/deploy/clikgate-signing.yaml';
import { SIGNING_SETTINGS_FILE } from '../constants';

export { STARTER };

/**
 * The comment line that keeps the backup key's reference in the settings file without the signing servers loading
 * it (they sign with the main key only; `signing revoke` reads the backup key from here).
 */
export const BACKUP_MARKER = 'backup key, kept apart:';

export interface VaultKeys {
  references: Record<KeyRole, string>;
  /** `cgpk_…`, in the order live, backup, test. */
  publicKeys: string[];
}

/** The block init writes: the live and test references (loaded by the servers), the backup as a comment, the public keys. */
export function keysBlock(keys: VaultKeys): string {
  return [
    '# Your key vault keys (never a secret key). Your signing servers sign with the live and test keys. The backup key',
    "# is kept apart: they can't use it, and `signing revoke` reads it from the line below.",
    'keys:',
    `  live: ${keys.references.live}`,
    `  test: ${keys.references.test}`,
    `# ${BACKUP_MARKER} ${keys.references.backup}`,
    '# The public keys built into your app. A key loaded above that is not listed here stops the signer from starting.',
    'public_keys:',
    ...keys.publicKeys.map((k) => `  - ${k}`),
    '',
  ].join('\n');
}

/** The starter file, with the organisation filled in and, for a key vault, the keys block in place of the example. */
export function settingsText(options: { org?: string; keys?: VaultKeys }): string {
  let text = STARTER;
  if (options.org) text = text.replace(/^# organization: org_\.\.\.$/m, `organization: ${options.org}`);
  if (options.keys) {
    const example = text.indexOf('# Keys in a key vault are listed here');
    text = (example >= 0 ? text.slice(0, example) : `${text.trimEnd()}\n\n`) + keysBlock(options.keys);
  }
  return text;
}

/** Throws RulesError when the text isn't a settings file the core accepts. */
export function checkSettings(text: string): Rules {
  return parseRules(text);
}

/** The settings file to use: `--file`, then CLIKGATE_SIGNING_RULES, then ./clikgate-signing.yaml. */
export function settingsPath(cwd: string, file: string | undefined, env: Record<string, string | undefined>): { path: string; given: boolean } {
  if (file) return { path: path.resolve(cwd, file), given: true };
  if (env.CLIKGATE_SIGNING_RULES) return { path: path.resolve(cwd, env.CLIKGATE_SIGNING_RULES), given: true };
  return { path: path.join(cwd, SIGNING_SETTINGS_FILE), given: false };
}

export interface LoadedSettings {
  path: string;
  text: string;
  rules: Rules;
  /** The backup key reference kept in the marker comment, if any. */
  backupReference?: string;
}

/** Reads and checks the settings file. Undefined when it doesn't exist (an error if it was named explicitly). */
export function loadSettings(cwd: string, file: string | undefined, env: Record<string, string | undefined>): LoadedSettings | undefined {
  const where = settingsPath(cwd, file, env);
  if (!fs.existsSync(where.path)) {
    if (where.given) throw new Error(`The signing settings file ${where.path} doesn't exist`);
    return undefined;
  }
  const text = fs.readFileSync(where.path, 'utf8');
  let rules: Rules;
  try {
    rules = parseRules(text);
  } catch (e) {
    throw new Error(`${where.path}: ${e instanceof RulesError ? e.message : (e as Error).message}`);
  }
  const marker = new RegExp(`^#\\s*${BACKUP_MARKER.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}\\s*(\\S+)\\s*$`, 'm').exec(text);
  return { path: where.path, text, rules, ...(marker ? { backupReference: marker[1] } : {}) };
}
