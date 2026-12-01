import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:clikgate_engage/src/features/contracts.dart';
import 'package:clikgate_engage/src/features/texts.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/safety/guard.dart';

/// A file of the signing vectors, decoded.
Map<String, Object?> signingVectors(String name) =>
    jsonDecode(File('../shared/signing/$name.json').readAsStringSync()) as Map<String, Object?>;

/// `en-NG` as a locale.
Locale locale(String code) {
  final parts = code.split('-');
  String? script;
  String? country;
  for (final part in parts.skip(1)) {
    if (part.length == 4) {
      script = part;
    } else {
      country = part;
    }
  }
  return Locale.fromSubtags(languageCode: parts.first, scriptCode: script, countryCode: country);
}

/// The texts part for an app in [language] (null: the app says none), with [languages], on a phone in [phone].
TextsFeature textsIn(String? language, {List<String>? languages, List<String> phone = const ['en-US']}) {
  final feature = TextsFeature(phoneLocales: () => [for (final code in phone) locale(code)]);
  feature.configure(
    languages: languages == null ? null : [for (final code in languages) locale(code)],
    language: language == null ? null : locale(language),
  );
  return feature;
}

/// A card with a heading `t_title` and a text `t_body`; [children] replaces them.
Map<String, Object?> card([List<Map<String, Object?>>? children]) => {
      'schema_version': 1,
      'design_mode': 'custom',
      'root': {
        'id': 'root',
        'type': 'container',
        'children': children ??
            [
              {'id': 'title', 'type': 'heading', 'text': 't_title'},
              {'id': 'body', 'type': 'text', 'text': 't_body'},
            ],
      },
    };

/// An accepted message whose signed `message` holds what is given.
Entry entryOf({
  Map<String, Object?>? content,
  required Map<String, Object?> translations,
  Map<String, Object?>? fallbacks,
  String? defaultLanguage = 'en',
  String? languageFallback,
  bool? pidginToEnglish,
  Map<String, Object?>? imageOverrides,
  Map<String, Object?>? assets,
  Map<String, Object?>? links,
  Map<String, Object?>? trigger,
  String format = 'inline_card',
  String id = 'iam_texts',
}) {
  final layout = content ?? card();
  return Entry(
    ref: MessageRef(id, 1),
    parsed: LayoutParser.parse(format, layout),
    message: {
      'schema_version': 1,
      'format': format,
      'content': layout,
      'translations': translations,
      if (fallbacks != null) 'placeholder_fallbacks': fallbacks,
      if (defaultLanguage != null) 'default_language': defaultLanguage,
      if (languageFallback != null) 'language_fallback': languageFallback,
      if (pidginToEnglish != null) 'pcm_falls_back_to_english': pidginToEnglish,
      if (imageOverrides != null) 'image_overrides': imageOverrides,
      if (assets != null) 'assets': assets,
      if (links != null) 'links': links,
      if (trigger != null) 'trigger': trigger,
    },
  );
}

/// A manifest whose organisation's default language is [defaultLanguage].
Catalog catalogOf({String? defaultLanguage}) => Catalog({
      'active': true,
      'settings': {if (defaultLanguage != null) 'default_language': defaultLanguage},
    });

/// The same words in every language named.
Map<String, Object?> wordsIn(List<String> languages, [Map<String, String> words = const {'t_title': 'Hi', 't_body': 'Body'}]) =>
    {for (final language in languages) language: {for (final entry in words.entries) entry.key: '${entry.value} $language'}};

/// A first strong isolate around [value], as an accepted value is put into a text.
String isolated(String value) => '\u2068$value\u2069';
