import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clikgate_engage/src/features/contracts.dart';
import 'package:clikgate_engage/src/features/ledger.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support.dart';
import 'rules_support.dart';

const String folder = '/data/clikgate_engage/live-abc';
const String file = '$folder/${Ledger.fileName}';

/// A moment of the phone's own local date and time.
int at(int y, int m, int d, [int h = 12, int min = 0]) => DateTime(y, m, d, h, min).millisecondsSinceEpoch;

/// Files whose writes wait until the test lets them finish.
class SlowFiles extends MemoryFiles {
  final List<Completer<void>> gates = [];
  int writing = 0;
  int most = 0;

  @override
  Future<bool> write(String path, List<int> bytes) async {
    writing++;
    if (writing > most) most = writing;
    final gate = Completer<void>();
    gates.add(gate);
    await gate.future;
    writing--;
    return super.write(path, bytes);
  }
}

void main() {
  late MemoryFiles files;
  late Ledger ledger;
  final now = at(2026, 12, 1);

  setUp(() async {
    freshStart();
    files = MemoryFiles();
    ledger = Ledger(files);
    await ledger.open(folder);
  });

  final a = entry('iam_a');
  final b = entry('iam_b');
  final pop = entry('iam_pop', overlay: true);
  final pop2 = entry('iam_pop2', overlay: true);

  String? blocked(Entry e, {Catalog? m}) =>
      ledger.blocked(e, m ?? catalog(perDay: 50, perWeek: 200, perSession: 5), now, overlay: false);

  group('stories seen', () {
    test('are kept by id and version: a new version is a story not seen', () async {
      expect(ledger.seen('iam_a:1'), isFalse);
      ledger.saw('iam_a:1');
      expect(ledger.seen('iam_a:1'), isTrue);
      expect(ledger.seen('iam_a:2'), isFalse);
      await ledger.save();
      final again = Ledger(files);
      await again.open(folder);
      expect(again.seen('iam_a:1'), isTrue);
      expect(again.seen('iam_a:2'), isFalse);
    });

    test('at most 200, the one opened longest ago going first', () async {
      for (var i = 0; i < Ledger.keptStories + 5; i++) {
        ledger.saw('iam_$i:1');
      }
      // Opened again: it is the newest now
      ledger.saw('iam_5:1');
      ledger.saw('iam_${Ledger.keptStories + 5}:1');
      expect(ledger.seen('iam_0:1'), isFalse);
      expect(ledger.seen('iam_5:1'), isTrue);
      expect(ledger.seen('iam_${Ledger.keptStories + 5}:1'), isTrue);
      await ledger.save();
      final again = Ledger(files);
      await again.open(folder);
      expect(again.seen('iam_5:1'), isTrue);
      expect(again.seen('iam_6:1'), isFalse);
      final kept = (jsonDecode((await files.readText(file))!) as Map<Object?, Object?>)['s']! as List<Object?>;
      expect(kept, hasLength(Ledger.keptStories));
    });

    test('stories opened never push out the marks of a revealed or answered block', () async {
      ledger
        ..saw('r:iam_gift')
        ..saw('q:iam_poll');
      for (var i = 0; i < Ledger.keptStories + 50; i++) {
        ledger.saw('iam_$i:1');
      }
      expect(ledger.seen('r:iam_gift'), isTrue);
      expect(ledger.seen('q:iam_poll'), isTrue);
      expect(ledger.seen('iam_0:1'), isFalse);
      await ledger.save();
      final again = Ledger(files);
      await again.open(folder);
      expect(again.seen('r:iam_gift'), isTrue);
      expect(again.seen('q:iam_poll'), isTrue);
      expect(again.seen('iam_${Ledger.keptStories + 49}:1'), isTrue);
      final kept = (jsonDecode((await files.readText(file))!) as Map<Object?, Object?>)['s']! as List<Object?>;
      expect(kept, hasLength(Ledger.keptStories + 2));
    });

    test('a full list of block marks and stories is read back whole, the newest included', () async {
      for (var i = 0; i < Ledger.keptMessages; i++) {
        ledger.saw('q:iam_$i');
      }
      for (var i = 0; i < Ledger.keptStories; i++) {
        ledger.saw('iam_$i:1');
      }
      await ledger.save();
      final again = Ledger(files);
      await again.open(folder);
      expect(again.seen('q:iam_0'), isTrue);
      expect(again.seen('iam_0:1'), isTrue);
      expect(again.seen('iam_${Ledger.keptStories - 1}:1'), isTrue, reason: 'the newest is kept');
      await again.save();
      final kept = (jsonDecode((await files.readText(file))!) as Map<Object?, Object?>)['s']! as List<Object?>;
      expect(kept, hasLength(Ledger.keptMessages + Ledger.keptStories));
    });

    test('a reset of the limits leaves what was seen', () {
      ledger.saw('iam_a:1');
      ledger.reset(now);
      expect(ledger.seen('iam_a:1'), isTrue);
    });
  });

  group('limits', () {
    test('nothing seen: nothing held back', () {
      expect(ledger.blocked(a, catalog(), now, overlay: false), isNull);
      expect(ledger.blocked(pop, catalog(), now, overlay: true), isNull);
      expect(ledger.count('iam_a'), 0);
    });

    test('limits never go above the most an organisation can set, nor below one, whatever the manifest says', () {
      final greedy = catalog(perDay: 9999, perWeek: 9999, perSession: 9999);
      expect(greedy.perDay, Catalog.maxPerDay);
      expect(greedy.perWeek, Catalog.maxPerWeek);
      expect(greedy.perSession, Catalog.maxPerSession);
      expect(Catalog.maxPerSession, 5);
      final none = catalog(perDay: 0, perWeek: -3, perSession: 0);
      expect([none.perDay, none.perWeek, none.perSession], [1, 1, 1]);
      // A message's own limits are held to the organisation's
      final own = entry('iam_g', limits: {'per_day': 9999, 'per_week': 9999});
      for (var i = 0; i < Catalog.maxPerDay; i++) {
        ledger.viewed(a, now);
      }
      expect(ledger.blocked(own, greedy, now, overlay: false), 'day_limit');
    });

    test('settings.json: a limit a message carries for itself only narrows the organisation\'s', () async {
      final limits = (jsonDecode(File('../shared/signing/settings.json').readAsStringSync()) as Map<String, Object?>)['message_limits']
          as List<Object?>;
      expect(limits.length, greaterThanOrEqualTo(7));
      final earlier = at(2026, 11, 28);
      for (final l in limits.cast<Map<String, Object?>>()) {
        final organisation = l['organisation'] as int;
        final limit = l['limit'] as int;
        final ownDay = entry('iam_own', limits: {'per_day': l['own']});
        final ownWeek = entry('iam_own', limits: {'per_week': l['own']});
        final other = entry('iam_seen');
        final day = catalog(perDay: organisation, perWeek: 200);
        final week = catalog(perDay: 50, perWeek: organisation);
        // One view short of the limit that counts, then at it: today for the day, earlier in the week for the week
        final today = Ledger(MemoryFiles());
        final thisWeek = Ledger(MemoryFiles());
        await today.open(folder);
        await thisWeek.open(folder);
        for (var i = 0; i < limit - 1; i++) {
          today.viewed(other, now);
          thisWeek.viewed(other, earlier);
        }
        expect(today.blocked(ownDay, day, now, overlay: false), isNull, reason: '$l');
        expect(thisWeek.blocked(ownWeek, week, now, overlay: false), isNull, reason: '$l');
        today.viewed(other, now);
        thisWeek.viewed(other, earlier);
        expect(today.blocked(ownDay, day, now, overlay: false), 'day_limit', reason: '$l');
        expect(thisWeek.blocked(ownWeek, week, now, overlay: false), 'week_limit', reason: '$l');
      }
    });

    test('per day, across all messages: the organisation\'s, or the message\'s own when that is lower', () {
      ledger.viewed(a, now);
      expect(ledger.blocked(b, catalog(perDay: 1), now, overlay: false), 'day_limit');
      expect(ledger.blocked(b, catalog(perDay: 2), now, overlay: false), isNull);
      // A message's own limit only narrows: a higher one is not used, and one that is no limit leaves the
      // organisation's
      final higher = entry('iam_c', limits: {'per_day': 2});
      expect(ledger.blocked(higher, catalog(perDay: 1), now, overlay: false), 'day_limit');
      final lower = entry('iam_d', limits: {'per_day': 1});
      expect(ledger.blocked(lower, catalog(perDay: 3), now, overlay: false), 'day_limit');
      for (final none in [0, -1, null, '1']) {
        expect(ledger.blocked(entry('iam_e', limits: {'per_day': none}), catalog(perDay: 2), now, overlay: false), isNull);
      }
      ledger.viewed(b, now);
      expect(ledger.blocked(higher, catalog(perDay: 3), now, overlay: false), 'day_limit');
      expect(ledger.blocked(b, catalog(perDay: 3), now, overlay: false), isNull);
    });

    test('a day is the phone\'s local date', () {
      ledger.viewed(a, at(2026, 11, 30, 23, 59));
      expect(ledger.blocked(b, catalog(perDay: 1), at(2026, 12, 1, 0, 1), overlay: false), isNull);
      expect(ledger.blocked(b, catalog(perDay: 1), at(2026, 11, 30, 23, 59), overlay: false), 'day_limit');
    });

    test('per week: today and the six dates before', () {
      final m = catalog(perDay: 5, perWeek: 3);
      ledger.viewed(a, at(2026, 11, 25, 9));
      ledger.viewed(a, at(2026, 11, 28));
      ledger.viewed(b, at(2026, 11, 30));
      final x = entry('iam_x');
      expect(ledger.blocked(x, m, at(2026, 12, 1), overlay: false), 'week_limit');
      // On 1 December the view of 25 November is six dates back; on 2 December, seven
      expect(ledger.blocked(x, m, at(2026, 12, 2, 0, 1), overlay: false), isNull);
      // A message's own limit only narrows the organisation's
      final higher = entry('iam_c', limits: {'per_week': 4});
      expect(ledger.blocked(higher, m, at(2026, 12, 1), overlay: false), 'week_limit');
      final lower = entry('iam_d', limits: {'per_week': 2});
      expect(ledger.blocked(lower, catalog(perDay: 5, perWeek: 9), at(2026, 12, 2, 0, 1), overlay: false), 'week_limit');
      expect(ledger.blocked(x, catalog(perDay: 5, perWeek: 9), at(2026, 12, 2, 0, 1), overlay: false), isNull);
    });

    test('at most N times per person', () {
      final twice = entry('iam_c', limits: {'max_per_person': 2});
      ledger.viewed(twice, at(2026, 11, 1));
      expect(blocked(twice), isNull);
      ledger.viewed(twice, at(2026, 11, 2));
      expect(blocked(twice), 'max_reached');
      expect(ledger.count('iam_c'), 2);
      expect(blocked(a), isNull, reason: 'another message has its own count');
    });

    test('stop after a tap', () {
      final once = entry('iam_c', limits: {'stop_after_tap': true});
      ledger.tapped(a, now);
      expect(blocked(once), isNull);
      ledger.tapped(once, now);
      expect(blocked(once), 'tapped_before');
      expect(blocked(a), isNull, reason: 'a tap stops only a message that asks for it');
    });

    test('stop after the goal', () {
      final goal = entry('iam_c', limits: {'stop_after_goal': true, 'goal_key': 'funded_wallet'});
      expect(blocked(goal, m: catalog(perDay: 9, perWeek: 9, goals: ['signed_up'])), isNull);
      expect(blocked(goal, m: catalog(perDay: 9, perWeek: 9, goals: ['funded_wallet'])), 'goal_reached');
      final noKey = entry('iam_d', limits: {'stop_after_goal': true});
      expect(blocked(noKey, m: catalog(perDay: 9, perWeek: 9, goals: ['funded_wallet'])), isNull);
    });

    test('pop-ups per session; messages in places are not counted against it', () {
      ledger.overlayShown(pop, now);
      expect(ledger.blocked(pop2, catalog(perDay: 9, perWeek: 9), now, overlay: true), 'session_limit');
      expect(ledger.blocked(pop2, catalog(perDay: 9, perWeek: 9, perSession: 2), now, overlay: true), isNull);
      expect(ledger.blocked(a, catalog(perDay: 9, perWeek: 9), now, overlay: false), isNull);
      ledger.newSession();
      expect(ledger.blocked(pop2, catalog(perDay: 9, perWeek: 9), now, overlay: true), isNull);
    });

    test('the session\'s count is not kept across launches', () async {
      ledger.overlayShown(pop, now);
      await ledger.save();
      final again = Ledger(files);
      await again.open(folder);
      expect(again.blocked(pop2, catalog(perDay: 9, perWeek: 9), now, overlay: true), isNull);
    });

    test('limits together: the first that holds is the reason', () {
      final strict = entry('iam_c', limits: {'max_per_person': 1, 'stop_after_tap': true}, overlay: true);
      ledger.viewed(strict, now);
      ledger.tapped(strict, now);
      ledger.overlayShown(strict, now);
      final m = catalog();
      expect(ledger.blocked(strict, m, now, overlay: true), 'tapped_before');
      expect(ledger.blocked(pop2, m, now, overlay: true), 'day_limit');
      expect(ledger.blocked(pop2, catalog(perDay: 3), now, overlay: true), 'session_limit');
      expect(ledger.blocked(entry('iam_d', limits: {'stop_after_goal': true, 'goal_key': 'g'}), catalog(goals: ['g']),
          now, overlay: false), 'goal_reached');
    });

    test('a message in a place seen in this session keeps its place when it comes back', () {
      ledger.viewed(a, now);
      expect(ledger.blocked(a, catalog(), now, overlay: false), isNull);
      expect(ledger.blocked(b, catalog(), now, overlay: false), 'day_limit');
      ledger.newSession();
      expect(ledger.blocked(a, catalog(), now, overlay: false), 'day_limit');
      // A pop-up's view doesn't give it that
      ledger.viewed(pop, now);
      expect(ledger.blocked(pop, catalog(perDay: 2), now, overlay: true), 'day_limit');
    });
  });

  group('a message that is showing', () {
    test('is never taken away by a limit that counts when a showing starts', () {
      final once = entry('iam_c', limits: {'max_per_person': 1, 'stop_after_tap': true, 'per_day': 1, 'per_week': 1});
      ledger.viewed(once, now);
      ledger.tapped(once, now);
      ledger.overlayShown(once, now);
      final m = catalog(perDay: 1, perWeek: 1, perSession: 1);
      expect(ledger.blocked(once, m, now, overlay: false, showing: true), isNull);
      expect(ledger.blocked(once, m, now, overlay: true, showing: true), isNull);
      expect(ledger.blocked(once, m, now, overlay: false), isNotNull);
    });

    test('still ends when its goal is reached', () {
      final goal = entry('iam_c', limits: {'stop_after_goal': true, 'goal_key': 'paid'});
      expect(ledger.blocked(goal, catalog(goals: ['paid']), now, overlay: false, showing: true), 'goal_reached');
    });
  });

  group('previews', () {
    test('are never recorded', () async {
      final draft = entry('iam_c', preview: true, overlay: true, limits: {'max_per_person': 1, 'stop_after_tap': true});
      ledger.viewed(draft, now);
      ledger.tapped(draft, now);
      ledger.overlayShown(draft, now);
      expect(ledger.count('iam_c'), 0);
      final published = entry('iam_c', overlay: true, limits: {'max_per_person': 1, 'stop_after_tap': true});
      expect(ledger.blocked(published, catalog(), now, overlay: true), isNull);
      expect(ledger.blocked(pop2, catalog(), now, overlay: true), isNull);
      await ledger.save();
      expect(files.files[file], isNull, reason: 'nothing changed: nothing written');
    });

    test('are held back by no limit', () {
      ledger.viewed(a, now);
      ledger.overlayShown(pop, now);
      final draft = entry('iam_c', preview: true, overlay: true, limits: {'max_per_person': 1});
      expect(ledger.blocked(draft, catalog(), now, overlay: true), isNull);
    });
  });

  group('reset and forget', () {
    test('a reset: what was recorded before it no longer counts', () {
      final twice = entry('iam_c', limits: {'max_per_person': 2, 'stop_after_tap': true});
      ledger.viewed(twice, now - 3600000);
      ledger.viewed(twice, now - 60000);
      ledger.tapped(twice, now - 60000);
      ledger.overlayShown(pop, now);
      expect(blocked(twice), 'tapped_before');
      ledger.reset(now - 30000);
      expect(ledger.count('iam_c'), 0);
      expect(ledger.blocked(twice, catalog(), now, overlay: false), isNull);
      expect(ledger.blocked(pop2, catalog(), now, overlay: true), isNull, reason: 'the session starts again too');
      ledger.viewed(twice, now);
      expect(ledger.count('iam_c'), 1);
      expect(ledger.blocked(b, catalog(), now, overlay: false), 'day_limit');
    });

    test('a reset counts the views after it, and an older reset changes nothing', () {
      ledger.viewed(a, now - 1000);
      ledger.viewed(a, now);
      ledger.reset(now - 500);
      expect(ledger.count('iam_a'), 1);
      ledger.viewed(a, now + 1);
      ledger.reset(now - 2000);
      expect(ledger.count('iam_a'), 2);
    });

    test('forget: what left the manifest and wasn\'t seen for 90 days goes', () {
      final day = 24 * 3600 * 1000;
      ledger.viewed(entry('iam_old'), now - 91 * day);
      ledger.tapped(entry('iam_tapped'), now - 91 * day);
      ledger.viewed(entry('iam_recent'), now - 89 * day);
      ledger.viewed(entry('iam_live'), now - 200 * day);
      ledger.viewed(entry('iam_ahead'), now + 91 * day);
      ledger.forget({'iam_live'}, now);
      expect(ledger.count('iam_old'), 0);
      expect(ledger.count('iam_recent'), 1);
      expect(ledger.count('iam_live'), 1);
      expect(ledger.count('iam_ahead'), 0, reason: 'a date far ahead came from a wrong date');
    });

    test('lists don\'t only grow', () async {
      final busy = entry('iam_c');
      for (var i = 0; i < 300; i++) {
        ledger.viewed(busy, now - (300 - i) * 1000);
      }
      ledger.viewed(entry('iam_d'), now - 10 * 24 * 3600 * 1000);
      expect(ledger.count('iam_c'), 300);
      ledger.forget({'iam_c', 'iam_d'}, now);
      await ledger.save();
      final saved = jsonDecode(utf8.decode(files.files[file]!)) as Map<String, Object?>;
      final messages = saved['m']! as Map<String, Object?>;
      expect(((messages['iam_c']! as Map<String, Object?>)['t']! as List<Object?>).length, Ledger.keptTimes);
      expect((messages['iam_d']! as Map<String, Object?>)['t'], isEmpty, reason: 'too old for any day or week');
      expect((messages['iam_d']! as Map<String, Object?>)['n'], 1, reason: 'still counted for "at most N times"');
    });

    test('at most so many messages are remembered, the one seen longest ago goes first', () {
      for (var i = 0; i <= Ledger.keptMessages; i++) {
        ledger.viewed(entry('iam_$i'), now + i);
      }
      expect(ledger.count('iam_0'), 0);
      expect(ledger.count('iam_1'), 1);
      expect(ledger.count('iam_${Ledger.keptMessages}'), 1);
    });
  });

  group('a date set back', () {
    test('a view dated later than now counts as today\'s, so setting the date back frees nothing', () {
      ledger.viewed(a, at(2026, 12, 3));
      expect(ledger.blocked(b, catalog(), at(2026, 12, 1), overlay: false), 'day_limit');
      expect(ledger.blocked(b, catalog(perDay: 9, perWeek: 1), at(2026, 12, 1), overlay: false), 'week_limit');
    });

    test('one dated more than eight days later came from a wrong date and is let go', () {
      ledger.viewed(a, at(2026, 12, 20));
      expect(ledger.blocked(b, catalog(), at(2026, 12, 1), overlay: false), isNull);
      expect(ledger.count('iam_a'), 1, reason: '"at most N times" counts views, not dates');
    });

    test('the phone\'s clock is never read: only the time it is handed', () {
      TestClock(wallMs: at(2030, 1, 1));
      ledger.viewed(a, now);
      expect(ledger.blocked(b, catalog(), now, overlay: false), 'day_limit');
      expect(MsgClock.wallMs(), at(2030, 1, 1));
    });
  });

  group('the file', () {
    test('survives a restart', () async {
      final once = entry('iam_c', limits: {'max_per_person': 1, 'stop_after_tap': true});
      ledger.reset(now - 10);
      ledger.viewed(once, now);
      ledger.tapped(a, now);
      ledger.viewed(b, now);
      expect(ledger.takeGoal('iam_g', now - 5), isTrue);
      expect(ledger.takeArrival('click_1'), isTrue);
      await ledger.save();
      final again = Ledger(files);
      await again.open(folder);
      expect(again.ready, isTrue);
      expect(again.count('iam_c'), 1);
      expect(again.blocked(once, catalog(perDay: 9, perWeek: 9), now, overlay: false), 'max_reached');
      expect(again.blocked(entry('iam_a', limits: {'stop_after_tap': true}), catalog(perDay: 9, perWeek: 9), now,
          overlay: false), 'tapped_before');
      expect(again.blocked(entry('iam_x'), catalog(perDay: 2), now, overlay: false), 'day_limit');
      expect(again.takeGoal('iam_g', now - 5), isFalse);
      expect(again.takeGoal('iam_g', now), isTrue);
      expect(again.takeArrival('click_1'), isFalse);
      expect(again.takeArrival('click_2'), isTrue);
    });

    test('holds message ids and times only', () async {
      ledger.viewed(a, now);
      ledger.tapped(a, now);
      await ledger.save();
      final saved = jsonDecode(utf8.decode(files.files[file]!)) as Map<String, Object?>;
      expect(saved.keys.toSet(), {'reset', 'm'});
      expect((saved['m']! as Map<String, Object?>)['iam_a'], {
        'n': 1,
        't': [now],
        'tap': true,
        'last': now,
      });
    });

    test('a damaged file: the ledger starts empty, and the file is gone', () async {
      for (final damaged in ['{"m": {"iam_a": {"n": 3', 'not json', '[1, 2]', '']) {
        files.files[file] = Uint8List.fromList(utf8.encode(damaged));
        final again = Ledger(files);
        await again.open(folder);
        expect(again.count('iam_a'), 0, reason: damaged);
        expect(again.ready, isTrue);
        expect(files.files[file], isNull, reason: damaged);
        again.viewed(a, now);
        await again.save();
        expect(files.files[file], isNotNull);
      }
      files.files[file] = Uint8List.fromList([0xff, 0xfe, 0x00]);
      final binary = Ledger(files);
      await binary.open(folder);
      expect(binary.count('iam_a'), 0);
    });

    test('parts of the wrong kind are passed over', () async {
      files.files[file] = Uint8List.fromList(utf8.encode(jsonEncode({
        'reset': 'x',
        'm': {
          'iam_a': {'n': 2, 't': ['x', now, null], 'tap': 1, 'last': now},
          'iam_b': 'seen',
          'iam_c': {'n': -4},
        },
      })));
      final again = Ledger(files);
      await again.open(folder);
      expect(again.count('iam_a'), 2);
      expect(again.count('iam_b'), 0);
      expect(again.count('iam_c'), 0);
      expect(again.blocked(entry('iam_a', limits: {'stop_after_tap': true}), catalog(perDay: 2), now, overlay: false),
          isNull);
      expect(again.blocked(b, catalog(), now, overlay: false), 'day_limit');
    });

    test('what was recorded before the file was read counts as well, once', () async {
      final first = Ledger(files);
      await first.open(folder);
      first.viewed(a, now - 1000);
      first.viewed(a, now - 500);
      await first.save();
      final again = Ledger(files);
      again.viewed(a, now);
      again.tapped(b, now);
      await again.save();
      expect(jsonDecode(utf8.decode(files.files[file]!))['m']['iam_a']['n'], 2, reason: 'not written before read');
      await again.open(folder);
      expect(again.count('iam_a'), 3);
      final third = Ledger(files);
      await third.open(folder);
      expect(third.count('iam_a'), 3);
      expect(third.blocked(entry('iam_b', limits: {'stop_after_tap': true}), catalog(perDay: 9), now, overlay: false),
          'tapped_before');
    });

    test('another key or mode keeps its own file, and what the one before had to write is written first', () async {
      const other = '/data/clikgate_engage/test-def';
      ledger.viewed(a, now);
      ledger.overlayShown(pop, now);
      await ledger.open(other);
      expect(ledger.count('iam_a'), 0);
      expect(ledger.blocked(pop2, catalog(), now, overlay: true), isNull, reason: 'a new session');
      ledger.viewed(b, now);
      await ledger.open(folder);
      expect(ledger.count('iam_a'), 1);
      expect(ledger.count('iam_b'), 0);
      await ledger.open(other);
      expect(ledger.count('iam_b'), 1);
    });

    test('written only when something changed', () async {
      await ledger.save();
      expect(files.writes, 0);
      ledger.viewed(a, now);
      await ledger.save();
      expect(files.writes, 1);
      await ledger.save();
      expect(files.writes, 1);
      ledger.forget({'iam_a'}, now);
      ledger.reset(0);
      await ledger.save();
      expect(files.writes, 1);
    });

    test('one write at a time, and what changes during one is written after it', () async {
      final slow = SlowFiles();
      final l = Ledger(slow);
      await l.open(folder);
      l.viewed(a, now);
      final first = l.save();
      await settle();
      l.viewed(b, now);
      final second = l.save();
      expect(identical(first, second), isTrue);
      expect(slow.gates, hasLength(1));
      slow.gates.single.complete();
      await settle();
      expect(slow.gates, hasLength(2));
      slow.gates.last.complete();
      await first;
      expect(slow.most, 1);
      final saved = jsonDecode(utf8.decode(slow.files[file]!)) as Map<String, Object?>;
      expect((saved['m']! as Map<String, Object?>).keys, containsAll(['iam_a', 'iam_b']));
    });

    test('a write that fails is tried again at the next save, not in a loop', () async {
      files.failWrites = true;
      ledger.viewed(a, now);
      await ledger.save();
      expect(files.files[file], isNull);
      files.failWrites = false;
      await ledger.save();
      expect(files.files[file], isNotNull);
    });
  });

  group('nothing throws', () {
    test('a fault inside answers the safe value', () {
      ledger.viewed(a, now);
      Faults.hook = (site) => throw StateError('broken');
      expect(ledger.blocked(a, catalog(), now, overlay: false), 'error');
      expect(ledger.count('iam_a'), 0);
      expect(() => ledger.viewed(a, now), returnsNormally);
      expect(() => ledger.reset(now), returnsNormally);
      expect(() => ledger.forget({}, now), returnsNormally);
      expect(ledger.takeArrival('c'), isFalse);
      Faults.hook = null;
      expect(ledger.count('iam_a'), 1);
    });
  });
}
