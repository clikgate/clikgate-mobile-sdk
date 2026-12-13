import 'dart:convert';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/runtime/values.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hub_kit.dart';

const List<Widget> _page = [ClikgatePlace('home_top'), Text('the app')];

/// A value only the app has, and nobody else may ever see: no request to Clikgate may hold it.
const String _secret = 'Zanzibarina';

/// A card of layout version 2 whose heading greets the person by the app's value, with the app's variables it
/// lists signed with it.
Map<String, Object?> greeting(int n, {String title = 'Hi {{first_name|there}}', Map<String, Object?>? variables}) => messageDoc(
      n,
      layout: cardLayout(extra: {'schema_version': 2}),
      translations: {
        'en': {...cardTexts, 't_title': title},
      },
      more: {
        'variables': variables ??
            {
              'first_name': {'source': 'app', 'fallback': 'friend'},
              'balance': {'source': 'app', 'fallback': ''},
            },
      },
    );

/// Every word of every request the phone sent: addresses, headers and bodies.
String everythingSent(HubKit kit) => [
      for (final sent in kit.server.transport.sent) ...[
        sent.address.toString(),
        for (final header in sent.headers.entries) '${header.key}: ${header.value}',
        if (sent.body != null) utf8.decode(sent.body!, allowMalformed: true),
        if (sent.body != null) latin1.decode(sent.body!),
      ],
    ].join('\n');

/// The heading of the card on the screen.
String? heading(WidgetTester tester) {
  for (final label in spoken(tester)) {
    if (label.startsWith('Hi ')) return label;
  }
  return null;
}

void main() {
  tearDown(LocalValues.reset);

  group('the names', () {
    testWidgets('go to Clikgate with their descriptions and the app\'s version, once until they change, and with the '
        'report', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      await kit.launch();
      ClikgateMessages.setLocalVariables([
        ClikgateLocalVariable('first_name', description: '  Customer first name '),
        ClikgateLocalVariable('balance'),
        ClikgateLocalVariable('first_name', description: 'twice'),
        ClikgateLocalVariable('2fa code'),
        ClikgateLocalVariable('${'a' * 40}x'),
      ]);
      await tester.pumpWidget(kit.app(_page));
      await kit.settle(const Duration(seconds: 7));
      final sent = kit.server.calls('variables');
      expect(sent, hasLength(1));
      expect(sent.single.address.path, '/v1/sdk/inapp/variables');
      expect(Server.bodyOf(sent.single), {
        'variables': [
          {'name': 'first_name', 'description': 'Customer first name'},
          {'name': 'balance'},
        ],
      });
      // And in what the app reports about itself
      final report = Server.bodyOf(kit.server.calls('report').last);
      expect(report['variables'], [
        {'name': 'first_name', 'description': 'Customer first name'},
        {'name': 'balance'},
      ]);
      expect(kit.log, contains('Local variables: names reported, values never sent'));
      await kit.end();

      // The next launch, the same names: not sent again
      await kit.launch();
      ClikgateMessages.setLocalVariables([
        const ClikgateLocalVariable('first_name', description: 'Customer first name'),
        const ClikgateLocalVariable('balance'),
      ]);
      await tester.pumpWidget(kit.app(_page));
      await kit.settle(const Duration(seconds: 7));
      expect(kit.server.calls('variables'), hasLength(1));
      // A name more: sent
      ClikgateMessages.setLocalVariables([
        const ClikgateLocalVariable('first_name', description: 'Customer first name'),
        const ClikgateLocalVariable('balance'),
        const ClikgateLocalVariable('tier', description: 'Bronze, Silver or Gold'),
      ]);
      await kit.settle(const Duration(seconds: 7));
      expect(kit.server.calls('variables'), hasLength(2));
      expect((Server.bodyOf(kit.server.calls('variables').last)['variables']! as List<Object?>).length, 3);
      await kit.end();
    });

    testWidgets('the short names of the documentation are the same calls', (tester) async {
      final kit = HubKit.make(tester);
      await kit.launch();
      Engage.setLocalVariables([LocalVariable('first_name', description: 'Customer first name')]);
      Engage.onMessageValues((needed) async => {'first_name': 'Ada'});
      expect(LocalValues.declared, {'first_name'});
      expect(LocalValues.source, isNotNull);
      Engage.onMessageValues(null);
      expect(LocalValues.source, isNull);
      await kit.end();
    });
  });

  group('the values', () {
    testWidgets('fill the words just before drawing, for that message\'s names only, and never leave the phone',
        (tester) async {
      final asked = <List<String>>[];
      final kit = HubKit.make(tester);
      kit.server.publish(greeting(1));
      await kit.launch();
      ClikgateMessages.setLocalVariables([
        const ClikgateLocalVariable('first_name'),
        const ClikgateLocalVariable('balance'),
      ]);
      ClikgateMessages.onMessageValues((needed) async {
        asked.add(needed);
        return {'first_name': _secret, 'balance': '₦12,400', 'pin': '9999'};
      });
      await tester.pumpWidget(kit.app(_page));
      await kit.settle(const Duration(seconds: 3));
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(heading(tester), 'Hi \u{2068}$_secret\u{2069}');
      expect(asked, [
        ['first_name'],
      ], reason: 'only the names the message\'s words use');
      // Views, the report, the names: everything that goes out, and none of it holds a value
      await kit.settle(const Duration(seconds: 8));
      expect(kit.server.events, isNotEmpty);
      expect(kit.server.calls('variables'), hasLength(1));
      expect(everythingSent(kit), isNot(contains(_secret)));
      expect(everythingSent(kit), isNot(contains('12,400')));
      expect(kit.log.join('\n'), isNot(contains(_secret)));
      await kit.end();
    });

    testWidgets('a name the app didn\'t list, a value that isn\'t text, or no function at all: the fallback',
        (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(greeting(1));
      kit.server.publish(greeting(2, title: 'Hi {{first_name}}'), delivery: {'priority': 'low'});
      await kit.launch();
      await tester.pumpWidget(kit.app(_page));
      await kit.settle(const Duration(seconds: 2));
      // No function: the use's own fallback
      expect(heading(tester), 'Hi there');
      // Listed, but answered with a number
      ClikgateMessages.setLocalVariables([const ClikgateLocalVariable('first_name')]);
      ClikgateMessages.onMessageValues((needed) => {'first_name': 42});
      await kit.settle();
      expect(heading(tester), 'Hi there');
      // Not listed: never asked, whatever the function would say
      var asked = 0;
      ClikgateMessages.setLocalVariables([const ClikgateLocalVariable('balance')]);
      ClikgateMessages.onMessageValues((needed) {
        asked++;
        return {'first_name': _secret};
      });
      await kit.settle();
      expect(heading(tester), 'Hi there');
      expect(asked, 0);
      await kit.end();
    });

    testWidgets('the message\'s signed fallback stands in where a use has none', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(greeting(1, title: 'Hi {{first_name}}'));
      await kit.launch();
      await tester.pumpWidget(kit.app(_page));
      await kit.settle(const Duration(seconds: 2));
      expect(heading(tester), 'Hi friend');
      await kit.end();
    });

    testWidgets('a message without the app\'s variables never asks', (tester) async {
      var asked = 0;
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      await kit.launch();
      ClikgateMessages.setLocalVariables([const ClikgateLocalVariable('first_name')]);
      ClikgateMessages.onMessageValues((needed) {
        asked++;
        return {'first_name': _secret};
      });
      await tester.pumpWidget(kit.app(_page));
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(asked, 0);
      await kit.end();
    });

    testWidgets('a function that throws: the fallback, on time, nothing of it logged, and the app carries on',
        (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(greeting(1));
      await kit.launch();
      ClikgateMessages.setLocalVariables([const ClikgateLocalVariable('first_name')]);
      ClikgateMessages.onMessageValues((needed) => throw StateError(_secret));
      await tester.pumpWidget(kit.app(_page));
      await kit.settle(const Duration(seconds: 2));
      expect(heading(tester), 'Hi there');
      expectNothingEscaped(tester);
      expect(kit.log.join('\n'), isNot(contains(_secret)));
      await kit.end();
    });
  });

  group('Clikgate\'s own values in double braces', () {
    Map<String, Object?> offer(int n, String title, {Map<String, Object?> more = const {}}) => messageDoc(
          n,
          layout: cardLayout(extra: {'schema_version': 2}),
          translations: {
            'en': {...cardTexts, 't_title': title},
          },
          more: more,
        );

    Future<String?> titleOf(WidgetTester tester, Map<String, Object?> doc, {Map<String, Object?> values = const {}}) async {
      final kit = HubKit.make(tester);
      kit.server.manifest['values'] = values;
      kit.server.publish(doc);
      await kit.launch();
      await tester.pumpWidget(kit.app(_page));
      await kit.settle(const Duration(seconds: 2));
      String? title;
      for (final label in spoken(tester)) {
        if (label.startsWith('Join')) title = label;
      }
      await kit.end();
      return title;
    }

    testWidgets('are the value, else the use\'s fallback, else the one the message lists, else its signed fallback',
        (tester) async {
      expect(await titleOf(tester, offer(1, 'Join {{campaign_name}}'), values: {'campaign_name': 'Harvest'}),
          'Join \u{2068}Harvest\u{2069}');
      expect(await titleOf(tester, offer(1, 'Join {{campaign_name|our offer}}')), 'Join our offer');
      expect(
          await titleOf(tester, offer(1, 'Join {{campaign_name}}', more: {
            'variables': {
              'campaign_name': {'source': 'clikgate', 'fallback': 'the offer'},
            },
          })),
          'Join the offer');
      expect(
          await titleOf(tester, offer(1, 'Join {{campaign_name}}', more: {
            'placeholder_fallbacks': {
              'campaign_name': {'en': 'us'},
            },
          })),
          'Join us');
    });

    testWidgets('with none of them the message isn\'t shown', (tester) async {
      expect(await titleOf(tester, offer(1, 'Join {{campaign_name}}')), isNull);
    });
  });
}
