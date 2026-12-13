import 'dart:convert';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/runtime/picture.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hub_kit.dart';

/// "Preview on my phone" for stories, what every preview says of the phone, and pairing with "Pair and show my
/// values".
void main() {
  const page = [ClikgatePlace('home_top'), Text('the app')];
  final fingerprint = 'cd' * 32;

  /// The `details` part of a picture sent to the dashboard.
  Map<String, Object?> detailsOf(Sent sent) {
    final text = latin1.decode(sent.body!);
    final details = RegExp(r'name="details"\r\n\r\n(.*?)\r\n--', dotAll: true).firstMatch(text)!.group(1)!;
    return (jsonDecode(details) as Map<Object?, Object?>).cast<String, Object?>();
  }

  /// Lets work that needs real time (a picture being made) arrive, with frames in between.
  Future<void> settleReal(WidgetTester tester, HubKit kit, {int rounds = 8}) async {
    for (var i = 0; i < rounds; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 200));
    }
    await kit.settle();
  }

  /// Pairs the phone with the person's answer: "Pair and show my values" when [values], else "Pair".
  Future<void> pair(WidgetTester tester, HubKit kit, {bool values = false}) async {
    final taken = ClikgateMessages.pair('K7P2QX');
    await kit.settle();
    expect(kit.runtime.overlay.asked.value?.more, 'Pair and show my values');
    kit.runtime.overlay.answer(true, more: values);
    await kit.settle();
    expect(await taken, isTrue);
    expect(kit.runtime.gate.isPaired, isTrue);
  }

  Future<HubKit> started(WidgetTester tester, {bool values = false}) async {
    final kit = HubKit.make(tester);
    await kit.launch();
    await tester.pumpWidget(kit.app(page));
    await kit.settle();
    await pair(tester, kit, values: values);
    return kit;
  }

  group('pairing', () {
    testWidgets('the question offers "Pair and show my values", read as a button of its own', (tester) async {
      final kit = HubKit.make(tester);
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle();
      final taken = ClikgateMessages.pair('K7P2QX');
      await kit.settle();
      expect(spoken(tester), containsAll(<String>['Not now', 'Pair and show my values', 'Pair']));
      final button = tester.getSize(find.bySemanticsLabel('Pair and show my values'));
      expect(button.height, greaterThanOrEqualTo(44));
      await tester.tap(find.bySemanticsLabel('Pair and show my values'));
      await kit.settle();
      expect(await taken, isTrue);
      expect(kit.runtime.gate.showsValues, isTrue);
      await kit.end();
    });

    testWidgets('"Pair and show my values" is kept with the pairing, across launches, and forgotten with it',
        (tester) async {
      final kit = await started(tester, values: true);
      expect(kit.runtime.gate.showsValues, isTrue);
      await kit.end();
      await kit.launch();
      await tester.pumpWidget(kit.app(page));
      await kit.settle();
      expect(kit.runtime.gate.isPaired, isTrue);
      expect(kit.runtime.gate.showsValues, isTrue);
      await ClikgateMessages.unpair();
      await kit.settle();
      expect(kit.runtime.gate.showsValues, isFalse);
      // Paired again with "Pair": the values stay covered
      await pair(tester, kit);
      expect(kit.runtime.gate.showsValues, isFalse);
      await kit.end();
    });
  });

  group('a preview', () {
    testWidgets('says phone or tablet, by the whole screen, and how the phone was held', (tester) async {
      tester.view.display.size = const Size(1170, 2532);
      tester.view.display.devicePixelRatio = 3;
      addTearDown(tester.view.display.reset);
      final kit = await started(tester);
      kit.server.publish(
        messageDoc(1, format: 'dialog', preview: {'device': kit.runtime.gate.previewId}, notAfter: MsgClock.wallMs() ~/ 1000 + 3600),
        delivery: {'preview': true, 'fingerprint': fingerprint},
      );
      kit.server.manifest['show_now'] = {'message_id': messageId(1), 'mode': 'preview'};
      kit.server.revise();
      await kit.refresh();
      await settleReal(tester, kit);
      final device = detailsOf(kit.server.calls('previews').single)['device']! as Map<Object?, Object?>;
      expect(device['device_type'], 'phone');
      // The test's window is wider than it is tall
      expect(device['orientation'], 'landscape');
      expect(MessagePictures.showLocalValues, isFalse, reason: 'paired with "Pair": values are covered');
      await kit.end();
    });

    testWidgets('of a story checks every part, and passes only when every one was checked and passed', (tester) async {
      final kit = await started(tester, values: true);
      kit.server.publish(
        storyDoc(1,
            place: null,
            preview: {'device': kit.runtime.gate.previewId},
            notAfter: MsgClock.wallMs() ~/ 1000 + 3600,
            parts: [
              {'id': 'p1', 'design_mode': 'custom', 'duration_seconds': 15, 'root': {'id': 'r1', 'type': 'container', 'children': [{'id': 'h1', 'type': 'heading', 'text': 't_p1'}]}},
              {'id': 'p2', 'design_mode': 'custom', 'duration_seconds': 15, 'root': {'id': 'r2', 'type': 'container', 'children': [{'id': 'h2', 'type': 'heading', 'text': 't_p2'}]}},
            ]),
        delivery: {'preview': true, 'fingerprint': fingerprint},
      );
      kit.server.manifest['show_now'] = {'message_id': messageId(1), 'mode': 'preview'};
      kit.server.revise();
      await kit.refresh();
      expect(kit.runtime.stories.current?.messageId, messageId(1));
      await settleReal(tester, kit);
      expect(kit.server.calls('previews'), isEmpty, reason: 'not before every part was seen');
      kit.runtime.stories.shown.value!.next();
      await settleReal(tester, kit);
      final details = detailsOf(kit.server.calls('previews').single);
      expect(details['message_id'], messageId(1));
      expect(details['parts'], [
        {'part_id': 'p1', 'checks': {'fits': true, 'text_not_cut_off': true, 'images_loaded': true}},
        {'part_id': 'p2', 'checks': {'fits': true, 'text_not_cut_off': true, 'images_loaded': true}},
      ]);
      expect(details['checks'], {'fits': true, 'text_not_cut_off': true, 'images_loaded': true});
      final device = details['device']! as Map<Object?, Object?>;
      expect(device.keys, containsAll(<String>['device_type', 'orientation']));
      expect(MessagePictures.showLocalValues, isTrue, reason: 'paired with "Pair and show my values"');
      // A preview's seen state is never kept, and its view is never counted
      expect(kit.features.ledger.seen('${messageId(1)}:1'), isFalse);
      kit.runtime.stories.dismiss('close');
      await kit.settle();
      await kit.end();
    });

    testWidgets('of a story closed early fails, and says which parts were checked', (tester) async {
      final kit = await started(tester);
      kit.server.publish(
        storyDoc(1, place: null, preview: {'device': kit.runtime.gate.previewId}, notAfter: MsgClock.wallMs() ~/ 1000 + 3600),
        delivery: {'preview': true, 'fingerprint': fingerprint},
      );
      kit.server.manifest['show_now'] = {'message_id': messageId(1), 'mode': 'preview'};
      kit.server.revise();
      await kit.refresh();
      await settleReal(tester, kit, rounds: 6);
      kit.runtime.stories.dismiss('close');
      await settleReal(tester, kit);
      final details = detailsOf(kit.server.calls('previews').single);
      expect([for (final part in details['parts']! as List<Object?>) (part! as Map<Object?, Object?>)['part_id']], ['p1']);
      expect(details['checks'], {'fits': false, 'text_not_cut_off': false, 'images_loaded': false});
      await kit.end();
    });
  });
}
