import 'dart:async';
import 'dart:convert';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/features/features.dart';
import 'package:clikgate_engage/src/host/overlay.dart';
import 'package:clikgate_engage/src/runtime/runtime.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/view/guarded.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hub_kit.dart';

/// "Preview on my phone" and "Show now": what a paired preview phone shows, what it sends back, and that
/// nothing from the network makes a phone a preview phone or stops it being one.
void main() {
  const page = [ClikgatePlace('home_top'), Text('the app')];
  final fingerprint = 'ab' * 32;
  const day = Duration(days: 1);

  String? upNow(HubKit kit) => kit.runtime.overlay.up?.session.ref.messageId;

  int nowSeconds(WidgetTester tester) => MsgClock.wallMs() ~/ 1000;

  /// Moves the phone's date [by] (the add-on's clock of seconds on screen doesn't move).
  void dateMoves(WidgetTester tester, Duration by) {
    final shift = MsgClock.wallMs() - tester.binding.clock.now().millisecondsSinceEpoch + by.inMilliseconds;
    MsgClock.wallMs = () => tester.binding.clock.now().millisecondsSinceEpoch + shift;
  }

  /// A launch of an app given the test signing key too, with an SDK key of [mode].
  Future<void> launchAs(HubKit kit, WidgetTester tester, String mode) async {
    kit.core.sdkKey = 'cg_sdk_${mode}_abc';
    kit.server.manifest['mode'] = mode;
    kit.log = freshStart();
    ErrorNet.remove();
    MsgClock.micros = () => tester.binding.clock.now().microsecondsSinceEpoch;
    MsgClock.wallMs = () => tester.binding.clock.now().millisecondsSinceEpoch;
    kit.core.on = true;
    kit.runtime = MessagesRuntime(core: kit.core, host: kit.host, files: kit.files, transport: () => kit.server.transport);
    MessagesRuntime.instance = kit.runtime;
    MessagesRuntime.install = Features.install;
    Features.of(kit.runtime);
    kit.runtime.attach([kit.server.live.text(), kit.server.backup.text(), kit.server.test.text()], later: false);
    await tester.pump();
  }

  Future<void> screen(HubKit kit, String name) async {
    ClikgateMessages.setScreen(name);
    await kit.settle();
  }

  Future<void> pair(HubKit kit) async {
    expect(await kit.pairAnswering('K7P2QX'), isTrue);
    await kit.settle();
    expect(kit.runtime.gate.isPaired, isTrue);
  }

  /// The app launched with [page] on screen and, when [paired], this phone paired.
  Future<HubKit> started(WidgetTester tester, {bool paired = true, bool published = true}) async {
    final kit = HubKit.make(tester);
    await kit.launch(published: published);
    await tester.pumpWidget(kit.app(page));
    await kit.settle();
    if (paired) await pair(kit);
    return kit;
  }

  /// A preview of message [n] signed for the phone [device] (this phone's own by default), and the dashboard
  /// asking for it to be shown now.
  Map<String, Object?> preview(HubKit kit, WidgetTester tester, int n,
      {String format = 'dialog', String? device, bool showNow = true, Map<String, Object?>? translations}) {
    final listed = kit.server.publish(
      messageDoc(n,
          format: format,
          preview: {'device': device ?? kit.runtime.gate.previewId},
          notAfter: nowSeconds(tester) + 3600,
          translations: translations),
      delivery: {'preview': true, 'fingerprint': fingerprint},
    );
    if (showNow) kit.server.manifest['show_now'] = {'message_id': messageId(n), 'mode': 'preview'};
    kit.server.revise();
    return listed;
  }

  /// Lets work that needs real time (a picture being made) arrive, with frames in between.
  Future<void> settleReal(WidgetTester tester, HubKit kit, {int rounds = 8}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 200));
    }
    await kit.settle();
  }

  /// The `details` part of a picture sent to the dashboard, and whether a PNG went with it.
  (Map<String, Object?>, bool) pictureOf(Sent sent) {
    final text = latin1.decode(sent.body!);
    final details = RegExp(r'name="details"\r\n\r\n(.*?)\r\n--', dotAll: true).firstMatch(text)!.group(1)!;
    final png = text.contains('Content-Type: image/png\r\n\r\n\x89PNG');
    return ((jsonDecode(details) as Map<Object?, Object?>).cast<String, Object?>(), png);
  }

  group('a preview', () {
    testWidgets('signed for this phone comes up at once on a paired phone', (tester) async {
      final kit = await started(tester);
      preview(kit, tester, 1);
      await kit.refresh();
      expect(upNow(kit), messageId(1));
      expect(find.text('Preview'), findsNothing, reason: 'a preview carries no mark');
      expectNothingEscaped(tester);
      await kit.end();
    });

    testWidgets('made for a place sits in its place, and the note offers to show it here in a sheet', (tester) async {
      final kit = await started(tester);
      preview(kit, tester, 1, format: 'inline_card', translations: {'en': {...cardTexts, 't_title': 'Draft'}});
      await kit.refresh();
      await kit.settle(const Duration(seconds: 1));
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(spoken(tester), contains('Draft'));
      final note = kit.runtime.overlay.noted.value;
      expect(note, isNotNull);
      expect(note!.text, contains('home_top'));
      note.onAction();
      await kit.settle(const Duration(seconds: 1));
      expect(upNow(kit), messageId(1));
      expect(kit.runtime.overlay.up!.asked.shape, Presentation.previewSheet);
      await kit.end();
    });

    testWidgets('made for a place on the screen in front: the note names the screen and stays only briefly',
        (tester) async {
      final kit = HubKit.make(tester);
      await kit.launch();
      await tester.pumpWidget(kit.app(page, routeName: 'home'));
      await kit.settle();
      await pair(kit);
      preview(kit, tester, 1, format: 'inline_card');
      await kit.refresh();
      expect(find.byType(MessageSurface), findsOneWidget, reason: 'drawn in its place already');
      final note = kit.runtime.overlay.noted.value!;
      expect(note.text, 'This message appears on home (home_top)');
      expect(note.action, 'Show it here');
      expect(note.here, isTrue);
      expect(find.text(note.text), findsOneWidget);
      await kit.settle(const Duration(seconds: 2));
      expect(kit.runtime.overlay.noted.value, isNotNull);
      await kit.settle(const Duration(seconds: 2));
      expect(kit.runtime.overlay.noted.value, isNull, reason: 'gone 4 seconds after it came');
      expect(upNow(kit), isNull);
      await kit.end();
    });

    testWidgets('made for a place on another screen: the note names the screen it was seen on, and Show it here '
        'opens it in a sheet', (tester) async {
      final kit = HubKit.make(tester);
      await kit.launch();
      await tester.pumpWidget(kit.app(page, routeName: 'home'));
      await kit.settle();
      await pair(kit);
      // Another page on top: the page with the place stays in the tree under it
      unawaited(tester.state<NavigatorState>(find.byType(Navigator)).push(MaterialPageRoute<void>(
          settings: const RouteSettings(name: 'wallet'), builder: (_) => const Scaffold(body: Text('the wallet')))));
      await kit.settle();
      expect(find.byType(ClikgatePlace, skipOffstage: false), findsOneWidget);
      expect(kit.features.screens.screen, 'wallet');
      preview(kit, tester, 1, format: 'inline_card');
      await kit.refresh();
      expect(find.byType(MessageSurface), findsNothing);
      final note = kit.runtime.overlay.noted.value!;
      expect(note.text, 'This message appears on home (home_top)');
      expect(note.here, isFalse);
      await kit.settle(const Duration(seconds: 5));
      expect(kit.runtime.overlay.noted.value, isNotNull, reason: 'its place is elsewhere: it stays longer');
      await tester.tap(find.text('Show it here'));
      await kit.settle(const Duration(seconds: 1));
      expect(kit.runtime.overlay.noted.value, isNull);
      expect(upNow(kit), messageId(1));
      expect(kit.runtime.overlay.up!.asked.shape, Presentation.previewSheet);
      expect(find.byType(MessageSurface), findsOneWidget);
      await kit.end();
    });

    testWidgets('made for a place never seen on a named screen: the note names the place alone', (tester) async {
      final kit = await started(tester);
      preview(kit, tester, 1, format: 'inline_card');
      await kit.refresh();
      final note = kit.runtime.overlay.noted.value!;
      expect(note.text, 'This message appears in home_top');
      expect(note.action, 'Show it here');
      await kit.end();
    });

    testWidgets('the note grows with the phone\'s text size, up to twice its own', (tester) async {
      double scaleOf(String text) => tester.renderObject<RenderParagraph>(find.text(text)).textScaler.scale(10) / 10;
      final kit = await started(tester);
      preview(kit, tester, 1, format: 'inline_card');
      await kit.refresh();
      await kit.settle(const Duration(seconds: 1));
      final note = kit.runtime.overlay.noted.value!;
      expect(scaleOf(note.text), 1);
      tester.platformDispatcher.textScaleFactorTestValue = 1.5;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pump();
      expect(scaleOf(note.text), 1.5);
      expect(scaleOf(note.action), 1.5);
      tester.platformDispatcher.textScaleFactorTestValue = 4;
      await tester.pump();
      expect(scaleOf(note.text), 2);
      expect(tester.takeException(), isNull);
      await kit.end();
    });

    testWidgets('signed for another phone\'s preview ID is refused and never shown', (tester) async {
      final kit = await started(tester);
      preview(kit, tester, 1, device: 'ffffffffffffffffffffffffffffffff');
      preview(kit, tester, 2, format: 'inline_card', device: 'ffffffffffffffffffffffffffffffff', showNow: false);
      kit.server.manifest['show_now'] = {'message_id': messageId(1), 'mode': 'preview'};
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 8));
      expect(upNow(kit), isNull);
      expect(find.byType(MessageSurface), findsNothing);
      expect(kit.server.eventsOf('inapp_render_skipped', ['reason', 'detail']),
          containsAll(<String>['${messageId(1)} signature_invalid wrong_device', '${messageId(2)} signature_invalid wrong_device']));
      await kit.end();
    });

    testWidgets('on a phone that isn\'t paired is never shown, whatever "Show now" says', (tester) async {
      final kit = await started(tester, paired: false);
      final listed = kit.server.publish(
        messageDoc(1, format: 'dialog', preview: {'device': 'ffffffffffffffffffffffffffffffff'}, notAfter: nowSeconds(tester) + 3600),
        delivery: {'preview': true, 'fingerprint': fingerprint},
      );
      kit.server.publish(
        messageDoc(2, preview: {'device': 'ffffffffffffffffffffffffffffffff'}, notAfter: nowSeconds(tester) + 3600),
        delivery: {'preview': true, 'fingerprint': fingerprint},
      );
      for (final id in [listed['id'], messageId(2)]) {
        kit.server.manifest['show_now'] = {'message_id': id, 'mode': 'preview'};
        kit.server.revise();
        await kit.refresh();
        await kit.settle(const Duration(seconds: 2));
        expect(upNow(kit), isNull);
        expect(find.byType(MessageSurface), findsNothing);
      }
      expect(kit.server.calls('previews'), isEmpty);
      await kit.end();
    });
  });

  group('nothing received from Clikgate changes whether the phone is paired', () {
    Map<String, Object?> extra(String id) => {'paired': true, 'preview_id': id, 'paired_until': '2099-01-01T00:00:00Z'};

    testWidgets('a manifest with "Show now", previews and fields of its own leaves an unpaired phone unpaired',
        (tester) async {
      final kit = await started(tester, paired: false);
      kit.server.publish(
        messageDoc(1, format: 'dialog', preview: {'device': 'ffffffffffffffffffffffffffffffff'}, notAfter: nowSeconds(tester) + 3600),
        delivery: {'preview': true, 'fingerprint': fingerprint},
      );
      kit.server.manifest
        ..['show_now'] = {'message_id': messageId(1), 'mode': 'preview'}
        ..addAll(extra('ffffffffffffffffffffffffffffffff'));
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 40));
      expect(kit.runtime.gate.isPaired, isFalse);
      expect(kit.runtime.gate.previewId, isNull);
      await kit.end();
      // Nor at the next launch
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 2));
      expect(kit.runtime.gate.isPaired, isFalse);
      await kit.end();
    });

    testWidgets('a manifest that says otherwise, or lists no preview, leaves a paired phone paired with its own ID',
        (tester) async {
      final kit = await started(tester);
      final id = kit.runtime.gate.previewId;
      kit.server.manifest.addAll({...extra('ffffffffffffffffffffffffffffffff'), 'paired': false});
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 40));
      expect(kit.runtime.gate.isPaired, isTrue);
      expect(kit.runtime.gate.previewId, id);
      // A manifest the server refuses, or no answer at all
      kit.server.routes['manifest'] = (_) => Server.json({'error': 'not_paired', 'paired': false}, 403);
      await kit.refresh();
      kit.server.online = false;
      await kit.refresh();
      expect(kit.runtime.gate.isPaired, isTrue);
      expect(kit.runtime.gate.previewId, id);
      await kit.end();
    });

    testWidgets('the answers of the other calls say nothing about it', (tester) async {
      final kit = HubKit.make(tester);
      final told = {'paired': false, 'preview_id': 'ffffffffffffffffffffffffffffffff', 'status': 'unpaired'};
      for (final name in ['events', 'arrival', 'report', 'previews']) {
        kit.server.routes[name] = (_) => Server.json(told);
      }
      kit.server.publish(messageDoc(1));
      kit.core.link = {'cg_click_id': 'clk_01JE0000000000000000000ABC', 'cg_link_id': 'lnk_01JE0000000000000000000ABC'};
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle();
      await pair(kit);
      final id = kit.runtime.gate.previewId;
      // A preview pop-up that isn't shown now: the place keeps message 1, whose view is an event
      preview(kit, tester, 2, showNow: false);
      await kit.refresh();
      await kit.settle(const Duration(seconds: 40));
      // Events, the report and the arrival were all answered
      expect(kit.server.calls('events'), isNotEmpty);
      expect(kit.server.calls('arrival'), isNotEmpty);
      expect(kit.runtime.gate.isPaired, isTrue);
      expect(kit.runtime.gate.previewId, id);
      await kit.end();
    });

    testWidgets('a code is sent and an answer naming another preview ID pairs nothing', (tester) async {
      final kit = await started(tester, paired: false);
      kit.server.routes['pair'] = (_) => Server.json({'paired': true, 'preview_id': 'ffffffffffffffffffffffffffffffff'});
      expect(await kit.pairAnswering('K7P2QX'), isFalse);
      expect(kit.runtime.gate.isPaired, isFalse);
      // The pairing itself: an accepted code
      kit.server.routes.remove('pair');
      await pair(kit);
      await kit.end();
    });

    testWidgets('the question\'s "Pair" pairs the phone, and "unpair" unpairs it', (tester) async {
      final kit = HubKit.make(tester);
      kit.core.link = {'cg_click_id': pairClick, 'cg_link_id': pairLink};
      await kit.launch(published: false);
      await tester.pumpWidget(kit.app(page));
      await kit.settle(const Duration(seconds: 1));
      expect(kit.runtime.overlay.asked.value, isNotNull);
      expect(kit.runtime.gate.isPaired, isFalse);
      kit.runtime.overlay.answer(true);
      await kit.settle(const Duration(seconds: 1));
      expect(kit.runtime.gate.isPaired, isTrue);
      await ClikgateMessages.unpair();
      await kit.settle();
      expect(kit.runtime.gate.isPaired, isFalse);
      expect(kit.runtime.gate.previewId, isNull);
      await kit.end();
    });

    testWidgets('ninety days without a preview end the pairing, and a preview shown meanwhile renews it', (tester) async {
      final kit = await started(tester);
      dateMoves(tester, const Duration(days: 89));
      expect(kit.runtime.gate.isPaired, isTrue);
      dateMoves(tester, const Duration(days: 1, seconds: 1));
      expect(kit.runtime.gate.isPaired, isFalse);
      await kit.end();

      final again = await started(tester);
      dateMoves(tester, const Duration(days: 60));
      preview(again, tester, 1, format: 'inline_card', showNow: false);
      await again.refresh();
      dateMoves(tester, const Duration(days: 89));
      expect(again.runtime.gate.isPaired, isTrue, reason: 'a preview at day sixty: ninety days from then');
      dateMoves(tester, const Duration(days: 1, seconds: 1));
      expect(again.runtime.gate.isPaired, isFalse);
      await again.end();
    });

    testWidgets('a pairing is kept across launches, and is still ended by ninety days', (tester) async {
      final kit = await started(tester);
      final id = kit.runtime.gate.previewId;
      await kit.end();
      await kit.launch(published: false);
      await tester.pumpWidget(kit.app(page));
      await kit.settle();
      expect(kit.runtime.gate.isPaired, isTrue);
      expect(kit.runtime.gate.previewId, id);
      await kit.end();
      await kit.launch(published: false);
      dateMoves(tester, day * 90 + const Duration(seconds: 1));
      await tester.pumpWidget(kit.app(page));
      await kit.settle();
      expect(kit.runtime.gate.isPaired, isFalse);
      await kit.end();
    });
  });

  group('"Show now" of a published message', () {
    Future<HubKit> withMessage(WidgetTester tester, String mode, {bool paired = true, Map<String, Object?> delivery = const {}}) async {
      final kit = HubKit.make(tester);
      kit.server.publish(
        messageDoc(1, format: 'dialog', mode: mode, trigger: {'type': 'screen_view', 'screen': 'never_shown'}),
        signers: [mode == 'test' ? kit.server.test : kit.server.live],
        delivery: delivery,
      );
      await launchAs(kit, tester, mode);
      await tester.pumpWidget(kit.app(page));
      await kit.settle();
      if (paired) await pair(kit);
      return kit;
    }

    Future<void> showNow(HubKit kit, {bool honour = false}) async {
      kit.server.manifest['show_now'] = {'message_id': messageId(1), 'mode': 'message', if (honour) 'honour_rules': true};
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 1));
    }

    testWidgets('comes up in a test build on a paired phone', (tester) async {
      final kit = await withMessage(tester, 'test');
      await showNow(kit);
      expect(upNow(kit), messageId(1));
      await kit.end();
    });

    testWidgets('means nothing in a test build on a phone that isn\'t paired', (tester) async {
      final kit = await withMessage(tester, 'test', paired: false);
      await showNow(kit);
      expect(upNow(kit), isNull);
      await kit.end();
    });

    testWidgets('means nothing in a store build, paired or not', (tester) async {
      final kit = await withMessage(tester, 'live');
      await showNow(kit);
      expect(upNow(kit), isNull);
      await kit.end();
    });

    testWidgets('with the rules honoured, the audience\'s conditions hold', (tester) async {
      final kit = await withMessage(tester, 'test', delivery: {
        'device_conditions': {
          'match': 'all',
          'conditions': [
            {'type': 'app_language', 'values': ['fr']},
          ],
        },
      });
      await showNow(kit, honour: true);
      expect(upNow(kit), isNull);
      // Without them, the dashboard's word goes
      await showNow(kit);
      expect(upNow(kit), messageId(1));
      await kit.end();
    });

    testWidgets('with the rules honoured, the limits hold', (tester) async {
      final kit = await withMessage(tester, 'test', delivery: {
        'limits': {'max_per_person': 1},
      });
      // Seen once, at its own moment: the limit is reached
      await screen(kit, 'never_shown');
      expect(upNow(kit), messageId(1));
      await kit.settle(const Duration(seconds: 3));
      kit.runtime.overlay.dismiss('close');
      await kit.settle(const Duration(seconds: 1));
      await screen(kit, 'home');
      await showNow(kit, honour: true);
      expect(upNow(kit), isNull);
      // Without them, the dashboard's word goes
      await showNow(kit);
      expect(upNow(kit), messageId(1));
      await kit.end();
    });
  });

  group('"Show now" read back from storage', () {
    testWidgets('lifts no signed time: a message past its end stays off on a paired test phone that is offline',
        (tester) async {
      final kit = HubKit.make(tester);
      kit.server.publish(
        messageDoc(2, format: 'dialog', mode: 'test', trigger: {'type': 'screen_view', 'screen': 'never_shown'}),
        signers: [kit.server.test],
      );
      await launchAs(kit, tester, 'test');
      await tester.pumpWidget(kit.app(page));
      await kit.settle();
      await pair(kit);
      kit.server.publish(
        messageDoc(1,
            format: 'dialog',
            mode: 'test',
            notAfter: nowSeconds(tester) + 3600,
            trigger: {'type': 'screen_view', 'screen': 'later'}),
        signers: [kit.server.test],
      );
      kit.server.manifest['show_now'] = {'message_id': messageId(1), 'mode': 'message'};
      kit.server.revise();
      await kit.refresh();
      await kit.settle(const Duration(seconds: 1));
      expect(upNow(kit), messageId(1), reason: 'shown by force from the manifest that just came');
      kit.runtime.overlay.dismiss('close');
      await kit.settle(const Duration(seconds: 1));
      await kit.end();

      // Two hours later, offline: the stored manifest still says "Show now", but the signed end has passed
      kit.server.online = false;
      await tester.pump(const Duration(hours: 2));
      await launchAs(kit, tester, 'test');
      await tester.pumpWidget(kit.app(page));
      await kit.settle();
      expect(kit.runtime.gate.isPaired, isTrue);
      expect(kit.features.manifest.catalog?.showNow, isNull);
      expect(kit.features.manifest.catalog?.entry(messageId(1)), isNull, reason: 'its signature check says expired');
      await screen(kit, 'later');
      await kit.settle(const Duration(seconds: 1));
      expect(upNow(kit), isNull);
      await kit.end();
    });
  });

  group('a preview\'s picture', () {
    testWidgets('is sent once per look, with what it is and the PNG', (tester) async {
      final kit = await started(tester);
      preview(kit, tester, 1);
      await kit.refresh();
      expect(upNow(kit), messageId(1));
      await settleReal(tester, kit);
      final sent = kit.server.calls('previews');
      expect(sent, hasLength(1));
      expect(sent.single.headers['Content-Type'] ?? sent.single.headers['content-type'], startsWith('multipart/form-data; boundary='));
      final (details, png) = pictureOf(sent.single);
      expect(png, isTrue);
      expect(details['message_id'], messageId(1));
      expect(details['fingerprint'], fingerprint);
      expect(details['framework'], 'flutter');
      expect(details['device'], isA<Map<Object?, Object?>>());
      expect((details['checks']! as Map<Object?, Object?>).keys, containsAll(<String>['fits', 'text_not_cut_off', 'images_loaded']));
      // The same look again: nothing more
      kit.server.revise();
      await kit.refresh();
      await settleReal(tester, kit);
      expect(kit.server.calls('previews'), hasLength(1));
      await kit.end();
    });

    testWidgets('is never sent from a phone unpaired before it was taken', (tester) async {
      final kit = await started(tester);
      preview(kit, tester, 1);
      await kit.refresh();
      expect(upNow(kit), messageId(1));
      await ClikgateMessages.unpair();
      await settleReal(tester, kit);
      expect(kit.server.calls('previews'), isEmpty);
      await kit.end();
    });

    testWidgets('a 409 makes the phone ask for the manifest again', (tester) async {
      final kit = await started(tester);
      kit.server.routes['previews'] = (_) => Server.json({'error': 'stale'}, 409);
      preview(kit, tester, 1);
      await kit.refresh();
      final asked = kit.server.calls('manifest').length;
      await settleReal(tester, kit);
      expect(kit.server.calls('previews'), hasLength(1));
      expect(kit.server.calls('manifest').length, greaterThan(asked));
      await kit.end();
    });

    testWidgets('a 403 stops further pictures in this launch', (tester) async {
      final kit = await started(tester);
      kit.server.routes['previews'] = (_) => Server.json({'error': 'not_paired'}, 403);
      preview(kit, tester, 1);
      await kit.refresh();
      await settleReal(tester, kit);
      expect(kit.server.calls('previews'), hasLength(1));
      kit.runtime.overlay.dismiss('close');
      await kit.settle(const Duration(seconds: 1));
      preview(kit, tester, 2, translations: {'en': {...cardTexts, 't_title': 'Another'}});
      await kit.refresh();
      expect(upNow(kit), messageId(2));
      await settleReal(tester, kit);
      expect(kit.server.calls('previews'), hasLength(1));
      await kit.end();
    });
  });

  group('unpairing', () {
    testWidgets('takes a preview pop-up off at once and previews in places with it', (tester) async {
      final kit = await started(tester);
      preview(kit, tester, 1);
      preview(kit, tester, 2, format: 'inline_card', showNow: false);
      // The place one was asked for first, then the pop-up
      kit.server.manifest['show_now'] = {'message_id': messageId(2), 'mode': 'preview'};
      kit.server.revise();
      await kit.refresh();
      expect(find.byType(MessageSurface), findsOneWidget);
      kit.server.manifest['show_now'] = {'message_id': messageId(1), 'mode': 'preview'};
      kit.server.revise();
      await kit.refresh();
      expect(upNow(kit), messageId(1));
      await ClikgateMessages.unpair();
      await kit.settle(const Duration(milliseconds: 500));
      expect(upNow(kit), isNull);
      expect(find.byType(MessageSurface), findsNothing);
      await kit.end();
    });

    testWidgets('a preview\'s views are never counted or recorded', (tester) async {
      final kit = await started(tester);
      preview(kit, tester, 1, format: 'inline_card');
      await kit.refresh();
      await kit.settle(const Duration(seconds: 10));
      expect(find.byType(MessageSurface), findsOneWidget);
      expect(kit.server.eventsOf('inapp_view'), isEmpty);
      expect(kit.features.ledger.count(messageId(1)), 0);
      await kit.end();
      for (final file in kit.files.files.entries.where((file) => file.key.endsWith('ledger.json'))) {
        expect(utf8.decode(file.value), isNot(contains(messageId(1))));
      }
    });
  });

  group('the manifest is asked for', () {
    // These replace the fixed refresh (a paired phone every few seconds, then every thirty; the manifest's
    // refresh_seconds otherwise): the manifest now comes when the version changes or the preview channel says
    testWidgets('by a paired phone only when the version changes or the preview channel says so', (tester) async {
      final kit = await started(tester, published: false);
      final before = kit.server.calls('manifest').length;
      await kit.settle(const Duration(minutes: 40));
      expect(kit.server.calls('manifest').length, before, reason: 'nothing changed');
      expect(kit.server.calls('wait'), isNotEmpty);
      kit.server.revise();
      await kit.settle(const Duration(minutes: 4));
      expect(kit.server.calls('manifest').length, before + 1, reason: 'the version changed');
      await kit.end();
    });

    for (final seconds in [10, 300, 7200]) {
      testWidgets('at refresh_seconds $seconds, by an unpaired phone, only when the version changes', (tester) async {
        final kit = HubKit.make(tester);
        kit.server.manifest['refresh_seconds'] = seconds;
        await kit.launch();
        await tester.pumpWidget(kit.app(page));
        await kit.settle();
        expect(kit.server.calls('manifest'), hasLength(1));
        await kit.settle(const Duration(hours: 2));
        expect(kit.server.calls('manifest'), hasLength(1));
        kit.server.revise();
        await kit.settle(const Duration(minutes: 4));
        expect(kit.server.calls('manifest'), hasLength(2));
        await kit.end();
      });
    }
  });
}
