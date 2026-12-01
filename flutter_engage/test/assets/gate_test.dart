import 'dart:async';
import 'dart:typed_data';

import 'package:clikgate_engage/src/assets/gate.dart';
import 'package:clikgate_engage/src/assets/store.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:clikgate_engage/src/safety/work.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const String folder = '/cache/clikgate_messages/assets';
const int kb = 1024;
const int mb = 1024 * 1024;
const String shaA = '1111111111111111111111111111111111111111111111111111111111111111';
const String shaB = '2222222222222222222222222222222222222222222222222222222222222222';
const String shaC = '3333333333333333333333333333333333333333333333333333333333333333';

Map<String, Object?> variant(String sha, {int bytes = 2000, int width = 100, int height = 50}) =>
    {'sha256': sha, 'bytes': bytes, 'content_type': 'image/webp', 'width': width, 'height': height};

Map<String, Object?> assetsOf(Map<String, Object?> variants) => {
      'ias_one': {'width': 100, 'height': 50, 'variants': variants},
    };

/// A phone with a store, a server that has some images, and a gate between them. Time only moves when a test
/// moves it.
class Phone {
  Phone() {
    store = AssetStore(files, folder, () async => free);
    gate = AssetGate(store, fetch, () async => network, mayDownload: () => may);
    gate.onStored = () => stored++;
    MsgClock.micros = () => now;
    MsgClock.wallMs = () => wall;
  }

  final MemoryFiles files = MemoryFiles();
  late final AssetStore store;
  late final AssetGate gate;

  /// What the server has, by checksum; what it was asked for, in order; and how much the gate would read.
  final Map<String, Uint8List> server = {};
  final List<String> asked = [];
  final List<int> limits = [];
  Future<Uint8List?> Function(String sha256)? answer;

  int network = 2;
  bool may = true;
  int free = 500 * mb;
  int stored = 0;
  int now = 5000000;
  int wall = 1800000000000;

  Future<Uint8List?> fetch(String sha256, int maxBytes) {
    asked.add(sha256);
    limits.add(maxBytes);
    final custom = answer;
    return custom != null ? custom(sha256) : Future.value(server[sha256]);
  }

  /// An image of [length] bytes that the server has.
  AssetNeed image(int seed, int length, {int width = 100, int height = 100}) {
    final body = blob(seed, length);
    final sha = shaOf(body);
    server[sha] = body;
    return AssetNeed('ias_$seed', sha, length, width, height);
  }

  /// Lets [time] pass on every clock, and everything due in it happen.
  Future<void> pass(WidgetTester tester, Duration time) async {
    now += time.inMicroseconds;
    wall += time.inMilliseconds;
    await tester.pump(time);
  }

  bool has(AssetNeed need) => files.files.containsKey('$folder/${need.sha256}');
}

MessageRef ref(String id) => MessageRef('iam_$id', 1);

void main() {
  late Phone phone;
  late List<String> reports;

  setUp(() {
    Work.inline = true;
    Safety.reset();
    reports = collectReports();
    phone = Phone();
  });

  tearDown(() {
    phone.gate.stop();
    Work.inline = false;
    Safety.reset();
    MsgClock.reset();
  });

  /// A test in which time is the test's own: nothing waits for real, and whatever the gate still waits for at
  /// the end is let go.
  void gateTest(String description, Future<void> Function(WidgetTester tester) body) {
    testWidgets(description, (tester) async {
      try {
        await body(tester);
      } finally {
        phone.gate.stop();
      }
    });
  }

  group('which file a phone takes for an image', () {
    final all = assetsOf({
      '1x': variant(shaA, width: 100, height: 50),
      '2x': variant(shaB, width: 200, height: 100),
      '3x': variant(shaC, width: 300, height: 150),
    });

    test('the smallest that is at least the screen\'s density', () {
      for (final (density, sha) in [
        (0.75, shaA),
        (1.0, shaA),
        (1.25, shaA),
        (1.5, shaB),
        (2.0, shaB),
        (2.25, shaB),
        (2.625, shaC),
        (3.0, shaC),
        (4.0, shaC)
      ]) {
        final need = AssetNeed.from(all, 'ias_one', density)!;
        expect(need.sha256, sha, reason: '$density');
        expect(need.assetId, 'ias_one');
        expect(need.tooLarge, isFalse);
      }
      final need = AssetNeed.from(all, 'ias_one', 2.0)!;
      expect(need.bytes, 2000);
      expect((need.pixelWidth, need.pixelHeight), (200, 100));
      expect((need.size.width, need.size.height), (200, 100));
    });

    test('a phone with little memory never starts at the largest', () {
      expect(AssetNeed.from(all, 'ias_one', 3.0, lowMemory: true)!.sha256, shaB);
      expect(AssetNeed.from(all, 'ias_one', 1.0, lowMemory: true)!.sha256, shaA);
    });

    test('the nearest when the one it wants is missing', () {
      final without2 = assetsOf({'1x': variant(shaA), '3x': variant(shaC)});
      expect(AssetNeed.from(without2, 'ias_one', 2.0)!.sha256, shaC);
      final only1 = assetsOf({'1x': variant(shaA)});
      expect(AssetNeed.from(only1, 'ias_one', 3.0)!.sha256, shaA);
      final only3 = assetsOf({'3x': variant(shaC)});
      expect(AssetNeed.from(only3, 'ias_one', 1.0)!.sha256, shaC);
      final without1 = assetsOf({'2x': variant(shaB), '3x': variant(shaC)});
      expect(AssetNeed.from(without1, 'ias_one', 1.0)!.sha256, shaB);
      final without3 = assetsOf({'1x': variant(shaA), '2x': variant(shaB)});
      expect(AssetNeed.from(without3, 'ias_one', 3.0)!.sha256, shaB);
    });

    test('a file over 512 KB, 4,096 pixels a side or 8 megapixels is passed over for the next one', () {
      final heavy = assetsOf({
        '1x': variant(shaA),
        '2x': variant(shaB, bytes: 512 * kb + 1),
        '3x': variant(shaC, width: 4097, height: 10),
      });
      expect(AssetNeed.from(heavy, 'ias_one', 3.0)!.sha256, shaA);
      expect(AssetNeed.from(heavy, 'ias_one', 2.0)!.sha256, shaA);
      final wide =
          assetsOf({'2x': variant(shaB, width: 4000, height: 2001), '1x': variant(shaA, width: 4000, height: 2000)});
      expect(AssetNeed.from(wide, 'ias_one', 2.0)!.sha256, shaA);
      // At the limits a file is taken
      final most = assetsOf({'2x': variant(shaB, bytes: 512 * kb, width: 4096, height: 1953)});
      expect(AssetNeed.from(most, 'ias_one', 2.0)!.tooLarge, isFalse);
    });

    test('when every file is too large, the first one tried comes back saying so', () {
      final none = assetsOf({
        '1x': variant(shaA, bytes: 600 * kb),
        '2x': variant(shaB, width: 5000, height: 5000),
        '3x': variant(shaC, width: 3000, height: 3000),
      });
      final need = AssetNeed.from(none, 'ias_one', 2.0)!;
      expect(need.sha256, shaB);
      expect(need.tooLarge, isTrue);
    });

    test('an entry that isn\'t a usable file is passed over; with none there is nothing to take', () {
      final odd = assetsOf({
        '3x': variant('not-a-checksum'),
        '2x': {'sha256': shaB, 'bytes': 0, 'width': 10, 'height': 10},
        '1x': variant(shaA),
      });
      expect(AssetNeed.from(odd, 'ias_one', 3.0)!.sha256, shaA);
      for (final broken in <Object?>[
        {'sha256': 'ABCDEF${shaA.substring(6)}', 'bytes': 10, 'width': 1, 'height': 1},
        {'sha256': shaA, 'bytes': '10', 'width': 1, 'height': 1},
        {'sha256': shaA, 'bytes': 10, 'width': 1.5, 'height': 1},
        {'sha256': shaA, 'bytes': 10, 'width': 1, 'height': 0},
        {'sha256': shaA, 'bytes': -1, 'width': 1, 'height': 1},
        {'bytes': 10, 'width': 1, 'height': 1},
        'file',
        null,
      ]) {
        expect(AssetNeed.from(assetsOf({'1x': broken}), 'ias_one', 1.0), isNull, reason: '$broken');
      }
      expect(AssetNeed.from(assetsOf({}), 'ias_one', 1.0), isNull);
      expect(
          AssetNeed.from({
            'ias_one': {'width': 1}
          }, 'ias_one', 1.0),
          isNull);
      expect(AssetNeed.from({'ias_one': 'x'}, 'ias_one', 1.0), isNull);
      expect(AssetNeed.from(all, 'ias_other', 1.0), isNull);
      expect(AssetNeed.from(null, 'ias_one', 1.0), isNull);
      expect(AssetNeed.from([all], 'ias_one', 1.0), isNull);
    });
  });

  group('downloading', () {
    gateTest('live messages first, small images before large ones, and each image once', (tester) async {
      final liveLarge = phone.image(1, 80 * kb);
      final liveSmall = phone.image(2, 20 * kb);
      final comingSmall = phone.image(3, 10 * kb);
      final comingLarge = phone.image(4, 50 * kb);
      final shared = phone.image(5, 30 * kb);
      final soon = phone.wall + 2 * 60 * 60 * 1000;
      await phone.gate.sync([
        AssetsOf([comingLarge, shared], liveNow: false, startsAtMs: soon, ref: ref('c1')),
        AssetsOf([comingSmall], liveNow: false, startsAtMs: soon, ref: ref('c2')),
        AssetsOf([liveLarge, shared], liveNow: true, ref: ref('l1')),
        AssetsOf([liveSmall], liveNow: true, ref: ref('l2')),
      ]);
      await phone.gate.settled;
      expect(phone.asked, [liveSmall.sha256, shared.sha256, liveLarge.sha256, comingSmall.sha256, comingLarge.sha256]);
      expect(phone.stored, 5);
      for (final need in [liveLarge, liveSmall, comingSmall, comingLarge, shared]) {
        expect(phone.has(need), isTrue);
        expect(phone.gate.downloading(need.sha256), isFalse);
      }
      expect(await phone.gate.ready([liveLarge, liveSmall, comingSmall, comingLarge, shared]), isTrue);
      expect(reports, isEmpty);
    });

    gateTest('an image that is already on the phone is not downloaded, and nobody is told', (tester) async {
      final need = phone.image(6, 3000);
      expect(await phone.store.put(need.sha256, 3000, phone.server[need.sha256]!), Ingest.stored);
      await phone.gate.sync([
        AssetsOf([need], liveNow: true, ref: ref('m')),
      ]);
      await phone.gate.settled;
      expect(phone.asked, isEmpty);
      expect(phone.stored, 0);
      expect(await phone.gate.ready([need]), isTrue);
      // Nor at the next manifest
      await phone.gate.sync([
        AssetsOf([need], liveNow: true, ref: ref('m')),
      ]);
      await phone.gate.settled;
      expect(phone.asked, isEmpty);
    });

    gateTest(
        'on mobile data a small image downloads at once; a large one waits two minutes for Wi-Fi, then downloads anyway',
        (tester) async {
      phone.network = 1;
      final small = phone.image(7, 100 * kb);
      final large = phone.image(8, 100 * kb + 1);
      await phone.gate.sync([
        AssetsOf([small, large], liveNow: true, ref: ref('m')),
      ]);
      await phone.gate.settled;
      expect(phone.asked, [small.sha256]);
      expect(phone.gate.downloading(large.sha256), isTrue);
      await phone.pass(tester, const Duration(seconds: 119));
      expect(phone.asked, [small.sha256]);
      await phone.pass(tester, const Duration(seconds: 2));
      expect(phone.asked, [small.sha256, large.sha256]);
      expect(phone.has(large), isTrue);
    });

    gateTest('Wi-Fi arriving ends the wait', (tester) async {
      phone.network = 1;
      final large = phone.image(9, 300 * kb);
      await phone.gate.sync([
        AssetsOf([large], liveNow: true, ref: ref('m')),
      ]);
      await phone.gate.settled;
      expect(phone.asked, isEmpty);
      await phone.pass(tester, const Duration(seconds: 10));
      phone.network = 2;
      phone.gate.retry();
      await phone.gate.settled;
      expect(phone.asked, [large.sha256]);
    });

    gateTest('on mobile data the image of a message that starts later waits for Wi-Fi until a day before its start',
        (tester) async {
      phone.network = 1;
      final later = phone.image(10, 5 * kb);
      final starts = phone.wall + 3 * 24 * 60 * 60 * 1000;
      List<AssetsOf> manifest() => [
            AssetsOf([later], liveNow: false, startsAtMs: starts, ref: ref('later')),
          ];
      await phone.gate.sync(manifest());
      await phone.gate.settled;
      await phone.pass(tester, const Duration(hours: 1));
      expect(phone.asked, isEmpty);
      // Two days on, the manifest is read again: still more than a day to go
      await phone.pass(tester, const Duration(hours: 46));
      await phone.gate.sync(manifest());
      await phone.gate.settled;
      expect(phone.asked, isEmpty);
      // Within a day of its start it comes on any network
      await phone.pass(tester, const Duration(hours: 2));
      await phone.gate.sync(manifest());
      await phone.gate.settled;
      expect(phone.asked, [later.sha256]);
    });

    gateTest('on Wi-Fi the image of a message that starts later downloads ahead', (tester) async {
      final later = phone.image(11, 400 * kb);
      await phone.gate.sync([
        AssetsOf([later], liveNow: false, startsAtMs: phone.wall + 3 * 24 * 60 * 60 * 1000, ref: ref('later')),
      ]);
      await phone.gate.settled;
      expect(phone.asked, [later.sha256]);
    });

    gateTest('a failed download is tried again after 1, 5, 30 and 60 minutes, then every hour, never sooner',
        (tester) async {
      final need = phone.image(12, 2000);
      phone.answer = (_) async => null;
      await phone.gate.sync([
        AssetsOf([need], liveNow: true, ref: ref('m')),
      ]);
      await phone.gate.settled;
      expect(phone.asked, hasLength(1));
      var tries = 1;
      for (final minutes in [1, 5, 30, 60, 60, 60]) {
        await phone.pass(tester, Duration(minutes: minutes) - const Duration(seconds: 2));
        expect(phone.asked, hasLength(tries), reason: 'before $minutes minutes are up');
        await phone.pass(tester, const Duration(seconds: 3));
        expect(phone.asked, hasLength(++tries), reason: 'after $minutes minutes');
      }
      expect(phone.gate.downloading(need.sha256), isTrue);
      // Then the server has it
      phone.answer = null;
      await phone.pass(tester, const Duration(minutes: 61));
      expect(phone.has(need), isTrue);
      expect(phone.stored, 1);
      // Nothing was reported: a download that fails only has to be made again
      expect(reports, isEmpty);
    });

    gateTest('the network coming back, or the app coming to the front, tries a failed download at once',
        (tester) async {
      final need = phone.image(13, 2000);
      phone.answer = (_) async => null;
      await phone.gate.sync([
        AssetsOf([need], liveNow: true, ref: ref('m')),
      ]);
      await phone.gate.settled;
      phone.answer = null;
      phone.gate.retry();
      await phone.gate.settled;
      expect(phone.asked, hasLength(2));
      expect(phone.has(need), isTrue);
    });

    gateTest('what arrives isn\'t the image: nothing is stored, the message says why it waits, and it is fetched again',
        (tester) async {
      final need = phone.image(14, 2000);
      phone.answer = (_) async => blob(99, 2000);
      await phone.gate.sync([
        AssetsOf([need], liveNow: true, ref: ref('a')),
        AssetsOf([need], liveNow: true, ref: ref('b')),
      ]);
      await phone.gate.settled;
      expect(phone.has(need), isFalse);
      expect(await phone.gate.ready([need]), isFalse);
      expect(reports, ['iam_a:1:asset_corrupt', 'iam_b:1:asset_corrupt']);
      phone.answer = null;
      await phone.pass(tester, const Duration(seconds: 61));
      expect(phone.has(need), isTrue);
      expect(await phone.gate.ready([need]), isTrue);
    });

    gateTest('an answer of another length than the message gives is not the image either', (tester) async {
      final need = phone.image(140, 2000);
      // The server has a longer file under that checksum's address
      phone.answer = (_) async => Uint8List.fromList([...phone.server[need.sha256]!, 1, 2, 3]);
      await phone.gate.sync([
        AssetsOf([need], liveNow: true, ref: ref('m')),
      ]);
      await phone.gate.settled;
      expect(phone.has(need), isFalse);
      expect(reports, ['iam_m:1:asset_corrupt']);
      // The gate reads up to what a message image may be, whatever length the message gives
      expect(phone.limits, [512 * kb]);
      expect(phone.gate.downloading(need.sha256), isTrue);
    });

    gateTest('when the images of live messages fill the store, a new message waits and says why', (tester) async {
      final live = [for (var i = 0; i < 20; i++) phone.image(100 + i, 500 * kb)];
      await phone.gate.sync([
        AssetsOf(live, liveNow: true, ref: ref('full')),
      ]);
      await phone.gate.settled;
      expect(await phone.gate.ready(live), isTrue);
      final extra = phone.image(200, 500 * kb);
      await phone.gate.sync([
        AssetsOf(live, liveNow: true, ref: ref('full')),
        AssetsOf([extra], liveNow: true, ref: ref('extra')),
      ]);
      await phone.gate.settled;
      expect(phone.has(extra), isFalse);
      expect(reports, ['iam_extra:1:asset_store_full']);
      expect(await phone.gate.ready(live), isTrue);
      // A message ends and its images go: now there is room
      await phone.gate.sync([
        AssetsOf(live.sublist(0, 19), liveNow: true, ref: ref('full')),
        AssetsOf([extra], liveNow: true, ref: ref('extra')),
      ]);
      await phone.gate.settled;
      await phone.pass(tester, const Duration(seconds: 61));
      expect(phone.has(extra), isTrue);
      expect(phone.has(live[19]), isFalse);
    });

    gateTest('an image larger than a message image may be is never downloaded, and its message says why',
        (tester) async {
      final heavy = AssetNeed('ias_h', shaA, 600 * kb, 100, 100);
      final wide = AssetNeed('ias_w', shaB, 1000, 5000, 100);
      final fine = phone.image(15, 1000);
      await phone.gate.sync([
        AssetsOf([heavy, fine], liveNow: true, ref: ref('heavy')),
        AssetsOf([wide], liveNow: false, startsAtMs: phone.wall + 1000, ref: ref('wide')),
      ]);
      await phone.gate.settled;
      await phone.pass(tester, const Duration(hours: 3));
      expect(phone.asked, [fine.sha256]);
      expect(reports, ['iam_heavy:1:image_too_large', 'iam_wide:1:image_too_large']);
      expect(await phone.gate.ready([heavy]), isFalse);
      expect(await phone.gate.ready([fine]), isTrue);
      expect(phone.gate.downloading(shaA), isFalse);
    });

    gateTest('a server that sends more than a message image may be is asked once and never again', (tester) async {
      final need = phone.image(16, 1000);
      phone.answer = (_) async => blob(17, 513 * kb);
      await phone.gate.sync([
        AssetsOf([need], liveNow: true, ref: ref('m')),
      ]);
      await phone.gate.settled;
      await phone.pass(tester, const Duration(hours: 5));
      expect(phone.asked, hasLength(1));
      expect(reports, ['iam_m:1:image_too_large']);
      expect(phone.gate.downloading(need.sha256), isFalse);
      phone.gate.retry();
      await phone.gate.settled;
      expect(phone.asked, hasLength(1));
    });

    gateTest('nothing is downloaded while the add-on may not download; when that ends, it starts', (tester) async {
      phone.may = false;
      final need = phone.image(18, 1000);
      await phone.gate.sync([
        AssetsOf([need], liveNow: true, ref: ref('m')),
      ]);
      await phone.gate.settled;
      await phone.pass(tester, const Duration(minutes: 30));
      expect(phone.asked, isEmpty);
      expect(await phone.gate.ready([need]), isFalse);
      expect(phone.asked, isEmpty, reason: 'asking whether a message is ready never downloads');
      phone.may = true;
      phone.gate.retry();
      await phone.gate.settled;
      expect(phone.asked, [need.sha256]);
    });

    gateTest('nothing is downloaded while the phone is short of space', (tester) async {
      phone.free = 49 * mb;
      final need = phone.image(19, 1000);
      await phone.gate.sync([
        AssetsOf([need], liveNow: true, ref: ref('m')),
      ]);
      await phone.gate.settled;
      await phone.pass(tester, const Duration(minutes: 30));
      expect(phone.asked, isEmpty);
      phone.free = 51 * mb;
      phone.gate.retry();
      await phone.gate.settled;
      expect(phone.asked, [need.sha256]);
    });

    gateTest('without a network nothing is asked for; the gate looks again a minute later', (tester) async {
      phone.network = 0;
      final need = phone.image(20, 1000);
      await phone.gate.sync([
        AssetsOf([need], liveNow: true, ref: ref('m')),
      ]);
      await phone.gate.settled;
      await phone.pass(tester, const Duration(seconds: 59));
      expect(phone.asked, isEmpty);
      phone.network = 2;
      await phone.pass(tester, const Duration(seconds: 2));
      expect(phone.asked, [need.sha256]);
      expect(phone.has(need), isTrue);
    });

    gateTest('a new manifest doesn\'t wait for a download that is on its way', (tester) async {
      final first = phone.image(21, 1000);
      final second = phone.image(22, 1000);
      final held = Completer<Uint8List?>();
      phone.answer = (sha) => sha == first.sha256 ? held.future : Future.value(phone.server[sha]);
      await phone.gate.sync([
        AssetsOf([first], liveNow: true, ref: ref('one')),
      ]);
      await tester.pump();
      expect(phone.asked, [first.sha256]);
      await phone.gate.sync([
        AssetsOf([first], liveNow: true, ref: ref('one')),
        AssetsOf([second], liveNow: true, ref: ref('two')),
      ]);
      await tester.pump();
      expect(phone.asked, [first.sha256], reason: 'one download at a time');
      held.complete(phone.server[first.sha256]);
      await phone.gate.settled;
      expect(phone.asked, [first.sha256, second.sha256]);
      expect(await phone.gate.ready([first, second]), isTrue);
    });

    gateTest('a message that left the manifest: its image isn\'t fetched any more and what was stored goes',
        (tester) async {
      final kept = phone.image(23, 1000);
      final dropped = phone.image(24, 1000);
      final never = phone.image(25, 1000);
      phone.answer = (sha) async => sha == never.sha256 ? null : phone.server[sha];
      await phone.gate.sync([
        AssetsOf([kept], liveNow: true, ref: ref('kept')),
        AssetsOf([dropped, never], liveNow: true, ref: ref('dropped')),
      ]);
      await phone.gate.settled;
      expect(phone.has(dropped), isTrue);
      final before = phone.asked.length;
      await phone.gate.sync([
        AssetsOf([kept], liveNow: true, ref: ref('kept')),
      ]);
      await phone.gate.settled;
      expect(phone.has(dropped), isFalse);
      expect(phone.has(kept), isTrue);
      expect(phone.gate.downloading(never.sha256), isFalse);
      await phone.pass(tester, const Duration(hours: 3));
      expect(phone.asked, hasLength(before));
    });

    gateTest('a listener that fails doesn\'t stop the next download', (tester) async {
      final a = phone.image(26, 1000);
      final b = phone.image(27, 2000);
      phone.gate.onStored = () => throw StateError('listener');
      await phone.gate.sync([
        AssetsOf([a, b], liveNow: true, ref: ref('m')),
      ]);
      await phone.gate.settled;
      expect(phone.asked, [a.sha256, b.sha256]);
      expect(await phone.gate.ready([a, b]), isTrue);
    });

    gateTest('stop ends the waiting until something starts it again', (tester) async {
      final need = phone.image(28, 1000);
      phone.answer = (_) async => null;
      await phone.gate.sync([
        AssetsOf([need], liveNow: true, ref: ref('m')),
      ]);
      await phone.gate.settled;
      phone.gate.stop();
      await phone.pass(tester, const Duration(hours: 4));
      expect(phone.asked, hasLength(1));
      phone.answer = null;
      phone.gate.retry();
      await phone.gate.settled;
      expect(phone.has(need), isTrue);
    });
  });

  group('the gate itself', () {
    gateTest('a message is ready only when every image it needs is stored and checked', (tester) async {
      phone.may = false;
      final a = phone.image(30, 1000);
      final b = phone.image(31, 1000);
      await phone.gate.sync([
        AssetsOf([a, b], liveNow: true, ref: ref('m')),
      ]);
      expect(await phone.gate.ready([a, b]), isFalse);
      expect(await phone.store.put(a.sha256, 1000, phone.server[a.sha256]!), Ingest.stored);
      expect(await phone.gate.ready([a]), isTrue);
      expect(await phone.gate.ready([a, b]), isFalse);
      expect(await phone.store.put(b.sha256, 1000, phone.server[b.sha256]!), Ingest.stored);
      expect(await phone.gate.ready([a, b]), isTrue);
      expect(await phone.gate.ready(const []), isTrue);
      expect(phone.asked, isEmpty);
    });

    gateTest('an image the system removed is fetched again once the gate is told', (tester) async {
      final need = phone.image(32, 1000);
      await phone.gate.sync([
        AssetsOf([need], liveNow: true, ref: ref('m')),
      ]);
      await phone.gate.settled;
      // The system empties the app's cache while it runs
      phone.files.files.clear();
      await expectLater(phone.store.load(need.sha256, 1000),
          throwsA(isA<Refused>().having((e) => e.reason, 'reason', SkipReason.assetMissing)));
      expect(await phone.gate.ready([need]), isFalse);
      phone.gate.again(need.sha256);
      phone.gate.again(shaA);
      await phone.gate.settled;
      expect(phone.asked, [need.sha256, need.sha256]);
      expect(await phone.gate.ready([need]), isTrue);
      expect(reports, isEmpty);
    });

    gateTest('a stored file that fails its checksum is deleted, its message says why, and it is fetched again',
        (tester) async {
      final need = phone.image(33, 1000);
      phone.files.files['$folder/${need.sha256}'] = blob(34, 1000);
      await phone.gate.sync([
        AssetsOf([need], liveNow: true, ref: ref('m')),
      ]);
      await phone.gate.settled;
      expect(reports, ['iam_m:1:asset_corrupt']);
      expect(phone.asked, [need.sha256]);
      expect(phone.files.files['$folder/${need.sha256}'], phone.server[need.sha256]);
      expect(await phone.gate.ready([need]), isTrue);
    });

    gateTest('a file damaged on the disk between two launches is caught at the next launch\'s first manifest',
        (tester) async {
      final need = phone.image(35, 1000);
      await phone.gate.sync([
        AssetsOf([need], liveNow: true, ref: ref('m')),
      ]);
      await phone.gate.settled;
      // A new launch finds the file changed on the disk
      phone.files.files['$folder/${need.sha256}'] = blob(36, 1000);
      final next = Phone()
        ..files.files.addAll(phone.files.files)
        ..server.addAll(phone.server);
      phone.gate.stop();
      phone = next;
      await phone.gate.sync([
        AssetsOf([need], liveNow: true, ref: ref('m')),
      ]);
      await phone.gate.settled;
      expect(reports, ['iam_m:1:asset_corrupt']);
      expect(phone.asked, [need.sha256]);
      expect(await phone.store.load(need.sha256, 1000), phone.server[need.sha256]);
    });
  });
}
