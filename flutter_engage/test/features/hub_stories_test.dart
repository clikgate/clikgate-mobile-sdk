import 'dart:io';
import 'dart:typed_data';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/gate/host.dart';
import 'package:clikgate_engage/src/story/circles.dart';
import 'package:clikgate_engage/src/story/host.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hub_kit.dart';

const List<Widget> _page = [ClikgatePlace(storyPlace), Text('the app')];

/// A picture as a message's signed `assets` names it, with the file's bytes.
(Map<String, Object?>, Uint8List, String) _picture({String id = 'ias_01JFIXTURESQUARE0000000000'}) {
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

/// What the circles of the screen say to a screen reader, in their order.
List<String> circles(WidgetTester tester) => [
      for (final label in spoken(tester))
        if (label.startsWith('Story: ')) label,
    ];

/// The heading of the story part that is up.
String? partUp(WidgetTester tester) {
  for (final label in spoken(tester)) {
    if (label.contains(' part ')) return label;
  }
  return null;
}

Future<HubKit> _launched(WidgetTester tester, void Function(HubKit kit) publish,
    {List<Widget> children = _page, String appName = ''}) async {
  final kit = HubKit.make(tester);
  kit.host.answer = HostFacts(
    platform: 'android',
    identifier: 'com.example.app',
    durable: '/durable',
    cache: '/cache',
    model: 'Test Phone 1',
    system: '15',
    name: appName,
  );
  publish(kit);
  await kit.launch();
  await tester.pumpWidget(kit.app(children));
  await kit.settle(const Duration(seconds: 2));
  return kit;
}

Future<void> _tapCircle(WidgetTester tester, HubKit kit, String label) async {
  await tester.tap(find.bySemanticsLabel(RegExp('^Story: ${RegExp.escape(label)}, ')));
  await kit.settle();
}

/// Lets the events go out.
Future<void> _flush(HubKit kit) => kit.settle(const Duration(seconds: 3));

void main() {
  group('the manifest', () {
    testWidgets('a story is read whole from its signed text, and every manifest call asks for layout version 2',
        (tester) async {
      final kit = await _launched(tester, (kit) => kit.server.publish(storyDoc(1)));
      final calls = kit.server.calls('manifest');
      expect(calls, isNotEmpty);
      for (final call in calls) {
        expect(call.headers['Clikgate-Layout-Schema'], '2');
      }
      final entry = kit.features.manifest.catalog!.entry(messageId(1))!;
      expect([for (final part in entry.story!.parts) part.id], ['p1', 'p2']);
      expect(entry.overlay, isTrue, reason: 'a story is over the screen, like a pop-up');
      expect(entry.ref.placeKey, isNull);
      expect(entry.place, storyPlace, reason: 'its circle\'s place');
      expect(kit.server.eventsOf('inapp_render_skipped'), isEmpty);
      await kit.end();
    });

    testWidgets('a story whose signed text was changed anywhere is left out whole', (tester) async {
      final kit = await _launched(tester, (kit) {
        final doc = storyDoc(1);
        final listed = entry(doc, [kit.server.live]);
        // The second part's heading names another text: the signature covers it, so nothing of the story is used
        listed['signed'] = (listed['signed']! as String).replaceFirst('"t_p2"', '"t_p1"');
        (kit.server.manifest['messages'] as List<Object?>).add(listed);
        kit.server.revise();
      });
      expect(kit.features.manifest.catalog!.entry(messageId(1)), isNull);
      expect(find.byType(StoryCircles), findsNothing);
      await _flush(kit);
      expect(kit.server.eventsOf('inapp_render_skipped', ['reason']), ['${messageId(1)} signature_invalid']);
      await kit.end();
    });

    testWidgets('a part with more than one button leaves the story out, reported', (tester) async {
      final kit = await _launched(tester, (kit) {
        kit.server.publish(storyDoc(1, parts: [
          storyPart('p1', children: [
            {'id': 'a', 'type': 'button', 'text': 't_go', 'action': {'type': 'close'}},
            {'id': 'b', 'type': 'button', 'text': 't_go', 'action': {'type': 'close'}},
          ]),
        ]));
      });
      expect(kit.features.manifest.catalog!.entry(messageId(1)), isNull);
      await _flush(kit);
      expect(kit.server.eventsOf('inapp_render_skipped', ['reason']), ['${messageId(1)} limit_exceeded']);
      await kit.end();
    });
  });

  group('circles', () {
    testWidgets('show in their place, not seen first then by priority, each read as a story not seen', (tester) async {
      final kit = await _launched(tester, (kit) {
        kit.server.publish(storyDoc(1, label: 'Low'), delivery: {'priority': 'low'});
        kit.server.publish(storyDoc(2, label: 'High'), delivery: {'priority': 'high'});
        kit.server.publish(storyDoc(3, label: 'Normal'));
      });
      expect(find.byType(StoryCircles), findsOneWidget);
      expect(circles(tester), ['Story: High, not seen', 'Story: Normal, not seen', 'Story: Low, not seen']);
      // Each circle is a target of at least 44 by 44
      final circle = tester.getSize(find.bySemanticsLabel('Story: High, not seen'));
      expect(circle.width, greaterThanOrEqualTo(44));
      expect(circle.height, greaterThanOrEqualTo(44));
      // Showing circles is no view of anything
      await _flush(kit);
      expect(kit.server.eventsOf('inapp_view'), isEmpty);
      expectNothingEscaped(tester);
      await kit.end();
    });

    testWidgets('a place shows its stories alone, and at most eight', (tester) async {
      tester.view.physicalSize = const Size(390 * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final kit = await _launched(tester, (kit) {
        for (var n = 1; n <= 10; n++) {
          kit.server.publish(storyDoc(n, label: 'S$n'));
        }
        kit.server.publish(messageDoc(20, place: storyPlace));
      });
      final row = tester.widget<StoryCircles>(find.byType(StoryCircles)).row;
      expect(row.circles, hasLength(8));
      expect(find.text('Welcome'), findsNothing, reason: 'the card made for the same place isn\'t shown beside them');
      // The row slides sideways
      final before = tester.getTopLeft(find.bySemanticsLabel('Story: S3, not seen')).dx;
      await tester.drag(find.byType(StoryCircles), const Offset(-120, 0));
      await kit.settle();
      expect(tester.getTopLeft(find.bySemanticsLabel('Story: S3, not seen')).dx, lessThan(before - 60));
      await kit.end();
    });

    testWidgets('in an app written from the right the row starts at the right', (tester) async {
      final kit = await _launched(tester, (kit) {
        kit.server.publish(storyDoc(1, label: 'First'), delivery: {'priority': 'high'});
        kit.server.publish(storyDoc(2, label: 'Second'));
      });
      final width = tester.view.physicalSize.width / tester.view.devicePixelRatio;
      expect(tester.getCenter(find.bySemanticsLabel('Story: First, not seen')).dx, lessThan(width / 2));
      ClikgateMessages.setLanguage(const Locale('ar'));
      await kit.settle();
      final first = tester.getCenter(find.bySemanticsLabel('Story: First, not seen')).dx;
      expect(first, greaterThan(width / 2));
      expect(tester.getCenter(find.bySemanticsLabel('Story: Second, not seen')).dx, lessThan(first));
      await kit.end();
    });

    testWidgets('a place without stories to show takes no room at all', (tester) async {
      final kit = await _launched(tester, (kit) {
        // A story for another place, and one only a trigger brings
        kit.server.publish(storyDoc(1, place: 'elsewhere'));
        kit.server.publish(storyDoc(2, place: null, trigger: {'type': 'screen_view', 'screen': 'wallet'}));
      });
      expect(find.byType(StoryCircles), findsNothing);
      expect(tester.getSize(find.byType(ClikgatePlace, skipOffstage: false)).height, 0);
      await kit.end();
    });

    testWidgets('a circle shows only once every picture of every part is stored and verified', (tester) async {
      final (assets, bytes, sha) = _picture();
      final kit = await _launched(tester, (kit) {
        kit.server.publish(storyDoc(1, assets: assets, parts: [
          storyPart('p1'),
          storyPart('p2', children: [
            {'id': 'pic', 'type': 'image', 'asset_id': 'ias_01JFIXTURESQUARE0000000000', 'alt': 't_alt', 'style': {'width': 120, 'height': 120}},
          ]),
        ], words: {'t_alt': 'A picture'}));
      });
      // The server doesn't have the second part's picture yet
      expect(find.byType(StoryCircles), findsNothing);
      expect(tester.getSize(find.byType(ClikgatePlace, skipOffstage: false)).height, 0);
      kit.server.files[sha] = bytes;
      await kit.settle(const Duration(seconds: 50));
      for (var i = 0; i < 150 && find.byType(StoryCircles).evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      }
      expect(find.byType(StoryCircles), findsOneWidget);
      // No picture is named for the circle and the first part has none: the label's first letter is drawn
      expect(tester.widget<StoryCircles>(find.byType(StoryCircles)).row.circles.single.picture, isNull);
      await kit.end();
    });

    testWidgets('a circle\'s picture is the one the story names, else the first of the part it names', (tester) async {
      final (assets, bytes, sha) = _picture();
      final image = {'id': 'pic', 'type': 'image', 'asset_id': 'ias_01JFIXTURESQUARE0000000000', 'alt': 't_alt', 'style': {'width': 120, 'height': 120}};
      final kit = HubKit.make(tester);
      kit.server.files[sha] = bytes;
      kit.server.publish(storyDoc(1, label: 'Own', assets: assets, thumbnail: {'asset_id': 'ias_01JFIXTURESQUARE0000000000'}));
      kit.server.publish(storyDoc(2,
          label: 'Part',
          assets: assets,
          thumbnail: {'part': 'p2'},
          parts: [storyPart('p1'), storyPart('p2', children: [image])],
          words: {'t_alt': 'A picture'}));
      await kit.launch();
      await tester.pumpWidget(kit.app(_page));
      // A picture is decoded in real time: the test's clock moves in small steps meanwhile
      for (var i = 0; i < 200; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
        await tester.pump(const Duration(milliseconds: 5));
        if (find.byType(StoryCircles).evaluate().isNotEmpty && (kit.runtime.memory?.bytesOf('$sha:120x120') ?? 0) > 0) break;
      }
      final row = tester.widget<StoryCircles>(find.byType(StoryCircles)).row;
      expect([for (final circle in row.circles) circle.picture?.sha256], [sha, sha]);
      // Decoded for the circle (never larger than the file's own 120), in the add-on's own image memory
      expect(kit.runtime.memory!.bytesOf('$sha:120x120'), greaterThan(0));
      expectNothingEscaped(tester);
      await kit.end();
    });

    testWidgets('a story opened turns grey and moves after the ones not seen; a new version is not seen again',
        (tester) async {
      final kit = await _launched(tester, (kit) {
        kit.server.publish(storyDoc(1, label: 'First'), delivery: {'priority': 'high'});
        kit.server.publish(storyDoc(2, label: 'Second'));
      });
      expect(circles(tester), ['Story: First, not seen', 'Story: Second, not seen']);
      await _tapCircle(tester, kit, 'First');
      expect(kit.runtime.stories.current?.messageId, messageId(1));
      kit.runtime.stories.dismiss(StoryHost.closed);
      await kit.settle();
      expect(circles(tester), ['Story: Second, not seen', 'Story: First, seen']);
      // Remembered across launches
      await kit.end();
      await kit.launch();
      await tester.pumpWidget(kit.app(_page));
      await kit.settle(const Duration(seconds: 2));
      expect(circles(tester), ['Story: Second, not seen', 'Story: First, seen']);
      // A new version is a new story to this person
      kit.server.messages.removeAt(0);
      kit.server.publish(storyDoc(1, label: 'First', version: 2), delivery: {'priority': 'high'});
      await kit.refresh();
      await kit.settle();
      expect(circles(tester), ['Story: First, not seen', 'Story: Second, not seen']);
      await kit.end();
    });
  });

  group('a story opened from its circle', () {
    testWidgets('is one view; each part\'s reach and where it was closed are reported, never a dismissal',
        (tester) async {
      final kit = await _launched(tester, (kit) => kit.server.publish(storyDoc(1)));
      await _tapCircle(tester, kit, 'Offers');
      expect(partUp(tester), 'Offers part p1');
      await kit.settle(const Duration(seconds: 2));
      await tester.pump(const Duration(seconds: 4));
      await kit.settle();
      expect(partUp(tester), 'Offers part p2');
      await tester.tap(find.bySemanticsLabel('Close'));
      await kit.settle();
      expect(kit.runtime.stories.showing, isFalse);
      await _flush(kit);
      final id = messageId(1);
      expect(kit.server.eventsOf('inapp_view'), [id]);
      expect(kit.server.eventsOf('inapp_story_part_view', ['slide_id']), ['$id p1', '$id p2']);
      expect(kit.server.eventsOf('inapp_story_close', ['slide_id']), ['$id p2']);
      expect(kit.server.eventsOf('inapp_story_complete'), isEmpty);
      expect(kit.server.eventsOf('inapp_dismiss'), isEmpty);
      await kit.end();
    });

    testWidgets('watched to its end is reported as watched, and the next story not seen opens after it',
        (tester) async {
      final kit = await _launched(tester, (kit) {
        kit.server.publish(storyDoc(1, label: 'A', parts: [storyPart('a1', seconds: 3)]), delivery: {'priority': 'high'});
        kit.server.publish(storyDoc(2, label: 'B', parts: [storyPart('b1', seconds: 3)]));
      });
      await _tapCircle(tester, kit, 'A');
      expect(kit.runtime.stories.current?.messageId, messageId(1));
      await tester.pump(const Duration(seconds: 3));
      await kit.settle();
      expect(kit.runtime.stories.current?.messageId, messageId(2), reason: 'the next one of the row not seen yet');
      await tester.pump(const Duration(seconds: 3));
      await kit.settle();
      expect(kit.runtime.stories.showing, isFalse);
      await _flush(kit);
      expect(kit.server.eventsOf('inapp_story_complete'), [messageId(1), messageId(2)]);
      expect(kit.server.eventsOf('inapp_view'), [messageId(1), messageId(2)], reason: 'each story opened is a view');
      expect(kit.server.eventsOf('inapp_dismiss'), isEmpty);
      await kit.end();
    });

    testWidgets('a story that is up leaves when its message is taken out of what is published', (tester) async {
      final kit = await _launched(tester, (kit) {
        kit.server.publish(storyDoc(1, label: 'A', parts: [storyPart('a1', seconds: 15), storyPart('a2', seconds: 15)]));
        kit.server.publish(storyDoc(2, label: 'B'));
      });
      await _tapCircle(tester, kit, 'A');
      expect(kit.runtime.stories.current?.messageId, messageId(1));
      // Something else changes: the story stays, and goes on
      kit.server.messages.removeWhere((entry) => entry['id'] == messageId(2));
      kit.server.revise();
      await kit.refresh();
      expect(kit.runtime.stories.current?.messageId, messageId(1), reason: 'its own message is as it was');
      // The team stops it while the person watches
      kit.server.messages.clear();
      kit.server.revise();
      await kit.refresh();
      await kit.settle();
      expect(kit.runtime.stories.showing, isFalse);
      expect(partUp(tester), isNull);
      await kit.end();
    });

    testWidgets('a story that is up leaves when a new version of it is published', (tester) async {
      final kit = await _launched(tester, (kit) {
        kit.server.publish(storyDoc(1, label: 'A', parts: [storyPart('a1', seconds: 15), storyPart('a2', seconds: 15)]));
      });
      await _tapCircle(tester, kit, 'A');
      expect(kit.runtime.stories.current?.messageId, messageId(1));
      kit.server.messages.clear();
      kit.server.publish(storyDoc(1, label: 'A', version: 2, parts: [storyPart('a1', seconds: 15), storyPart('a3', seconds: 15)]));
      await kit.refresh();
      await kit.settle();
      expect(kit.runtime.stories.showing, isFalse, reason: 'no part of the old version is drawn beside the new one');
      expect(circles(tester), ['Story: A, not seen']);
      await kit.end();
    });

    testWidgets('the story that follows is not opened once its message was taken out of what is published',
        (tester) async {
      final kit = await _launched(tester, (kit) {
        kit.server.publish(storyDoc(1, label: 'A', parts: [storyPart('a1', seconds: 3)]), delivery: {'priority': 'high'});
        kit.server.publish(storyDoc(2, label: 'B', parts: [storyPart('b1', seconds: 3)]));
      });
      await _tapCircle(tester, kit, 'A');
      expect(kit.runtime.stories.current?.messageId, messageId(1));
      kit.server.messages.removeWhere((entry) => entry['id'] == messageId(2));
      kit.server.revise();
      await kit.refresh();
      expect(kit.runtime.stories.current?.messageId, messageId(1));
      await tester.pump(const Duration(seconds: 3));
      await kit.settle();
      expect(kit.runtime.stories.showing, isFalse, reason: 'the row has ended: the story after this one is no more');
      expect(partUp(tester), isNull);
      await _flush(kit);
      expect(kit.server.eventsOf('inapp_view'), [messageId(1)]);
      await kit.end();
    });

    testWidgets('has a header with the app\'s name and the story\'s label, and a close button of 44 or more',
        (tester) async {
      final kit = await _launched(tester, (kit) => kit.server.publish(storyDoc(1, label: 'Offers')), appName: 'Wallet');
      await _tapCircle(tester, kit, 'Offers');
      expect(find.descendant(of: find.byType(StoryFrame), matching: find.text('Wallet')), findsOneWidget);
      expect(find.descendant(of: find.byType(StoryFrame), matching: find.text('Offers')), findsOneWidget);
      final close = tester.getSize(find.bySemanticsLabel('Close'));
      expect(close.width, greaterThanOrEqualTo(44));
      expect(close.height, greaterThanOrEqualTo(44));
      // Parts move on by themselves: no next or back button
      expect(find.bySemanticsLabel('Next'), findsNothing);
      // A tap on the close button is the button's, never a tap on the story
      await tester.tap(find.bySemanticsLabel('Close'));
      await kit.settle();
      expect(kit.runtime.stories.showing, isFalse);
      await kit.end();
    });

    testWidgets('with animations off parts stay, and next and back buttons are there for a screen reader',
        (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final kit = await _launched(tester, (kit) => kit.server.publish(storyDoc(1)));
      await _tapCircle(tester, kit, 'Offers');
      expect(partUp(tester), 'Offers part p1');
      await tester.pump(const Duration(seconds: 20));
      await kit.settle();
      expect(partUp(tester), 'Offers part p1', reason: 'it never moves on by itself');
      expect(find.bySemanticsLabel('Next'), findsOneWidget);
      expect(find.bySemanticsLabel('Back'), findsOneWidget);
      final next = tester.getSize(find.bySemanticsLabel('Next'));
      expect(next.width, greaterThanOrEqualTo(44));
      tester.semantics.tap(find.semantics.byLabel('Next'));
      await kit.settle();
      expect(partUp(tester), 'Offers part p2');
      tester.semantics.tap(find.semantics.byLabel('Back'));
      await kit.settle();
      expect(partUp(tester), 'Offers part p1');
      kit.runtime.stories.dismiss(StoryHost.closed);
      await kit.settle();
      await kit.end();
    });

    testWidgets('a tap on a part\'s button is reported with the part and the button', (tester) async {
      final kit = await _launched(tester, (kit) {
        kit.server.publish(storyDoc(1, parts: [
          storyPart('p1', children: [
            {'id': 'go', 'type': 'button', 'text': 't_go', 'action': {'type': 'close'}},
          ]),
        ]));
      });
      await _tapCircle(tester, kit, 'Offers');
      await tester.tap(find.bySemanticsLabel('Go'));
      await kit.settle();
      expect(kit.runtime.stories.showing, isFalse);
      await _flush(kit);
      expect(kit.server.eventsOf('inapp_tap', ['slide_id', 'button_id', 'action_type']),
          ['${messageId(1)} p1 go close']);
      await kit.end();
    });

    testWidgets('counts against no pop-up limit', (tester) async {
      final kit = await _launched(tester, (kit) {
        kit.server.manifest['settings'] = {
          'limits': {'per_day': 50, 'per_week': 200, 'overlays_per_session': 1},
        };
        kit.server.publish(storyDoc(1));
        kit.server.publish(messageDoc(2, format: 'dialog', trigger: {'type': 'screen_view', 'screen': 'wallet'}));
      });
      await _tapCircle(tester, kit, 'Offers');
      kit.runtime.stories.dismiss(StoryHost.closed);
      await kit.settle();
      ClikgateMessages.setScreen('wallet');
      await kit.settle();
      expect(kit.runtime.overlay.up?.session.ref.messageId, messageId(2), reason: 'the session\'s one pop-up is still free');
      await kit.end();
    });
  });

  group('a story that opens by itself', () {
    testWidgets('opens on its trigger and counts like a pop-up; one without a trigger never opens by itself',
        (tester) async {
      final kit = await _launched(tester, (kit) {
        kit.server.manifest['settings'] = {
          'limits': {'per_day': 50, 'per_week': 200, 'overlays_per_session': 1},
        };
        // Made for circles only: it never comes up by itself, at the app's opening either
        kit.server.publish(storyDoc(1, label: 'Circle'));
        kit.server.publish(storyDoc(2, place: null, label: 'Wallet', trigger: {'type': 'screen_view', 'screen': 'wallet'}));
        kit.server.publish(messageDoc(3, format: 'dialog', trigger: {'type': 'screen_view', 'screen': 'shop'}));
      });
      expect(kit.runtime.stories.showing, isFalse);
      ClikgateMessages.setScreen('wallet');
      await kit.settle();
      expect(kit.runtime.stories.current?.messageId, messageId(2));
      kit.runtime.stories.dismiss(StoryHost.closed);
      await kit.settle();
      ClikgateMessages.setScreen('shop');
      await kit.settle();
      expect(kit.runtime.overlay.up, isNull, reason: 'the story used the session\'s one pop-up');
      await kit.end();
    });

    testWidgets('never on a quiet screen, and a quiet screen closes one a trigger opened', (tester) async {
      final kit = await _launched(tester, (kit) {
        kit.server.publish(storyDoc(1, place: null, trigger: {'type': 'screen_view', 'screen': 'login'}));
        kit.server.publish(storyDoc(2, place: null, trigger: {'type': 'screen_view', 'screen': 'wallet'}));
      });
      ClikgateMessages.setScreen('login');
      await kit.settle();
      expect(kit.runtime.stories.showing, isFalse);
      ClikgateMessages.setScreen('wallet');
      await kit.settle();
      expect(kit.runtime.stories.current?.messageId, messageId(2));
      ClikgateMessages.setScreen('payment');
      await kit.settle();
      expect(kit.runtime.stories.showing, isFalse);
      await kit.end();
    });

    testWidgets('a quiet screen leaves a story the person opened from its circle', (tester) async {
      final kit = await _launched(tester, (kit) => kit.server.publish(storyDoc(1)));
      await _tapCircle(tester, kit, 'Offers');
      ClikgateMessages.setScreen('payment');
      await kit.settle();
      expect(kit.runtime.stories.current?.messageId, messageId(1));
      kit.runtime.stories.dismiss(StoryHost.closed);
      await kit.settle();
      await kit.end();
    });

    testWidgets('waits for every picture of every part', (tester) async {
      final (assets, bytes, sha) = _picture();
      final kit = await _launched(tester, (kit) {
        kit.server.publish(storyDoc(1, place: null, assets: assets, trigger: {'type': 'screen_view', 'screen': 'wallet'}, parts: [
          storyPart('p1'),
          storyPart('p2', children: [
            {'id': 'pic', 'type': 'image', 'asset_id': 'ias_01JFIXTURESQUARE0000000000', 'alt': 't_alt', 'style': {'width': 120, 'height': 120}},
          ]),
        ], words: {'t_alt': 'A picture'}));
      });
      ClikgateMessages.setScreen('wallet');
      await kit.settle();
      expect(kit.runtime.stories.showing, isFalse);
      kit.server.files[sha] = bytes;
      await kit.settle(const Duration(seconds: 61));
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      ClikgateMessages.setScreen('home');
      await kit.settle();
      ClikgateMessages.setScreen('wallet');
      for (var i = 0; i < 40 && !kit.runtime.stories.covering; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(kit.runtime.stories.current?.messageId, messageId(1));
      kit.runtime.stories.dismiss(StoryHost.closed);
      await kit.settle();
      await kit.end();
    });

    testWidgets('messages switched off in the app\'s code take a story down', (tester) async {
      final kit = await _launched(tester, (kit) => kit.server.publish(storyDoc(1)));
      await _tapCircle(tester, kit, 'Offers');
      expect(kit.runtime.stories.covering, isTrue);
      ClikgateMessages.setEnabled(false);
      await kit.settle();
      expect(kit.runtime.stories.showing, isFalse);
      expect(find.byType(StoryCircles), findsNothing);
      await kit.end();
    });

    testWidgets('a story shown only to tablets is not offered on a phone, and the other way round', (tester) async {
      // A phone: 390 by 844 logical pixels
      tester.view.display.size = const Size(1170, 2532);
      tester.view.display.devicePixelRatio = 3;
      addTearDown(tester.view.display.reset);
      final kit = await _launched(tester, (kit) {
        kit.server.publish(storyDoc(1, label: 'Tablets'), delivery: {
          'device_conditions': {
            'match': 'all',
            'conditions': [
              {'type': 'device', 'values': ['tablet']},
            ],
          },
        });
        kit.server.publish(storyDoc(2, label: 'Phones'), delivery: {
          'device_conditions': {
            'match': 'all',
            'conditions': [
              {'type': 'device', 'values': ['tablet'], 'negate': true},
            ],
          },
        });
      });
      expect(circles(tester), ['Story: Phones, not seen']);
      await kit.end();
      // A tablet: its shorter side 800, whatever the app's window is
      tester.view.display.size = const Size(2400, 3600);
      await kit.launch();
      await tester.pumpWidget(kit.app(_page));
      await kit.settle(const Duration(seconds: 2));
      expect(circles(tester), ['Story: Tablets, not seen']);
      await kit.end();
    });
  });
}
