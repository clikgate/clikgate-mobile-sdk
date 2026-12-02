/// The referral invite for in-app message buttons: `ClikgateMessages.onReferralInvite(shareReferralLink)`. A
/// library of its own, so an app without referrals doesn't carry the Clikgate SDK's referral features because
/// of in-app messages.
library;

export 'src/public/referral_invite.dart' show shareReferralLink;
