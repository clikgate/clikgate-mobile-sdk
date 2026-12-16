import 'dart:async';
import 'dart:collection';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:clikgate_engage/src/runtime/pipeline.dart';
import 'package:clikgate_engage/src/runtime/values.dart';
import 'package:clikgate_engage/src/safety/clock.dart' show GuardSite;
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';

const String _fsi = '\u{2068}';
const String _pdi = '\u{2069}';

/// A value as it stands in a text: a piece of its own.
String own(String value) => '$_fsi$value$_pdi';

/// A card whose words use the app's values.
RenderRequest valued(
  String id, {
  Map<String, String> texts = const {'t_title': 'Hi {{first_name|there}}', 't_body': 'Your balance is {{balance}}.', 't_go': 'Go'},
  Map<String, String> fallbacks = const {'first_name': 'friend', 'balance': 'not shown'},
  int limit = 60,
  String format = 'inline_card',
  Map<String, Object?>? layout,
  ActionPolicy policy = const ActionPolicy(),
}) =>
    RenderRequest(
      ref: MessageRef(id, 1),
      message: LayoutParser.parse(format, layout ?? cardLayout()),
      texts: texts,
      policy: policy,
      local: LocalNames(fallbacks, limit: limit),
    );

/// A map the app answers with that throws when a value is read from it.
class _Failing extends MapBase<Object?, Object?> {
  @override
  Object? operator [](Object? key) => throw StateError('secret');

  @override
  void operator []=(Object? key, Object? value) {}

  @override
  void clear() {}

  @override
  Iterable<Object?> get keys => const ['first_name'];

  @override
  Object? remove(Object? key) => null;
}

/// The values the app's own function gives a message, on the phone, just before the message is drawn.
void main() {
  setUp(LocalValues.reset);
  tearDown(LocalValues.reset);

  group('the words', () {
    Future<LocalTexts?> fill(Map<String, String> texts,
            {Map<String, String> fallbacks = const {'first_name': 'friend', 'balance': ''}, int limit = 60}) =>
        LocalValues.fill(texts, LocalNames(fallbacks, limit: limit));

    test('texts that hold none of the message\'s names are left alone, and the app is never asked', () async {
      var asked = 0;
      LocalValues.declared = {'first_name'};
      LocalValues.source = (needed) {
        asked++;
        return {'first_name': 'Ada'};
      };
      expect(await fill({'a': 'Hello', 'b': '{campaign_name} and {{other}}'}), isNull);
      expect(asked, 0);
    });

    test('the app is asked for the names this message uses and it declared, and for nothing else', () async {
      final asked = <List<String>>[];
      LocalValues.declared = {'first_name', 'balance', 'tier'};
      LocalValues.source = (needed) {
        asked.add(needed);
        return {'first_name': 'Ada', 'balance': '₦12,400', 'tier': 'Gold', 'pin': '1234'};
      };
      final filled = await fill({'a': 'Hi {{first_name}}', 'b': 'Balance {{ balance }}', 'c': '{{tier}} {{pin}}', 'd': 'plain'});
      expect(asked, [
        ['first_name', 'balance']
      ], reason: 'tier and pin are not names of this message');
      expect(filled!.words, {
        'a': 'Hi ${own('Ada')}',
        'b': 'Balance ${own('₦12,400')}',
        'c': '{{tier}} {{pin}}',
        'd': 'plain',
      });
      expect(filled.fromApp, {'a', 'b'});
    });

    test('values are matched by name, never by position, and a name the app did not declare is never filled', () async {
      LocalValues.declared = {'balance'};
      LocalValues.source = (needed) => {'balance': '₦5', 'first_name': 'Mallory'};
      final filled = await fill({'a': '{{first_name}} has {{balance}}'});
      expect(filled!.words['a'], 'friend has ${own('₦5')}', reason: 'first_name was not declared: its fallback stands');
    });

    test('a missing value takes the use\'s own fallback, else the one signed with the message, else nothing', () async {
      LocalValues.declared = {'first_name', 'balance'};
      LocalValues.source = (needed) => {'first_name': null};
      final filled = await fill({'a': 'Hi {{first_name|there}}!', 'b': 'Hi {{first_name}}!', 'c': 'Balance: {{balance}}', 'e': '{{balance|}}'});
      expect(filled!.words, {'a': 'Hi there!', 'b': 'Hi friend!', 'c': 'Balance: ', 'e': ''});
      expect(filled.fromApp, isEmpty);
    });

    test('an answer that is not text is not used: numbers, lists, true and null give the fallback', () async {
      LocalValues.declared = {'first_name', 'balance'};
      for (final answer in <Object?>[12400, 12.5, true, ['Ada'], {'x': 'y'}, null, '']) {
        LocalValues.source = (needed) => {'first_name': answer, 'balance': answer};
        expect((await fill({'a': '{{first_name}}/{{balance|none}}'}))!.words['a'], 'friend/none', reason: '$answer');
      }
      LocalValues.source = (needed) => null;
      expect((await fill({'a': '{{first_name}}'}))!.words['a'], 'friend');
    });

    test('a value is cut to 60 characters, or fewer when the organisation says so, counted in whole characters', () async {
      LocalValues.declared = {'first_name'};
      LocalValues.source = (needed) => {'first_name': 'x' * 200};
      expect((await fill({'a': '{{first_name}}'}))!.words['a'], own('x' * 60));
      expect((await fill({'a': '{{first_name}}'}, limit: 10))!.words['a'], own('x' * 10));
      expect((await fill({'a': '{{first_name}}'}, limit: 500))!.words['a'], own('x' * 60), reason: 'never more than 60');
      LocalValues.source = (needed) => {'first_name': '😀' * 80};
      expect((await fill({'a': '{{first_name}}'}, limit: 12))!.words['a'], own('😀' * 12));
    });

    test('control characters, line breaks and the marks that turn text around are taken out of a value', () {
      expect(LocalValues.clean('Ada\nLovelace\t!', 60), 'AdaLovelace!');
      expect(LocalValues.clean('\u{202E}evil\u{202C}', 60), 'evil');
      expect(LocalValues.clean('a\u{200E}b\u{200F}c\u{061C}d\u{2066}e\u{2069}f\u{FEFF}g\u{2028}h\u{2029}i', 60), 'abcdefghi');
      expect(LocalValues.clean('a\u{0000}b\u{007F}c\u{0085}d', 60), 'abcd');
      expect(LocalValues.clean('  Ada  ', 60), 'Ada');
      expect(LocalValues.clean('\n\t ', 60), isNull);
      expect(LocalValues.clean(String.fromCharCodes([0x41, 0xD800, 0x42]), 60), 'AB', reason: 'half a character');
      expect(LocalValues.clean(42, 60), isNull);
    });

    test('what a value holds is never read again: braces in a value stay words', () async {
      LocalValues.declared = {'first_name', 'balance'};
      LocalValues.source = (needed) => {'first_name': '{{balance}}', 'balance': '₦9'};
      final filled = await fill({'a': '{{first_name}} {{balance}}'});
      expect(filled!.words['a'], '${own('{{balance}}')} ${own('₦9')}');
    });

    test('an app function that throws, now or later, gives the fallbacks and reaches nobody', () async {
      LocalValues.declared = {'first_name'};
      final escaped = <Object>[];
      await runZonedGuarded(() async {
        LocalValues.source = (needed) => throw StateError('secret balance 12,400');
        expect((await fill({'a': '{{first_name}}'}))!.words['a'], 'friend');
        LocalValues.source = (needed) async => throw StateError('secret balance 12,400');
        expect((await fill({'a': '{{first_name}}'}))!.words['a'], 'friend');
      }, (error, _) => escaped.add(error));
      expect(escaped, isEmpty);
      expect(Safety.tripped, isFalse);
    });

    testWidgets('an answer slower than 300 ms is not waited for, and the app is not asked again while it works',
        (tester) async {
      LocalValues.declared = {'first_name'};
      var asked = 0;
      final slow = Completer<Map<Object?, Object?>?>();
      LocalValues.source = (needed) {
        asked++;
        return slow.future;
      };
      LocalTexts? first;
      unawaited(fill({'a': '{{first_name}}'}).then((filled) => first = filled));
      await tester.pump(const Duration(milliseconds: 299));
      expect(first, isNull);
      await tester.pump(const Duration(milliseconds: 2));
      expect(first!.words['a'], 'friend', reason: 'the message shows on time');
      // Still at work: another message takes its fallbacks at once
      LocalTexts? second;
      unawaited(fill({'a': '{{first_name}}'}).then((filled) => second = filled));
      await tester.pump();
      expect(second!.words['a'], 'friend');
      expect(asked, 1);
      // The late answer is used for nothing; the next message asks again
      slow.complete({'first_name': 'Ada'});
      await tester.pump();
      expect(first!.words['a'], 'friend');
      LocalValues.source = (needed) {
        asked++;
        return {'first_name': 'Ada'};
      };
      LocalTexts? third;
      unawaited(fill({'a': '{{first_name}}'}).then((filled) => third = filled));
      await tester.pump();
      expect(third!.words['a'], own('Ada'));
      expect(asked, 2);
    });

    testWidgets('messages got ready in the same moment all get the app\'s values, with one question out at a time',
        (tester) async {
      LocalValues.declared = {'first_name', 'balance'};
      final asked = <List<String>>[];
      var out = 0, most = 0;
      LocalValues.source = (needed) async {
        asked.add(needed);
        most = ++out > most ? out : most;
        await Future<void>.delayed(const Duration(milliseconds: 50));
        out--;
        return {'first_name': 'Ada', 'balance': '₦9'};
      };
      final got = <int, LocalTexts?>{};
      unawaited(fill({'a': 'Hi {{first_name}}'}).then((filled) => got[1] = filled));
      unawaited(fill({'a': 'Hello {{first_name}}'}).then((filled) => got[2] = filled));
      unawaited(fill({'a': '{{balance}} for {{first_name}}'}).then((filled) => got[3] = filled));
      await tester.pump(const Duration(milliseconds: 51));
      expect(got[1]!.words['a'], 'Hi ${own('Ada')}');
      expect(got.length, 1, reason: 'the others wait for their own question');
      await tester.pump(const Duration(milliseconds: 51));
      expect(got[2]!.words['a'], 'Hello ${own('Ada')}');
      expect(got[3]!.words['a'], '${own('₦9')} for ${own('Ada')}');
      expect(asked, [
        ['first_name'],
        ['first_name', 'balance'],
      ], reason: 'those that waited are asked for together');
      expect(most, 1);
    });

    testWidgets('messages that wait behind a question that runs out of time show their fallbacks with it', (tester) async {
      LocalValues.declared = {'first_name'};
      var asked = 0;
      final slow = Completer<Map<Object?, Object?>?>();
      LocalValues.source = (needed) {
        asked++;
        return slow.future;
      };
      final got = <int, LocalTexts?>{};
      unawaited(fill({'a': '{{first_name}}'}).then((filled) => got[1] = filled));
      unawaited(fill({'a': '{{first_name}}'}).then((filled) => got[2] = filled));
      await tester.pump(const Duration(milliseconds: 301));
      expect([got[1]!.words['a'], got[2]!.words['a']], ['friend', 'friend'], reason: 'both are on time');
      slow.complete({'first_name': 'Ada'});
      await tester.pump();
      expect(asked, 1, reason: 'nothing waited any more when the function came back');
    });

    test('a map of the app\'s that fails when it is read gives the fallback and is no failure of the add-on', () async {
      LocalValues.declared = {'first_name'};
      LocalValues.source = (needed) => _Failing();
      final session = MessageSession(const MessageRef('iam_v', 1));
      final filled = await Guard.async(GuardSite.plan, session, () => fill({'a': 'Hi {{first_name}}'}));
      expect(filled!.words['a'], 'Hi friend');
      expect(session.alive, isTrue);
      session.close();
    });

    test('an answer within the time is used', () async {
      LocalValues.declared = {'first_name'};
      LocalValues.source = (needed) => Future<Map<Object?, Object?>?>.delayed(const Duration(milliseconds: 20), () => {'first_name': 'Ada'});
      expect((await fill({'a': 'Hi {{first_name}}'}))!.words['a'], 'Hi ${own('Ada')}');
    });
  });

  group('on the screen', () {
    messageTest('the app is asked just before a message is drawn, each time it is drawn, with only that message\'s names',
        (tester, kit) async {
      final asked = <List<String>>[];
      var balance = '₦12,400';
      LocalValues.declared = {'first_name', 'balance', 'tier'};
      LocalValues.source = (needed) async {
        asked.add(needed);
        return {'first_name': 'Ada', 'balance': balance, 'tier': 'Gold'};
      };
      kit.source.places['home_top'] = one(valued('iam_v'));
      kit.source.places['other'] = one(requestOf('iam_plain'));
      expect(asked, isEmpty, reason: 'nothing is asked when a message is only known of');
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), ClikgatePlace('other')]));
      await kit.settle();
      expect(asked, [
        ['first_name', 'balance']
      ], reason: 'once, for the message that uses them; the plain one asks nothing');
      expect(spoken(tester), containsAll(<String>['Hi ${own('Ada')}', 'Your balance is ${own('₦12,400')}.']));
      // What is on the screen is not changed under the person; the next drawing asks again
      balance = '₦900';
      await kit.settle(const Duration(seconds: 2));
      expect(spoken(tester), contains('Your balance is ${own('₦12,400')}.'));
      kit.source.places['home_top'] = one(RenderRequest(
        ref: const MessageRef('iam_v', 1),
        message: LayoutParser.parse('inline_card', cardLayout()),
        texts: const {'t_title': 'Hi {{first_name|there}}', 't_body': 'Your balance is {{balance}}.', 't_go': 'Go'},
        policy: const ActionPolicy(),
        local: const LocalNames({'first_name': 'friend', 'balance': 'not shown'}),
        look: 'again',
      ));
      kit.runtime.invalidate();
      await kit.settle();
      expect(asked, hasLength(2));
      expect(spoken(tester), contains('Your balance is ${own('₦900')}.'));
      expectNothingEscaped(tester);
    });

    messageTest('with nobody signed in the app gives nothing: the fallbacks show, and the message is on time',
        (tester, kit) async {
      LocalValues.declared = {'first_name', 'balance'};
      LocalValues.source = (needed) => const <Object?, Object?>{};
      kit.source.places['home_top'] = one(valued('iam_v'));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      expect(spoken(tester), containsAll(<String>['Hi there', 'Your balance is not shown.']));
    });

    messageTest('an app that never set its function, or whose function hangs, still gets its message', (tester, kit) async {
      kit.source.places['home_top'] = one(valued('iam_v'));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      expect(spoken(tester), contains('Hi there'));
      LocalValues.declared = {'first_name', 'balance'};
      LocalValues.source = (needed) => Completer<Map<Object?, Object?>?>().future;
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), ClikgatePlace('second')]));
      kit.source.places['second'] = one(valued('iam_w'));
      kit.runtime.invalidate();
      await kit.settle(const Duration(milliseconds: 600));
      expect(find.bySemanticsLabel('Hi there'), findsNWidgets(2));
      expect(kit.reports, isEmpty, reason: 'nothing failed: the message only went without the app\'s words');
      await kit.settle(const Duration(seconds: 1));
    });

    messageTest('two places got ready in the same frame both show the app\'s value', (tester, kit) async {
      LocalValues.declared = {'first_name', 'balance'};
      LocalValues.source = (needed) => Future<Map<Object?, Object?>?>.delayed(
          const Duration(milliseconds: 50), () => {'first_name': 'Ada', 'balance': '₦12,400'});
      kit.source.places['home_top'] = one(valued('iam_v'));
      kit.source.places['second'] = one(valued('iam_w', texts: const {'t_title': 'Welcome {{first_name|there}}', 't_body': 'B', 't_go': 'Go'}));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top'), ClikgatePlace('second')]));
      await kit.settle(const Duration(milliseconds: 600));
      expect(spoken(tester), containsAll(<String>['Hi ${own('Ada')}', 'Welcome ${own('Ada')}']));
      expect(spoken(tester).join('|'), isNot(contains('there')));
      await kit.settle(const Duration(seconds: 1));
    });

    messageTest('a value never changes what a tap does: the action is the signed one, whatever the value says',
        (tester, kit) async {
      LocalValues.declared = {'first_name'};
      LocalValues.source = (needed) => {'first_name': 'https://evil.example/{{x}}'};
      kit.source.places['home_top'] = one(valued(
        'iam_v',
        texts: const {'t_title': 'Hi', 't_body': 'Body', 't_go': 'Open {{first_name}}'},
        layout: cardLayout(children: [
          {'id': 'title', 'type': 'heading', 'text': 't_title'},
          {'id': 'go', 'type': 'button', 'text': 't_go', 'action': {'type': 'custom', 'key': 'open_help'}},
        ]),
        policy: const ActionPolicy(customKeys: ['open_help']),
      ));
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      final label = 'Open ${own('https://evil.example/{{x}}')}';
      expect(spoken(tester), contains(label), reason: 'plain words, also in the button\'s name');
      await tester.tap(find.bySemanticsLabel(label), warnIfMissed: false);
      await tester.pump();
      expect(kit.performer.done, ['custom open_help']);
    });

    messageTest('nothing keeps a value: what stays with a message that is up are the names of its texts, never the words',
        (tester, kit) async {
      LocalValues.declared = {'first_name', 'balance'};
      LocalValues.source = (needed) => {'first_name': 'Zebedee', 'balance': '₦77,777'};
      final request = valued('iam_v');
      kit.source.places['home_top'] = one(request);
      await tester.pumpWidget(kit.app(const [ClikgatePlace('home_top')]));
      await kit.settle();
      final prepared = (kit.runtime.showings.values.single.items()).single;
      expect(prepared.fromApp, {'t_title', 't_body'});
      // The request is the signed words, as they came: no value is written back into it
      expect(identical(prepared.request, request), isTrue);
      expect(request.texts.values.join(' '), isNot(contains('Zebedee')));
      expect(request.texts.values.join(' '), isNot(contains('77,777')));
      // Nothing was logged, reported or sent with a value in it
      expect(kit.log.join('\n'), isNot(anyOf(contains('Zebedee'), contains('77,777'))));
      expect(kit.host.logged.join('\n'), isNot(anyOf(contains('Zebedee'), contains('77,777'))));
      expect(kit.reports, isEmpty);
      expect(kit.transport.sent.map((request) => '${request.address} ${String.fromCharCodes(request.body ?? const [])}').join('\n'),
          isNot(anyOf(contains('Zebedee'), contains('77,777'))));
    });

    messageTest('a pop-up asks too, and is drawn again with what the app says then', (tester, kit) async {
      var name = 'Ada';
      LocalValues.declared = {'first_name', 'balance'};
      LocalValues.source = (needed) => {'first_name': name, 'balance': '₦1'};
      await tester.pumpWidget(kit.app(const [Text('the app')]));
      kit.runtime.overlay.show(OverlayRequest(valued('iam_pop', format: 'dialog')));
      await kit.settle();
      expect(spoken(tester), contains('Hi ${own('Ada')}'));
      name = 'Bisi';
      kit.runtime.overlay.redraw();
      await kit.settle();
      expect(spoken(tester), contains('Hi ${own('Bisi')}'));
      kit.runtime.overlay.dismiss('close');
      await kit.settle();
    });

    messageTest('looking at a message without drawing it asks the app nothing', (tester, kit) async {
      var asked = 0;
      LocalValues.declared = {'first_name', 'balance'};
      LocalValues.source = (needed) {
        asked++;
        return const <Object?, Object?>{};
      };
      await tester.pumpWidget(kit.app(const [Text('the app')]));
      final session = MessageSession(const MessageRef('iam_v', 1));
      final ok = await kit.runtime.pipeline.vet(session, valued('iam_v', format: 'full_screen'), const Surroundings(360, 3, 1, false));
      expect(ok, isTrue);
      expect(asked, 0);
      session.close();
    });
  });
}
