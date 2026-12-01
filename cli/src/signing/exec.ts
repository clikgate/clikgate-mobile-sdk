import { spawnSync } from 'node:child_process';
import { which } from '../which';

/** What a cloud command-line tool answered. */
export interface RunResult {
  status: number;
  stdout: string;
  stderr: string;
}

/**
 * Runs the cloud command-line tools (gcloud, aws, az). Tests pass a fake that plays the clouds. Never through a
 * shell, except Windows batch files (gcloud.cmd, az.cmd), whose arguments are checked first.
 */
export interface Runner {
  /** The tool's path, or undefined when it isn't installed. */
  which(tool: string): string | undefined;
  run(tool: string, args: string[]): RunResult;
}

// Arguments the command builds itself (names, IDs, filters). On Windows a .cmd file needs cmd.exe: every argument
// is put in double quotes, where cmd.exe reads & | < > ( ) ^ as text, and the few characters it would still
// expand inside quotes are refused rather than escaped.
function quoteForCmd(arg: string): string {
  if (/["%!\r\n]/.test(arg)) throw new Error(`can't pass "${arg}" to a Windows batch file safely`);
  return /^[A-Za-z0-9_.,:=@\/+-]+$/.test(arg) ? arg : `"${arg}"`;
}

export const systemRunner: Runner = {
  which,
  run(tool, args) {
    const path = which(tool) ?? tool;
    const batch = process.platform === 'win32' && /\.(cmd|bat)$/i.test(path);
    const r = batch
      ? spawnSync([quoteForCmd(path), ...args.map(quoteForCmd)].join(' '), { encoding: 'utf8', shell: true, windowsHide: true, timeout: 180_000 })
      : spawnSync(path, args, { encoding: 'utf8', windowsHide: true, timeout: 180_000 });
    if (r.error) return { status: 127, stdout: '', stderr: r.error.message };
    return { status: r.status ?? 1, stdout: r.stdout ?? '', stderr: r.stderr ?? '' };
  },
};

/** A command as the person could type it. For printing only. */
export function formatCommand(tool: string, args: string[]): string {
  return [tool, ...args].map((a) => (/^[A-Za-z0-9_.,:=@\/+-]+$/.test(a) ? a : `'${a.replace(/'/g, `'\\''`)}'`)).join(' ');
}

/** The first useful line a failed command printed, shortened. Cloud tools don't print credentials on stderr. */
export function firstError(r: RunResult): string {
  const lines = r.stderr
    .split('\n')
    .map((l) => l.trim())
    .filter((l) => l !== '' && !/^(WARNING|Traceback)/.test(l));
  const line = lines.find((l) => /error|denied|not found|invalid|permission|exist/i.test(l)) ?? lines[0] ?? `exit code ${r.status}`;
  return line.length > 300 ? `${line.slice(0, 297)}…` : line;
}

/** Parses a tool's JSON answer; undefined when it isn't JSON. */
export function parseJson<T>(text: string): T | undefined {
  try {
    return JSON.parse(text) as T;
  } catch {
    return undefined;
  }
}
