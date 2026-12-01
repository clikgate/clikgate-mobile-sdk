import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clikgate_engage/src/assets/store.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/files.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:clikgate_engage/src/safety/work.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const String folder = '/cache/clikgate_messages/assets';
const int kb = 1024;
const int mb = 1024 * 1024;

Matcher refusedWith(SkipReason reason) => throwsA(isA<Refused>().having((e) => e.reason, 'reason', reason));

void main() {
  late MemoryFiles files;
  late AssetStore store;
  var free = 500 * mb;
  var wall = 1000000;

  AssetStore open() => AssetStore(files, folder, () async => free);

  setUp(() {
    Work.inline = true;
    files = MemoryFiles();
    free = 500 * mb;
    wall = 1000000;
    MsgClock.wallMs = () => wall;
    store = open();
  });

  tearDown(() {
    Work.inline = false;
    MsgClock.reset();
  });

  /// Stores a made-up image of [length] bytes and answers its checksum.
  Future<String> add(int seed, int length, {AssetStore? into}) async {
    final body = blob(seed, length);
    final sha = shaOf(body);
    expect(await (into ?? store).put(sha, length, body), Ingest.stored, reason: 'image $seed');
    return sha;
  }

  group('storing and reading', () {
    test('an image is one file named by its checksum, in the folder inside the app\'s cache', () async {
      expect(AssetStore.folderIn('/data/user/0/app/cache'), '/data/user/0/app/cache/clikgate_messages/assets');
      final body = blob(1, 3000);
      final sha = shaOf(body);
      expect(await store.ready(sha, 3000), isFalse);
      expect(await store.put(sha, 3000, body), Ingest.stored);
      expect(files.files['$folder/$sha'], body);
      expect(await store.ready(sha, 3000), isTrue);
      expect(await store.load(sha, 3000), body);
      expect(await store.usedBytes(), 3000);
    });

    test('a message that gives no length takes the file at the length it has', () async {
      final sha = await add(2, 700);
      expect(await store.ready(sha, 0), isTrue);
      expect(await store.load(sha, 0), hasLength(700));
    });

    test('what arrives with another checksum, another length or no bytes is not the image', () async {
      final body = blob(3, 1000);
      final sha = shaOf(body);
      expect(await store.put(sha, 1000, blob(4, 1000)), Ingest.corrupt);
      expect(await store.put(sha, 999, body), Ingest.corrupt);
      expect(await store.put(sha, 1001, body), Ingest.corrupt);
      expect(await store.put(sha, 0, Uint8List(0)), Ingest.corrupt);
      expect(files.files, isEmpty);
      expect(await store.ready(sha, 1000), isFalse);
    });

    test('an image over 512 KB is never stored', () async {
      final big = blob(5, 512 * kb + 1);
      expect(await store.put(shaOf(big), big.length, big), Ingest.tooBig);
      // Also when the message only says so
      final small = blob(6, 100);
      expect(await store.put(shaOf(small), 600 * kb, small), Ingest.tooBig);
      expect(files.files, isEmpty);
      // At the limit it is
      final most = blob(7, 512 * kb);
      expect(await store.put(shaOf(most), most.length, most), Ingest.stored);
    });

    test('only a checksum is ever a file name', () async {
      final body = blob(8, 50);
      final sha = shaOf(body);
      for (final name in [
        '',
        'picture.png',
        '../../etc/passwd',
        sha.toUpperCase(),
        sha.substring(1),
        '${sha}a',
        '${sha.substring(0, 63)}g',
        '${sha.substring(0, 62)}/a',
        'index.json',
      ]) {
        expect(AssetStore.isSha(name), isFalse, reason: name);
        expect(await store.put(name, 50, body), Ingest.tooBig, reason: name);
        expect(await store.ready(name, 50), isFalse, reason: name);
        await expectLater(store.load(name, 50), refusedWith(SkipReason.assetMissing), reason: name);
      }
      expect(AssetStore.isSha(sha), isTrue);
      expect(AssetStore.isSha(42), isFalse);
      expect(AssetStore.isSha(null), isFalse);
      expect(files.files, isEmpty);
    });

    test('an image that isn\'t stored is missing', () async {
      await expectLater(store.load(shaOf(blob(9, 10)), 10), refusedWith(SkipReason.assetMissing));
    });

    test('a write that fails stores nothing', () async {
      files.failWrites = true;
      final body = blob(10, 400);
      final sha = shaOf(body);
      expect(await store.put(sha, 400, body), Ingest.failed);
      expect(await store.ready(sha, 400), isFalse);
      expect(await store.usedBytes(), 0);
      files.failWrites = false;
      expect(await store.put(sha, 400, body), Ingest.stored);
    });
  });

  group('the check of a stored file', () {
    test('a file is read and checked the first time it is used in a launch, and not again', () async {
      final sha = await add(11, 2000);
      // Stored in this launch: already checked while it was written
      files.reads = 0;
      expect(await store.ready(sha, 2000), isTrue);
      expect(files.reads, 0);

      // A new launch: the first use reads it, later ones don't
      store = open();
      files.reads = 0;
      expect(await store.ready(sha, 2000), isTrue);
      final afterFirst = files.reads;
      expect(afterFirst, greaterThanOrEqualTo(1));
      expect(await store.ready(sha, 2000), isTrue);
      expect(await store.ready(sha, 2000), isTrue);
      expect(files.reads, afterFirst);
      // Reading it for the decoder reads the file, without checking it twice
      expect(await store.load(sha, 2000), hasLength(2000));
    });

    test('a stored file whose content isn\'t its name is deleted, reported and never used', () async {
      final sha = shaOf(blob(12, 900));
      files.files['$folder/$sha'] = blob(13, 900);
      final told = <String>[];
      store.onCorrupt = told.add;
      expect(await store.ready(sha, 900), isFalse);
      expect(files.files.containsKey('$folder/$sha'), isFalse);
      expect(told, [sha]);
      await expectLater(store.load(sha, 900), refusedWith(SkipReason.assetMissing));
    });

    test('reading such a file for the decoder says it is corrupt', () async {
      final sha = shaOf(blob(14, 900));
      files.files['$folder/$sha'] = blob(15, 900);
      await expectLater(store.load(sha, 900), refusedWith(SkipReason.assetCorrupt));
      expect(files.files.containsKey('$folder/$sha'), isFalse);
    });

    test('a stored image is not the image of a message that gives it another length, and stays for the others',
        () async {
      final sha = await add(16, 1200);
      store = open();
      final told = <String>[];
      store.onCorrupt = told.add;
      expect(await store.ready(sha, 1300), isFalse);
      await expectLater(store.load(sha, 1300), refusedWith(SkipReason.assetMissing));
      // The file is the image its name says: it is kept, and nobody is told it was damaged
      expect(files.files.containsKey('$folder/$sha'), isTrue);
      expect(told, isEmpty);
      expect(await store.ready(sha, 1200), isTrue);
      expect(await store.load(sha, 1200), hasLength(1200));
      // Asked again with the wrong length, now that the file was checked: the same answer
      expect(await store.ready(sha, 1300), isFalse);
      await expectLater(store.load(sha, 1300), refusedWith(SkipReason.assetMissing));
      expect(files.files.containsKey('$folder/$sha'), isTrue);
    });

    test('a file of another length whose content isn\'t its name either is deleted', () async {
      final sha = shaOf(blob(160, 1200));
      files.files['$folder/$sha'] = blob(161, 1100);
      final told = <String>[];
      store.onCorrupt = told.add;
      expect(await store.ready(sha, 1200), isFalse);
      expect(files.files.containsKey('$folder/$sha'), isFalse);
      expect(told, [sha]);
    });

    test('an empty file and a file over 512 KB found in the folder are not images', () async {
      final empty = shaOf(blob(17, 5));
      final huge = shaOf(blob(18, 6));
      files.files['$folder/$empty'] = Uint8List(0);
      files.files['$folder/$huge'] = Uint8List(513 * kb);
      await expectLater(store.load(empty, 0), refusedWith(SkipReason.assetCorrupt));
      expect(await store.ready(huge, 0), isFalse);
      expect(files.files, isEmpty);
    });

    test('a file the system removed while the app ran is missing, not corrupt, and is forgotten', () async {
      final sha = await add(19, 800);
      files.files.remove('$folder/$sha');
      final told = <String>[];
      store.onCorrupt = told.add;
      await expectLater(store.load(sha, 800), refusedWith(SkipReason.assetMissing));
      expect(told, isEmpty);
      expect(await store.usedBytes(), 0);
      // It can be stored again
      expect(await store.put(sha, 800, blob(19, 800)), Ingest.stored);
    });

    test('a check that couldn\'t be finished is not proof of damage: the file stays', () async {
      final sha = await add(20, 1500);
      var fail = true;
      store = AssetStore(files, folder, () async => free, checksum: (bytes) async {
        if (fail) throw const BudgetExceeded();
        return shaOf(bytes);
      });
      expect(await store.ready(sha, 1500), isFalse);
      await expectLater(store.load(sha, 1500), refusedWith(SkipReason.assetMissing));
      expect(files.files.containsKey('$folder/$sha'), isTrue);
      fail = false;
      expect(await store.ready(sha, 1500), isTrue);
    });

    test('a download whose check couldn\'t be finished is not stored this time', () async {
      store = AssetStore(files, folder, () async => free, checksum: (bytes) async => throw const WorkFailed());
      final body = blob(21, 100);
      expect(await store.put(shaOf(body), 100, body), Ingest.failed);
      expect(files.files, isEmpty);
    });
  });

  group('room', () {
    test('while the phone has under 50 MB free nothing new is written, and what is stored stays', () async {
      final kept = await add(22, 1000);
      free = 50 * mb - 1;
      expect(await store.lowStorage(), isTrue);
      final body = blob(23, 1000);
      expect(await store.put(shaOf(body), 1000, body), Ingest.lowStorage);
      expect(files.files.keys, ['$folder/$kept', '$folder/index.json']);
      expect(await store.load(kept, 1000), hasLength(1000));
      free = 50 * mb;
      expect(await store.lowStorage(), isFalse);
      expect(await store.put(shaOf(body), 1000, body), Ingest.stored);
    });

    test('free space that can\'t be told counts as short', () async {
      free = -1;
      expect(await store.lowStorage(), isTrue);
      store = AssetStore(files, folder, () async => throw StateError('no'));
      expect(await store.lowStorage(), isTrue);
      final body = blob(24, 10);
      expect(await store.put(shaOf(body), 10, body), Ingest.lowStorage);
    });

    test('at 10 MB, files no message uses go first, the one used longest ago first', () async {
      // Twenty images of 500 KB: 10,240,000 bytes, just under the 10 MB the store keeps
      final all = <String>[];
      for (var i = 0; i < 20; i++) {
        wall += 1000;
        all.add(await add(100 + i, 500 * kb));
      }
      expect(await store.usedBytes(), 20 * 500 * kb);
      // 0 to 9 are live, 10 to 14 are of messages still to come, 15 to 19 are used by nothing
      store.setInUse(all.sublist(0, 10), all.sublist(0, 15));
      wall += 1000;
      final extra = await add(200, 500 * kb);
      expect(files.files.containsKey('$folder/${all[15]}'), isFalse, reason: 'the oldest unused file went');
      for (var i = 0; i < 20; i++) {
        if (i != 15) expect(files.files.containsKey('$folder/${all[i]}'), isTrue, reason: 'image $i');
      }
      expect(files.files.containsKey('$folder/$extra'), isTrue);
      expect(await store.usedBytes(), lessThanOrEqualTo(AssetStore.capBytes));
    });

    test('then files of messages still to come, the least recently used first; never a live message\'s file', () async {
      final all = <String>[];
      for (var i = 0; i < 20; i++) {
        wall += 1000;
        all.add(await add(300 + i, 500 * kb));
      }
      // 0 to 17 live, 18 and 19 to come; 18 was stored before 19, but is used again later
      store.setInUse(all.sublist(0, 18), all);
      wall += 2 * 60 * 60 * 1000;
      expect(await store.ready(all[18], 500 * kb), isTrue);
      wall += 1000;
      final first = await add(400, 500 * kb);
      expect(files.files.containsKey('$folder/${all[19]}'), isFalse, reason: 'used longest ago');
      expect(files.files.containsKey('$folder/${all[18]}'), isTrue);
      // The new image belongs to a message still to come too, and was used after the other one
      store.setInUse(all.sublist(0, 18), [...all, first]);
      wall += 1000;
      final second = await add(401, 500 * kb);
      expect(files.files.containsKey('$folder/${all[18]}'), isFalse);
      expect(files.files.containsKey('$folder/$first'), isTrue);
      // Now only live files and the two new ones (which nothing uses yet) are there
      final body = blob(402, 500 * kb);
      store.setInUse([...all.sublist(0, 18), first, second], [...all.sublist(0, 18), first, second]);
      expect(await store.put(shaOf(body), body.length, body), Ingest.noRoom);
      for (var i = 0; i < 18; i++) {
        expect(files.files.containsKey('$folder/${all[i]}'), isTrue, reason: 'live image $i');
      }
      expect(files.files.containsKey('$folder/$first'), isTrue);
      expect(files.files.containsKey('$folder/$second'), isTrue);
      expect(files.files.containsKey('$folder/${shaOf(body)}'), isFalse);
    });

    test('a small image still fits when the large ones leave room for it', () async {
      final all = <String>[];
      for (var i = 0; i < 20; i++) {
        all.add(await add(500 + i, 500 * kb));
      }
      store.setInUse(all, all);
      // 245,760 bytes are left under the cap
      final fits = blob(600, 200 * kb);
      expect(await store.put(shaOf(fits), fits.length, fits), Ingest.stored);
      store.setInUse([...all, shaOf(fits)], [...all, shaOf(fits)]);
      final over = blob(601, 100 * kb);
      expect(await store.put(shaOf(over), over.length, over), Ingest.noRoom);
    });

    test('two downloads arriving together are stored one after the other, each with its own room', () async {
      final all = <String>[];
      for (var i = 0; i < 19; i++) {
        all.add(await add(700 + i, 500 * kb));
      }
      final a = blob(800, 500 * kb);
      final b = blob(801, 500 * kb);
      final live = [...all, shaOf(a), shaOf(b)];
      store.setInUse(live, live);
      final results = await Future.wait([store.put(shaOf(a), a.length, a), store.put(shaOf(b), b.length, b)]);
      expect(results, [Ingest.stored, Ingest.noRoom]);
      expect(await store.usedBytes(), 20 * 500 * kb);
    });
  });

  group('housekeeping', () {
    test('a sweep removes what no live or coming message uses, and what an interrupted write left behind', () async {
      final live = await add(30, 1000);
      final coming = await add(31, 1000);
      final gone = await add(32, 1000);
      files.files['$folder/$gone.part'] = Uint8List(10);
      files.files['$folder/index.json.part'] = Uint8List(3);
      files.files['$folder/notes.txt'] = Uint8List(3);
      store = open();
      store.setInUse([live], [live, coming]);
      await store.sweep();
      expect(files.files.keys.toSet(), {'$folder/$live', '$folder/$coming', '$folder/index.json'});
      expect(await store.ready(live, 1000), isTrue);
      expect(await store.ready(coming, 1000), isTrue);
      expect(await store.ready(gone, 1000), isFalse);
    });

    test('before anyone has said what is in use, a sweep leaves the images alone', () async {
      final sha = await add(33, 1000);
      files.files['$folder/$sha.part'] = Uint8List(10);
      store = open();
      await store.sweep();
      expect(files.files.containsKey('$folder/$sha'), isTrue);
      expect(files.files.containsKey('$folder/$sha.part'), isFalse);
    });

    test('a sweep brings a folder that grew over 10 MB back under it, and removes files over 512 KB', () async {
      final names = <String>[];
      for (var i = 0; i < 22; i++) {
        final body = blob(900 + i, 500 * kb);
        names.add(shaOf(body));
        files.files['$folder/${names[i]}'] = body;
      }
      final huge = shaOf(blob(950, 9));
      files.files['$folder/$huge'] = Uint8List(600 * kb);
      store = open();
      store.setInUse(names.sublist(0, 5), [...names, huge]);
      await store.sweep();
      expect(files.files.containsKey('$folder/$huge'), isFalse);
      expect(await store.usedBytes(), lessThanOrEqualTo(AssetStore.capBytes));
      for (var i = 0; i < 5; i++) {
        expect(files.files.containsKey('$folder/${names[i]}'), isTrue);
      }
    });

    test('clear deletes everything, and the store goes on working', () async {
      final sha = await add(34, 1000);
      await store.clear();
      expect(files.files, isEmpty);
      expect(await store.ready(sha, 1000), isFalse);
      expect(await store.usedBytes(), 0);
      expect(await store.put(sha, 1000, blob(34, 1000)), Ingest.stored);
      expect(await store.ready(sha, 1000), isTrue);
    });
  });

  group('across launches', () {
    test('an image stored in one launch is there in the next, with no download', () async {
      final sha = await add(40, 5000);
      store = open();
      expect(await store.usedBytes(), 5000);
      expect(await store.ready(sha, 5000), isTrue);
      expect(await store.load(sha, 5000), blob(40, 5000));
    });

    test('when each file was last used is remembered, so the next launch still removes the right one', () async {
      final all = <String>[];
      for (var i = 0; i < 20; i++) {
        wall += 1000;
        all.add(await add(1000 + i, 500 * kb));
      }
      // The first one stored is used again much later
      wall += 3 * 60 * 60 * 1000;
      expect(await store.ready(all[0], 500 * kb), isTrue);
      final saved = jsonDecode(utf8.decode(files.files['$folder/index.json']!)) as Map<String, Object?>;
      expect(saved[all[0]], wall);
      expect(saved.length, 20);

      store = open();
      store.setInUse(const [], all);
      wall += 1000;
      await add(1100, 500 * kb);
      expect(files.files.containsKey('$folder/${all[0]}'), isTrue, reason: 'used most recently');
      expect(files.files.containsKey('$folder/${all[1]}'), isFalse, reason: 'used longest ago');
    });

    test('a use is written down at most once an hour for a file', () async {
      final sha = await add(41, 100);
      final writes = files.writes;
      wall += 59 * 60 * 1000;
      expect(await store.ready(sha, 100), isTrue);
      expect(files.writes, writes);
      wall += 2 * 60 * 1000;
      expect(await store.ready(sha, 100), isTrue);
      expect(files.writes, writes + 1);
    });

    test('a damaged list of last uses is an empty one', () async {
      final a = await add(42, 500 * kb);
      final b = await add(43, 500 * kb);
      for (final damaged in ['', '{', '[1,2]', 'null', '{"$a":"yesterday"}', '\u0000\u0001']) {
        files.files['$folder/index.json'] = Uint8List.fromList(utf8.encode(damaged));
        store = open();
        expect(await store.ready(a, 500 * kb), isTrue, reason: damaged);
        expect(await store.ready(b, 500 * kb), isTrue, reason: damaged);
        expect(await store.usedBytes(), 2 * 500 * kb, reason: damaged);
      }
      // And it is written afresh
      wall += 2 * 60 * 60 * 1000;
      expect(await store.ready(a, 500 * kb), isTrue);
      final saved = jsonDecode(utf8.decode(files.files['$folder/index.json']!)) as Map<String, Object?>;
      expect(saved.keys, contains(a));
    });

    test('a list of last uses that names files that are gone doesn\'t bring them back', () async {
      final sha = await add(44, 100);
      files.files.remove('$folder/$sha');
      store = open();
      expect(await store.ready(sha, 100), isFalse);
      expect(await store.usedBytes(), 0);
    });
  });

  group('on the phone\'s own disk, with the checksum worked out in the background isolate', () {
    late Directory temp;

    setUp(() {
      Work.inline = false;
      temp = Directory.systemTemp.createTempSync('clikgate_engage_assets');
    });

    tearDown(() => temp.deleteSync(recursive: true));

    test('an image is stored, found again by a new store, and a damaged file is caught', () async {
      final disk = DiskFiles();
      final where = AssetStore.folderIn(temp.path);
      final spawned = Work.spawned;
      var real = AssetStore(disk, where, () async => free);
      final body = blob(50, 40 * kb);
      final sha = shaOf(body);
      expect(await real.put(sha, body.length, body), Ingest.stored);
      expect(Work.spawned, spawned + 1);
      expect(File('$where/$sha').readAsBytesSync(), body);

      real = AssetStore(disk, where, () async => free);
      expect(await real.load(sha, body.length), body);
      expect(Work.spawned, spawned + 2);

      // The file is damaged on the disk between two launches
      File('$where/$sha').writeAsBytesSync(blob(51, 40 * kb));
      real = AssetStore(disk, where, () async => free);
      await expectLater(real.load(sha, body.length), refusedWith(SkipReason.assetCorrupt));
      expect(File('$where/$sha').existsSync(), isFalse);
    });
  });
}
