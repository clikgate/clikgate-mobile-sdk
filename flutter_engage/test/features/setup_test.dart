import 'dart:convert';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/assets/http.dart';
import 'package:clikgate_engage/src/features/contracts.dart';
import 'package:clikgate_engage/src/features/setup.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/trust/keys.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';
import '../trust/support.dart' show listOf, utf8Bytes, vectors;

/// What Clikgate takes in a report, and in its theme and its places: anything else is refused.
const Set<String> reportFields = {
  'engage_version', 'clikgate_sdk_version', 'clikgate_sdk_native_version', 'requires_clikgate_sdk', 'theme', //
  'places', 'screens', 'custom_actions', 'paths', 'languages', 'language', 'app_version', 'setup_check',
  'signing_key_ids',
};
const Set<String> themeFields = {'font_family', 'system_font', 'weights', 'colors', 'corner_radius', 'mode'};
const Set<String> placeFields = {'key', 'screen'};

final RegExp version = RegExp(r'^[0-9]{1,6}(\.[0-9]{1,6}){0,3}([-+][0-9A-Za-z.-]{1,30})?$');
final RegExp language = RegExp(r'^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8}){0,2}$');

/// The public keys of the shared vectors with the role [role].
List<String> keysOf(String role) => [
      for (final key in listOf(vectors('keys')['keys']))
        if (key['role'] == role) key['public']! as String,
    ];

Map<String, Object?> goodFacts() => {
      'theme': {
        'font_family': 'Inter',
        'system_font': false,
        'weights': [400, 700],
        'colors': {'primary': '#0A84FF', 'surface': '#FFFFFF'},
        'corner_radius': 12.0,
        'mode': 'system',
      },
      'places': [
        {'key': 'home_top', 'screen': 'home'},
      ],
      'screens': ['home', 'wallet'],
      'custom_actions': ['open_kyc'],
      'paths': ['/wallet/fund', '/product/:id'],
      'languages': ['en-NG', 'yo'],
      'language': 'en-NG',
      'app_version': '4.2.0',
    };

/// A message with [actions] on its buttons (at most two), and [links] signed with it.
Entry messageWith(List<Map<String, Object?>> actions, {Map<Object?, Object?>? links}) => Entry(
      ref: const MessageRef('iam_01JSETUPCHECK0000000000000', 1),
      message: const {},
      parsed: LayoutParser.parse(
        'inline_card',
        cardLayout(children: [
          for (var i = 0; i < actions.length; i++) {'id': 'b$i', 'type': 'button', 'text': 't_go', 'action': actions[i]},
        ]),
      ),
      policy: ActionPolicy(links: links),
    );

/// The reports that went to Clikgate, as they were sent.
List<Map<String, Object?>> sentReports(Kit kit) => [
      for (final sent in kit.transport.sent)
        if (sent.address.path == '/v1/sdk/inapp/report') jsonDecode(utf8.decode(sent.body!)) as Map<String, Object?>,
    ];

/// The app: [host] and [observer] as asked, in [locale].
Widget appWith(Kit kit, {bool host = true, bool observer = true, Locale locale = const Locale('en', 'NG')}) => MaterialApp(
      locale: locale,
      supportedLocales: const [Locale('en', 'NG'), Locale('en', 'GB')],
      navigatorObservers: [if (observer) kit.runtime.routes],
      builder: (context, child) => host ? ClikgateMessagesHost(child: child!) : child!,
      home: const SizedBox(),
    );

/// Wakes the add-on with an SDK key of [mode] and the keys of [roles], and makes the part with [facts].
Future<SetupFeature> wake(WidgetTester tester, Kit kit, Map<String, Object?> facts,
    {String mode = 'test', List<String> roles = const ['live', 'backup', 'test'], List<Entry> messages = const []}) async {
  kit.core.sdkKey = 'cg_sdk_${mode}_abc';
  kit.runtime.opener.onPath = (path, data) => true;
  kit.runtime.attach([for (final role in roles) ...keysOf(role)], later: false);
  await tester.pump();
  await tester.pump();
  expect(kit.runtime.gate.current?.mode, mode);
  return SetupFeature(kit.runtime, facts: () => facts, messages: () => messages);
}

/// Lets a change's report go.
Future<void> later(WidgetTester tester) async {
  await tester.pump(SetupFeature.pace);
  await tester.pump();
  await tester.pump();
}

void main() {
  group('the report', () {
    messageTest('holds exactly the fields Clikgate takes, each within its limits', (tester, kit) async {
      final facts = goodFacts()
        ..addAll({
          'places': [
            {'key': 'p000', 'screen': 's' * 101},
            for (var i = 1; i < 250; i++) {'key': 'p${'$i'.padLeft(3, '0')}', 'screen': 'home'},
            {'key': 'Not a key'},
            {'key': 'p001', 'screen': 'twice'},
          ],
          'screens': [for (var i = 0; i < 600; i++) 'screen$i', 'x' * 101, ''],
          'custom_actions': [for (var i = 0; i < 250; i++) 'action_$i', 'Open KYC'],
          'paths': [for (var i = 0; i < 600; i++) '/page/$i', 'page', '/${'a' * 600}'],
          'languages': [
            for (var i = 0; i < 120; i++) String.fromCharCodes([97 + i ~/ 26, 97 + i % 26]),
            'not a language',
          ],
          'language': 'x' * 40,
          'app_version': '1' * 51,
          'theme': {
            'font_family': 'f' * 101,
            'weights': [400, 400, 450, 1000, 900, 800, 700, 600, 500, 300, 200, 100, '500'],
            'colors': {'primary': '#0A84FF', 'accent': '#0A84FF80', 'text': 'blue', 'surface': 5},
            'corner_radius': 80,
            'mode': 'sepia',
            'shadow': true,
          },
          'unknown': 'never sent',
        });
      final setup = await wake(tester, kit, facts);
      setup.changed();
      await later(tester);
      final body = sentReports(kit).single;
      expect(body.keys.toSet().difference(reportFields), isEmpty);
      expect(body.containsKey('setup_check'), isFalse);
      expect(body['engage_version'], '3.0.0');
      expect(body['clikgate_sdk_version'], '2.1.8');
      expect(body['clikgate_sdk_native_version'], '2.1.8');
      expect(body['requires_clikgate_sdk'], '2.1.8');
      for (final field in ['engage_version', 'clikgate_sdk_version', 'clikgate_sdk_native_version', 'requires_clikgate_sdk']) {
        expect(version.hasMatch(body[field]! as String), isTrue, reason: field);
      }
      final theme = body['theme']! as Map<String, Object?>;
      expect(theme.keys.toSet().difference(themeFields), isEmpty);
      expect(theme, {
        'system_font': false,
        'weights': [100, 200, 300, 400, 500, 600, 700, 800, 900],
        'colors': {'primary': '#0A84FF', 'accent': '#0A84FF80'},
      });
      final places = listOf(body['places']);
      expect(places, hasLength(200));
      for (final place in places) {
        expect(place.keys.toSet().difference(placeFields), isEmpty);
        expect(RegExp(r'^[a-z][a-z0-9_]{0,59}$').hasMatch(place['key']! as String), isTrue);
      }
      expect(places.first, {'key': 'p000'});
      expect(places[1], {'key': 'p001', 'screen': 'home'});
      final screens = (body['screens']! as List<Object?>).cast<String>();
      expect(screens, hasLength(500));
      expect(screens.every((name) => name.isNotEmpty && name.length <= 100), isTrue);
      final actions = (body['custom_actions']! as List<Object?>).cast<String>();
      expect(actions, hasLength(200));
      expect(actions, isNot(contains('Open KYC')));
      final paths = (body['paths']! as List<Object?>).cast<String>();
      expect(paths, hasLength(500));
      expect(paths.every((path) => path.startsWith('/') && path.length <= 501), isTrue);
      final languages = (body['languages']! as List<Object?>).cast<String>();
      expect(languages, hasLength(100));
      expect(languages.take(2), ['aa', 'ab'], reason: 'in the order the app gave them');
      expect(languages.every(language.hasMatch), isTrue);
      expect(body.containsKey('language'), isFalse);
      expect(body.containsKey('app_version'), isFalse);
      final ids = (body['signing_key_ids']! as List<Object?>).cast<String>();
      expect(ids, [for (final key in SigningKeys.read(kit.runtime.signingKeys)) key.keyId]);
      expect(ids.length, inInclusiveRange(1, 16));
      expect(ids.every(RegExp(r'^[a-z2-7]{16}$').hasMatch), isTrue);
      // Nothing about the person and no key itself: the call's headers say which app and installation it is
      final text = utf8.decode(kit.transport.sent.last.body!);
      for (final never in ['0b0e8a3c', 'cg_sdk_', 'cgpk_', 'never sent']) {
        expect(text, isNot(contains(never)));
      }
      expect(kit.transport.sent.last.method, 'POST');
      expect(kit.transport.sent.last.headers['Content-Type'], startsWith('application/json'));
    }, awake: false);

    messageTest('a well set up app reports its setup as it is', (tester, kit) async {
      final setup = await wake(tester, kit, goodFacts());
      setup.changed();
      await later(tester);
      final body = sentReports(kit).single;
      expect(body['theme'], goodFacts()['theme']);
      expect(body['places'], [
        {'key': 'home_top', 'screen': 'home'},
      ]);
      expect(body['screens'], ['home', 'wallet']);
      expect(body['custom_actions'], ['open_kyc']);
      expect(body['paths'], ['/product/:id', '/wallet/fund']);
      expect(body['languages'], ['en-NG', 'yo']);
      expect(body['language'], 'en-NG');
      expect(body['app_version'], '4.2.0');
      // A theme with no colours of the app's is reported (its font is), and isn't a theme the app gave
      final plain = goodFacts()..['theme'] = {'font_family': null, 'system_font': true, 'weights': <int>[], 'colors': <String, String>{}};
      final bare = SetupFeature(kit.runtime, facts: () => plain);
      expect(bare.report()['theme'], {'system_font': true, 'weights': <int>[], 'colors': <String, String>{}});
      expect((await bare.check())['theme'], isFalse);
      await tester.pump();
      // A map of place to screen reads the same
      final again = SetupFeature(kit.runtime, facts: () => {'places': {'home_top': 'home', 'Bad': 'x'}});
      expect(again.report()['places'], body['places']);
      expect(again.report().containsKey('theme'), isFalse, reason: 'no theme given, none reported');
      expect(again.report().containsKey('variables'), isFalse, reason: 'no variables listed, none reported');
      // The app's own variables: names that are short code names, once each, with short descriptions only
      final named = SetupFeature(kit.runtime, facts: () => {
            'variables': [
              {'name': 'first_name', 'description': 'Customer first name'},
              {'name': 'first_name', 'description': 'twice'},
              {'name': 'balance', 'description': 'x' * 201},
              {'name': '1st', 'description': 'not a name'},
              {'name': 'tier', 'value': 'Gold'},
              'tier',
            ],
          });
      expect(named.report()['variables'], [
        {'name': 'first_name', 'description': 'Customer first name'},
        {'name': 'balance'},
        {'name': 'tier'},
      ]);
    }, awake: false);

    messageTest('goes once for a change, a little later, and only when it differs from the one sent last', (tester, kit) async {
      final facts = goodFacts();
      final setup = await wake(tester, kit, facts);
      setup
        ..changed()
        ..changed()
        ..changed();
      await tester.pump(SetupFeature.pace - const Duration(milliseconds: 1));
      expect(sentReports(kit), isEmpty, reason: 'not at once');
      await later(tester);
      expect(sentReports(kit), hasLength(1));
      setup.changed();
      await later(tester);
      expect(sentReports(kit), hasLength(1), reason: 'nothing changed');
      facts['screens'] = ['home', 'wallet', 'help'];
      setup.changed();
      await later(tester);
      expect(sentReports(kit), hasLength(2));
      expect(sentReports(kit).last['screens'], ['help', 'home', 'wallet']);
      // One Clikgate didn't take goes again with the next change
      kit.transport.answer = (_) => null;
      facts['screens'] = ['home'];
      setup.changed();
      await later(tester);
      expect(sentReports(kit), hasLength(3));
      kit.transport.answer = (_) => HttpAnswer(200, utf8Bytes('{"ok":true}'));
      setup.changed();
      await later(tester);
      expect(sentReports(kit), hasLength(4));
      setup.changed();
      await later(tester);
      expect(sentReports(kit), hasLength(4));
    }, awake: false);

    messageTest('is never sent while the add-on sleeps', (tester, kit) async {
      final facts = goodFacts();
      final setup = await wake(tester, kit, facts);
      // Asked while awake, asleep when it is due
      setup.changed();
      kit.runtime.gate.setEnabled(false);
      await later(tester);
      // Asked while asleep
      setup.changed();
      await later(tester);
      expect(kit.transport.sent, isEmpty);
      kit.runtime.gate.setEnabled(true);
      await tester.pump();
      await tester.pump();
      expect(kit.runtime.gate.isActive, isTrue);
      setup.changed();
      await later(tester);
      expect(sentReports(kit), hasLength(1));
    }, awake: false);

    messageTest('nothing published: no call at all', (tester, kit) async {
      kit.core.sdkKey = 'cg_sdk_test_abc';
      kit.runtime.attach(keysOf('test'), later: false);
      await tester.pump();
      expect(kit.runtime.gate.isActive, isFalse);
      final setup = SetupFeature(kit.runtime, facts: goodFacts);
      setup.changed();
      await later(tester);
      await tester.pumpWidget(appWith(kit));
      expect(await setup.check(), {
        'sdk_version': true,
        'activated': false,
        'overlay_host': true,
        'navigator_observer': true,
      });
      final steps = await SetupFeature.steps(kit.runtime, null);
      expect(steps.map((step) => '$step'), [
        'sdk_version: passed',
        'activated: failed',
        'overlay_host: passed',
        'navigator_observer: passed',
      ]);
      await later(tester);
      // Only the small check an asleep add-on makes once a launch; no report
      expect([for (final sent in kit.transport.sent) sent.address.path], ['/v1/sdk/inapp/version']);
    }, published: false, awake: false);
  });

  group('Check my setup', () {
    messageTest('the store app checks nothing and sends nothing', (tester, kit) async {
      await tester.pumpWidget(appWith(kit));
      final setup = await wake(tester, kit, goodFacts(), mode: 'live');
      expect(await setup.check(), isEmpty);
      expect(await SetupFeature.steps(kit.runtime, setup), isEmpty);
      expect(await SetupFeature.asleep(kit.runtime), isEmpty);
      await later(tester);
      expect(kit.transport.sent, isEmpty);
    }, awake: false);

    messageTest('every step passes in an app set up in full, and the result goes with the report', (tester, kit) async {
      await tester.pumpWidget(appWith(kit));
      final setup = await wake(tester, kit, goodFacts(), messages: [
        messageWith([
          {'type': 'custom', 'key': 'open_kyc'},
          {'type': 'deep_link', 'path': '/wallet/fund?amount=5000'},
        ]),
        messageWith([
          {'type': 'deep_link', 'path': '/not/listed', 'fallback': {'path': '/home'}},
          {'type': 'clikgate_link', 'link_id': 'lnk_1'},
        ], links: {
          'lnk_1': {'web_url': 'https://go.example.com/x', 'deep_link': {'path': '/not/listed'}},
        }),
      ]);
      final steps = await setup.check();
      expect(steps, {
        'sdk_version': true,
        'theme': true,
        'overlay_host': true,
        'navigator_observer': true,
        'places': true,
        'screens': true,
        'paths': true,
        'custom_actions': true,
        'signing_keys': true,
        'languages': true,
        'language_switch': true,
      });
      await tester.pump();
      final body = sentReports(kit).single;
      expect(body['setup_check'], steps);
      expect(body.keys.toSet().difference(reportFields), isEmpty);
      // Sent with a check, it doesn't count as the report Clikgate has: the next change sends it as well
      setup.changed();
      await later(tester);
      expect(sentReports(kit), hasLength(2));
      expect(sentReports(kit).last.containsKey('setup_check'), isFalse);
      final named = await SetupFeature.steps(kit.runtime, setup);
      expect(named.first.name, 'sdk_version');
      expect(named.every((step) => step.passed), isTrue);
    }, awake: false);

    messageTest('each step fails when its part of the setup is missing', (tester, kit) async {
      await tester.pumpWidget(appWith(kit, locale: const Locale('en', 'GB')));
      final facts = <String, Object?>{};
      final messages = <Entry>[];
      final setup = await wake(tester, kit, facts, roles: ['live', 'backup'], messages: messages);
      kit.runtime.opener.onPath = null;
      expect(await setup.check(), {
        'sdk_version': true,
        'theme': false,
        'overlay_host': true,
        'navigator_observer': true,
        'places': false,
        'screens': false,
        'paths': false,
        'custom_actions': true,
        'signing_keys': false,
        'languages': false,
        'language_switch': false,
      });
      await tester.pump();

      // Each one put right, then a button that needs what the app hasn't got
      facts.addAll(goodFacts()..['language'] = 'en-GB');
      kit.runtime.opener.onPath = (path, data) => true;
      messages.add(messageWith([
        {'type': 'custom', 'key': 'open_wallet'},
        {'type': 'deep_link', 'path': '/not/listed'},
      ]));
      var steps = await setup.check();
      expect([for (final step in steps.entries) if (!step.value) step.key], ['paths', 'custom_actions', 'signing_keys']);
      // With no paths listed every page goes to the app's handler
      facts['paths'] = <String>[];
      steps = await setup.check();
      expect(steps['paths'], isTrue);
      // A Clikgate link that opens a page the app doesn't list, with no web address to fall back on
      facts['paths'] = ['/wallet/fund'];
      messages
        ..clear()
        ..add(messageWith([
          {'type': 'clikgate_link', 'link_id': 'lnk_2'},
        ], links: {
          'lnk_2': {'deep_link': {'path': '/not/listed'}},
        }));
      steps = await setup.check();
      expect(steps['paths'], isFalse);
      expect(steps['custom_actions'], isTrue);
      await tester.pump();
    }, awake: false);

    messageTest('the host widget, the observer and the language are looked for in the app as it is', (tester, kit) async {
      final facts = goodFacts();
      final setup = await wake(tester, kit, facts);
      await tester.pumpWidget(appWith(kit, host: false, observer: false));
      var steps = await setup.check();
      expect(steps['overlay_host'], isFalse);
      expect(steps['navigator_observer'], isFalse);
      expect(steps.containsKey('language_switch'), isFalse, reason: 'without the host the app\'s language isn\'t known');
      await tester.pumpWidget(appWith(kit, locale: const Locale('en', 'GB')));
      steps = await setup.check();
      expect(steps['overlay_host'], isTrue);
      expect(steps['navigator_observer'], isTrue);
      expect(steps['language_switch'], isFalse, reason: 'the app is in en-GB, messages in en-NG');
      facts['language'] = 'en';
      steps = await setup.check();
      expect(steps['language_switch'], isTrue);
      facts['language'] = 'yo';
      steps = await setup.check();
      expect(steps['language_switch'], isFalse);
      await tester.pump();
    }, awake: false);

    messageTest('a place on screen counts even before it is in the report', (tester, kit) async {
      final setup = await wake(tester, kit, goodFacts()..remove('places'));
      expect((await setup.check())['places'], isFalse);
      await tester.pumpWidget(kit.app([const ClikgatePlace('home_top')]));
      await kit.settle();
      expect((await setup.check())['places'], isTrue);
      await tester.pumpWidget(const SizedBox());
      await kit.settle();
    }, awake: false);

    messageTest('a Clikgate SDK the add-on doesn\'t work with fails the first step', (tester, kit) async {
      kit.core.version = '2.1.0';
      kit.core.sdkKey = 'cg_sdk_test_abc';
      kit.runtime.attach(keysOf('test'), later: false);
      await tester.pump();
      await tester.pump();
      expect(kit.runtime.gate.isActive, isFalse);
      final steps = await SetupFeature.steps(kit.runtime, null);
      expect(steps.take(2).map((step) => '$step'), ['sdk_version: failed', 'activated: failed']);
      expect(sentReports(kit).every((body) => !body.containsKey('setup_check')), isTrue);
    }, awake: false);

    messageTest('an error in a part it asks never reaches the app', (tester, kit) async {
      final setup = SetupFeature(kit.runtime, facts: () => throw StateError('broken'));
      await wake(tester, kit, goodFacts());
      expect(await setup.check(), isEmpty);
      setup.changed();
      await later(tester);
      expect(kit.transport.sent, isEmpty);
      expectNothingEscaped(tester);
    }, awake: false);
  });

  test('a step reads as its name and its result', () {
    expect('${const ClikgateSetupStep('theme', true)}', 'theme: passed');
    expect(const ClikgateSetupStep('places', false).passed, isFalse);
  });
}
