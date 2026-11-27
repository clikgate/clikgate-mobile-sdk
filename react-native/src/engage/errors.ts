/**
 * Error codes specific to the Engage features, in addition to the core `ClikgateError` codes.
 * Every failure is a `ClikgateError` from `@clikgate/react-native` (`code`, `status`, `param`,
 * `feature`, `offlineTouchId`).
 */
export const EngageErrorCodes = {
  /** `leaderboards.hostedPageUrl`: the server returned no `embed_url` (older server). */
  hostedPageUnavailable: 'hosted_page_unavailable',
  /** `share.*`: the system share sheet could not be shown. */
  shareUnavailable: 'share_unavailable',
  notIdentified: 'not_identified',
  identityRequired: 'identity_required',
  referrerNotFound: 'referrer_not_found',
  /** `referrals.createLink`: the organisation has no website or app yet (a link has nowhere to send people). */
  noDestination: 'no_destination',
  /** `referrals.createLink`: the organisation's plan doesn't include referrals (`feature` is `referrals`). */
  planFeatureUnavailable: 'plan_feature_unavailable',
  leaderboardNotFound: 'leaderboard_not_found',
  invalidSegment: 'invalid_segment',
  periodNotFound: 'period_not_found',
  codeNotFound: 'code_not_found',
  codeExpired: 'code_expired',
  codeDisabled: 'code_disabled',
  redemptionLimitReached: 'redemption_limit_reached',
  serverError: 'server_error',
  validationError: 'validation_error',
} as const;
