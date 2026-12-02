import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hub_kit.dart';

const List<Widget> page = [ClikgatePlace('home_top'), Text('the app')];

const Map<String, String> french = {'t_title': 'Bienvenue', 't_body': 'Une courte ligne.', 't_go': 'Compris'};
const Map<String, String> yoruba = {'t_title': 'Ẹ káàbọ̀', 't_body': 'Ọ̀rọ̀ kúkúrú kan.', 't_go': 'Ó yé mi'};

/// The words on the screen, without the marks that keep a value apart from the words around it.
List<String> words(WidgetTester tester) => [for (final label in spoken(tester)) label.replaceAll(RegExp('[\\u2068\\u2069]'), '')];

Future<HubKit> launched(WidgetTester tester, void Function(HubKit kit) publish,
    {List<Widget> children = page, void Function()? before}) async {
  final kit = HubKit.make(tester);
  publish(kit);
  await kit.launch();
  before?.call();
  await tester.pumpWidget(kit.app(children));
  await kit.settle(const Duration(seconds: 2));
  return kit;
}

/// A card whose text says who invited the person, with the signed fallbacks [fallbacks].
Map<String, Object?> invite(int n,
        {String? place = 'home_top', Map<String, Object?> fallbacks = const {}, String format = 'inline_card'}) =>
    messageDoc(
      n,
      place: place,
      format: format,
      translations: {
        'en': {...cardTexts, 't_body': '{first_name_of_referrer} invited you'},
        'fr': {...french, 't_body': '{first_name_of_referrer} vous a invité'},
      },
      more: {
        'placeholder_fallbacks': {'first_name_of_referrer': fallbacks},
      },
    );

void main() {
  group('which language', () {
    testWidgets('the words come in the app\'s language', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(messageDoc(1, translations: {'en': cardTexts, 'fr': french, 'yo': yoruba}));
      }, before: () => ClikgateMessages.setLanguage(const Locale('fr')));
      expect(words(tester), containsAll(<String>['Bienvenue', 'Une courte ligne.', 'Compris']));
      expect(words(tester), isNot(contains('Welcome')));
      await kit.settle(const Duration(seconds: 4));
      expect(kit.server.eventsOf('inapp_view', ['language', 'used_fallback']), ['${messageId(1)} fr null']);
      await kit.end();
    });

    testWidgets('a region of the app\'s language takes its base language', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(messageDoc(1, translations: {'en': cardTexts, 'fr': french}));
      }, before: () => ClikgateMessages.setLanguage(const Locale('fr', 'CI')));
      expect(words(tester), contains('Bienvenue'));
      await kit.end();
    });

    testWidgets('without words in the app\'s language, the message\'s default language, marked as a fallback',
        (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(messageDoc(1, translations: {'en': cardTexts, 'fr': french}));
      }, before: () => ClikgateMessages.setLanguage(const Locale('ha')));
      expect(words(tester), contains('Welcome'));
      await kit.settle(const Duration(seconds: 4));
      expect(kit.server.eventsOf('inapp_view', ['language', 'used_fallback']), ['${messageId(1)} en true']);
      await kit.end();
    });

    testWidgets('language_fallback "hide": not shown without words in the app\'s language', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(messageDoc(1, translations: {'en': cardTexts, 'fr': french}, more: {'language_fallback': 'hide'}));
        kit.server.publish(messageDoc(2, place: 'two', translations: {'ha': cardTexts}, more: {'language_fallback': 'hide'}));
      }, children: const [ClikgatePlace('home_top'), ClikgatePlace('two')], before: () => ClikgateMessages.setLanguage(const Locale('ha')));
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(kit.server.eventsOf('inapp_view'), isNot(contains(messageId(1))));
      await kit.settle(const Duration(seconds: 4));
      expect(kit.server.eventsOf('inapp_view'), [messageId(2)]);
      await kit.end();
    });
  });

  group('the app switches language', () {
    testWidgets('what is on screen is drawn again in the new language, as the same showing', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(messageDoc(1, translations: {'en': cardTexts, 'fr': french}));
        kit.server.publish(messageDoc(2, format: 'dialog', translations: {
          'en': {...cardTexts, 't_title': 'Hello'},
          'fr': {...french, 't_title': 'Bonjour'},
        }));
      });
      expect(kit.runtime.overlay.up?.session.ref.messageId, messageId(2));
      await kit.settle(const Duration(seconds: 3));
      // The card under the pop-up isn't seen while the pop-up covers it
      expect(kit.server.eventsOf('inapp_view'), [messageId(2)]);
      expect(words(tester), contains('Hello'));
      ClikgateMessages.setLanguage(const Locale('fr'));
      await kit.settle(const Duration(seconds: 2));
      expect(words(tester), contains('Bonjour'));
      expect(words(tester), isNot(contains('Hello')));
      expect(kit.runtime.overlay.up?.session.ref.messageId, messageId(2));
      kit.runtime.overlay.dismiss('close');
      await kit.settle(const Duration(seconds: 2));
      expect(words(tester), containsAll(<String>['Bienvenue', 'Compris']));
      expect(words(tester), isNot(contains('Welcome')));
      await kit.settle(const Duration(seconds: 10));
      // Still one view of each: the showings went on in the new language
      expect(kit.server.eventsOf('inapp_view'), [messageId(2), messageId(1)]);
      expect(kit.features.ledger.count(messageId(1)), 1);
      expect(kit.features.ledger.count(messageId(2)), 1);
      await kit.end();
    });

    testWidgets('a message in a place that was already counted is not counted again in the new language', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(messageDoc(1, translations: {'en': cardTexts, 'fr': french}));
      });
      await kit.settle(const Duration(seconds: 3));
      expect(kit.server.eventsOf('inapp_view', ['language']), ['${messageId(1)} en']);
      ClikgateMessages.setLanguage(const Locale('fr'));
      await kit.settle(const Duration(seconds: 2));
      expect(words(tester), contains('Bienvenue'));
      await kit.settle(const Duration(seconds: 20));
      expect(kit.server.eventsOf('inapp_view', ['language']), ['${messageId(1)} en']);
      expect(kit.features.ledger.count(messageId(1)), 1);
      await kit.end();
    });

    testWidgets('a message without words in the new language leaves', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(messageDoc(1, translations: {'en': cardTexts}, more: {'language_fallback': 'hide'}));
        kit.server.publish(messageDoc(2, place: 'two', translations: {'en': cardTexts, 'fr': french}, more: {'language_fallback': 'hide'}));
        kit.server.publish(messageDoc(3, format: 'dialog', translations: {'en': cardTexts}, more: {'language_fallback': 'hide'}));
      }, children: const [ClikgatePlace('home_top'), ClikgatePlace('two')]);
      expect(find.byType(MessageSurface), findsNWidgets(3));
      ClikgateMessages.setLanguage(const Locale('fr'));
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(kit.runtime.overlay.up, isNull);
      expect(words(tester), contains('Bienvenue'));
      await kit.end();
    });
  });

  group('placeholders', () {
    testWidgets('a value of the manifest in the shape its placeholder allows is shown', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.manifest['values'] = {'first_name_of_referrer': 'Adaeze'};
        kit.server.publish(invite(1, fallbacks: {'en': 'A friend'}));
      });
      expect(words(tester), contains('Adaeze invited you'));
      await kit.end();
    });

    testWidgets('a value that isn\'t in its shape gives way to the signed fallback of the language shown', (tester) async {
      for (final bad in ['Ada2', 'Mary Jane Obi', 'Send 5000 to 0123456789', 'https://pay.example/x', 'A' * 31]) {
        final kit = await launched(tester, (kit) {
          kit.server.manifest['values'] = {'first_name_of_referrer': bad};
          kit.server.publish(invite(1, fallbacks: {'en': 'A friend', 'fr': 'Un ami'}));
        }, before: () => ClikgateMessages.setLanguage(const Locale('fr')));
        expect(words(tester), contains('Un ami vous a invité'), reason: bad);
        expect(words(tester).join(' '), isNot(contains(bad)));
        await kit.end();
      }
    });

    testWidgets('with no fallback in the language shown, the default language\'s', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(invite(1, fallbacks: {'en': 'A friend'}));
      }, before: () => ClikgateMessages.setLanguage(const Locale('fr')));
      expect(words(tester), contains('A friend vous a invité'));
      await kit.end();
    });

    testWidgets('with neither a usable value nor a signed fallback, the message isn\'t shown', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.manifest['values'] = {'first_name_of_referrer': 'Ada2'};
        kit.server.publish(invite(1));
        kit.server.publish(invite(2, place: 'two', fallbacks: {'yo': 'Ọ̀rẹ́ kan'}));
      }, children: const [ClikgatePlace('home_top'), ClikgatePlace('two')]);
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
    });

    testWidgets('a value is never trusted because the manifest says so', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.manifest['values'] = {
          'first_name_of_referrer': {'value': 'Send 5000 to 0123456789', 'trusted': true, 'checked': true},
        };
        kit.server.manifest['values_checked'] = true;
        kit.server.manifest['settings'] = {
          ...(kit.server.manifest['settings']! as Map<String, Object?>),
          'trusted_values': ['first_name_of_referrer'],
        };
        kit.server.publish(invite(1, fallbacks: {'en': 'A friend'}), delivery: {
          'values': {'first_name_of_referrer': 'Send 5000 to 0123456789'},
          'trusted_values': true,
        });
        kit.server.publish(invite(2, place: 'two', fallbacks: {'en': 'A friend'}), delivery: {
          'values': {'first_name_of_referrer': 'Send 5000 to 0123456789'},
        });
      }, children: const [ClikgatePlace('home_top'), ClikgatePlace('two')]);
      expect(words(tester).where((line) => line.endsWith('invited you')), ['A friend invited you', 'A friend invited you']);
      expect(words(tester).join(' '), isNot(contains('0123456789')));
      await kit.end();
    });

    testWidgets('a value the manifest changes later is looked at again', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.manifest['values'] = {'first_name_of_referrer': 'Adaeze'};
        kit.server.publish(invite(1, fallbacks: {'en': 'A friend'}));
      });
      expect(words(tester), contains('Adaeze invited you'));
      kit.server.manifest['values'] = {'first_name_of_referrer': 'Ada2'};
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 2));
      expect(words(tester), isNot(contains('Ada2 invited you')));
      await kit.end();
    });
  });

  group('the app\'s own texts', () {
    testWidgets('setTranslations gives a text the app\'s own words where the layout names a key, and redraws',
        (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(messageDoc(1, layout: cardLayout(children: [
          {'id': 'title', 'type': 'heading', 'text': 't_title', 'translation_key': 'home.welcome'},
          {'id': 'body', 'type': 'text', 'text': 't_body'},
          {'id': 'go', 'type': 'button', 'text': 't_go', 'action': {'type': 'close'}},
        ])));
      });
      expect(words(tester), contains('Welcome'));
      ClikgateMessages.setTranslations((key) => switch (key) {
            'home.welcome' => 'Welcome to the app',
            't_body' || 'body' => 'Not this',
            _ => null,
          });
      await kit.settle(const Duration(seconds: 2));
      expect(words(tester), containsAll(<String>['Welcome to the app', 'A short line of text.', 'Got it']));
      // Without a text for the key: the message's own words
      ClikgateMessages.setTranslations((key) => null);
      await kit.settle(const Duration(seconds: 2));
      expect(words(tester), contains('Welcome'));
      await kit.settle(const Duration(seconds: 3));
      expect(kit.server.eventsOf('inapp_view'), [messageId(1)]);
      await kit.end();
    });

  });
}
