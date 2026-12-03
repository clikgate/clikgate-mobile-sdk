import 'dart:async';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/features/actions.dart';
import 'package:clikgate_engage/src/layout/model.dart' show DesignMode;
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:clikgate_engage/src/runtime/runtime.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

const FramePlan _frame = FramePlan(0, null, DesignMode.custom, 'root', 360, 100, 1, [], null, 0, false);
const ActionPolicy _policy = ActionPolicy(appSchemes: ['example'], customKeys: ['open_kyc']);

ActionSource popUp([String id = 'iam_pop']) => ActionSource(MessageRef(id, 1), 1, _frame, null);

ActionSource inPlace([String id = 'iam_card']) =>
    ActionSource(MessageRef(id, 1, placeKey: 'home_top'), 2, _frame, null);

SafeAction vet(Map<String, Object?> action) => SafeAction.vet(action, _policy);

Map<String, Object?> page(String path, {Map<String, Object?>? fallback}) =>
    {'type': 'deep_link', 'path': path, if (fallback != null) 'fallback': fallback};

/// Lets the turns that follow a tap run.
Future<void> turns() async {
  for (var i = 0; i < 6; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late List<String> log;
  late List<String> reports;
  late FakeHost host;
  late MessagesRuntime runtime;
  late ActionsFeature actions;
  late List<String?> invited;
  late Future<bool> Function(String? program)? invite;
  late int changes;

  setUp(() {
    log = freshStart();
    reports = [];
    Safety.setReporter((ref, reason, detail) => reports.add('${ref.messageId}:${reason.code}'));
    host = FakeHost();
    runtime = MessagesRuntime(core: TestCore(), host: host, files: MemoryFiles());
    invited = [];
    invite = (program) async {
      invited.add(program);
      return true;
    };
    actions = ActionsFeature(runtime)..invite = (program) => invite!(program);
    changes = 0;
    actions.onNew = () => changes++;
  });

  /// Nothing personal, no address and no key ever reaches the debug log.
  void expectQuietLog() {
    for (final line in log) {
      expect(line, isNot(anyOf(contains('/'), contains('open_kyc'), contains('https'), contains('kyc_level'))),
          reason: line);
    }
  }

  group('what the app registers', () {
    test('custom actions: keys as the app writes them, at most 200, the same key again replaces its handler', () {
      void none(Map<String, String> values) {}
      for (final key in ['open_kyc', 'a', 'x${'1' * 59}', 'a_b_9']) {
        actions.register(key, none);
      }
      for (final key in ['', 'Open', '1abc', '_a', 'a-b', 'a b', 'x${'1' * 60}', 'é']) {
        actions.register(key, none);
      }
      expect(actions.customKeys, ['open_kyc', 'a', 'x${'1' * 59}', 'a_b_9']);
      expect(changes, 4);
      actions.register('open_kyc', none);
      expect(actions.customKeys.length, 4);
      expect(changes, 4, reason: 'a key registered again is nothing new');
      for (var i = 0; i < 300; i++) {
        actions.register('k$i', none);
      }
      expect(actions.customKeys.length, ActionsFeature.maxKeys);
      expect(() => actions.customKeys.add('z'), throwsUnsupportedError);
    });

    test('paths: parameters after ? are dropped, only paths of the app, each once, at most 500, handed to the opener',
        () {
      actions.registerPaths([
        '/product/:id?ref=home',
        '/offers/*',
        ' /home ',
        'home',
        '//evil',
        'https://x.example/a',
        '/offers/*',
        '/${'a' * 200}'
      ]);
      expect(actions.paths, ['/product/:id', '/offers/*', '/home']);
      expect(runtime.opener.paths, ['/product/:id', '/offers/*', '/home']);
      expect(changes, 1);
      actions.registerPaths(['/home']);
      expect(changes, 1);
      actions.registerPaths([for (var i = 0; i < 600; i++) '/p$i']);
      expect(actions.paths.length, ActionsFeature.maxPaths);
      expect(runtime.opener.paths.length, ActionsFeature.maxPaths);
    });

    test('the app\'s handler for paths is the opener\'s; null takes it away', () async {
      final got = <String>[];
      actions.onOpenPath = (path, data) {
        got.add('$path $data');
        return true;
      };
      expect(runtime.opener.onPath, isNotNull);
      expect(await actions.perform(vet(page('/wallet/fund?amount=5000')), const {}, inPlace()), isFalse);
      expect(got, ['/wallet/fund?amount=5000 {}']);
      actions.onOpenPath = null;
      expect(runtime.opener.onPath, isNull);
    });
  });

  group('a page, a link on the app\'s scheme, a web page: through the opener and nowhere else', () {
    test('a path goes to the app\'s handler with its values filled in; a pop-up closes after it, a place stays',
        () async {
      final got = <String>[];
      actions.onOpenPath = (path, data) async {
        got.add(path);
        return true;
      };
      final action = vet(page('/offers?campaign={campaign_name}'));
      expect(await actions.perform(action, const {'campaign_name': 'Black Friday'}, popUp()), isTrue);
      expect(await actions.perform(action, const {'campaign_name': 'a/b?c'}, inPlace()), isFalse);
      expect(got, ['/offers?campaign=Black%20Friday', '/offers?campaign=a%2Fb%3Fc']);
      expect(reports, isEmpty);
      expect(host.opened, isEmpty);
    });

    test('a path this app version doesn\'t know opens the fallback', () async {
      final got = <String>[];
      actions.onOpenPath = (path, data) {
        got.add(path);
        return true;
      };
      actions.registerPaths(['/home', '/product/:id']);
      final action = vet(page('/brand-new/page', fallback: {'url': 'https://example.com/new'}));
      expect(await actions.perform(action, const {}, popUp()), isTrue);
      expect(got, isEmpty);
      expect(host.opened, ['inApp https://example.com/new']);
      await actions.perform(vet(page('/product/7', fallback: {'path': '/home'})), const {}, popUp());
      expect(got, ['/product/7']);
      expect(reports, isEmpty);
    });

    test('a link on the app\'s scheme stays inside the app, as the page it names; a web page goes to the phone, '
        'the way the button says', () async {
      final got = <String>[];
      actions.onOpenPath = (path, data) {
        got.add(path);
        return true;
      };
      await actions.perform(vet(page('example://wallet/fund')), const {}, inPlace());
      await actions.perform(
          vet({'type': 'web', 'url': 'https://example.com/a', 'open_in': 'browser'}), const {}, inPlace());
      await actions.perform(vet({'type': 'web', 'url': 'https://example.com/b'}), const {}, inPlace());
      expect(got, ['/wallet/fund'], reason: 'handed to the app\'s own handler, never to the system');
      expect(host.opened, ['browser https://example.com/a', 'inApp https://example.com/b']);
      expect(reports, isEmpty);
    });

    test('a tap that opens nothing, nor its fallback, is a failed action; the message isn\'t ended for it', () async {
      host.opens = false;
      expect(await actions.perform(vet({'type': 'web', 'url': 'https://example.com/a'}), const {}, popUp()), isTrue);
      expect(await actions.perform(vet(page('/home', fallback: {'url': 'https://example.com/b'})), const {}, inPlace()),
          isFalse);
      expect(host.opened, ['inApp https://example.com/a', 'inApp https://example.com/b']);
      expect(reports, ['iam_pop:action_failed', 'iam_card:action_failed']);
      expect(Safety.mayShow(const MessageRef('iam_card', 1)), isTrue);
      expect(Safety.tripped, isFalse);
      expectQuietLog();
    });

    test('the app\'s path handler that throws or says no: a failed action, and its error goes to the app', () async {
      final escaped = <Object>[];
      runZonedGuarded(() {
        actions.onOpenPath = (path, data) => path == '/no' ? false : throw StateError('the app');
      }, (error, _) => escaped.add(error));
      expect(await actions.perform(vet(page('/no')), const {}, inPlace('iam_a')), isFalse);
      expect(await actions.perform(vet(page('/yes')), const {}, popUp('iam_b')), isTrue);
      await turns();
      expect(escaped, [isA<StateError>()]);
      expect(reports, ['iam_a:action_failed', 'iam_b:action_failed']);
      expect(Safety.tripped, isFalse);
      expectQuietLog();
    });
  });

  group('another message, the referral invite, close', () {
    test('another message is handed on with where the tap came from', () async {
      final heard = <String>[];
      actions.onFollowOn = (id, source) => heard.add('$id ${source.ref.messageId}');
      final action =
          SafeAction.vet({'type': 'message', 'message_id': 'iam_next'}, const ActionPolicy(messageIds: ['iam_next']));
      expect(await actions.perform(action, const {}, popUp()), isTrue);
      expect(await actions.perform(action, const {}, inPlace()), isFalse);
      expect(heard, ['iam_next iam_pop', 'iam_next iam_card']);
      expect(reports, isEmpty);
      // With nobody to show it, or a listener that fails, it is a failed action
      actions.onFollowOn = (id, source) => throw StateError('hub');
      await actions.perform(action, const {}, inPlace('iam_x'));
      actions.onFollowOn = null;
      await actions.perform(action, const {}, inPlace('iam_y'));
      expect(reports, ['iam_x:action_failed', 'iam_y:action_failed']);
    });

    test('the referral invite is asked for the programme the button names; the tap doesn\'t wait for it', () async {
      expect(
          await actions.perform(vet({'type': 'referral_invite', 'program_id': 'prog_1'}), const {}, popUp()), isTrue);
      expect(await actions.perform(vet({'type': 'referral_invite'}), const {}, inPlace()), isFalse);
      await turns();
      expect(invited, ['prog_1', null]);
      expect(reports, isEmpty);

      final never = Completer<bool>();
      invite = (_) => never.future;
      expect(await actions.perform(vet({'type': 'referral_invite'}), const {}, popUp()), isTrue);
      never.complete(false);
      invite = (_) async => throw StateError('no link');
      await actions.perform(vet({'type': 'referral_invite'}), const {}, inPlace('iam_b'));
      await turns();
      expect(reports, ['iam_pop:action_failed', 'iam_b:action_failed']);
    });

    test('with nothing to ask for an invite, it is a failed action', () async {
      final bare = ActionsFeature(runtime);
      expect(await bare.perform(vet({'type': 'referral_invite'}), const {}, popUp()), isTrue);
      await turns();
      expect(reports, ['iam_pop:action_failed']);
    });

    test('close does nothing more: a pop-up closes, a message in a place stays', () async {
      expect(await actions.perform(vet({'type': 'close'}), const {}, popUp()), isTrue);
      expect(await actions.perform(vet({'type': 'close'}), const {}, inPlace()), isFalse);
      expect(reports, isEmpty);
      expect(host.opened, isEmpty);
    });
  });

  group('a custom action', () {
    final custom = {
      'type': 'custom',
      'key': 'open_kyc',
      'values': {'kyc_level': 2, 'campaign': 'For {campaign_name}', 'strict': true},
    };

    test('runs the app\'s handler on a turn of its own just after the tap, with its values filled in', () async {
      final got = <Map<String, String>>[];
      actions.register('open_kyc', got.add);
      expect(await actions.perform(vet(custom), const {'campaign_name': 'Easter'}, popUp()), isTrue);
      expect(got, isEmpty, reason: 'not inside the tap');
      await turns();
      expect(got, [
        {'kyc_level': '2', 'campaign': 'For Easter', 'strict': 'true'},
      ]);
      expect(await actions.perform(vet(custom), const {}, inPlace()), isFalse);
      await turns();
      expect(got.last['campaign'], 'For ');
      expect(reports, isEmpty);
    });

    test('what the handler throws, at once or later, goes to the app and is a failed action; nothing else is',
        () async {
      final escaped = <Object>[];
      runZonedGuarded(() {
        actions.register('open_kyc', (values) => throw StateError('now'));
        actions.register('later', (values) async {
          await Future<void>.delayed(Duration.zero);
          throw StateError('later');
        });
      }, (error, _) => escaped.add(error));
      await actions.perform(vet(custom), const {}, inPlace('iam_a'));
      await actions.perform(
          SafeAction.vet({'type': 'custom', 'key': 'later'}, const ActionPolicy(customKeys: ['later'])),
          const {},
          inPlace('iam_b'));
      await turns();
      expect(escaped.map((e) => '$e'), ['Bad state: now', 'Bad state: later']);
      expect(reports, ['iam_a:action_failed', 'iam_b:action_failed']);
      expect(Safety.tripped, isFalse);
      expect(Safety.mayShow(const MessageRef('iam_a', 1)), isTrue);
      expectQuietLog();
    });

    test('a key without a handler (registered elsewhere, or not at all) is a failed action', () async {
      await actions.perform(vet(custom), const {}, popUp());
      await turns();
      expect(reports, ['iam_pop:action_failed']);
    });
  });

  group('on the screen', () {
    messageTest('a tap on a button runs the app\'s custom action, then its path; the message in its place stays',
        (tester, kit) async {
      final escaped = <Object>[];
      final got = <String>[];
      final feature = ActionsFeature(kit.runtime);
      kit.runtime.actions = feature;
      runZonedGuarded(() {
        feature.register('open_kyc', (values) {
          got.add('custom $values');
          throw StateError('the app');
        });
        feature.onOpenPath = (path, data) {
          got.add('path $path');
          return true;
        };
      }, (error, _) => escaped.add(error));
      kit.source.places['home_top'] = one(requestOf(
        'iam_ok',
        policy: _policy,
        layout: cardLayout(children: [
          {
            'id': 'a',
            'type': 'button',
            'text': 't_go',
            'action': {
              'type': 'custom',
              'key': 'open_kyc',
              'values': {'n': 1}
            }
          },
          {
            'id': 'b',
            'type': 'button',
            'text': 't_title',
            'action': {'type': 'deep_link', 'path': '/wallet/fund'}
          },
        ]),
      ));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      await tester.tap(find.bySemanticsLabel('Got it'));
      await kit.settle();
      await tester.tap(find.bySemanticsLabel('Welcome'));
      await kit.settle();
      expect(got, ['custom {n: 1}', 'path /wallet/fund']);
      expect(escaped.map((e) => '$e'), ['Bad state: the app']);
      expect(reasonsFor(kit, 'iam_ok'), ['action_failed']);
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(kit.heard.of('tapped'), ['tapped iam_ok #1 a custom', 'tapped iam_ok #1 b appPath']);
      expectNothingEscaped(tester);
    });
  });
}
