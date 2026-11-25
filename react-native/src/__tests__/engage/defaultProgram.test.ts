import { ClikgateError } from '../../errors';
import { EngageErrorCodes } from '../../engage/errors';
import type { EngageSavedLinks } from '../../engage/ClikgateEngage';
import { referralFromJson } from '../../engage/models';
import { fixture, fixtureText, rig } from './harness';

const PROGRAM = 'rpg_01JAB3C4D5E6F7G8H9JKMNPQRS';
const LINK = 'POST /v1/sdk/referrals/link';

/** Saved links of one signed-in customer, by key. */
function savedLinks(): EngageSavedLinks & { map: Map<string, unknown> } {
  const map = new Map<string, unknown>();
  return {
    map,
    saved: async (key) => ({ link: map.get(key) ?? null, token: 'user_42' }),
    save: async (key, link) => {
      map.set(key, link);
    },
  };
}

const bodies = (r: ReturnType<typeof rig>) =>
  r.calls.map((c) => JSON.parse(c.body ?? '{}') as Record<string, unknown>);

async function rejection(p: Promise<unknown>): Promise<ClikgateError> {
  try {
    await p;
  } catch (e) {
    return e as ClikgateError;
  }
  throw new Error('expected a rejection');
}

describe('referrals.createLink() without a program ID (the default programme)', () => {
  it('sends no program_id and saves the link under its own key', async () => {
    const links = savedLinks();
    const r = rig({ savedLinks: links });
    r.on(LINK, r.ok(fixtureText('referral_link_response')));
    const link = await r.engage.referrals.createLink();
    expect(link.code).toBe('ADA42X');
    expect(link.programId).toBe(PROGRAM);
    expect(bodies(r)).toEqual([fixture('referral_link_request_default')]);
    expect([...links.map.keys()]).toEqual(['default']);
  });

  it('the default saved link answers only the default case', async () => {
    const links = savedLinks();
    links.map.set('default', fixture('referral_link_response'));
    const r = rig({ savedLinks: links });
    r.on(LINK, {
      status: 503,
      body: '{"error":{"type":"server","code":"server_error","message":"down"}}',
    });
    expect((await r.engage.referrals.createLink()).code).toBe('ADA42X');
    const e = await rejection(
      r.engage.referrals.createLink({ programId: PROGRAM })
    );
    expect(e.code).toBe('server_error');
    expect(bodies(r).some((b) => b.program_id === PROGRAM)).toBe(true);
    expect(links.map.has(PROGRAM)).toBe(false);
  });

  it('an explicit program still sends its ID', async () => {
    const links = savedLinks();
    const r = rig({ savedLinks: links });
    r.on(LINK, r.ok(fixtureText('referral_link_response')));
    await r.engage.referrals.createLink({
      programId: PROGRAM,
      displayName: 'Ada',
    });
    expect(bodies(r)).toEqual([fixture('referral_link_request_program')]);
    expect([...links.map.keys()]).toEqual([PROGRAM]);
  });

  it('no_destination is typed', async () => {
    const r = rig({ savedLinks: savedLinks() });
    r.on(LINK, { status: 409, body: fixtureText('error_no_destination') });
    const e = await rejection(r.engage.referrals.createLink());
    expect(e).toBeInstanceOf(ClikgateError);
    expect(e.code).toBe(EngageErrorCodes.noDestination);
    expect(e.status).toBe(409);
    expect(e.message).toBe(
      'Add your website or app to start sharing referral links.'
    );
  });

  it('plan_feature_unavailable names the feature and is not a switched-off feature', async () => {
    const r = rig({ savedLinks: savedLinks() });
    r.on(LINK, {
      status: 403,
      body: fixtureText('error_plan_feature_unavailable'),
    });
    const e = await rejection(r.engage.referrals.createLink());
    expect(e.code).toBe(EngageErrorCodes.planFeatureUnavailable);
    expect(e.status).toBe(403);
    expect(e.feature).toBe('referrals');
    expect(r.core.reportServerError).not.toHaveBeenCalled();
  });

  it('a blank program ID is still refused', async () => {
    const r = rig({ savedLinks: savedLinks() });
    const e = await rejection(
      r.engage.referrals.createLink({ programId: ' ' })
    );
    expect(e.code).toBe('invalid_argument');
    expect(r.calls).toHaveLength(0);
  });

  it('an already_referred referral from the API keeps its winner', () => {
    const ref = referralFromJson(fixture('referral_already_referred'));
    expect(ref.isAlreadyReferred).toBe(true);
    expect(ref.winningReferralId).toBe('ref_01JAB3C4D5E6F7G8H9JKMNPQRT');
    const plain = referralFromJson(fixture('referral'));
    expect(plain.isAlreadyReferred).toBe(false);
    expect(plain.winningReferralId).toBeNull();
  });
});
