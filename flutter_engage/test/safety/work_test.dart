import 'dart:io';

import 'package:clikgate_engage/src/safety/files.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:clikgate_engage/src/safety/work.dart';
import 'package:flutter_test/flutter_test.dart';

int _double(int value) => value * 2;

int _throws(int value) => throw StateError('no');

int _spins(int value) {
  // Work that never comes back by itself
  for (;;) {
    value = (value * 31 + 7) & 0xffffff;
  }
}

void main() {
  group('work in the background isolate', () {
    setUp(() => Work.inline = false);

    test('an answer comes back from another isolate', () async {
      final before = Work.spawned;
      expect(await Work.run(_double, 21), 42);
      expect(Work.spawned, before + 1);
    });

    test('work that throws fails with WorkFailed, never with what it threw', () async {
      await expectLater(Work.run(_throws, 1), throwsA(isA<WorkFailed>()));
    });

    test('work that passes its limit is stopped from outside and fails with BudgetExceeded', () async {
      final watch = Stopwatch()..start();
      await expectLater(
        Work.run(_spins, 1, limit: const Duration(milliseconds: 150)),
        throwsA(isA<BudgetExceeded>()),
      );
      expect(watch.elapsedMilliseconds, lessThan(5000));
      // The isolate is gone: new work still runs
      expect(await Work.run(_double, 4), 8);
    });

    test('in a test that asks for it, work runs in place', () async {
      Work.inline = true;
      addTearDown(() => Work.inline = false);
      final before = Work.spawned;
      expect(await Work.run(_double, 5), 10);
      expect(Work.spawned, before);
    });
  });

  group('the package\'s own files', () {
    late Directory folder;
    final files = DiskFiles();

    setUp(() => folder = Directory.systemTemp.createTempSync('clikgate_engage_files'));
    tearDown(() => folder.deleteSync(recursive: true));

    test('a file is written whole and read back; one that is too large or missing is not there', () async {
      final path = '${folder.path}/deep/er/state.json';
      expect(await files.readText(path), isNull);
      expect(await files.writeText(path, '{"a":1}'), isTrue);
      expect(await files.readText(path), '{"a":1}');
      expect(await files.read(path, 3), isNull);
      // Nothing is left beside it
      expect(await files.list('${folder.path}/deep/er'), {'state.json': 7});
    });

    test('a file that is not text reads as not there; removing twice is fine', () async {
      final path = '${folder.path}/x';
      expect(await files.write(path, [0xff, 0xfe, 0x00]), isTrue);
      expect(await files.readText(path), isNull);
      await files.remove(path);
      await files.remove(path);
      expect(await files.list(folder.path), isEmpty);
      await files.removeAll('${folder.path}/none');
    });

    test('a write that cannot be made answers false', () async {
      File('${folder.path}/blocker').writeAsStringSync('x');
      expect(await files.writeText('${folder.path}/blocker/inside', 'y'), isFalse);
    });
  });
}
