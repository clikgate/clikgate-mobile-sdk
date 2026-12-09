import 'dart:io';
import 'dart:typed_data';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/gate/host.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hub_kit.dart';

/// The test's clock starts at 2015-01-01 00:00 UTC (a Thursday): this, in seconds.
const int t0 = 1420070400;

/// An ISO time [seconds] after the test's clock started.
String at(int seconds) => DateTime.fromMillisecondsSinceEpoch((t0 + seconds) * 1000, isUtc: true).toIso8601String();

/// The [n]th message, its heading reading `Title n`.
Map<String, Object?> titled(
  int n, {
  String format = 'inline_card',
  String? place = 'home_top',
  int? notBefore,
  int? notAfter,
  Map<String, Object?>? schedule,
  Map<String, Object?>? layout,
  Map<String, Object?>? translations,
  Object? preview = false,
  Map<String, Object?> more = const {},
}) =>
    messageDoc(
      n,
      format: format,
      place: place,
      notBefore: notBefore,
      notAfter: notAfter,
      schedule: schedule,
      layout: layout,
      preview: preview,
      translations: translations ?? {'en': {...cardTexts, 't_title': 'Title $n'}},
      more: more,
    );

/// The headings of the messages on the screen.
List<String> titles(WidgetTester tester) => [
      for (final label in spoken(tester))
        if (label.startsWith('Title ')) label,
    ];

/// The ids of the messages the place [placeKey] would show now, as the hub picks them.
Future<List<String>> picked(HubKit kit, String placeKey) async {
  final content = await kit.features.forPlace(placeKey);
  return [...?content?.requests.map((request) => request.ref.messageId)];
}

/// Lets work that needs real time (a picture being decoded) arrive, with frames in between.
Future<void> settleReal(WidgetTester tester, HubKit kit) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
    await tester.pump(const Duration(milliseconds: 5));
  }
  await kit.settle();
}

const List<Widget> page = [ClikgatePlace('home_top'), Text('the app')];

Future<HubKit> launched(WidgetTester tester, void Function(HubKit kit) publish, {List<Widget> children = page}) async {
  final kit = HubKit.make(tester);
  publish(kit);
  await kit.launch();
  await tester.pumpWidget(kit.app(children));
  await kit.settle(const Duration(seconds: 2));
  return kit;
}

HostFacts facts({String version = ''}) => HostFacts(
      platform: 'android',
      identifier: 'com.example.app',
      durable: '/durable',
      cache: '/cache',
      model: 'Test Phone 1',
      system: '15',
      version: version,
    );

/// A picture as a message's signed `assets` names it, with the file's bytes.
(Map<String, Object?>, Uint8List, String) picture({String id = 'ias_01JFIXTURESQUARE0000000000'}) {
  final bytes = File('test/image/fixtures/picture.png').readAsBytesSync();
  final sha = shaOf(bytes);
  return (
    {
      id: {
        'width': 120,
        'height': 120,
        'variants': {
          '1x': {'sha256': sha, 'bytes': bytes.length, 'content_type': 'image/png', 'width': 120, 'height': 120},
        },
      },
    },
    bytes,
    sha,
  );
}

void main() {
  group('which message a place shows', () {
    testWidgets('the eligible message with the highest priority', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(titled(1), delivery: {'priority': 'low'});
        kit.server.publish(titled(2));
        kit.server.publish(titled(3), delivery: {'priority': 'high'});
        kit.server.publish(titled(4), delivery: {'priority': 'normal'});
      });
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(titles(tester), ['Title 3']);
      await kit.end();
    });

    testWidgets('between equal priorities, the lowest id', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(titled(3));
        kit.server.publish(titled(2));
        kit.server.publish(titled(5));
      });
      expect(titles(tester), ['Title 2']);
      await kit.end();
    });

    testWidgets('between equal priorities, the one this person has seen least, before the lowest id', (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(titled(1)));
      expect(titles(tester), ['Title 1']);
      // Seen once (a view is a full second on the screen)
      await kit.settle(const Duration(seconds: 4));
      expect(kit.server.eventsOf('inapp_view'), [messageId(1)]);
      await kit.end();

      // The next launch: a second message of the same priority, never seen
      kit.server.publish(titled(2));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(titles(tester), ['Title 2']);
      await kit.end();
    });

    testWidgets('a rotating place shows up to five as a carousel, by priority, and the rest never', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.manifest['settings'] = {
          ...(kit.server.manifest['settings'] as Map<String, Object?>),
          'rotating_places': ['home_top'],
        };
        for (var n = 1; n <= 7; n++) {
          kit.server.publish(titled(n), delivery: {'priority': n == 7 ? 'high' : n == 1 ? 'low' : 'normal'});
        }
      });
      expect(await picked(kit, 'home_top'), [messageId(7), messageId(2), messageId(3), messageId(4), messageId(5)]);
      expect(find.byType(MessageSurface), findsWidgets);
      // A minute of rotation: the two left out never come
      await kit.settle(const Duration(seconds: 60));
      final viewed = kit.server.eventsOf('inapp_view').toSet();
      expect(viewed, isNot(contains(messageId(1))));
      expect(viewed, isNot(contains(messageId(6))));
      expect(viewed, isNotEmpty);
      await kit.end();
    });

    testWidgets('a place that doesn\'t rotate shows one, however many are eligible', (tester) async {
      final kit = await launched(tester, (kit) {
        for (var n = 1; n <= 3; n++) {
          kit.server.publish(titled(n));
        }
      });
      expect(await picked(kit, 'home_top'), hasLength(1));
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(titles(tester), ['Title 1']);
      await kit.end();
    });
  });

  group('never in a place by itself', () {
    testWidgets('a message for another place, a pop-up and a follow-on', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(titled(1, place: 'elsewhere'));
        kit.server.publish(titled(2, format: 'dialog'), delivery: {'priority': 'low'});
        kit.server.publish(titled(3, format: 'bottom_sheet'), delivery: {'priority': 'low'});
        kit.server.publish(titled(4), delivery: {'follow_on_only': true, 'priority': 'high'});
      });
      expect(await picked(kit, 'home_top'), isEmpty);
      expect(find.descendant(of: find.byType(ClikgatePlace), matching: find.byType(MessageSurface)), findsNothing);
      expect(tester.getSize(find.byType(ClikgatePlace, skipOffstage: false)).height, 0);
      await kit.settle(const Duration(seconds: 10));
      expect(kit.server.eventsOf('inapp_view', ['place_key']), isNot(contains('${messageId(4)} home_top')));
      expect(kit.server.eventsOf('inapp_view', ['place_key']), isNot(contains('${messageId(1)} home_top')));
      await kit.end();
    });

    // Changed with updates without an app restart: a preview listed for this phone is now shown in its place while
    // it is listed (the lead's rule), so it is no longer "never in a place"; what it was shown for is checked here
    testWidgets('a preview signed for this paired phone only while it is listed for it', (tester) async {
      final kit = await launched(tester, (kit) {});
      expect(await kit.pairAnswering('K7P2QX'), isTrue);
      await kit.settle();
      final device = kit.runtime.gate.previewId!;
      kit.server.publish(titled(1, preview: {'device': device}, notAfter: t0 + 3600),
          delivery: {'preview': true, 'fingerprint': 'a' * 64});
      await kit.refresh();
      await kit.settle(const Duration(seconds: 2));
      expect(kit.features.manifest.catalog?.entry(messageId(1)), isNotNull, reason: 'the preview was accepted');
      expect(await picked(kit, 'home_top'), [messageId(1)]);
      expect(find.descendant(of: find.byType(ClikgatePlace), matching: find.byType(MessageSurface)), findsOneWidget);
      expect(kit.server.eventsOf('inapp_view'), isEmpty, reason: 'a preview is never counted');
      (kit.server.manifest['messages'] as List<Object?>).clear();
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 2));
      expect(await picked(kit, 'home_top'), isEmpty);
      expect(find.descendant(of: find.byType(ClikgatePlace), matching: find.byType(MessageSurface)), findsNothing);
      await kit.end();
    });
  });

  group('images', () {
    testWidgets('a message whose image isn\'t stored yet waits for it, then comes by itself', (tester) async {
      final (assets, bytes, sha) = picture();
      final layout = cardLayout(children: [
        {'id': 'pic', 'type': 'image', 'asset_id': 'ias_01JFIXTURESQUARE0000000000', 'alt': 't_alt', 'style': {'width': 120, 'height': 120}},
        {'id': 'title', 'type': 'heading', 'text': 't_title'},
      ]);
      final kit = await launched(tester, (kit) {
        kit.server.publish(titled(1, layout: layout, translations: {
          'en': {'t_title': 'Title 1', 't_alt': 'A picture'},
        }, more: {'assets': assets}));
      });
      // The server doesn't have the file yet
      await kit.settle(const Duration(seconds: 5));
      expect(find.byType(MessageSurface), findsNothing);
      expect(kit.server.transport.sent.where((s) => s.address.path.contains('/assets/')), isNotEmpty);
      // Now it has: the phone takes it at its next try and the place shows the message, the app doing nothing
      await settleReal(tester, kit);
      expect(find.byType(MessageSurface), findsNothing);
      kit.server.files[sha] = bytes;
      // The phone tries again a minute after the first try failed. The picture is decoded in real time, so the
      // test's clock moves in small steps around then
      await kit.settle(const Duration(seconds: 50));
      for (var i = 0; i < 150 && find.byType(MessageSurface).evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      }
      await settleReal(tester, kit);
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(kit.server.eventsOf('inapp_render_skipped'), isEmpty);
      expect(titles(tester), ['Title 1']);
      await kit.end();
    });

    testWidgets('a carousel shows without the slide whose image is missing', (tester) async {
      // A place as wide as a slide may be: only the slide in front is drawn (in a wider place the next one's
      // edge shows too)
      tester.view.physicalSize = const Size(600 * 3, 600 * 3);
      addTearDown(tester.view.resetPhysicalSize);
      final (assets, _, _) = picture();
      final layout = carouselLayout(3);
      final slides = layout['slides'] as List<Object?>;
      final second = (slides[1] as Map<String, Object?>)['root'] as Map<String, Object?>;
      second['children'] = [
        {'id': 'pic', 'type': 'image', 'asset_id': 'ias_01JFIXTURESQUARE0000000000', 'alt': 't_alt', 'style': {'width': 120, 'height': 120}},
        ...(second['children'] as List<Object?>),
      ];
      final kit = await launched(tester, (kit) {
        kit.server.publish(titled(1, format: 'inline_carousel', layout: layout, translations: {'en': {...carouselTexts(3), 't_alt': 'A picture'}},
            more: {'assets': assets}));
      });
      expect(find.byType(MessageSurface), findsOneWidget);
      // Long enough for the carousel to have gone round: the slide with the picture never comes
      final seen = <String>{};
      for (var i = 0; i < 30; i++) {
        await kit.settle(const Duration(seconds: 2));
        seen.addAll(spoken(tester).where((label) => label.startsWith('Slide ')));
      }
      expect(seen, {'Slide 0', 'Slide 2'});
      final slideViews = kit.server.eventsOf('inapp_slide_view', ['slide_id']);
      expect(slideViews, isNotEmpty);
      expect(slideViews, isNot(contains('${messageId(1)} s1')));
      await kit.end();
    });
  });

  group('the time a message is signed for, its schedule and its audience', () {
    testWidgets('not before its signed start, nor at or after its signed end', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(titled(1, notBefore: t0 + 3600));
        kit.server.publish(titled(2, place: 'two', notAfter: t0 + 1));
        kit.server.publish(titled(3, place: 'three', notBefore: t0, notAfter: t0 + 3600));
      }, children: const [ClikgatePlace('home_top'), ClikgatePlace('two'), ClikgatePlace('three')]);
      expect(titles(tester), ['Title 3']);
      await kit.end();
    });

    testWidgets('outside its schedule\'s start and end', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(titled(1, schedule: {'starts_at': at(3600)}));
        kit.server.publish(titled(2, place: 'two', schedule: {'ends_at': at(0)}));
        kit.server.publish(titled(3, place: 'three', schedule: {'starts_at': at(0), 'ends_at': at(3600)}));
      }, children: const [ClikgatePlace('home_top'), ClikgatePlace('two'), ClikgatePlace('three')]);
      expect(titles(tester), ['Title 3']);
      await kit.end();
    });

    testWidgets('on the days and hours of its schedule, in its time zone as the phone knows it', (tester) async {
      // In Lagos the test starts on Thursday 1 January at 01:00
      final kit = await launched(tester, (kit) {
        kit.server.publish(titled(1, place: 'p1', schedule: {'days_of_week': [4], 'timezone': 'Africa/Lagos'}));
        kit.server.publish(titled(2, place: 'p2', schedule: {'days_of_week': [5], 'timezone': 'Africa/Lagos'}));
        kit.server.publish(titled(3, place: 'p3', schedule: {'hours_from': 1, 'hours_to': 2, 'timezone': 'Africa/Lagos'}));
        kit.server.publish(titled(4, place: 'p4', schedule: {'hours_from': 2, 'hours_to': 3, 'timezone': 'Africa/Lagos'}));
        kit.server.publish(titled(5, place: 'p5', schedule: {'hours_from': 0, 'hours_to': 1, 'timezone': 'Africa/Lagos'}));
        // In UTC it is Thursday too; a zone the phone doesn't know shows nothing
        kit.server.publish(titled(6, place: 'p6', schedule: {'days_of_week': [3], 'timezone': 'UTC'}));
        kit.server.publish(titled(7, place: 'p7', schedule: {'days_of_week': [4], 'timezone': 'Elsewhere/Unknown'}));
        kit.server.publish(titled(8, place: 'p8', schedule: {'days_of_week': [4], 'timezone': 'UTC'}));
      }, children: [for (var n = 1; n <= 8; n++) ClikgatePlace('p$n')]);
      await kit.settle(const Duration(seconds: 2));
      expect(titles(tester), ['Title 1', 'Title 3', 'Title 8']);
      await kit.end();
    });

    testWidgets('only to the audience\'s app version, app language and phone language', (tester) async {
      final kit = HubKit.make(tester);
      kit.host.answer = facts(version: '2.4.0');
      Map<String, Object?> one(String type, Object value, {String op = 'eq'}) => {
            'device_conditions': {
              'match': 'all',
              'conditions': [
                type == 'app_version' ? {'type': type, 'op': op, 'value': value} : {'type': type, 'values': value},
              ],
            },
          };
      kit.server.publish(titled(1, place: 'p1'), delivery: one('app_version', '2.4.0', op: 'gte'));
      kit.server.publish(titled(2, place: 'p2'), delivery: one('app_version', '2.4.1', op: 'gte'));
      kit.server.publish(titled(3, place: 'p3'), delivery: one('app_version', '2.4', op: 'lte'));
      kit.server.publish(titled(4, place: 'p4'), delivery: one('app_version', '2.3.9', op: 'lte'));
      kit.server.publish(titled(5, place: 'p5'), delivery: one('app_language', ['en']));
      kit.server.publish(titled(6, place: 'p6'), delivery: one('app_language', ['fr']));
      kit.server.publish(titled(7, place: 'p7'), delivery: one('phone_language', ['en-US']));
      kit.server.publish(titled(8, place: 'p8'), delivery: one('phone_language', ['yo']));
      await kit.launch();
      await tester.pumpWidget(kit.app([for (var n = 1; n <= 8; n++) ClikgatePlace('p$n')]));
      await kit.settle(const Duration(seconds: 2));
      expect(titles(tester), ['Title 1', 'Title 3', 'Title 5', 'Title 7']);
      await kit.end();
    });

    testWidgets('an app that says no version of its own meets no version condition', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(titled(1), delivery: {
          'device_conditions': {
            'match': 'all',
            'conditions': [
              {'type': 'app_version', 'op': 'gte', 'value': '0.0.1'},
            ],
          },
        });
      });
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
    });
  });

  group('starts and ends come by the clock', () {
    testWidgets('a message leaves at the moment its signed end passes, with no word from the server', (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(titled(1, notAfter: t0 + 60)));
      await kit.settle(const Duration(seconds: 55));
      expect(find.byType(MessageSurface), findsOneWidget, reason: 'before its end');
      await kit.settle(const Duration(seconds: 4));
      expect(find.byType(MessageSurface), findsNothing, reason: 'its end has passed');
      expect(kit.server.calls('manifest'), hasLength(1));
      await kit.end();
    });

    testWidgets('a message appears at the moment its signed start comes, with no word from the server', (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(titled(1, notBefore: t0 + 60)));
      expect(find.byType(MessageSurface), findsNothing);
      await kit.settle(const Duration(seconds: 55));
      expect(find.byType(MessageSurface), findsNothing, reason: 'before its start');
      await kit.settle(const Duration(seconds: 5));
      // A few frames to draw it
      await kit.settle();
      expect(find.byType(MessageSurface), findsOneWidget, reason: 'its start has come');
      expect(kit.server.calls('manifest'), hasLength(1));
      await kit.end();
    });

    testWidgets('a message leaves when its schedule ends and another appears when its schedule starts', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(titled(1, schedule: {'ends_at': at(60)}));
        kit.server.publish(titled(2, place: 'two', schedule: {'starts_at': at(90)}));
      }, children: const [ClikgatePlace('home_top'), ClikgatePlace('two')]);
      expect(titles(tester), ['Title 1']);
      await kit.settle(const Duration(seconds: 55));
      expect(titles(tester), ['Title 1']);
      await kit.settle(const Duration(seconds: 6));
      expect(titles(tester), isEmpty, reason: 'the schedule of the first has ended');
      await kit.settle(const Duration(seconds: 25));
      expect(titles(tester), isEmpty, reason: 'the second hasn\'t started');
      await kit.settle(const Duration(seconds: 6));
      await kit.settle();
      expect(titles(tester), ['Title 2']);
      expect(kit.server.calls('manifest'), hasLength(1));
      await kit.end();
    });

    testWidgets('a message appears when the hour its schedule allows begins in its time zone', (tester) async {
      final kit = HubKit.make(tester);
      // Half past five in Kolkata when the test starts: six o'clock there comes 30 minutes in
      kit.host.zones['Asia/Kolkata'] = 19800;
      kit.server.manifest['refresh_seconds'] = 3600;
      kit.server.publish(titled(1, schedule: {'hours_from': 6, 'hours_to': 7, 'timezone': 'Asia/Kolkata'}));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsNothing);
      await kit.settle(const Duration(minutes: 29));
      expect(find.byType(MessageSurface), findsNothing, reason: 'before six there');
      await kit.settle(const Duration(minutes: 1));
      await kit.settle();
      expect(find.byType(MessageSurface), findsOneWidget, reason: 'six o\'clock has come there');
      expect(kit.server.calls('manifest'), hasLength(1));
      await kit.end();
    });

    testWidgets('a message leaves when the hours its schedule allows are over in its time zone', (tester) async {
      final kit = HubKit.make(tester);
      kit.host.zones['Asia/Kolkata'] = 19800;
      kit.server.manifest['refresh_seconds'] = 3600;
      kit.server.publish(titled(1, schedule: {'hours_from': 5, 'hours_to': 6, 'timezone': 'Asia/Kolkata'}));
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(find.byType(MessageSurface), findsOneWidget);
      await kit.settle(const Duration(minutes: 29));
      expect(find.byType(MessageSurface), findsOneWidget, reason: 'before six there');
      await kit.settle(const Duration(minutes: 1));
      await kit.settle();
      expect(find.byType(MessageSurface), findsNothing, reason: 'six o\'clock has come there');
      await kit.end();
    });

    testWidgets('while the app is away nothing is looked at; when it is back, what ended is gone', (tester) async {
      final kit = await launched(tester, (kit) => kit.server.publish(titled(1, notAfter: t0 + 60)));
      expect(find.byType(MessageSurface), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await kit.settle();
      await kit.settle(const Duration(minutes: 10));
      expect(kit.server.calls('manifest'), hasLength(1), reason: 'nothing is asked for while the app is away');
      // Nothing was looked at: what was drawn stays as it was until the app is back
      expect(find.byType(MessageSurface), findsOneWidget);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await kit.settle(const Duration(seconds: 1));
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
    });
  });

  group('what the manifest says', () {
    testWidgets('a message that left the manifest leaves the screen at the next manifest', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(titled(1));
        kit.server.publish(titled(2, place: 'two'));
      }, children: const [ClikgatePlace('home_top'), ClikgatePlace('two')]);
      expect(titles(tester), ['Title 1', 'Title 2']);
      kit.server.messages.removeWhere((entry) => entry['id'] == messageId(1));
      kit.server.revise();
      await kit.settle(const Duration(seconds: 5));
      expect(titles(tester), ['Title 1', 'Title 2'], reason: 'until the phone asks again');
      await kit.refresh();
      expect(titles(tester), ['Title 2']);
      await kit.end();
    });

    testWidgets('"Pause all" takes everything down until the manifest says active again', (tester) async {
      final kit = await launched(tester, (kit) {
        kit.server.publish(titled(1));
        kit.server.publish(titled(2, format: 'dialog'));
      });
      expect(find.byType(MessageSurface), findsNWidgets(2));
      expect(kit.runtime.overlay.up, isNotNull);
      kit.server.manifest
        ..['active'] = false
        ..['reason'] = 'paused';
      kit.server.revise();
      await kit.refresh();
      expect(find.byType(MessageSurface), findsNothing);
      expect(kit.runtime.overlay.up, isNull);
      expect(kit.runtime.gate.isActive, isTrue, reason: 'it keeps asking for the manifest');
      // Another page with the place: it asks anew
      await tester.pumpWidget(KeyedSubtree(key: UniqueKey(), child: kit.app(const [ClikgatePlace('home_top'), Text('again')])));
      await kit.settle(const Duration(seconds: 30));
      expect(find.byType(MessageSurface), findsNothing);
      kit.server.manifest
        ..['active'] = true
        ..['reason'] = null;
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 2));
      expect(titles(tester), contains('Title 1'));
      await kit.end();
    });

    for (final reason in ['unavailable', 'something_new']) {
      testWidgets('"$reason" puts the add-on to sleep', (tester) async {
        final kit = await launched(tester, (kit) => kit.server.publish(titled(1)));
        expect(find.byType(MessageSurface), findsOneWidget);
        kit.server.manifest
          ..['active'] = false
          ..['reason'] = reason;
        kit.server.revise();
        await kit.refresh();
        expect(find.byType(MessageSurface), findsNothing);
        expect(kit.runtime.gate.isActive, isFalse);
        final asked = kit.server.calls('manifest').length;
        await kit.settle(const Duration(minutes: 10));
        expect(kit.server.calls('manifest'), hasLength(asked), reason: 'asleep, it asks for nothing');
        await kit.end();
      });
    }
  });
}
