import 'dart:async';
import 'dart:ui' show Locale;

import 'package:clikgate_engage/src/features/contracts.dart';
import 'package:clikgate_engage/src/features/texts.dart';
import 'package:clikgate_engage/src/layout/text.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/safety/log.dart';
import 'package:clikgate_engage/src/trust/placeholders.dart';
import 'package:flutter_test/flutter_test.dart';

import 'texts_support.dart';

const String first = 'first_name_of_referrer';
const String campaign = 'campaign_name';
const String amount = 'reward_amount';
const String progress = 'goal_progress';

/// The words [texts] picks for [entry], with [values] from the manifest.
TextChoice? pickFor(TextsFeature texts, Entry entry,
        {Map<Object?, Object?> values = const {}, Set<String> goals = const {}, String? orgDefault}) =>
    texts.choose(entry, catalogOf(defaultLanguage: orgDefault), values, goals);

/// A message whose body is [body] in English (and in whatever else [more] says).
Entry saying(String body,
        {Map<String, Object?>? fallbacks, String? defaultLanguage = 'en', Map<String, Object?>? content, Map<String, String>? more}) =>
    entryOf(
      content: content,
      translations: {
        'en': {'t_title': 'Hello', 't_body': body},
        if (more != null)
          for (final entry in more.entries) entry.key: {'t_title': 'Hello', 't_body': entry.value},
      },
      fallbacks: fallbacks,
      defaultLanguage: defaultLanguage,
    );

void main() {
  tearDown(() {
    MsgLog.sink = null;
    Faults.hook = null;
    Safety.reset();
  });

  group('which version of a message a person sees', () {
    // The app's language, the message's languages, its own fallback, the organisation's default: what is shown
    // and whether it is a fallback; null: nothing
    const cases = <(String, List<String>, String?, String?, (String, bool)?)>[
      ('en-NG', ['en', 'en-NG', 'fr'], 'en', null, ('en-NG', false)),
      ('en-ng', ['en', 'en-NG'], 'en', null, ('en-NG', false)),
      ('en_NG', ['en-NG'], null, null, ('en-NG', false)),
      ('en-NG', ['en', 'fr'], 'fr', null, ('en', false)),
      ('en-NG', ['en-US', 'en-GB', 'fr'], 'fr', null, ('en-GB', false)),
      ('fr-CA', ['fr-FR', 'en'], 'en', null, ('fr-FR', false)),
      ('de', ['fr', 'en'], 'fr', 'en', ('fr', true)),
      ('de', ['ha', 'en'], 'yo', 'ha', ('ha', true)),
      ('de', ['ha', 'en'], null, 'en', ('en', true)),
      ('de', ['en'], 'en-NG', null, ('en', true)),
      ('de', ['fr'], 'en', 'en', null),
      ('de', ['fr'], null, null, null),
      ('yo', ['yo', 'en'], 'en', null, ('yo', false)),
      ('ig-NG', ['ig', 'en'], 'en', null, ('ig', false)),
    ];
    for (final (app, have, own, org, wanted) in cases) {
      test('an app in $app, a message in $have (its fallback $own, the organisation\'s $org): $wanted', () {
        expect(TextsFeature.pick(app, have, messageDefault: own, orgDefault: org), wanted);
        final choice = pickFor(textsIn(app), entryOf(translations: wordsIn(have), defaultLanguage: own), orgDefault: org);
        expect(choice == null ? null : (choice.language, choice.usedFallback), wanted);
        if (choice != null) expect(choice.texts['t_body'], 'Body ${choice.language}');
      });
    }

    test('"don\'t show to people whose language isn\'t translated" leaves the message out', () {
      final entry = entryOf(translations: wordsIn(['en', 'fr']), languageFallback: 'hide');
      expect(pickFor(textsIn('de'), entry, orgDefault: 'en'), isNull);
      // A language it is written in, exactly or by its base, is still shown
      expect(pickFor(textsIn('fr'), entry)?.language, 'fr');
      expect(pickFor(textsIn('en-NG'), entry)?.language, 'en');
      // "Show the default language" is the default
      expect(pickFor(textsIn('de'), entryOf(translations: wordsIn(['en', 'fr']), languageFallback: 'show_default'))?.language,
          'en');
    });

    test('Nigerian Pidgin never falls back to English by itself', () {
      expect(pickFor(textsIn('pcm'), entryOf(translations: wordsIn(['en']))), isNull);
      expect(pickFor(textsIn('pcm-NG'), entryOf(translations: wordsIn(['en', 'en-NG']), defaultLanguage: 'en-NG')),
          isNull);
      expect(pickFor(textsIn('pcm'), entryOf(translations: wordsIn(['en'])), orgDefault: 'en'), isNull);
      // Unless the message says so
      final chosen = pickFor(textsIn('pcm'), entryOf(translations: wordsIn(['en']), pidginToEnglish: true));
      expect((chosen?.language, chosen?.usedFallback), ('en', true));
      // Its own words, and a fallback in another language, are shown as for anyone
      expect(pickFor(textsIn('pcm'), entryOf(translations: wordsIn(['pcm', 'en'])))?.language, 'pcm');
      expect(pickFor(textsIn('pcm'), entryOf(translations: wordsIn(['en', 'yo'])), orgDefault: 'yo')?.language, 'yo');
      // And English speakers still get English
      expect(pickFor(textsIn('en'), entryOf(translations: wordsIn(['en'])))?.language, 'en');
    });

    test('a language entry that isn\'t a list of words is not a version', () {
      final entry = entryOf(translations: {
        'fr': 'not words',
        ...wordsIn(['en']),
      });
      expect(pickFor(textsIn('fr'), entry)?.language, 'en');
    });

    test('Clikgate follows the app\'s language, not the phone\'s', () {
      final entry = entryOf(translations: wordsIn(['en', 'yo']));
      expect(pickFor(textsIn('en', phone: ['yo-NG']), entry)?.language, 'en');
      expect(pickFor(textsIn('yo', phone: ['en-GB']), entry)?.language, 'yo');
    });

    test('an app that says only its languages is in the first of the phone\'s that it has', () {
      expect(textsIn(null, languages: ['en', 'yo'], phone: ['yo-NG', 'en-NG']).language, 'yo');
      expect(textsIn(null, languages: ['en', 'yo'], phone: ['fr-FR', 'en-US']).language, 'en');
      expect(textsIn(null, languages: ['ha', 'en'], phone: ['fr-FR']).language, 'ha');
      expect(textsIn(null, phone: ['fr-CA']).language, 'fr-CA');
      expect(textsIn(null, phone: []).language, 'en');
      expect(textsIn(null, phone: ['de-DE']).phoneLanguage, 'de-DE');
    });

    test('codes are kept as BCP-47 codes', () {
      expect(TextsFeature.normalize('en_ng'), 'en-NG');
      expect(TextsFeature.normalize('zh-hant-tw'), 'zh-Hant-TW');
      expect(TextsFeature.normalize('PCM'), 'pcm');
      expect(TextsFeature.normalize('es-419'), 'es-419');
      for (final bad in ['', 'e', 'english', 'en--NG', 'en NG', '12', 'und', null]) {
        expect(TextsFeature.normalize(bad), isNull, reason: '$bad');
      }
      final texts = textsIn('yo-NG', languages: ['en-NG', 'yo', 'pcm', 'en_NG']);
      expect(texts.languages, ['en-NG', 'yo', 'pcm']);
      expect(texts.report(), {
        'languages': ['en-NG', 'yo', 'pcm'],
        'language': 'yo-NG',
      });
    });
  });

  group('a switch of language', () {
    test('tells the listener only when the language really changes', () {
      final texts = textsIn('en', languages: ['en', 'yo']);
      var told = 0;
      texts.onChanged = () => told++;
      texts.setLanguage(const Locale('en'));
      expect(told, 0);
      texts.setLanguage(const Locale('yo'));
      expect((told, texts.language), (1, 'yo'));
      texts.setLanguage(const Locale('YO'));
      expect(told, 1);
      texts.setLanguage(const Locale.fromSubtags(languageCode: 'yo', countryCode: 'NG'));
      expect((told, texts.language), (2, 'yo-NG'));
      texts.configure(languages: [const Locale('en'), const Locale('yo')]);
      expect(told, 2);
      texts.configure(languages: [const Locale('en'), const Locale('yo'), const Locale('ha')]);
      expect(told, 3);
    });

    test('a message on the screen is chosen again in the new language, or not shown', () {
      final texts = textsIn('en', languages: ['en', 'yo', 'fr']);
      final entry = entryOf(translations: wordsIn(['en', 'yo']), languageFallback: 'hide');
      expect(pickFor(texts, entry)?.texts['t_title'], 'Hi en');
      texts.setLanguage(const Locale('yo'));
      expect(pickFor(texts, entry)?.texts['t_title'], 'Hi yo');
      texts.setLanguage(const Locale('fr'));
      expect(pickFor(texts, entry), isNull);
    });

    test('the phone\'s language is followed only while the app said none', () {
      var phone = ['en-US'];
      final texts = TextsFeature(phoneLocales: () => [for (final code in phone) locale(code)]);
      var told = 0;
      texts.onChanged = () => told++;
      phone = ['fr-FR'];
      expect(texts.localesChanged(), isTrue);
      expect((told, texts.language, texts.phoneLanguage), (1, 'fr-FR', 'fr-FR'));
      texts.setLanguage(const Locale('yo'));
      phone = ['ha-NG'];
      expect(texts.localesChanged(), isTrue);
      expect((told, texts.language, texts.phoneLanguage), (2, 'yo', 'ha-NG'));
      expect(texts.localesChanged(), isFalse);
    });

    test('a listener or a platform that throws never reaches the caller', () {
      final texts = TextsFeature(phoneLocales: () => throw StateError('no locales'));
      texts.onChanged = () => throw StateError('listener');
      expect(() => texts.setLanguage(const Locale('yo')), returnsNormally);
      expect(texts.language, 'yo');
      expect(texts.localesChanged(), isFalse);
    });
  });

  group('placeholders', () {
    final fallbacks = {
      first: {'en': 'a friend', 'yo': 'ọ̀rẹ́ kan'},
      campaign: {'en': 'our offer'},
      amount: {'fr': '5 €'},
    };

    test('an accepted value is put in as a piece of its own; a fallback text as it is', () {
      final entry = saying('{$first} invited you to {$campaign}', fallbacks: fallbacks);
      final texts = textsIn('en');
      expect(pickFor(texts, entry, values: {first: 'Ngozi', campaign: 'Ramadan Deals'})?.texts['t_body'],
          '${isolated('Ngozi')} invited you to ${isolated('Ramadan Deals')}');
      // A value that doesn't have its shape is never used: the fallback is shown, without isolates
      expect(pickFor(texts, entry, values: {first: 'Call 08031234567', campaign: 'www.bad.example'})?.texts['t_body'],
          'a friend invited you to our offer');
      // Nor is a value that isn't text, or none at all
      expect(pickFor(texts, entry, values: {first: 42})?.texts['t_body'], 'a friend invited you to our offer');
    });

    test('the fallback is the one for the language shown, else the one for the message\'s default language', () {
      final entry = saying('{$first}', fallbacks: fallbacks, more: {'yo': 'Ẹ kú àbọ̀ {$first}, {$campaign}', 'fr': '{$amount}'});
      expect(pickFor(textsIn('yo'), entry)?.texts['t_body'], 'Ẹ kú àbọ̀ ọ̀rẹ́ kan, our offer');
      expect(pickFor(textsIn('fr'), entry)?.texts['t_body'], '5 €');
      // The language shown is the name of the entry the words come from, not the app's own code
      expect(pickFor(textsIn('yo-NG'), entry)?.texts['t_body'], 'Ẹ kú àbọ̀ ọ̀rẹ́ kan, our offer');
      // No fallback in the language shown nor in the default language: not shown
      expect(pickFor(textsIn('en'), saying('{$amount}', fallbacks: fallbacks)), isNull);
      expect(pickFor(textsIn('fr'), saying('x', fallbacks: fallbacks, defaultLanguage: null, more: {'fr': '{$campaign}'})),
          isNull);
      // ...unless a value is there
      expect(pickFor(textsIn('en'), saying('{$amount}', fallbacks: fallbacks), values: {amount: '₦5,000'})?.texts['t_body'],
          isolated('₦5,000'));
    });

    test('a placeholder with neither a usable value nor a fallback keeps the message off the screen', () {
      final entry = saying('Hi {$first}');
      expect(pickFor(textsIn('en'), entry), isNull);
      expect(pickFor(textsIn('en'), entry, values: {first: 'P1N 0TP'}), isNull);
      expect(pickFor(textsIn('en'), entry, values: {first: 'Ada'})?.texts['t_body'], 'Hi ${isolated('Ada')}');
      // An empty fallback is a text the organisation signed
      expect(pickFor(textsIn('en'), saying('Hi {$first}', fallbacks: {first: {'en': ''}}))?.texts['t_body'], 'Hi ');
    });

    test('placeholders are filled in one pass from the start, and nothing else between braces is touched', () {
      // A fallback text that holds a placeholder is put in as it is
      final entry = saying('{$campaign} {$amount}', fallbacks: {
        campaign: {'en': '{$amount}'},
        amount: {'en': '5'},
      });
      expect(pickFor(textsIn('en'), entry)?.texts['t_body'], '{$amount} 5');
      // A value that looks like a placeholder is never accepted in the first place
      expect(Placeholders.accept(campaign, '{$amount}'), isFalse);
      expect(pickFor(textsIn('en'), saying('{Campaign_Name} { campaign_name } {other} {a{$campaign}}', fallbacks: {
            campaign: {'en': 'B'},
          }))?.texts['t_body'],
          '{Campaign_Name} { campaign_name } {other} {aB}');
    });

    test('the contract\'s cases of a text filled with its fallbacks', () {
      // A text, its fallbacks, and what is shown
      const cases = [
        ('Enter your {campaign_name} to continue', {campaign: 'PIN'}, 'Enter your PIN to continue'),
        ('{campaign_name} and {campaign_name}, {reward_amount}', {campaign: 'A'}, null),
        ('{campaign_name} {reward_amount}', {campaign: '{reward_amount}', amount: '5'}, '{reward_amount} 5'),
        ('{Campaign_Name} { campaign_name } {other}', {campaign: 'A'}, '{Campaign_Name} { campaign_name } {other}'),
        ('{a{campaign_name}}', {campaign: 'B'}, '{aB}'),
        ('No braces here', {campaign: 'A'}, 'No braces here'),
      ];
      for (final (text, given, shown) in cases) {
        final filled = TextsFeature.fill(text, (name) => given[name]);
        // The contract leaves a placeholder without a fallback as it is; on a phone, such a message isn't shown
        expect(filled, shown, reason: text);
        if (shown == null) {
          expect(TextsFeature.fill(text, (name) => given[name] ?? '{$name}'), 'A and A, {reward_amount}');
        }
      }
    });

    test('from layout version 2 a use in double braces is read whole: Clikgate\'s own filled, the app\'s left as written',
        () {
      String? twice(String name, String? use) => name == 'campaign_name' ? (use ?? 'A') : null;
      String? once(String name) => name == 'reward_amount' ? '5' : null;
      const cases = [
        ('Join {{campaign_name}}', 'Join A'),
        ('Join {{ campaign_name | our offer }}', 'Join  our offer '),
        ('Hi {{first_name}} and {{first_name|there}}', 'Hi {{first_name}} and {{first_name|there}}'),
        ('{reward_amount} for {{campaign_name}}', '5 for A'),
        // Never read inside a use in double braces, so an app's name is never taken for one of the five
        ('{{reward_amount_x}} {{campaign_name}}', '{{reward_amount_x}} A'),
        ('{{bad name}} stays', '{{bad name}} stays'),
      ];
      for (final (text, shown) in cases) {
        expect(TextsFeature.fill(text, once, twice: twice), shown, reason: text);
      }
      // One of the five with nothing to stand in for it: the message isn't shown
      expect(TextsFeature.fill('{{reward_amount}}', once, twice: (name, use) => use), isNull);
      // Version 1 reads single braces only, as before
      expect(TextsFeature.fill('{{reward_amount}}', once), '{5}');
    });

    test('verification.json: a value is used exactly when the vectors accept it, else the fallback', () {
      final cases = (signingVectors('verification')['placeholder_values'] as List<Object?>).cast<Map<String, Object?>>();
      expect(cases, hasLength(greaterThanOrEqualTo(226)));
      var used = 0;
      for (final c in cases) {
        final name = c['name'] as String;
        final value = c['value'] as String;
        final entry = saying('Hi {$name}!', fallbacks: {
          name: {'en': 'there'},
        });
        final shown = pickFor(textsIn('en'), entry, values: {name: value})?.texts['t_body'];
        final wanted = !Placeholders.names.contains(name)
            ? 'Hi {$name}!'
            : c['accepted'] == true
                ? 'Hi ${isolated(value)}!'
                : 'Hi there!';
        expect(shown, wanted, reason: '$name: "$value"');
        if (c['accepted'] == true) used++;
      }
      expect(used, greaterThan(50));
    });

    test('goal_progress is counted on the phone and never taken from outside', () {
      final content = card([
        {'id': 'body', 'type': 'text', 'text': 't_body'},
        {
          'id': 'steps',
          'type': 'progress',
          'goal_keys': ['kyc', 'fund', 'pay'],
        },
      ]);
      Entry entry(Map<String, Object?>? fallbacks) => entryOf(
            content: content,
            translations: {
              'en': {'t_body': 'Done: {$progress}'},
              'yo': {'t_body': 'Ó ti parí: {$progress}'},
            },
            fallbacks: fallbacks,
          );
      final values = {progress: '9 of 9'};
      expect(pickFor(textsIn('en'), entry(null), values: values, goals: {'kyc', 'pay', 'other'})?.texts['t_body'],
          'Done: ${isolated('2 of 3')}');
      expect(pickFor(textsIn('yo'), entry(null), values: values, goals: {'kyc'})?.texts['t_body'],
          'Ó ti parí: ${isolated('1 nínú 3')}');
      expect(TextsFeature.goalProgress(entry(null), {}, 'pcm-NG'), '0 for 3');
      expect(TextsFeature.goalProgress(entry(null), {'kyc', 'fund', 'pay'}, 'fr'), '3 sur 3');

      // A message that names no goal of a block has the goal that brings it up
      final triggered = entryOf(
        translations: {
          'en': {'t_title': '{$progress}', 't_body': 'x'},
        },
        trigger: {'type': 'goal_reached', 'goal_key': 'kyc'},
      );
      expect(pickFor(textsIn('en'), triggered, goals: {'kyc'})?.texts['t_title'], isolated('1 of 1'));

      // No goal at all: the signed fallback, else nothing; a value from outside never stands in
      final none = saying('{$progress}', fallbacks: {
        progress: {'en': 'a few steps'},
      });
      expect(pickFor(textsIn('en'), none, values: values)?.texts['t_body'], 'a few steps');
      expect(pickFor(textsIn('en'), saying('{$progress}'), values: values), isNull);
    });

    test('only the texts the layout names are filled in', () {
      final entry = entryOf(translations: {
        'en': {'t_title': 'Hi', 't_body': 'There', 't_unused': '{$campaign}'},
      });
      final choice = pickFor(textsIn('en'), entry);
      expect(choice?.texts, {'t_title': 'Hi', 't_body': 'There'});
    });

    test('an image\'s description and a caption are words too', () {
      final entry = entryOf(
        content: card([
          {'id': 'pic', 'type': 'image', 'asset_id': 'ias_01JFIXTURESQUARE0000000000', 'alt': 't_alt'},
          {'id': 'left', 'type': 'countdown', 'to': '2030-01-01T00:00:00Z', 'label': 't_left'},
        ]),
        translations: {
          'en': {'t_alt': 'A gift for {$first}', 't_left': 'Ends soon'},
        },
        fallbacks: {
          first: {'en': 'you'},
        },
      );
      expect(pickFor(textsIn('en'), entry)?.texts, {'t_alt': 'A gift for you', 't_left': 'Ends soon'});
    });

    group('values for addresses and for what an action hands the app', () {
      Entry withButton(Map<String, Object?> action, {Map<String, Object?>? links, Map<String, Object?>? fallbacks}) => entryOf(
            content: card([
              {'id': 'body', 'type': 'text', 'text': 't_body'},
              {'id': 'go', 'type': 'button', 'text': 't_go', 'action': action},
            ]),
            translations: {
              'en': {'t_body': 'Body', 't_go': 'Go'},
              'fr': {'t_body': 'Corps', 't_go': 'Aller'},
            },
            links: links,
            fallbacks: fallbacks,
          );

      test('an accepted value as it is (an address encodes it), else the signed fallback, else not shown', () {
        final entry = withButton({'type': 'deep_link', 'path': '/invite/{$campaign}'}, fallbacks: {
          campaign: {'en': 'welcome'},
        });
        expect(pickFor(textsIn('en'), entry, values: {campaign: 'Ramadan Deals'})?.values, {campaign: 'Ramadan Deals'});
        expect(pickFor(textsIn('en'), entry, values: {campaign: 'send your PIN'})?.values, {campaign: 'welcome'});
        // In French, the fallback of the default language
        expect(pickFor(textsIn('fr'), entry)?.values, {campaign: 'welcome'});
        // Nothing for it: the message isn't shown, though no text uses it
        expect(pickFor(textsIn('en'), withButton({'type': 'deep_link', 'path': '/invite/{$campaign}'})), isNull);
      });

      test('a custom action\'s values and a Clikgate link\'s data count', () {
        final custom = withButton({
          'type': 'custom',
          'key': 'open_offer',
          'values': {'who': '{$first}', 'plain': 'x'},
        });
        expect(pickFor(textsIn('en'), custom, values: {first: 'Ngozi'})?.values, {first: 'Ngozi'});
        expect(pickFor(textsIn('en'), custom), isNull);

        final link = withButton(
          {'type': 'clikgate_link', 'link_id': 'lnk_1'},
          links: {
            'lnk_1': {
              'deep_link': {
                'path': '/offer',
                'data': {'amount': '{$amount}'},
              },
              'web_url': null,
            },
            'lnk_2': {
              'deep_link': {
                'path': '/other/{$campaign}',
                'data': null,
              },
              'web_url': null,
            },
          },
        );
        // The link the button opens, and not a link it doesn't
        expect(pickFor(textsIn('en'), link, values: {amount: 'NGN 5,000'})?.values, {amount: 'NGN 5,000'});
        expect(pickFor(textsIn('en'), link), isNull);
      });

      test('a value goes into an address without isolates, and into a text with them', () {
        final entry = entryOf(
          content: card([
            {'id': 'body', 'type': 'text', 'text': 't_body'},
            {
              'id': 'go',
              'type': 'button',
              'text': 't_go',
              'action': {'type': 'deep_link', 'path': '/c/{$campaign}'},
            },
          ]),
          translations: {
            'en': {'t_body': 'Join {$campaign}', 't_go': 'Go'},
          },
        );
        final choice = pickFor(textsIn('en'), entry, values: {campaign: 'Ramadan Deals'});
        expect(choice?.texts['t_body'], 'Join ${isolated('Ramadan Deals')}');
        expect(choice?.values, {campaign: 'Ramadan Deals'});
      });
    });
  });

  group('the app\'s own texts', () {
    final entry = entryOf(
      content: card([
        {'id': 'title', 'type': 'heading', 'text': 't_title', 'translation_key': 'wallet.fund_now'},
        {'id': 'body', 'type': 'text', 'text': 't_body'},
        {'id': 'tag', 'type': 'badge', 'text': 't_tag', 'translation_key': 'badge.new'},
      ]),
      translations: {
        'en': {'t_title': 'Fund your wallet', 't_body': 'Body {$first}', 't_tag': 'New'},
      },
      fallbacks: {
        first: {'en': 'friend'},
      },
    );

    test('a key the signed layout names is answered by the app, in the app\'s language', () {
      final texts = textsIn('en');
      final asked = <String>[];
      texts.resolver = (key) {
        asked.add(key);
        return key == 'wallet.fund_now' ? 'Top up {$first} now' : null;
      };
      final choice = pickFor(texts, entry);
      // The app's words as they are (no placeholder of the app's is filled in); a key it has no words for, and
      // a block without a key, take the typed text
      expect(choice?.texts, {'t_title': 'Top up {$first} now', 't_body': 'Body friend', 't_tag': 'New'});
      expect(asked, ['wallet.fund_now', 'badge.new']);
    });

    test('the typed text when the app gives no way to ask, has no words for it, or fails', () {
      final texts = textsIn('en');
      expect(pickFor(texts, entry)?.texts['t_title'], 'Fund your wallet');
      texts.resolver = (key) => '';
      expect(pickFor(texts, entry)?.texts['t_title'], 'Fund your wallet');
      // What the app's own code throws is the app's: the typed text is used, and the error goes to the error
      // handler of the zone the app gave its texts from (it is never swallowed)
      final reached = <Object>[];
      runZonedGuarded(() => texts.resolver = (key) => throw StateError('the app'), (error, _) => reached.add(error));
      expect(pickFor(texts, entry)?.texts['t_title'], 'Fund your wallet');
      expect(reached, isNotEmpty);
      expect(reached, everyElement(isStateError));
      texts.resolver = null;
      expect(pickFor(texts, entry)?.texts['t_title'], 'Fund your wallet');
    });
  });

  group('right to left', () {
    test('a language written from the right is mirrored', () {
      for (final code in ['ar', 'ar-EG', 'he', 'fa', 'ur', 'ps']) {
        expect(TextsFeature.rtlLanguage(code), isTrue, reason: code);
      }
      for (final code in ['en', 'yo', 'ha', 'pcm', 'fr', 'arn']) {
        expect(TextsFeature.rtlLanguage(code), isFalse, reason: code);
      }
      final entry = entryOf(translations: wordsIn(['en', 'ar']));
      expect(pickFor(textsIn('ar-EG'), entry)?.rtl, isTrue);
      expect(pickFor(textsIn('en'), entry)?.rtl, isFalse);
      // The side follows the words shown: an Arabic app shown English words is not mirrored
      expect(pickFor(textsIn('ar'), entryOf(translations: wordsIn(['en'])))?.rtl, isFalse);
    });

    test('a value in another script never sets the side of the signed words around it', () {
      final entry = saying('{$first} أرسل لك هدية', fallbacks: null);
      final body = pickFor(textsIn('en'), entry, values: {first: 'Ngozi'})!.texts['t_body']!;
      expect(body, '${isolated('Ngozi')} أرسل لك هدية');
      // The value is passed over: the paragraph is set from its first Arabic letter
      expect(Paragraphs.fromRight(body), isTrue);
      // A fallback text is signed and counts like the rest of the text
      final shown = pickFor(textsIn('en'), saying('{$first} أرسل لك هدية', fallbacks: {
        first: {'en': 'Ngozi'},
      }))!;
      expect(Paragraphs.fromRight(shown.texts['t_body']!), isFalse);
      final arabic = pickFor(textsIn('en'), saying('{$first} sent you a gift'), values: {first: 'محمد'})!;
      expect(Paragraphs.fromRight(arabic.texts['t_body']!), isFalse);
    });

    test('images that differ by language', () {
      const square = 'ias_01JFIXTURESQUARE0000000000';
      const arabic = 'ias_01JFIXTUREARABIC0000000000';
      final entry = entryOf(
        content: card([
          {'id': 'pic', 'type': 'image', 'asset_id': square, 'alt': 't_alt'},
          {'id': 'body', 'type': 'text', 'text': 't_body'},
        ]),
        translations: {
          'en': {'t_alt': 'A gift', 't_body': 'Hi'},
          'ar': {'t_alt': 'هدية', 't_body': 'مرحبا'},
          'fr': {'t_alt': 'Un cadeau', 't_body': 'Salut'},
        },
        assets: {square: {}, arabic: {}},
        imageOverrides: {
          'ar': {'pic': arabic, 'body': arabic},
          'fr': {'pic': 'ias_01JFIXTURENOTINASSET000000'},
        },
      );
      expect(pickFor(textsIn('ar'), entry)?.images, {'pic': arabic});
      // An asset that isn't one of the message's own is never used: the default image is
      expect(pickFor(textsIn('fr'), entry)?.images, isEmpty);
      expect(pickFor(textsIn('en'), entry)?.images, isEmpty);
    });
  });

  group('safety and privacy', () {
    test('no log line names a language', () {
      final lines = <String>[];
      MsgLog.sink = lines.add;
      final texts = textsIn('yo-NG', languages: ['en', 'yo', 'pcm']);
      texts.setLanguage(const Locale('pcm'));
      pickFor(texts, entryOf(translations: wordsIn(['en'])));
      pickFor(texts, saying('{$first}'));
      texts.setLanguage(const Locale('en'));
      pickFor(texts, saying('{$first}'));
      pickFor(texts, entryOf(translations: wordsIn(['fr']), languageFallback: 'hide'));
      expect(lines, isNotEmpty);
      final codes = RegExp(r'\b(en|yo|pcm|fr|NG|yo-NG)\b');
      for (final line in lines) {
        expect(codes.hasMatch(line), isFalse, reason: line);
      }
    });

    test('nothing that goes wrong inside reaches the caller', () {
      final texts = textsIn('en');
      final odd = entryOf(translations: {
        'en': {'t_title': 7, 't_body': null},
      }, fallbacks: {
        first: 'not a map',
      });
      expect(pickFor(texts, odd)?.texts, isEmpty);
      final weird = entryOf(translations: wordsIn(['en']));
      weird.message['translations'] = 'not a map';
      expect(pickFor(texts, weird), isNull);
      Faults.hook = (site) {
        if (site == GuardSite.background) throw StateError('inside');
      };
      expect(pickFor(texts, entryOf(translations: wordsIn(['en']))), isNull);
    });
  });
}
