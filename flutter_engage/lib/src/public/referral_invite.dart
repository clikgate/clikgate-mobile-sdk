import 'package:clikgate_flutter/engage.dart';

/// The Clikgate SDK's referral and share features, made the first time a button asks for the share sheet.
ClikgateEngage? _engage;

/// Opens the share sheet with the person's own referral link, in the programme [programId] or, without one, in
/// your app's default programme: what a "referral invite" button of a message does. Give it to
/// `ClikgateMessages.onReferralInvite` once, at start:
///
/// ```dart
/// import 'package:clikgate_engage/referral_invite.dart';
///
/// ClikgateMessages.onReferralInvite(shareReferralLink);
/// ```
///
/// It uses the referral features of the Clikgate SDK (`package:clikgate_flutter/engage.dart`), so the person
/// must be known to the SDK (`Clikgate.identifyUser`). It is a library of its own so that an app without
/// referrals doesn't carry those features because of in-app messages.
///
/// True when the sheet was shown. Throws when there is no link to share or nothing can share: the tap is then
/// reported as failed and the message stays.
Future<bool> shareReferralLink(String? programId) async {
  final engage = _engage ??= ClikgateEngage();
  final link =
      programId == null ? await engage.referrals.createLink() : await engage.referrals.myLink(programId: programId);
  await engage.share.referralLink(link);
  return true;
}
