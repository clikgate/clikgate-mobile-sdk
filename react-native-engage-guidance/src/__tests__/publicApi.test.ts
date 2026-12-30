/**
 * Public-API snapshot: the runtime exports of src/index.ts must equal the checked-in api/public-api.txt. After an
 * intended API change run `UPDATE_API_SNAPSHOT=1 npx jest publicApi` and commit the file.
 */
import { readFileSync, writeFileSync } from 'fs';
import { join } from 'path';

jest.mock('../specs/NativeClikgateEngageGuidance', () => ({
  __esModule: true,
  default: null,
}));

const SNAPSHOT = join(__dirname, '..', '..', 'api', 'public-api.txt');

test('the public API equals api/public-api.txt', () => {
  const api = require('../index') as Record<string, unknown>;
  const listing =
    Object.keys(api)
      .sort()
      .map((name) => `export ${name}`)
      .join('\n') + '\n';
  if (process.env.UPDATE_API_SNAPSHOT === '1') writeFileSync(SNAPSHOT, listing);
  expect(listing).toBe(readFileSync(SNAPSHOT, 'utf8'));
});
