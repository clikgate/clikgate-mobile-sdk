import 'package:clikgate_engage/src/gate/host.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/story/host.dart';
import 'package:clikgate_engage/src/view/guarded.dart';
import 'package:clikgate_engage/src/view/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart';
import 'rig.dart';

const _picture = 'ias_01JFIXTURESQUARE0000000000';

/// A story of [parts] parts, each with a picture.
Story pictured(String id, int parts, Map<String, Object?> assets) => Story(MessageRef(id, 1), [
      for (var i = 1; i <= parts; i++)
        partOf(id, i, assets: assets, texts: const {'t_alt': 'A picture'}, children: [
          {'id': 'pic', 'type': 'image', 'asset_id': _picture, 'alt': 't_alt', 'style': {'width': 120, 'height': 120}},
        ]),
    ]);

/// Memory for a story of up to 10 parts: only the part that is up and the next one are ever held.
void main() {
  storyTest('of ten parts with pictures, two at most are held at any moment, and none once the story has gone',
      (tester, kit) async {
    final assets = await storedPicture(kit);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    final memory = kit.runtime.memory!;
    expect(kit.runtime.stories.show(StoryRequest([pictured('iam_s', 10, assets)])), isTrue);
    await settleReal(tester, kit);
    expect(partUp(tester), 'iam_s part 1');
    var most = 0;
    for (var part = 1; part <= 10; part++) {
      expect(partUp(tester), 'iam_s part $part');
      expect(find.byType(MessageSurface), findsOneWidget);
      most = kit.runtime.stories.partsHeld > most ? kit.runtime.stories.partsHeld : most;
      expect(kit.runtime.stories.partsHeld, lessThanOrEqualTo(2), reason: 'at part $part');
      // The same picture in two parts is one decoded copy, counted once
      expect(memory.count, lessThanOrEqualTo(1));
      expect(Safety.live.length, lessThanOrEqualTo(3), reason: 'the story, the part that is up and the one made ahead');
      if (part < 10) {
        await tapStory(tester, 0.8);
        await settleReal(tester, kit);
      }
    }
    expect(most, 2, reason: 'the next part was made ahead');
    kit.runtime.stories.dismiss('close');
    await kit.settle();
    expect(kit.runtime.stories.partsHeld, 0);
    expect(memory.used, 0, reason: 'every decoded picture was given back');
    expect(memory.count, 0);
  });

  storyTest('a picture is decoded at the size it is shown, never at the file\'s own', (tester, kit) async {
    final assets = await storedPicture(kit);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    expect(kit.runtime.stories.show(StoryRequest([pictured('iam_s', 1, assets)])), isTrue);
    await settleReal(tester, kit);
    final frame = kit.runtime.stories.shown.value!.prepared!.frames.single.plan;
    final need = frame.images(3).single;
    // 120 design units at one and a half times, three pixels to a logical one
    expect([need.width, need.height], [540, 540]);
    expect(kit.runtime.memory!.used, lessThanOrEqualTo(540 * 540 * 4));
    kit.runtime.stories.dismiss('close');
    await kit.settle();
  });

  testWidgets('on a phone with little memory no part is made ahead', (tester) async {
    final semantics = tester.ensureSemantics();
    final kit = await Kit.start(tester, awake: false);
    try {
      kit.host.answer = const HostFacts(
          platform: 'android', identifier: 'com.example.app', durable: '/durable', cache: '/cache', model: 'Small', system: '12', lowMemory: true);
      kit.runtime.attach(const ['cgpk_test_key'], later: false);
      await tester.pump();
      expect(kit.runtime.memory!.lowMemory, isTrue);
      final assets = await storedPicture(kit);
      await tester.pumpWidget(kit.app(const [Text('the app')]));
      expect(kit.runtime.stories.show(StoryRequest([pictured('iam_s', 4, assets)])), isTrue);
      await settleReal(tester, kit);
      for (var part = 1; part <= 4; part++) {
        expect(partUp(tester), 'iam_s part $part');
        expect(kit.runtime.stories.partsHeld, 1, reason: 'only the part that is up');
        if (part < 4) {
          await tapStory(tester, 0.8);
          await settleReal(tester, kit);
        }
      }
      kit.runtime.stories.dismiss('close');
      await kit.settle(const Duration(seconds: 2));
      expect(kit.runtime.memory!.used, 0);
      expect(Safety.live, isEmpty);
    } finally {
      ErrorNet.remove();
      semantics.dispose();
    }
  });

  storyTest('when the phone says memory is short the story goes like every message, and all its pictures with it',
      (tester, kit) async {
    final assets = await storedPicture(kit);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    final closed = <String>[];
    expect(kit.runtime.stories.show(StoryRequest([pictured('iam_s', 3, assets)], onClosed: closed.add)), isTrue);
    await settleReal(tester, kit);
    expect(kit.runtime.stories.partsHeld, 2);
    tester.binding.handleMemoryPressure();
    await kit.settle();
    expect(find.byType(MessageSurface), findsNothing);
    expect(closed, ['gone']);
    expect(kit.runtime.memory!.used, 0);
    expect(reasonsFor(kit, 'iam_s'), ['memory_low']);
    // For a while after, nothing is made ahead
    await kit.settle(const Duration(seconds: 2));
    expect(kit.runtime.memory!.tight, isTrue);
  });

  storyTest('a part made ahead is given back when the story moves another way', (tester, kit) async {
    final assets = await storedPicture(kit);
    await tester.pumpWidget(kit.app(const [Text('the app')]));
    expect(kit.runtime.stories.show(StoryRequest([pictured('iam_s', 5, assets)])), isTrue);
    await settleReal(tester, kit);
    await tapStory(tester, 0.8);
    await settleReal(tester, kit);
    await tapStory(tester, 0.8);
    await settleReal(tester, kit);
    expect(partUp(tester), 'iam_s part 3');
    // Back twice, quickly: what was made ahead and what was on its way are dropped, nothing piles up
    await tapStory(tester, 0.1);
    await tapStory(tester, 0.1);
    await settleReal(tester, kit);
    expect(partUp(tester), 'iam_s part 1');
    expect(kit.runtime.stories.partsHeld, lessThanOrEqualTo(2));
    expect(Safety.live.length, lessThanOrEqualTo(3));
    kit.runtime.stories.dismiss('close');
    await kit.settle();
    expect(kit.runtime.memory!.used, 0);
  });
}
