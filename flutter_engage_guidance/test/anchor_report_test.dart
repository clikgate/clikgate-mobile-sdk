import 'package:clikgate_engage_guidance/src/anchor_report.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late DateTime now;
  late AnchorReport report;

  setUp(() {
    now = DateTime.utc(2026, 12, 30, 9);
    report = AnchorReport(now: () => now);
  });

  List<Object?> screens(Map<String, Object?>? body) => body!['screens'] as List<Object?>;

  test('sends each screen once, with its anchor names sorted, and the app version', () {
    report.observe('home', {'balance_card', 'deposit_button'});
    report.observe('profile', {'avatar'});
    expect(report.take(appVersion: '3.4.1'), {
      'app_version': '3.4.1',
      'screens': [
        {'screen': 'home', 'anchors': ['balance_card', 'deposit_button']},
        {'screen': 'profile', 'anchors': ['avatar']},
      ],
    });
    expect(report.take(appVersion: '3.4.1'), isNull);
  });

  test('a changed set is sent again, but at most once a minute a screen', () {
    report.observe('home', {'a'});
    report.take();
    report.observe('home', {'a', 'b'});
    expect(report.take(), isNull);
    now = now.add(const Duration(seconds: 59));
    expect(report.take(), isNull);
    now = now.add(const Duration(seconds: 1));
    expect(screens(report.take()), [
      {'screen': 'home', 'anchors': ['a', 'b']},
    ]);
  });

  test('the same set seen again is not sent again', () {
    report.observe('home', {'a', 'b'});
    report.take();
    now = now.add(const Duration(hours: 1));
    report.observe('home', {'b', 'a'});
    expect(report.take(), isNull);
  });

  test('names of the wrong shape and an empty screen name are left out; no app version, no field', () {
    report.observe('', {'a'});
    report.observe('home', {'ok_name', 'Bad', '9x', 'with space'});
    expect(report.take(), {
      'screens': [
        {'screen': 'home', 'anchors': ['ok_name']},
      ],
    });
  });

  test('at most 50 screens a call and 100 anchors a screen; the rest go in the next call', () {
    for (var i = 0; i < 60; i++) {
      report.observe('s$i', {for (var j = 0; j < 120; j++) 'a$j'});
    }
    final first = screens(report.take());
    expect(first, hasLength(AnchorReport.maxScreens));
    expect((first.first as Map)['anchors'], hasLength(AnchorReport.maxAnchors));
    expect(screens(report.take()), hasLength(10));
  });

  test('a failed call is sent again once the minute has passed', () {
    report.observe('home', {'a'});
    final body = report.take()!;
    report.failed(body);
    expect(report.take(), isNull);
    now = now.add(const Duration(minutes: 1));
    expect(screens(report.take()), [
      {'screen': 'home', 'anchors': ['a']},
    ]);
  });

  test('failing calls wait longer each time, a minute doubling to an hour, and a success starts again', () {
    report.observe('home', {'a'});
    var body = report.take()!;
    final waits = <int>[];
    for (var i = 0; i < 9; i++) {
      report.failed(body);
      var minutes = 0;
      Map<String, Object?>? next;
      while ((next = report.take()) == null) {
        now = now.add(const Duration(minutes: 1));
        if (++minutes > 120) fail('never sent again');
      }
      body = next!;
      waits.add(minutes);
    }
    expect(waits, [1, 2, 4, 8, 16, 32, 60, 60, 60]);
    report.succeeded();
    report.observe('home', {'b'});
    now = now.add(const Duration(minutes: 1));
    expect(report.take(), isNotNull);
  });
}
