/**
 * Public-API snapshot: the runtime exports, the members of `ClikgateMessages` and the exported
 * type names of src/index.ts must equal the checked-in api/public-api.txt. After an intended API
 * change run `UPDATE_API_SNAPSHOT=1 npx jest publicApi` and commit the file.
 */
import { readFileSync, writeFileSync } from 'fs';
import { join } from 'path';

jest.mock('../specs/NativeClikgateMessages', () => ({
  __esModule: true,
  default: null,
}));

const ROOT = join(__dirname, '..', '..');
const SNAPSHOT = join(ROOT, 'api', 'public-api.txt');

function exportedTypeNames(): string[] {
  const src = readFileSync(join(ROOT, 'src', 'index.ts'), 'utf8');
  const names: string[] = [];
  for (const m of src.matchAll(/export\s+(type\s+)?\{([^}]*)\}/g)) {
    const whole = m[1] != null;
    for (const raw of m[2]!.split(',')) {
      const item = raw.trim();
      if (item.length === 0) continue;
      if (whole || item.startsWith('type ')) {
        names.push(
          item
            .replace(/^type\s+/, '')
            .split(/\s+as\s+/)
            .pop()!
        );
      }
    }
  }
  return names;
}

function listing(): string {
  const api = require('../index') as Record<string, unknown>;
  const lines: string[] = [];
  for (const k of Object.keys(api).sort()) lines.push(`export ${k}`);
  for (const k of Object.keys(api.ClikgateMessages as object).sort()) {
    lines.push(`ClikgateMessages.${k}`);
  }
  for (const t of exportedTypeNames().sort()) lines.push(`type ${t}`);
  return lines.join('\n') + '\n';
}

describe('public API', () => {
  it('matches api/public-api.txt', () => {
    const current = listing();
    if (process.env.UPDATE_API_SNAPSHOT === '1')
      writeFileSync(SNAPSHOT, current);
    expect(current).toBe(readFileSync(SNAPSHOT, 'utf8'));
  });

  it('has no way to show, build or change a message, or to name a preview or a phone, from JavaScript', () => {
    // Messages come only from the native add-on, after their signature was checked there
    const forbidden = [
      'show',
      'present',
      'render',
      'draw',
      'layout',
      'message(',
      'manifest',
      'verify',
      'sign',
      'preview',
      'device',
    ];
    const offending = listing()
      .split('\n')
      .filter(
        (line) =>
          line.startsWith('ClikgateMessages.') || line.startsWith('export ')
      )
      .filter((line) =>
        forbidden.some((word) =>
          line
            .replace('ClikgateMessages.', '')
            .replace('export ClikgateMessages', '')
            .toLowerCase()
            .includes(word)
        )
      );
    expect(offending).toEqual([]);
  });
});
