import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:flutter_test/flutter_test.dart';

/// A referral invite button can be carried out only in an app that gave the add-on the way to the share sheet.
void main() {
  test('with the way given (the default of a policy), the button is a referral invite', () {
    final action = SafeAction.vet(const {'type': 'referral_invite', 'program_id': 'rpg_01JE0000000000000000000001'}, const ActionPolicy());
    expect(action.kind, ActionKind.referralInvite);
    expect(action.target, 'rpg_01JE0000000000000000000001');
    expect(SafeAction.vet(const {'type': 'referral_invite'}, const ActionPolicy()).target, isNull);
  });

  test('without it the button is unavailable in this app, like a custom action it has not registered', () {
    for (final action in const [
      {'type': 'referral_invite'},
      {'type': 'referral_invite', 'program_id': 'rpg_01JE0000000000000000000001'},
    ]) {
      expect(
        () => SafeAction.vet(action, const ActionPolicy(canInvite: false)),
        throwsA(isA<Refused>().having((refused) => refused.reason, 'reason', SkipReason.actionUnavailable)),
      );
    }
    // What is written wrongly is still refused as that, whoever asks
    expect(
      () => SafeAction.vet(const {'type': 'referral_invite', 'extra': 1}, const ActionPolicy(canInvite: false)),
      throwsA(isA<Refused>().having((refused) => refused.reason, 'reason', SkipReason.unknownField)),
    );
  });
}
