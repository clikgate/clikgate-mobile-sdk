import 'dart:ui' as ui;

import 'package:clikgate_engage/blocks.dart';
import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/assets/transport.dart' show HttpAnswer;
import 'package:clikgate_engage/src/blocks/board.dart' show BoardView, BoardViewState;
import 'package:clikgate_engage/src/blocks/parts.dart' show FieldBox, Show;
import 'package:clikgate_engage/src/layout/blocks.dart';
import 'package:clikgate_engage/src/layout/engine.dart';
import 'package:clikgate_engage/src/layout/model.dart';
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/layout/styles.dart';
import 'package:clikgate_engage/src/runtime/pipeline.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:clikgate_engage/src/view/painters.dart' show BlockDrawing;
import 'package:clikgate_engage/src/view/stage.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../features/hub_kit.dart';

const List<Widget> page = [ClikgatePlace('home_top'), Text('the app')];

/// The add-on put in as `ClikgateMessages.useBlocks` puts it, before the launch.
void useBlocks([MessageBlocks blocks = questionAndRevealBlocks]) {
  MessageBlocks.installed = blocks;
  BlockStage.installed = blocks is BlockStage ? blocks as BlockStage : null;
}

Future<HubKit> launched(WidgetTester tester, Map<String, Object?> layout, Map<String, String> words,
    {bool blocks = true}) async {
  if (blocks) useBlocks();
  final kit = HubKit.make(tester);
  kit.server.publish(messageDoc(1, layout: layout, translations: {'en': words}));
  await kit.launch();
  await tester.pumpWidget(kit.app(page));
  await kit.settle(const Duration(seconds: 2));
  return kit;
}

List<Map<String, Object?>> eventsOf(HubKit kit, String type) => [
      for (final event in kit.server.events)
        if (event['type'] == type) event,
    ];

/// A card with a heading, [block] and a button of the app's own.
Map<String, Object?> card(Map<String, Object?> block) => {
      'schema_version': 3,
      'design_mode': 'custom',
      'root': {
        'id': 'root',
        'type': 'container',
        'style': {'padding': 16, 'spacing': 12, 'background': '#FFFFFF'},
        'children': [
          {'id': 'title', 'type': 'heading', 'text': 'title'},
          block,
          {'id': 'shop', 'type': 'button', 'text': 'shop', 'action': {'type': 'deep_link', 'path': '/offers'}},
        ],
      },
    };

const Map<String, Object?> thanks = {
  'id': 'thanks',
  'type': 'container',
  'children': [
    {'id': 'thanks_title', 'type': 'heading', 'text': 'thanks'},
  ],
};

Map<String, Object?> question(List<Map<String, Object?>> questions) => {
      'id': 'poll',
      'type': 'question',
      'questions': questions,
      'submit': 'submit',
      'next': 'next',
      'skip': 'skip',
      'thanks': thanks,
    };

const Map<String, Object?> single = {
  'id': 'hear',
  'kind': 'single_choice',
  'text': 'q_hear',
  'options': [
    {'id': 'friend', 'text': 'o_friend'},
    {'id': 'social', 'text': 'o_social'},
  ],
};

const Map<String, Object?> multiple = {
  'id': 'add',
  'kind': 'multiple_choice',
  'text': 'q_add',
  'max_choices': 2,
  'options': [
    {'id': 'cards', 'text': 'o_cards'},
    {'id': 'savings', 'text': 'o_savings'},
    {'id': 'bills', 'text': 'o_bills'},
  ],
};

const Map<String, Object?> rating = {'id': 'rate', 'kind': 'rating', 'text': 'q_rate', 'required': false};

const Map<String, Object?> faces = {'id': 'mood', 'kind': 'rating', 'text': 'q_mood', 'scale': 'faces'};

const Map<String, Object?> short = {
  'id': 'why',
  'kind': 'short_text',
  'text': 'q_why',
  'required': false,
  'placeholder': 'hint',
  'max_length': 10,
};

const Map<String, String> words = {
  'title': 'One quick question',
  'q_hear': 'How did you hear about us?',
  'o_friend': 'A friend',
  'o_social': 'Social media',
  'q_add': 'What should we add next?',
  'o_cards': 'Virtual cards',
  'o_savings': 'Savings goals',
  'o_bills': 'More bills',
  'q_rate': 'How was your experience?',
  'q_mood': 'How do you feel?',
  'q_why': 'Anything to change?',
  'hint': 'Tell us',
  'submit': 'Submit',
  'next': 'Next',
  'skip': 'Skip',
  'thanks': 'Thank you!',
  'shop': 'Shop now',
  'cover': 'Tap to reveal',
  'cover_label': 'Reveal your reward',
  'reward': '10% off your next order',
  'code': '\u200ETHANKS10',
  'copy': 'Copy',
  'copied': 'Copied',
};

Map<String, Object?> reveal({String animation = 'flip', bool confetti = false, bool code = false}) => {
      'id': 'gift',
      'type': 'reveal',
      'animation': animation,
      'label': 'cover_label',
      if (confetti) 'confetti': true,
      'closed': {
        'id': 'cover',
        'type': 'container',
        'style': {'background': '#0F3D3E', 'padding': 20, 'corner_radius': 16},
        'children': [
          {'id': 'cover_text', 'type': 'text', 'text': 'cover', 'style': {'color': '#FFFFFF'}},
        ],
      },
      'revealed': {
        'id': 'reward_box',
        'type': 'container',
        'style': {'background': '#FFF4E5', 'padding': 16, 'spacing': 10},
        'children': [
          {'id': 'reward', 'type': 'heading', 'text': 'reward'},
          if (code) {'id': 'code', 'type': 'code', 'text': 'code', 'copy': 'copy', 'copied': 'copied'},
        ],
      },
    };

/// [card] with a dark design of its own.
Map<String, Object?> darkCard(Map<String, Object?> block) {
  final light = card(block);
  final root = light['root']! as Map<String, Object?>;
  return {
    ...light,
    'dark': {
      'mode': 'custom',
      'root': {
        ...root,
        'style': {'padding': 16, 'spacing': 12, 'background': '#101418'},
      },
    },
  };
}

/// A story whose first part, of 3 seconds, asks [single]; [more] parts after it.
Map<String, Object?> storyWithQuestion(int n, {List<Map<String, Object?>> more = const []}) => document(
      id: messageId(n),
      message: {
        'schema_version': 2,
        'format': 'story',
        'place_key': storyPlace,
        'screen': null,
        'trigger': null,
        'schedule': <String, Object?>{},
        'image_overrides': <String, Object?>{},
        'default_language': 'en',
        'language_fallback': 'default',
        'pcm_falls_back_to_english': false,
        'placeholder_fallbacks': <String, Object?>{},
        'content': {
          'schema_version': 3,
          'story': {'label': 't_label'},
          'parts': [
            {
              'id': 'p1',
              'design_mode': 'custom',
              'duration_seconds': 3,
              'root': {
                'id': 'p1_root',
                'type': 'container',
                'style': {'background': '#FFFFFF', 'padding': 16, 'spacing': 8},
                'children': [
                  {'id': 'p1_title', 'type': 'heading', 'text': 'title'},
                  question([single]),
                ],
              },
            },
            ...more,
          ],
        },
        'translations': {
          'en': {...words, 't_label': 'Offers'},
        },
        'assets': <String, Object?>{},
        'links': <String, Object?>{},
      },
    );

/// The node a screen reader names [label] (or whose name starts with it).
Finder named(String label) => find.bySemanticsLabel(RegExp('^${RegExp.escape(label)}'));

Future<void> tapNamed(HubKit kit, String label) async {
  await kit.tester.tap(named(label).first, warnIfMissed: false);
  await kit.tester.pump();
}

/// The phone's screen reader asks [action] of the node named [label].
void ask(WidgetTester tester, String label, SemanticsAction action) {
  final node = tester.getSemantics(find.bySemanticsLabel(label));
  // ignore: deprecated_member_use
  tester.binding.pipelineOwner.semanticsOwner!.performAction(node.id, action);
}

/// The next launch of the app; the one before stops its timers.
Future<void> relaunch(HubKit kit) async {
  kit.runtime.ambient.stop();
  kit.features.versions.stop();
  await kit.launch();
}

bool enabled(WidgetTester tester, String label) =>
    tester.getSemantics(named(label).first).getSemanticsData().flagsCollection.isEnabled;

bool selected(WidgetTester tester, String label) =>
    tester.getSemantics(named(label).first).getSemanticsData().flagsCollection.isSelected;

void main() {
  tearDown(() {
    MessageBlocks.installed = null;
    BlockStage.installed = null;
  });

  group('without the add-on', () {
    testWidgets('a message with a block is refused, named, and the manifest asks for none', (tester) async {
      final handle = tester.ensureSemantics();
      final kit = await launched(tester, card(question([single])), words, blocks: false);
      expect(find.byType(MessageSurface), findsNothing);
      for (final call in kit.server.calls('manifest')) {
        expect(call.headers['Clikgate-Layout-Schema'], '3');
        expect(call.headers.containsKey('Clikgate-Layout-Blocks'), isFalse);
      }
      await kit.settle(const Duration(seconds: 6));
      expect(kit.server.eventsOf('inapp_render_skipped', ['reason', 'detail']), ['${messageId(1)} block_not_drawn question']);
      await kit.end();
      handle.dispose();
    });

    test('a layout of version 3 with no block is refused, and one with a block is named', () {
      final layout = card(question([single]));
      expect(MessageBlocks.missing(layout), 'question');
      expect(MessageBlocks.missing(card(reveal())), 'reveal');
      expect(MessageBlocks.missing(card(const {'id': 'x', 'type': 'text', 'text': 'title'})), isNull);
    });
  });

  group('reading', () {
    test('a written null is a wrong value where the API reads a default, and nothing where it reads none', () {
      useBlocks();
      Object? refused(Map<String, Object?> block) {
        try {
          LayoutParser.parse('dialog', card(block));
          return null;
        } on Refused catch (refused) {
          return refused.reason;
        }
      }

      for (final (base, key) in [
        (single, 'required'),
        (multiple, 'max_choices'),
        (rating, 'scale'),
        (short, 'max_length'),
      ]) {
        expect(refused(question([{...base, key: null}])), SkipReason.invalidLayout, reason: key);
      }
      for (final key in ['confetti', 'haptic']) {
        expect(refused({...reveal(), key: null}), SkipReason.invalidLayout, reason: key);
      }
      expect(refused(question([{...short, 'placeholder': null}])), isNull);
      expect(refused({...question([single]), 'next': null, 'skip': null, 'styles': null}), isNull);
    });
  });

  group('with the add-on', () {
    testWidgets('useBlocks puts it in once, and every manifest call says which blocks it draws', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1, layout: card(question([single])), translations: {'en': words}));
      await kit.launch();
      ClikgateMessages.useBlocks(questionAndRevealBlocks);
      ClikgateMessages.useBlocks(questionAndRevealBlocks);
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(MessageBlocks.installed, same(questionAndRevealBlocks));
      final calls = kit.server.calls('manifest');
      expect(calls, isNotEmpty);
      expect(calls.last.headers['Clikgate-Layout-Blocks'], 'question,reveal');
      expect(calls.last.headers['Clikgate-Layout-Schema'], '3');
      expect(find.byType(MessageSurface), findsWidgets);
      expectNothingEscaped(tester);
      await kit.end();
    });
  });

  group('asking again for what the app draws', () {
    testWidgets('messages taken in without the blocks are asked for once more, whole; nothing more after that',
        (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      final before = kit.server.calls('manifest').length;
      ClikgateMessages.useBlocks(questionAndRevealBlocks);
      await kit.settle();
      final calls = kit.server.calls('manifest');
      expect(calls, hasLength(before + 1));
      expect(calls.last.headers['Clikgate-Layout-Blocks'], 'question,reveal');
      expect(calls.last.headers.containsKey('If-None-Match'), isFalse, reason: 'the answer kept was for no blocks');
      await kit.end();
    });

    testWidgets('blocks put in use while the first manifest is on its way are asked for right after it',
        (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      kit.server.routes['manifest'] = (request) {
        // The app puts the blocks in use while this request is on its way
        kit.server.routes.remove('manifest');
        ClikgateMessages.useBlocks(questionAndRevealBlocks);
        return HttpAnswer(200, Server.json(kit.server.manifest).body, '"m${kit.server.revision}"');
      };
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      final calls = kit.server.calls('manifest');
      expect(calls, hasLength(2));
      expect(calls.first.headers.containsKey('Clikgate-Layout-Blocks'), isFalse);
      expect(calls.last.headers['Clikgate-Layout-Blocks'], 'question,reveal');
      expect(calls.last.headers.containsKey('If-None-Match'), isFalse);
      await kit.end();
    });

    testWidgets('a manifest kept from a launch without the blocks is not taken as "nothing new"', (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      // The next launch, with the add-on from the start
      kit.runtime.ambient.stop();
      kit.features.versions.stop();
      useBlocks();
      await kit.launch();
      await tester.pumpWidget(KeyedSubtree(key: UniqueKey(), child: kit.app(page)));
      await kit.settle(const Duration(seconds: 2));
      final last = kit.server.calls('manifest').last;
      expect(last.headers['Clikgate-Layout-Blocks'], 'question,reveal');
      expect(last.headers.containsKey('If-None-Match'), isFalse);
      // And the one after it, with the same blocks, is
      kit.runtime.ambient.stop();
      kit.features.versions.stop();
      await kit.launch();
      await tester.pumpWidget(KeyedSubtree(key: UniqueKey(), child: kit.app(page)));
      await kit.settle(const Duration(seconds: 2));
      expect(kit.server.calls('manifest').last.headers['If-None-Match'], isNotNull);
      await kit.end();
    });
  });

  group('a single choice', () {
    testWidgets('Submit waits until an option is chosen; one choice at a time; the answer goes out at Submit',
        (tester) async {
      final handle = tester.ensureSemantics();
      final kit = await launched(tester, card(question([single])), words);
      expect(enabled(tester, 'Submit'), isFalse, reason: 'required, nothing chosen');
      await tapNamed(kit, 'Submit');
      expect(spoken(tester), isNot(contains('Thank you!')));
      await tapNamed(kit, 'A friend');
      expect(selected(tester, 'A friend'), isTrue);
      await tapNamed(kit, 'Social media');
      expect(selected(tester, 'A friend'), isFalse);
      expect(selected(tester, 'Social media'), isTrue);
      expect(enabled(tester, 'Submit'), isTrue);
      await kit.settle(const Duration(seconds: 6));
      expect(eventsOf(kit, 'inapp_question_answered'), isEmpty, reason: 'nothing leaves before the final Submit');
      await tapNamed(kit, 'Submit');
      await kit.settle(const Duration(seconds: 6));
      expect(spoken(tester), contains('Thank you!'));
      final answered = eventsOf(kit, 'inapp_question_answered');
      expect(answered, hasLength(1));
      expect(answered.single['message_id'], messageId(1));
      expect(answered.single['question_id'], 'hear');
      expect(answered.single['option_ids'], ['social']);
      expect(answered.single.containsKey('skipped'), isFalse);
      expectNothingEscaped(tester);
      await kit.end();
      handle.dispose();
    });

    testWidgets('options are named with their place, and the question with what it needs', (tester) async {
      final handle = tester.ensureSemantics();
      final kit = await launched(tester, card(question([multiple, rating])), words);
      expect(spoken(tester), containsAll(['Question 1 of 2, What should we add next?, Required, Choose up to 2', 'Virtual cards, 1 of 3']));
      await kit.end();
      handle.dispose();
    });

    testWidgets("a chosen option's words take the colour of the selected style, and lose it when unchosen",
        (tester) async {
      /// How many pixels of the message are the selected style's red.
      Future<int> red(WidgetTester tester) async {
        RenderObject? at = tester.renderObject(find.byType(MessageSurface).first);
        while (at != null && at is! RenderRepaintBoundary) {
          at = at.parent;
        }
        final bytes = await tester.runAsync(() async {
          final image = await (at! as RenderRepaintBoundary).toImage();
          final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
          image.dispose();
          return data!.buffer.asUint8List();
        }) as Uint8List;
        var count = 0;
        for (var p = 0; p < bytes.length; p += 4) {
          if (bytes[p] > 200 && bytes[p + 1] < 40 && bytes[p + 2] < 40 && bytes[p + 3] > 200) count++;
        }
        return count;
      }

      final handle = tester.ensureSemantics();
      final kit = await launched(
          tester,
          card({
            ...question([multiple]),
            'styles': {
              'selected': {'color': '#FF0000'},
            },
          }),
          words);
      expect(await red(tester), 0);
      await tapNamed(kit, 'Virtual cards, 1 of 3');
      await tester.pump();
      final one = await red(tester);
      expect(one, greaterThan(0), reason: "the chosen option's words are red");
      await tapNamed(kit, 'Savings goals, 2 of 3');
      await tester.pump();
      expect(await red(tester), greaterThan(one), reason: 'two options are red');
      await tapNamed(kit, 'Virtual cards, 1 of 3');
      await tapNamed(kit, 'Savings goals, 2 of 3');
      await tester.pump();
      expect(await red(tester), 0, reason: 'nothing chosen, nothing red');
      expectNothingEscaped(tester);
      await kit.end();
      handle.dispose();
    });

    testWidgets('an answered question is not asked again', (tester) async {
      final handle = tester.ensureSemantics();
      final kit = await launched(tester, card(question([single])), words);
      await tapNamed(kit, 'A friend');
      await tapNamed(kit, 'Submit');
      await kit.settle(const Duration(seconds: 2));
      await relaunch(kit);
      await tester.pumpWidget(KeyedSubtree(key: UniqueKey(), child: kit.app(page)));
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
      handle.dispose();
    });
  });

  group('steps', () {
    testWidgets('multiple choice up to its most, a rating, a skipped short answer: one event each, in order',
        (tester) async {
      final handle = tester.ensureSemantics();
      final kit = await launched(tester, card(question([multiple, rating, short])), words);
      await tapNamed(kit, 'Virtual cards');
      await tapNamed(kit, 'Savings goals');
      // With two chosen the third waits
      expect(enabled(tester, 'More bills'), isFalse);
      await tapNamed(kit, 'More bills');
      expect(selected(tester, 'More bills'), isFalse);
      // A second tap takes a choice back
      await tapNamed(kit, 'Savings goals');
      expect(enabled(tester, 'More bills'), isTrue);
      await tapNamed(kit, 'More bills');
      await tapNamed(kit, 'Next');
      await kit.settle();
      expect(spoken(tester), contains(startsWith('Question 2 of 3')));
      ask(tester, 'How was your experience?', SemanticsAction.increase);
      await tester.pump();
      ask(tester, 'How was your experience?', SemanticsAction.increase);
      await tester.pump();
      expect(tester.getSemantics(find.bySemanticsLabel('How was your experience?')).value, '2 of 5');
      await tapNamed(kit, 'Next');
      await kit.settle();
      await tapNamed(kit, 'Skip');
      await kit.settle(const Duration(seconds: 6));
      expect(spoken(tester), contains('Thank you!'));
      final answered = eventsOf(kit, 'inapp_question_answered');
      expect([for (final e in answered) e['question_id']], ['add', 'rate', 'why']);
      expect(answered[0]['option_ids'], ['cards', 'bills']);
      expect(answered[1]['rating'], 2);
      expect(answered[2]['skipped'], isTrue);
      expect(answered[2].containsKey('text'), isFalse);
      expectNothingEscaped(tester);
      await kit.end();
      handle.dispose();
    });

    testWidgets('a short answer: a line break becomes a space, the limit holds, Return submits', (tester) async {
      final handle = tester.ensureSemantics();
      final kit = await launched(tester, card(question([short])), words);
      expect(enabled(tester, 'Submit'), isFalse, reason: 'an empty answer is skipped, not sent');
      await tapNamed(kit, 'Anything to change?, Tell us');
      expect(tester.testTextInput.isVisible, isTrue);
      tester.testTextInput.enterText('ab\ncd efghijklmn');
      await tester.pump();
      expect(tester.getSemantics(named('Anything to change?, Tell us').first).value, 'ab cd efgh');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await kit.settle(const Duration(seconds: 6));
      expect(spoken(tester), contains('Thank you!'));
      final answered = eventsOf(kit, 'inapp_question_answered').single;
      expect(answered['text'], 'ab cd efgh');
      expect(tester.testTextInput.isVisible, isFalse, reason: 'the keyboard closes with the question');
      expectNothingEscaped(tester);
      await kit.end();
      handle.dispose();
    });

    testWidgets('faces: one value at a time, named', (tester) async {
      final handle = tester.ensureSemantics();
      final kit = await launched(tester, card(question([faces])), words);
      expect(enabled(tester, 'Submit'), isFalse);
      ask(tester, 'How do you feel?', SemanticsAction.increase);
      await tester.pump();
      expect(tester.getSemantics(find.bySemanticsLabel('How do you feel?')).value, 'Very unhappy');
      expect(enabled(tester, 'Submit'), isTrue);
      await tapNamed(kit, 'Submit');
      await kit.settle(const Duration(seconds: 6));
      expect(eventsOf(kit, 'inapp_question_answered').single['rating'], 1);
      await kit.end();
      handle.dispose();
    });
  });

  group('a reveal', () {
    for (final animation in ['flip', 'open', 'shine', 'burst']) {
      testWidgets('$animation: drawn over time, then the reward, said once; the event once', (tester) async {
        final handle = tester.ensureSemantics();
        final kit = await launched(tester, card(reveal(animation: animation, confetti: true)), words);
        expect(spoken(tester), contains('Reveal your reward'));
        expect(enabled(tester, 'Shop now'), isFalse, reason: 'the app button waits for the reveal');
        await tapNamed(kit, 'Reveal your reward');
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byType(Show), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(Show), findsOneWidget);
        await kit.settle(const Duration(seconds: 6));
        expect(find.byType(Show), findsNothing);
        expect(spoken(tester), contains('10% off your next order'));
        expect(enabled(tester, 'Shop now'), isTrue);
        expect(eventsOf(kit, 'inapp_reveal'), hasLength(1));
        expectNothingEscaped(tester);
        await kit.end();
        handle.dispose();
      });
    }

    testWidgets('with less motion: a fade, and a message revealed before opens revealed', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final handle = tester.ensureSemantics();
      final kit = await launched(tester, card(reveal(animation: 'burst')), words);
      await tapNamed(kit, 'Reveal your reward');
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(Show), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();
      expect(find.byType(Show), findsNothing, reason: 'the one fade is 200 ms');
      await kit.settle(const Duration(seconds: 6));
      await relaunch(kit);
      await tester.pumpWidget(KeyedSubtree(key: UniqueKey(), child: kit.app(page)));
      await kit.settle(const Duration(seconds: 6));
      expect(spoken(tester), contains('10% off your next order'));
      expect(spoken(tester), isNot(contains('Reveal your reward')));
      expect(eventsOf(kit, 'inapp_reveal'), hasLength(1));
      await kit.end();
      handle.dispose();
    });

    testWidgets('a code is copied without its direction marks; "Copied" for two seconds; the event once',
        (tester) async {
      final copied = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map<Object?, Object?>)['text']! as String);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final handle = tester.ensureSemantics();
      final kit = await launched(tester, card(reveal(code: true)), words);
      await tapNamed(kit, 'Reveal your reward');
      await kit.settle(const Duration(seconds: 2));
      await tapNamed(kit, '\u200ETHANKS10');
      await tester.pump(const Duration(milliseconds: 500));
      await tapNamed(kit, '\u200ETHANKS10');
      expect(copied, ['THANKS10', 'THANKS10']);
      await kit.settle(const Duration(seconds: 6));
      final events = eventsOf(kit, 'inapp_code_copied');
      expect(events, hasLength(1));
      expect(events.single['block_id'], 'code');
      expectNothingEscaped(tester);
      await kit.end();
      handle.dispose();
    });
  });

  group('in a story', () {
    testWidgets('the part\'s time stands still while its question is answered, and runs on after the Submit',
        (tester) async {
      final handle = tester.ensureSemantics();
      useBlocks();
      final kit = HubKit.make(tester);
      kit.server.publish(storyWithQuestion(1));
      await kit.launch();
      await tester.pumpWidget(kit.app(const [ClikgatePlace(storyPlace), Text('the app')]));
      await kit.settle(const Duration(seconds: 2));
      await tester.tap(find.bySemanticsLabel(RegExp('^Story: Offers, ')));
      await kit.settle();
      expect(kit.runtime.stories.current?.messageId, messageId(1));
      await tapNamed(kit, 'A friend');
      // Far past the part's 3 seconds: still up, as long as the question waits on the person
      await tester.pump(const Duration(seconds: 6));
      await kit.settle();
      expect(kit.runtime.stories.showing, isTrue);
      await tapNamed(kit, 'Submit');
      await kit.settle();
      await tester.pump(const Duration(seconds: 4));
      await kit.settle();
      expect(kit.runtime.stories.showing, isFalse, reason: 'after the Submit the part runs out');
      expectNothingEscaped(tester);
      await kit.end();
      handle.dispose();
    });
    testWidgets('a part left before its question was sent lets the story run on', (tester) async {
      final handle = tester.ensureSemantics();
      useBlocks();
      final kit = HubKit.make(tester);
      kit.server.publish(storyWithQuestion(1, more: [
        {
          'id': 'p2',
          'design_mode': 'custom',
          'duration_seconds': 3,
          'root': {
            'id': 'p2_root',
            'type': 'container',
            'children': [
              {'id': 'p2_title', 'type': 'heading', 'text': 'thanks'},
            ],
          },
        },
      ]));
      await kit.launch();
      await tester.pumpWidget(kit.app(const [ClikgatePlace(storyPlace), Text('the app')]));
      await kit.settle(const Duration(seconds: 2));
      await tester.tap(find.bySemanticsLabel(RegExp('^Story: Offers, ')));
      await kit.settle();
      await tapNamed(kit, 'A friend');
      // On to the next part by a tap on the end side of the screen
      final size = tester.view.physicalSize / tester.view.devicePixelRatio;
      await tester.tapAt(Offset(size.width - 20, size.height * 0.2));
      await kit.settle();
      expect(spoken(tester), contains('Thank you!'));
      await tester.pump(const Duration(seconds: 5));
      await kit.settle();
      expect(kit.runtime.stories.showing, isFalse, reason: 'the second part runs out on its own');
      await kit.end();
      handle.dispose();
    });
  });

  group('where a place rotates its messages', () {
    Future<HubKit> rotating(WidgetTester tester, {required String block, bool plain = true}) async {
      useBlocks();
      final kit = HubKit.make(tester);
      kit.server.manifest['settings'] = {
        ...(kit.server.manifest['settings']! as Map<String, Object?>),
        'rotating_places': ['home_top'],
      };
      kit.server.publish(messageDoc(1, layout: card(question([single])), translations: {'en': words}),
          delivery: {'priority': block});
      if (plain) {
        kit.server.publish(messageDoc(2));
        kit.server.publish(messageDoc(3));
      }
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 6));
      return kit;
    }

    testWidgets('a message with a block that comes first shows alone', (tester) async {
      final handle = tester.ensureSemantics();
      final kit = await rotating(tester, block: 'high');
      expect(named('A friend'), findsOneWidget);
      expect(kit.server.eventsOf('inapp_view'), [messageId(1)]);
      expect(kit.server.eventsOf('inapp_render_skipped'), isEmpty);
      expectNothingEscaped(tester);
      await kit.end();
      handle.dispose();
    });

    testWidgets('one that comes later is left out, and the others rotate', (tester) async {
      final handle = tester.ensureSemantics();
      final kit = await rotating(tester, block: 'low');
      // The second slide comes after the first one's time
      await kit.settle(const Duration(seconds: 8));
      expect(named('A friend'), findsNothing);
      expect(kit.server.eventsOf('inapp_view'), containsAll([messageId(2), messageId(3)]));
      expect(kit.server.eventsOf('inapp_view'), isNot(contains(messageId(1))));
      expect(kit.server.eventsOf('inapp_render_skipped'), isEmpty);
      expectNothingEscaped(tester);
      await kit.end();
      handle.dispose();
    });

    testWidgets('a place with only a message with a block shows it', (tester) async {
      final handle = tester.ensureSemantics();
      final kit = await rotating(tester, block: 'normal', plain: false);
      expect(named('A friend'), findsOneWidget);
      await kit.end();
      handle.dispose();
    });
  });

  group('a reveal from the right and in the dark', () {
    for (final animation in ['flip', 'open', 'shine', 'burst']) {
      testWidgets('$animation is drawn mirrored, on the dark design, without a fault', (tester) async {
        tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        final handle = tester.ensureSemantics();
        useBlocks();
        final kit = HubKit.make(tester);
        kit.server.publish(messageDoc(1,
            layout: darkCard(reveal(animation: animation, confetti: true)),
            translations: {'ar': words},
            more: {'default_language': 'ar'}));
        await kit.launch();
        await tester.pumpWidget(kit.app(page));
        await kit.settle(const Duration(seconds: 2));
        await tapNamed(kit, 'Reveal your reward');
        // Every moment of the change is drawn: the turn, the halves, the band, the pieces, the confetti
        for (var ms = 0; ms < 1500; ms += 50) {
          await tester.pump(const Duration(milliseconds: 50));
          if (ms == 300) {
            final show = tester.widget<Show>(find.byType(Show));
            expect(show.view.direction, TextDirection.rtl);
            expect(show.view.widget.shown.prepared.around.dark, isTrue);
          }
        }
        await kit.settle(const Duration(seconds: 2));
        expect(find.byType(Show), findsNothing);
        expect(spoken(tester), contains('10% off your next order'));
        expectNothingEscaped(tester);
        await kit.end();
        handle.dispose();
      });
    }
  });

  group('a short answer as drawn', () {
    /// A fingerprint of the pixels the field is drawn in.
    Future<int> drawn(WidgetTester tester) async {
      RenderObject? at = tester
          .renderObject(find.descendant(of: find.byType(FieldBox), matching: find.byType(CustomPaint)).last);
      while (at != null && at is! RenderRepaintBoundary) {
        at = at.parent;
      }
      final bytes = await tester.runAsync(() async {
        final image = await (at! as RenderRepaintBoundary).toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        return data!.buffer.asUint8List();
      });
      var hash = 17;
      for (final value in bytes as Uint8List) {
        hash = (hash * 31 + value) & 0x3fffffff;
      }
      return hash;
    }

    Future<void> typed(WidgetTester tester, String text) async {
      tester.testTextInput.enterText(text);
      await tester.idle();
      await tester.pump();
    }

    testWidgets('what is typed is drawn, the caret shows while the keyboard is open and goes when it closes',
        (tester) async {
      final handle = tester.ensureSemantics();
      final kit = await launched(tester, card(question([short])), words);
      final closed = await drawn(tester);
      await tapNamed(kit, 'Anything to change?, Tell us');
      await tester.pump();
      final open = await drawn(tester);
      expect(open, isNot(closed), reason: 'the caret shows');
      await typed(tester, 'a');
      final one = await drawn(tester);
      expect(one, isNot(open), reason: 'the letter is drawn');
      await typed(tester, 'ab');
      final two = await drawn(tester);
      expect(two, isNot(one), reason: 'the next letter is drawn');
      tester.testTextInput.closeConnection();
      await tester.idle();
      await tester.pump();
      final gone = await drawn(tester);
      expect(gone, isNot(two), reason: 'the caret goes with the keyboard');
      await tapNamed(kit, 'Anything to change?, Tell us');
      await tester.pump();
      expect(await drawn(tester), two, reason: 'the same caret comes back with the keyboard');
      await kit.end();
      handle.dispose();
    });
  });

  group('a code copied while the confetti still falls', () {
    testWidgets('ends the change: the block takes touches again, and the reveal is not drawn again', (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async => null);
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      final handle = tester.ensureSemantics();
      final kit = await launched(tester, card(reveal(confetti: true, code: true)), words);
      await tapNamed(kit, 'Reveal your reward');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(Show), findsOneWidget);
      // A screen reader's tap reaches the code before the confetti is gone
      ask(tester, '\u200ETHANKS10, Copy', SemanticsAction.tap);
      await tester.pump();
      expect(find.byType(Show), findsNothing);
      await kit.settle(const Duration(seconds: 3));
      expect(find.byType(Show), findsNothing);
      expect(eventsOf(kit, 'inapp_reveal'), hasLength(1));
      expectNothingEscaped(tester);
      await kit.end();
      handle.dispose();
    });
  });

  group('a short answer aligned and from the right', () {
    /// The field's pixels: the whole picture it is drawn in, its width, and the field's box in it.
    Future<(Uint8List, int, Rect)> pixels(WidgetTester tester) async {
      final field = tester.renderObject<RenderBox>(
          find.descendant(of: find.byType(FieldBox), matching: find.byType(CustomPaint)).last);
      RenderObject? at = field;
      while (at != null && at is! RenderRepaintBoundary) {
        at = at.parent;
      }
      final boundary = at! as RenderRepaintBoundary;
      final box = MatrixUtils.transformRect(field.getTransformTo(boundary), Offset.zero & field.size);
      final (bytes, width) = await tester.runAsync(() async {
        final image = await boundary.toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        final width = image.width;
        image.dispose();
        return (data!.buffer.asUint8List(), width);
      }) as (Uint8List, int);
      return (bytes, width, box);
    }

    /// Where across the field it changed since [before], as a share of its width from its left edge: the middle
    /// of the columns that differ.
    Future<double> across(WidgetTester tester, Uint8List before) async {
      final (bytes, width, box) = await pixels(tester);
      var first = -1;
      var last = -1;
      for (var x = box.left.ceil(); x < box.right.floor(); x++) {
        for (var y = box.top.ceil(); y < box.bottom.floor(); y++) {
          final p = (y * width + x) * 4;
          var differs = false;
          for (var k = 0; k < 4; k++) {
            if (bytes[p + k] != before[p + k]) differs = true;
          }
          if (differs) {
            if (first < 0) first = x;
            last = x;
            break;
          }
        }
      }
      expect(first, isNonNegative, reason: 'something is drawn');
      return ((first + last) / 2 - box.left) / box.width;
    }

    Future<HubKit> shown(WidgetTester tester, String align, {bool rtl = false}) async {
      useBlocks();
      final kit = HubKit.make(tester);
      kit.server.publish(messageDoc(1,
          layout: card({
            ...question([short]),
            'styles': {
              'field': {'text_align': align},
            },
          }),
          translations: {rtl ? 'ar' : 'en': words},
          more: rtl ? {'default_language': 'ar'} : const {}));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      return kit;
    }

    for (final (align, rtl, side) in [
      ('start', false, 'left'),
      ('center', false, 'middle'),
      ('end', false, 'right'),
      ('start', true, 'right'),
      ('center', true, 'middle'),
      ('end', true, 'left'),
    ]) {
      testWidgets('text_align $align${rtl ? ' from the right' : ''}: what is typed grows on the $side',
          (tester) async {
        final handle = tester.ensureSemantics();
        final kit = await shown(tester, align, rtl: rtl);
        await tapNamed(kit, 'Anything to change?, Tell us');
        await tester.pump();
        tester.testTextInput.enterText('ab');
        await tester.idle();
        await tester.pump();
        final (two, _, _) = await pixels(tester);
        tester.testTextInput.enterText('abab');
        await tester.idle();
        await tester.pump();
        // What changed: the two letters more, and the caret after them
        final share = await across(tester, two);
        switch (side) {
          case 'left':
            expect(share, lessThan(0.3));
          case 'right':
            expect(share, greaterThan(0.7));
          default:
            expect(share, closeTo(0.5, 0.1));
        }
        await kit.end();
        handle.dispose();
      });
    }

    for (final (align, rtl, at) in [
      ('start', false, 0.0),
      ('start', true, 1.0),
      ('center', false, 0.5),
      ('end', false, 1.0),
      ('end', true, 0.0),
    ]) {
      testWidgets('the caret of an empty field stands where its lines would, text_align $align${rtl ? ', from the right' : ''}',
          (tester) async {
        final handle = tester.ensureSemantics();
        final kit = await shown(tester, align, rtl: rtl);
        final (closed, _, _) = await pixels(tester);
        await tapNamed(kit, 'Anything to change?, Tell us');
        await tester.pump();
        expect(await across(tester, closed), closeTo(at, 0.05));
        await kit.end();
        handle.dispose();
      });
    }

    testWidgets('a keyboard that fails is the phone\'s: the field stays, nothing escapes', (tester) async {
      final handle = tester.ensureSemantics();
      final kit = await shown(tester, 'start');
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
          SystemChannels.textInput, (call) async => throw PlatformException(code: 'broken', message: call.method));
      addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.textInput, null));
      await tapNamed(kit, 'Anything to change?, Tell us');
      await tester.pump();
      await tester.idle();
      await tester.pump();
      expect(find.byType(FieldBox), findsOneWidget);
      expectNothingEscaped(tester);
      await kit.end();
      handle.dispose();
    });
  });

  group('the guard', () {
    testWidgets('an error while a part of the block is drawn again closes the message, with no error widget',
        (tester) async {
      final handle = tester.ensureSemantics();
      final kit = await launched(tester, card(question([single])), words);
      expect(spoken(tester), contains('One quick question'));
      // What the board knows is broken under it: the next time its parts are drawn they fail
      final board = tester.state<BoardViewState>(find.byType(BoardView)).board;
      board.frames.clear();
      board.poke();
      await tester.pump();
      await kit.settle();
      expectNothingEscaped(tester);
      expect(spoken(tester), isNot(contains('One quick question')));
      expect(find.text('the app'), findsOneWidget);
      await kit.end();
      handle.dispose();
    });

    testWidgets('an error in the add-on closes the message and never reaches the app', (tester) async {
      final handle = tester.ensureSemantics();
      useBlocks(const Breaks());
      final kit = await launched(tester, card(question([single])), words, blocks: false);
      await kit.settle(const Duration(seconds: 2));
      expectNothingEscaped(tester);
      expect(find.text('the app'), findsOneWidget);
      expect(spoken(tester), isNot(contains('One quick question')));
      await kit.end();
      handle.dispose();
    });
  });
}

/// The add-on, failing as it draws.
final class Breaks extends MessageBlocks implements BlockStage {
  const Breaks();

  static const MessageBlocks _real = questionAndRevealBlocks;

  @override
  String get names => _real.names;

  @override
  Block? read(Map<String, Object?> node, LayoutWalk walk, int depth, DesignMode mode, bool layered) =>
      _real.read(node, walk, depth, mode, layered);

  @override
  ParsedMessage check(ParsedMessage message, bool story) => _real.check(message, story);

  @override
  MessagePlan? plan(RenderInput input, MessagePlan Function(String? state, int at) one) => _real.plan(input, one);

  @override
  List<FramePlan> states(MessagePlan plan) => _real.states(plan);

  @override
  PlacedBlock? lay(Block block, LayoutPass pass, ResolvedStyle style, double maxW, double fixedW, double fixedH) =>
      _real.lay(block, pass, style, maxW, fixedW, fixedH);

  @override
  BlockTaps? taps(List<PlacedBlock> blocks, List<HitArea> candidates) => _real.taps(blocks, candidates);

  @override
  Widget? surface(MessageSurface shown) => throw StateError('broken');

  @override
  Widget leaf(Prepared prepared, PlacedBlock placed, Widget leaf) => throw StateError('broken');

  @override
  CustomPainter? painter(Prepared prepared, PlacedBlock placed, BlockDrawing drawing) => throw StateError('broken');
}
