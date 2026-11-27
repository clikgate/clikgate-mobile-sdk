import 'dart:convert';
import 'dart:io';

import 'package:clikgate_flutter/clikgate_flutter.dart';
import 'package:clikgate_flutter/engage.dart';
import 'package:clikgate_flutter/src/engage/models.dart' show referralFromJson;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, dynamic> fixture(String name) =>
    jsonDecode(File('../shared/fixtures/$name.json').readAsStringSync()) as Map<String, dynamic>;

String fixtureText(String name) => File('../shared/fixtures/$name.json').readAsStringSync();

class _Core implements EngageCore {
  final reports = <String>[];

  @override
  Future<bool> isFeatureEnabled(String key) async => true;

  @override
  Future<ClikgateRequestContext> requestContext() async => const ClikgateRequestContext(
        installationId: '6a1f0c2e-1111-4222-8333-444455556666',
        sdkKey: 'cg_sdk_test_abc',
        environment: 'production',
        apiBaseUrl: 'https://sdk.example.test',
        identityToken: 'sig.1760954400',
        customerUserId: 'user_42',
        sdkVersion: 'flutter/1.0.0',
      );

  @override
  Future<void> reportServerError(String code, {String? feature}) async => reports.add(code);
}

/// `referrals.createLink()` without a program ID: the default programme, its
/// own saved link, and its errors.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const engageChannel = MethodChannel('com.clikgate/engage');
  const program = 'rpg_01JAB3C4D5E6F7G8H9JKMNPQRS';

  late _Core core;
  late List<http.Request> requests;
  late List<http.Response> replies;
  // The native saved links: key -> link JSON (one signed-in customer)
  late Map<String, String> saved;

  ClikgateEngage engage() => ClikgateEngage(
        httpClient: MockClient((req) async {
          requests.add(req);
          return replies.length > 1 ? replies.removeAt(0) : replies.single;
        }),
        core: core,
        retryDelay: Duration.zero,
      );

  http.Response reply(String body, [int status = 200]) =>
      http.Response(body, status, headers: {'content-type': 'application/json'});
  List<Map<String, dynamic>> bodies() => requests
      .where((r) => r.method == 'POST')
      .map((r) => jsonDecode(r.body) as Map<String, dynamic>)
      .toList();

  setUp(() {
    core = _Core();
    requests = [];
    replies = [reply(fixtureText('referral_link_response'))];
    saved = {};
    messenger.setMockMethodCallHandler(engageChannel, (call) async {
      final args = (call.arguments as Map).cast<String, Object?>();
      final key = args['programId'] as String;
      switch (call.method) {
        case 'savedLink':
          return {'link': saved[key], 'token': 'user_42'};
        case 'saveLink':
          saved[key] = args['link'] as String;
          return null;
      }
      return null;
    });
  });

  tearDown(() => messenger.setMockMethodCallHandler(engageChannel, null));

  test('without a program ID the body has no program_id and the link is saved under its own key', () async {
    final link = await engage().referrals.createLink();
    expect(link.code, 'ADA42X');
    expect(link.programId, program);
    expect(bodies().single, fixture('referral_link_request_default'));
    expect(saved.keys, ['default']);
  });

  test('the default saved link answers only the default case', () async {
    saved['default'] = fixtureText('referral_link_response');
    replies = [reply('{"error":{"type":"server","code":"server_error","message":"down"}}', 503)];
    final e = engage();
    expect((await e.referrals.createLink()).code, 'ADA42X');
    await pumpEventQueue();
    // The background refresh reads the default programme's link (no program ID)
    expect(requests.first.url.path, '/v1/sdk/referrals/me/link');
    expect(requests.first.url.queryParameters, isEmpty);
    await expectLater(e.referrals.createLink(programId: program),
        throwsA(isA<ClikgateException>().having((x) => x.code, 'code', 'server_error')));
    expect(bodies().any((b) => b['program_id'] == program), isTrue);
    expect(saved.containsKey(program), isFalse);
  });

  test('an explicit program still sends its ID', () async {
    await engage().referrals.createLink(programId: program, displayName: 'Ada');
    expect(bodies().single, fixture('referral_link_request_program'));
    expect(saved.keys, [program]);
  });

  test('no_destination is typed', () async {
    replies = [reply(fixtureText('error_no_destination'), 409)];
    await expectLater(
      engage().referrals.createLink(),
      throwsA(isA<ClikgateException>()
          .having((x) => x.code, 'code', ClikgateEngageErrors.noDestination)
          .having((x) => x.status, 'status', 409)
          .having((x) => x.message, 'message', 'Add your website or app to start sharing referral links.')),
    );
  });

  test('plan_feature_unavailable names the feature and is not a switched-off feature', () async {
    replies = [reply(fixtureText('error_plan_feature_unavailable'), 403)];
    await expectLater(
      engage().referrals.createLink(),
      throwsA(isA<ClikgateException>()
          .having((x) => x.code, 'code', ClikgateEngageErrors.planFeatureUnavailable)
          .having((x) => x.status, 'status', 403)
          .having((x) => x.feature, 'feature', 'referrals')),
    );
    expect(core.reports, isEmpty);
  });

  test('a blank program ID is still refused', () async {
    await expectLater(engage().referrals.createLink(programId: ' '),
        throwsA(isA<ClikgateException>().having((x) => x.code, 'code', ClikgateException.invalidArgument)));
    expect(requests, isEmpty);
  });

  test('an already_referred referral from the API (codes.redeem) keeps its winner', () {
    final r = referralFromJson(fixture('referral_already_referred'));
    expect(r.isAlreadyReferred, isTrue);
    expect(r.winningReferralId, 'ref_01JAB3C4D5E6F7G8H9JKMNPQRT');
  });
}
