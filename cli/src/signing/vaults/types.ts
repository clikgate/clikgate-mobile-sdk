import type { KeyAlgorithm, KeyRole } from '@clikgate/signing';
import { Exit } from '../../setup';
import { EXIT } from '../../constants';
import type { UI } from '../../ui';
import type { CloudLogin } from '../credentials';
import { firstError, formatCommand, type RunResult, type Runner } from '../exec';
import type { SigningOptions } from '../options';

export const ROLES: KeyRole[] = ['live', 'backup', 'test'];

export interface VaultContext {
  ui: UI;
  runner: Runner;
  opts: SigningOptions;
  algorithm: KeyAlgorithm;
  /** init --dry-run: only read-only checks are run. */
  dryRun: boolean;
}

/** One cloud's part of `signing init --vault`: checks, the plan, then the keys. */
export interface VaultSetup {
  /** "Google Cloud KMS" */
  readonly label: string;
  /** The signing servers' identity, as given. */
  readonly signer: string;
  /** True when the backup key is in another project, account or vault than the main key. */
  readonly backupApart: boolean;
  /** Where each key goes and what will be done, as lines for the person to read. */
  plan(): string[];
  /** Creates the keys (or uses the ones an earlier run made), lets the signer sign, returns the references. */
  apply(log: (line: string) => void): Record<KeyRole, string>;
  /** The cloud login that reads a key (an AWS profile, an Azure subscription). */
  login(role: KeyRole): CloudLogin;
  /** The commands that let the signer use the backup key, for after a revocation. */
  backupGrant(): string[];
}

/** Stops with a message (exit 1). */
export function stop(message: string): never {
  throw new Exit(EXIT.PROBLEMS, message);
}

/** Runs a command that must work; stops with the tool's own reason when it doesn't. */
export function must(runner: Runner, log: ((line: string) => void) | undefined, tool: string, args: string[], what: string): RunResult {
  log?.(`  $ ${formatCommand(tool, args)}`);
  const r = runner.run(tool, args);
  if (r.status !== 0) stop(`${what} failed: ${firstError(r)}`);
  return r;
}

/** Asks for a value when it's missing (in a terminal), or stops naming the flag. */
export async function need(ctx: VaultContext, value: string | undefined, flag: string, question: string, check: RegExp, def?: string): Promise<string> {
  if (value !== undefined) {
    if (!check.test(value)) stop(`${flag}: "${value}" isn't valid`);
    return value;
  }
  if (!ctx.ui.interactive) {
    if (def !== undefined) return def;
    stop(`${flag} is needed`);
  }
  for (let tries = 0; tries < 3; tries++) {
    const a = (await ctx.ui.ask(def ? `${question} (Enter for ${def}):` : `${question}:`)).trim();
    if (a === '' && def !== undefined) return def;
    if (check.test(a)) return a;
    ctx.ui.err(`  "${a}" isn't valid.`);
  }
  stop(`${flag} is needed`);
}
