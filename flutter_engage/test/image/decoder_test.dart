import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:clikgate_engage/src/image/decoder.dart';
import 'package:clikgate_engage/src/image/memory.dart';
import 'package:clikgate_engage/src/image/sniff.dart';
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const int mb = 1024 * 1024;
const String shaOne = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const String shaTwo = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

Matcher refusedWith(SkipReason reason) => throwsA(isA<Refused>().having((e) => e.reason, 'reason', reason));

ImageNeed box(int width, int height, {bool cover = true}) => ImageNeed('block', 'ias_x', width, height, cover);

void main() {
  late ImageMemory memory;
  late MessageSession session;
  late MessageImages images;

  MessageSession newSession(String id) => MessageSession(MessageRef('iam_$id', 1));

  setUp(() {
    Safety.reset();
    MessageImages.limit = Deadline.decode;
    memory = ImageMemory();
    session = newSession('one');
    images = MessageImages(session, memory);
  });

  tearDown(() {
    Safety.hideAll();
    Safety.reset();
    MsgClock.reset();
    MessageImages.limit = Deadline.decode;
  });

  group('the size a picture is decoded at', () {
    test('fills or fits its box, and is never larger than the file', () {
      // 240 by 120 into a box of 100 by 100
      expect(MessageImages.targetSize(240, 120, 100, 100, true, 1), (200, 100));
      expect(MessageImages.targetSize(240, 120, 100, 100, false, 1), (100, 50));
      // A box larger than the file: the file's own size
      expect(MessageImages.targetSize(240, 120, 1000, 1000, true, 1), (240, 120));
      expect(MessageImages.targetSize(240, 120, 1000, 1000, false, 1), (240, 120));
      expect(MessageImages.targetSize(240, 120, 240, 120, true, 1), (240, 120));
      // Half and a quarter of that when memory is short
      expect(MessageImages.targetSize(240, 120, 100, 100, true, 2), (100, 50));
      expect(MessageImages.targetSize(240, 120, 100, 100, true, 4), (50, 25));
      expect(MessageImages.targetSize(240, 120, 1000, 1000, true, 4), (60, 30));
      // Never less than a pixel, and rounded up
      expect(MessageImages.targetSize(4000, 10, 3, 3, false, 4), (1, 1));
      expect(MessageImages.targetSize(120, 120, 50, 31, true, 1), (50, 50));
      expect(MessageImages.targetSize(1000, 333, 100, 100, false, 1), (100, 34));
    });

    test('a PNG is decoded at the size of its box, not the file\'s', () async {
      final image = await images.load(box(60, 60), fixture('picture.png'), sha256: shaOne);
      expect((image.width, image.height), (60, 60));
      expect(memory.used, 60 * 60 * 4);
      expect(memory.count, 1);
    });

    test('a picture that only has to fit inside its box keeps its shape', () async {
      final image = await images.load(box(60, 60, cover: false), fixture('picture.webp'), sha256: shaOne);
      expect((image.width, image.height), (60, 30));
    });

    test('a picture that fills its box covers it', () async {
      final image = await images.load(box(100, 100), fixture('picture.webp'), sha256: shaOne);
      expect((image.width, image.height), (200, 100));
    });

    test('a box larger than the file gets the file\'s own size', () async {
      final image = await images.load(box(900, 900), fixture('picture.png'), sha256: shaOne);
      expect((image.width, image.height), (120, 120));
      expect(memory.used, 120 * 120 * 4);
    });

    test('each of the three kinds decodes', () async {
      for (final name in ['picture.png', 'picture.jpg', 'picture.webp']) {
        final image = await images.load(box(40, 40), fixture(name));
        expect(image.height, 40, reason: name);
        final pixels = await image.toByteData();
        expect(pixels!.lengthInBytes, image.width * image.height * 4, reason: name);
      }
    });
  });

  group('memory', () {
    test('the pictures are given back the moment the message leaves', () async {
      final first = await images.load(box(60, 60), fixture('picture.png'), sha256: shaOne);
      final second = await images.load(box(100, 50), fixture('picture.webp'), sha256: shaTwo);
      expect(memory.count, 2);
      expect(memory.used, 60 * 60 * 4 + 100 * 50 * 4);
      expect(first.debugDisposed, isFalse);
      session.close();
      expect(first.debugDisposed, isTrue);
      expect(second.debugDisposed, isTrue);
      expect(memory.count, 0);
      expect(memory.used, 0);
    });

    test('the same picture at the same size in two messages is decoded once and held once', () async {
      final other = newSession('two');
      final first = await images.load(box(60, 60), fixture('picture.png'), sha256: shaOne);
      final second = await MessageImages(other, memory).load(box(60, 60), fixture('picture.png'), sha256: shaOne);
      expect(memory.count, 1);
      expect(memory.used, 60 * 60 * 4);
      expect(first.isCloneOf(second), isTrue);
      // The first message leaves: the second still has its picture
      session.close();
      expect(first.debugDisposed, isTrue);
      expect(second.debugDisposed, isFalse);
      expect(memory.count, 1);
      expect((await second.toByteData())!.lengthInBytes, 60 * 60 * 4);
      other.close();
      expect(second.debugDisposed, isTrue);
      expect(memory.used, 0);
    });

    test('the same picture at another size, or without a name, is a copy of its own', () async {
      await images.load(box(60, 60), fixture('picture.png'), sha256: shaOne);
      await images.load(box(30, 30), fixture('picture.png'), sha256: shaOne);
      await images.load(box(60, 60), fixture('picture.png'));
      await images.load(box(60, 60), fixture('picture.png'));
      expect(memory.count, 4);
      expect(memory.used, 3 * 60 * 60 * 4 + 30 * 30 * 4);
    });

    test('two places asking for the same picture at once end with one copy', () async {
      final other = newSession('two');
      final both = await Future.wait([
        images.load(box(60, 60), fixture('picture.png'), sha256: shaOne),
        MessageImages(other, memory).load(box(60, 60), fixture('picture.png'), sha256: shaOne),
      ]);
      expect(memory.count, 1);
      expect(memory.used, 60 * 60 * 4);
      expect(both[0].isCloneOf(both[1]), isTrue);
      session.close();
      other.close();
      expect(memory.used, 0);
    });

    test('a picture that doesn\'t fit one message\'s share is decoded at half the size', () async {
      // 2048 by 2048 is 16 MB decoded; with the other picture the message would pass its 16 MB
      await images.load(box(120, 120), fixture('picture.png'), sha256: shaOne);
      final image = await images.load(box(2048, 2048), fixture('large.png'), sha256: shaTwo);
      expect((image.width, image.height), (1024, 1024));
      expect(memory.used, 120 * 120 * 4 + 1024 * 1024 * 4);
    });

    test('on a phone with little memory, at a quarter when half is still too much', () async {
      memory = ImageMemory(lowMemory: true);
      images = MessageImages(session, memory);
      // The first picture takes 5.8 MB of this message's 8
      final first = await images.load(box(1200, 1200), fixture('large.png'), sha256: shaOne);
      expect((first.width, first.height), (1200, 1200));
      // The next one needs 16 MB whole and 4 MB at half: only a quarter (1 MB) fits beside the first
      final second = await images.load(box(2048, 2048), fixture('large.png'), sha256: shaTwo);
      expect((second.width, second.height), (512, 512));
    });

    test('on a phone with little memory a picture over 2,048 by 2,048 pixels is never decoded', () async {
      memory = ImageMemory(lowMemory: true);
      images = MessageImages(session, memory);
      // The same file, saying in its head that it is 2,049 pixels wide (nothing of it is decoded to find out)
      final bytes = Uint8List.fromList(fixture('large.png'));
      ByteData.sublistView(bytes).setUint32(16, 2049);
      await expectLater(
          images.load(box(100, 100), bytes), throwsA(isA<Refused>().having((r) => r.reason, 'reason', SkipReason.imageTooLarge)));
      expect(memory.used, 0);
      // Where memory isn't short the same file goes on to the decoder (which then refuses a head that lies)
      final roomy = MessageImages(session, ImageMemory());
      await expectLater(roomy.load(box(100, 100), bytes),
          throwsA(isA<Refused>().having((r) => r.reason, 'reason', isNot(SkipReason.imageTooLarge))));
    });

    test('a large PNG drawn small counts its whole decode while it runs, and such decodes run one at a time', () async {
      // A PNG is decoded whole (2048 by 2048: 16 MB) before it is made 100 by 100
      const extra = 2048 * 2048 * 4 - 100 * 100 * 4;
      expect(MessageImages.decodingBytes(const ImageHead(0, 2048, 2048), 100, 100), 2048 * 2048 * 4);
      // A JPEG at the eighth that still covers the box; a WebP at the size asked for
      expect(MessageImages.decodingBytes(const ImageHead(1, 2048, 2048), 100, 100), 256 * 256 * 4);
      expect(MessageImages.decodingBytes(const ImageHead(1, 2048, 2048), 1500, 1500), 2048 * 2048 * 4);
      expect(MessageImages.decodingBytes(const ImageHead(2, 2048, 2048), 100, 100), 100 * 100 * 4);
      final other = MessageImages(newSession('two'), memory);
      var most = 0;
      var room = true;
      final watch = Timer.periodic(const Duration(microseconds: 200), (_) {
        if (memory.working > most) most = memory.working;
        if (memory.working > 0 && memory.fits(20 * mb)) room = false;
      });
      final both = await Future.wait([
        images.load(box(100, 100), fixture('large.png'), sha256: shaOne),
        other.load(box(100, 100, cover: false), fixture('large.png'), sha256: shaTwo),
      ]);
      watch.cancel();
      expect(both.map((image) => (image.width, image.height)), [(100, 100), (100, 100)]);
      expect(most, extra, reason: 'one whole decode at a time, counted while it runs');
      expect(room, isTrue, reason: 'nothing else is decoded into the room it takes');
      expect(memory.working, 0);
      expect(memory.used, 2 * 100 * 100 * 4);
    });

    test('when even a quarter doesn\'t fit, the message isn\'t shown', () async {
      // Other messages hold all but 100 KB of the memory
      expect(memory.put('others', Object(), 32 * mb - 100 * 1024, () {}), isTrue);
      await expectLater(
          images.load(box(2048, 2048), fixture('large.png'), sha256: shaOne), refusedWith(SkipReason.memoryLow));
      expect(memory.count, 1);
      // A small picture still fits
      final small = await images.load(box(100, 100), fixture('picture.png'), sha256: shaTwo);
      expect((small.width, small.height), (100, 100));
    });

    test('for a minute after the phone said memory is short, pictures are decoded at half their size', () async {
      var now = 0;
      MsgClock.micros = () => now;
      memory.pressure();
      final half = await images.load(box(120, 120), fixture('picture.png'), sha256: shaOne);
      expect((half.width, half.height), (60, 60));
      now += 61 * 1000 * 1000;
      final whole = await images.load(box(120, 120), fixture('picture.png'), sha256: shaTwo);
      expect((whole.width, whole.height), (120, 120));
    });

    test('a memory warning gives the copies back; the message\'s own handles go when it leaves', () async {
      final image = await images.load(box(60, 60), fixture('picture.png'), sha256: shaOne);
      memory.pressure();
      expect(memory.used, 0);
      expect(image.debugDisposed, isFalse);
      session.close();
      expect(image.debugDisposed, isTrue);
      expect(memory.used, 0);
    });
  });

  group('what is refused', () {
    test('a file that isn\'t a still PNG, JPEG or WebP', () async {
      await expectLater(images.load(box(10, 10), Uint8List.fromList([...'GIF89a'.codeUnits, ...List.filled(40, 0)])),
          refusedWith(SkipReason.imageFormatUnsupported));
      await expectLater(
          images.load(box(10, 10), pngHead(50, 50, animated: true)), refusedWith(SkipReason.imageFormatUnsupported));
      await expectLater(images.load(box(10, 10), webpExtended(50, 50, animated: true)),
          refusedWith(SkipReason.imageFormatUnsupported));
      expect(memory.used, 0);
    });

    test('a picture over the limits, before any of it is decoded', () async {
      await expectLater(images.load(box(10, 10), pngHead(5000, 5000)), refusedWith(SkipReason.imageTooLarge));
      await expectLater(images.load(box(10, 10), pngHead(4096, 4096)), refusedWith(SkipReason.imageTooLarge));
      expect(memory.used, 0);
    });

    test('a file whose head is right and whose picture isn\'t', () async {
      // The head of a real picture, then nothing
      final cut = Uint8List.sublistView(fixture('picture.png'), 0, 60);
      await expectLater(images.load(box(10, 10), cut), refusedWith(SkipReason.imageDecodeFailed));
      // The head of a picture, then other bytes
      final spoiled = Uint8List.fromList(fixture('picture.webp'));
      for (var i = 40; i < spoiled.length; i++) {
        spoiled[i] = (i * 31) & 0xFF;
      }
      try {
        // A decoder may make something of it; then it is a picture of the right size, and nothing more
        final image = await images.load(box(10, 10), spoiled);
        expect((image.width, image.height), (20, 10));
      } on Refused catch (e) {
        expect(e.reason, SkipReason.imageDecodeFailed);
      }
      // Only a head
      await expectLater(images.load(box(10, 10), pngHead(50, 50)), refusedWith(SkipReason.imageDecodeFailed));
      await expectLater(images.load(box(10, 10), jpegHead(50, 50)), refusedWith(SkipReason.imageDecodeFailed));
      await expectLater(images.load(box(10, 10), webpLossy(50, 50)), refusedWith(SkipReason.imageDecodeFailed));
      await expectLater(images.load(box(10, 10), Uint8List(0)), refusedWith(SkipReason.imageDecodeFailed));
      session.close();
      expect(memory.used, 0);
    });

    test('a box that no layout can have', () async {
      for (final (width, height) in [(0, 10), (10, 0), (-1, 10), (8193, 10), (10, 8193)]) {
        await expectLater(
            images.load(box(width, height), fixture('picture.png')), refusedWith(SkipReason.invalidLayout),
            reason: '$width x $height');
      }
    });

    test('a picture whose message left while it was being decoded is given back at once', () async {
      final loading = images.load(box(60, 60), fixture('picture.png'), sha256: shaOne);
      session.close();
      await expectLater(loading, throwsA(isA<Refused>()));
      expect(memory.count, 0);
      expect(memory.used, 0);
      expect(Safety.live, isEmpty);
    });

    test('a message that has left gets no picture', () async {
      session.close();
      await expectLater(images.load(box(60, 60), fixture('picture.png'), sha256: shaOne), throwsA(isA<Refused>()));
      expect(memory.used, 0);
    });

    test('a decode that takes longer than it may ends as "the phone is busy", and what arrives late is given back',
        () async {
      MessageImages.limit = Duration.zero;
      await expectLater(
          images.load(box(60, 60), fixture('picture.png'), sha256: shaOne), refusedWith(SkipReason.prepareTimeout));
      // The decoder finishes a moment later: nothing of it is kept
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(memory.count, 0);
      expect(memory.used, 0);
      // And the next one, in time, is fine
      MessageImages.limit = Deadline.decode;
      final image = await images.load(box(60, 60), fixture('picture.png'), sha256: shaOne);
      expect(image.width, 60);
    });
  });

  group('the app\'s own image cache', () {
    test('never sees a message\'s picture', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final cache = PaintingBinding.instance.imageCache;
      cache.clear();
      cache.clearLiveImages();
      final first = await images.load(box(60, 60), fixture('picture.png'), sha256: shaOne);
      final second = await images.load(box(60, 60), fixture('picture.webp'));
      expect((first.width, second.height), (60, 60));
      expect(cache.currentSize, 0);
      expect(cache.liveImageCount, 0);
      expect(cache.pendingImageCount, 0);
      expect(cache.currentSizeBytes, 0);
    });
  });

  group('under the guard', () {
    test('a picture that can\'t be used ends its message with the reason, and nothing escapes', () async {
      final result = await Guard.async(GuardSite.decode, session, () => images.load(box(10, 10), pngHead(5000, 10)));
      expect(result, isNull);
      expect(session.failed, isTrue);
      expect(session.failure, SkipReason.imageTooLarge);
    });

    test('a fault in the decoding step ends the message as a failed decode', () async {
      // The first mark is the guarded call itself; the second is the decoder's own step
      var marks = 0;
      Faults.hook = (site) {
        if (site == GuardSite.decode && ++marks == 2) throw StateError('injected');
      };
      addTearDown(() => Faults.hook = null);
      final loaded = <ui.Image>[];
      final result = await Guard.async(GuardSite.decode, session, () async {
        loaded.add(await images.load(box(10, 10), fixture('picture.png')));
        return true;
      });
      expect(result, isNull);
      expect(marks, 2);
      expect(loaded, isEmpty);
      expect(session.failed, isTrue);
      expect(session.failure, SkipReason.imageDecodeFailed);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(memory.used, 0);
    });
  });
}
