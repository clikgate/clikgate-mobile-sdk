import { ClikgateError } from '../../index';

import { rig } from './harness';

const PROGRAM = 'rpg_01JAB3C4D5E6F7G8H9JKMNPQRS';
const scope = globalThis as unknown as { __DEV__?: boolean };

describe('the API base URL', () => {
  const before = scope.__DEV__;
  afterEach(() => {
    scope.__DEV__ = before;
  });

  it('a release build never sends over plain http', async () => {
    scope.__DEV__ = false;
    const r = rig({ ctx: { apiBaseUrl: 'http://sdk.example.test' } });
    await expect(
      r.engage.referrals.createLink({ programId: PROGRAM })
    ).rejects.toMatchObject({ code: ClikgateError.invalidArgument });
    expect(r.calls).toEqual([]);
  });

  it('a release build still reaches a backend on this device', async () => {
    scope.__DEV__ = false;
    const r = rig({ ctx: { apiBaseUrl: 'http://localhost:8000' } });
    await r.engage.referrals
      .createLink({ programId: PROGRAM })
      .catch(() => undefined);
    expect(r.calls.length).toBeGreaterThan(0);
  });

  it('a development build may use plain http', async () => {
    scope.__DEV__ = true;
    const r = rig({ ctx: { apiBaseUrl: 'http://10.0.2.2:8000' } });
    await r.engage.referrals
      .createLink({ programId: PROGRAM })
      .catch(() => undefined);
    expect(r.calls.length).toBeGreaterThan(0);
  });
});
