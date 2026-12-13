import 'dart:ui' show Size;

import 'package:clikgate_engage/src/features/contracts.dart' show RuleContext;
import 'package:clikgate_engage/src/features/rules.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support.dart';
import 'rules_support.dart';

const Rules rules = Rules();

/// Milliseconds of a UTC moment.
int utc(int y, int m, int d, [int h = 0, int min = 0]) => DateTime.utc(y, m, d, h, min).millisecondsSinceEpoch;

/// A zone at a fixed offset (seconds east of UTC).
int? Function(String, int) fixed(int seconds) => (_, __) => seconds;

/// Europe/London in 2026: GMT until 01:00 UTC on 29 March, then BST (+1) until 01:00 UTC on 25 October.
int? london(String zone, int at) =>
    zone != 'Europe/London' ? null : (at >= utc(2026, 3, 29, 1) && at < utc(2026, 10, 25, 1) ? 3600 : 0);

void main() {
  setUp(freshStart);

  bool on(Map<String, Object?> schedule, int now, {int? Function(String, int)? zones}) =>
      rules.scheduled(schedule, context(now, zones: zones));

  group('schedule', () {
    test('none, or an empty one, is always on', () {
      expect(on(const {}, utc(2026, 12, 1)), isTrue);
      expect(on({'days_of_week': <int>[], 'hours_from': null, 'hours_to': null}, utc(2026, 12, 1)), isTrue);
    });

    test('the start is the first moment it is on and the end the first it is not', () {
      final s = {'starts_at': '2026-12-01T09:00:00Z', 'ends_at': '2026-12-02T09:00:00+01:00'};
      expect(on(s, utc(2026, 12, 1, 8, 59)), isFalse);
      expect(on(s, utc(2026, 12, 1, 9)), isTrue);
      expect(on(s, utc(2026, 12, 2, 7, 59)), isTrue);
      expect(on(s, utc(2026, 12, 2, 8)), isFalse);
    });

    test('a start or end that is not a date is no start or end', () {
      expect(on({'starts_at': 'soon', 'ends_at': 7}, utc(2026, 12, 1)), isTrue);
    });

    test('days of the week: 1 is Monday and 7 Sunday, in the schedule\'s zone', () {
      // 30 November 2026 is a Monday
      expect(DateTime.utc(2026, 11, 30).weekday, DateTime.monday);
      final weekdays = {'days_of_week': [1, 2, 3, 4, 5], 'timezone': 'Etc/UTC'};
      expect(on(weekdays, utc(2026, 11, 30, 12), zones: fixed(0)), isTrue);
      expect(on(weekdays, utc(2026, 12, 4, 23, 59), zones: fixed(0)), isTrue);
      expect(on(weekdays, utc(2026, 12, 5, 0), zones: fixed(0)), isFalse);
      expect(on({'days_of_week': [7], 'timezone': 'Etc/UTC'}, utc(2026, 12, 6, 10), zones: fixed(0)), isTrue);
      // Sunday 23:30 UTC is already Monday in Lagos
      expect(on({'days_of_week': [1], 'timezone': 'Africa/Lagos'}, utc(2026, 12, 6, 23, 30), zones: fixed(3600)), isTrue);
      expect(on({'days_of_week': [8], 'timezone': 'Etc/UTC'}, utc(2026, 12, 6, 10), zones: fixed(0)), isFalse);
    });

    test('hours: from the first hour on, and before the last', () {
      final s = {'hours_from': 9, 'hours_to': 17, 'timezone': 'Etc/UTC'};
      expect(on(s, utc(2026, 12, 1, 8, 59), zones: fixed(0)), isFalse);
      expect(on(s, utc(2026, 12, 1, 9), zones: fixed(0)), isTrue);
      expect(on(s, utc(2026, 12, 1, 16, 59), zones: fixed(0)), isTrue);
      expect(on(s, utc(2026, 12, 1, 17), zones: fixed(0)), isFalse);
      expect(on({'hours_from': 0, 'hours_to': 24, 'timezone': 'Etc/UTC'}, utc(2026, 12, 1, 23, 59), zones: fixed(0)),
          isTrue);
    });

    test('only a first hour, or only a last one', () {
      expect(on({'hours_from': 20, 'timezone': 'Z'}, utc(2026, 12, 1, 23), zones: fixed(0)), isTrue);
      expect(on({'hours_from': 20, 'timezone': 'Z'}, utc(2026, 12, 1, 19), zones: fixed(0)), isFalse);
      expect(on({'hours_to': 6, 'timezone': 'Z'}, utc(2026, 12, 1, 5), zones: fixed(0)), isTrue);
      expect(on({'hours_to': 6, 'timezone': 'Z'}, utc(2026, 12, 1, 6), zones: fixed(0)), isFalse);
    });

    test('hours over midnight', () {
      final s = {'hours_from': 22, 'hours_to': 6, 'timezone': 'Z'};
      expect(on(s, utc(2026, 12, 1, 21, 59), zones: fixed(0)), isFalse);
      expect(on(s, utc(2026, 12, 1, 22), zones: fixed(0)), isTrue);
      expect(on(s, utc(2026, 12, 2, 0, 30), zones: fixed(0)), isTrue);
      expect(on(s, utc(2026, 12, 2, 5, 59), zones: fixed(0)), isTrue);
      expect(on(s, utc(2026, 12, 2, 6), zones: fixed(0)), isFalse);
      // The day is the day of the hour itself: Monday night's hours after midnight are Tuesday's
      final monday = {...s, 'days_of_week': [1]};
      expect(on(monday, utc(2026, 11, 30, 23), zones: fixed(0)), isTrue);
      expect(on(monday, utc(2026, 12, 1, 1), zones: fixed(0)), isFalse);
    });

    test('a zone with a known offset is read at that offset, whole hours or not', () {
      final s = {'hours_from': 9, 'hours_to': 17, 'timezone': 'Africa/Lagos'};
      expect(on(s, utc(2026, 12, 1, 7, 59), zones: fixed(3600)), isFalse);
      expect(on(s, utc(2026, 12, 1, 8), zones: fixed(3600)), isTrue);
      final india = {'hours_from': 9, 'hours_to': 17, 'timezone': 'Asia/Kolkata'};
      expect(on(india, utc(2026, 12, 1, 3, 29), zones: fixed(19800)), isFalse);
      expect(on(india, utc(2026, 12, 1, 3, 30), zones: fixed(19800)), isTrue);
      final west = {'hours_from': 9, 'hours_to': 17, 'timezone': 'America/New_York'};
      expect(on(west, utc(2026, 12, 1, 14), zones: fixed(-18000)), isTrue);
      expect(on(west, utc(2026, 12, 1, 22), zones: fixed(-18000)), isFalse);
    });

    test('a zone whose offset is not known yet is not on; a schedule that needs no zone still is', () {
      final s = {'hours_from': 0, 'hours_to': 24, 'timezone': 'Africa/Lagos'};
      expect(on(s, utc(2026, 12, 1, 12), zones: (_, __) => null), isFalse);
      expect(on(s, utc(2026, 12, 1, 12)), isFalse, reason: 'nothing to ask the offset of');
      expect(on(s, utc(2026, 12, 1, 12), zones: fixed(90000)), isFalse, reason: 'more than a day is no offset');
      expect(on({'timezone': 'Africa/Lagos', 'starts_at': '2026-11-01T00:00:00Z'}, utc(2026, 12, 1)), isTrue);
    });

    test('the zone and the moment are what the offset is asked for', () {
      final asked = <(String, int)>[];
      rules.scheduled({'hours_from': 9, 'hours_to': 17, 'timezone': 'Africa/Lagos'},
          context(utc(2026, 12, 1, 8), zones: (zone, at) {
        asked.add((zone, at));
        return 3600;
      }));
      expect(asked, [('Africa/Lagos', utc(2026, 12, 1, 8))]);
    });

    test('daylight saving: the offset at the moment decides', () {
      final s = {'hours_from': 9, 'hours_to': 17, 'timezone': 'Europe/London'};
      // 08:30 UTC is 08:30 in winter and 09:30 in summer
      expect(on(s, utc(2026, 3, 28, 8, 30), zones: london), isFalse);
      expect(on(s, utc(2026, 3, 29, 8, 30), zones: london), isTrue);
      expect(on(s, utc(2026, 10, 24, 8, 30), zones: london), isTrue);
      expect(on(s, utc(2026, 10, 25, 8, 30), zones: london), isFalse);
      // Around the change itself: 00:59 UTC is 00:59 GMT, 01:00 UTC is 02:00 BST
      final night = {'hours_from': 2, 'hours_to': 3, 'timezone': 'Europe/London'};
      expect(on(night, utc(2026, 3, 29, 0, 59), zones: london), isFalse);
      expect(on(night, utc(2026, 3, 29, 1), zones: london), isTrue);
      // In autumn 01:00 to 02:00 local comes twice: 00:00 UTC (BST) and 01:00 UTC (GMT)
      final one = {'hours_from': 1, 'hours_to': 2, 'timezone': 'Europe/London'};
      expect(on(one, utc(2026, 10, 25, 0, 30), zones: london), isTrue);
      expect(on(one, utc(2026, 10, 25, 1, 30), zones: london), isTrue);
      expect(on(one, utc(2026, 10, 25, 2, 30), zones: london), isFalse);
    });

    test('without a zone, the phone\'s own local time', () {
      final s = {'hours_from': 9, 'hours_to': 11, 'days_of_week': [DateTime(2026, 12, 1).weekday]};
      expect(on(s, DateTime(2026, 12, 1, 8, 59).millisecondsSinceEpoch), isFalse);
      expect(on(s, DateTime(2026, 12, 1, 9).millisecondsSinceEpoch), isTrue);
      expect(on(s, DateTime(2026, 12, 1, 10, 59).millisecondsSinceEpoch), isTrue);
      expect(on(s, DateTime(2026, 12, 1, 11).millisecondsSinceEpoch), isFalse);
      expect(on(s, DateTime(2026, 12, 2, 10).millisecondsSinceEpoch), isFalse);
    });

    test('the clock is the one in the context, never the phone\'s', () {
      TestClock(wallMs: utc(2030, 1, 1));
      expect(MsgClock.wallMs(), utc(2030, 1, 1));
      expect(on({'ends_at': '2027-01-01T00:00:00Z'}, utc(2026, 12, 1)), isTrue);
    });

    test('values of the wrong kind are left out', () {
      expect(on({'days_of_week': 'monday', 'hours_from': '9', 'hours_to': true}, utc(2026, 12, 1)), isTrue);
      expect(on({'hours_from': 30, 'timezone': 'Z'}, utc(2026, 12, 1, 3), zones: fixed(0)), isTrue);
      expect(on({'days_of_week': ['x', 2], 'timezone': 'Z'}, utc(2026, 12, 1), zones: fixed(0)), isTrue);
      expect(on({'timezone': 5, 'hours_from': 0, 'hours_to': 24}, utc(2026, 12, 1)), isTrue);
    });
  });

  group('next hour', () {
    int next(Map<String, Object?> schedule, int now, {int? Function(String, int)? zones}) =>
        rules.nextHour(schedule, context(now, zones: zones));

    test('0 for a schedule without days or hours', () {
      expect(next(const {}, utc(2026, 12, 1, 10, 20)), 0);
      expect(next({'starts_at': '2026-12-01T00:00:00Z', 'days_of_week': <int>[]}, utc(2026, 12, 1, 10, 20)), 0);
    });

    test('the start of the next hour in the schedule\'s zone', () {
      expect(next({'days_of_week': [1], 'timezone': 'Z'}, utc(2026, 12, 1, 10, 20), zones: fixed(0)),
          utc(2026, 12, 1, 11));
      expect(next({'hours_from': 9, 'timezone': 'Z'}, utc(2026, 12, 1, 10), zones: fixed(0)), utc(2026, 12, 1, 11));
      expect(next({'hours_to': 9, 'timezone': 'L'}, utc(2026, 12, 1, 10, 20), zones: fixed(3600)), utc(2026, 12, 1, 11));
      // Half an hour off UTC: 15:40 in India is 10:10 UTC, and 16:00 there is 10:30 UTC
      expect(next({'hours_to': 9, 'timezone': 'I'}, utc(2026, 12, 1, 10, 10), zones: fixed(19800)),
          utc(2026, 12, 1, 10, 30));
      expect(next({'hours_to': 9, 'timezone': 'N'}, utc(2026, 12, 1, 10, 10), zones: fixed(-12600)),
          utc(2026, 12, 1, 10, 30));
    });

    test('across a change of daylight saving', () {
      expect(next({'hours_from': 2, 'timezone': 'Europe/London'}, utc(2026, 3, 29, 0, 30), zones: london),
          utc(2026, 3, 29, 1));
      expect(next({'hours_from': 2, 'timezone': 'Europe/London'}, utc(2026, 3, 29, 1, 30), zones: london),
          utc(2026, 3, 29, 2));
    });

    test('an offset not known yet: the next hour of UTC', () {
      expect(next({'hours_to': 9, 'timezone': 'Africa/Lagos'}, utc(2026, 12, 1, 10, 20), zones: (_, __) => null),
          utc(2026, 12, 1, 11));
    });

    test('without a zone, the next hour of the phone\'s local time', () {
      expect(next({'hours_from': 9}, DateTime(2026, 12, 1, 10, 20).millisecondsSinceEpoch),
          DateTime(2026, 12, 1, 11).millisecondsSinceEpoch);
    });

    test('an hour exactly on the hour waits for the next one', () {
      expect(next({'hours_from': 9, 'timezone': 'Z'}, utc(2026, 12, 1, 10), zones: fixed(0)), utc(2026, 12, 1, 11));
    });
  });

  group('conditions', () {
    bool hit(Map<String, Object?>? c, {String? version = '3.4.0', String app = 'en-NG', String phone = 'en-NG'}) =>
        rules.conditions(c, context(0, appVersion: version, app: app, phone: phone));

    Map<String, Object?> one(Map<String, Object?> condition, {String match = 'all'}) => {
          'match': match,
          'conditions': [condition],
        };

    test('none: everyone', () {
      expect(hit(null), isTrue);
      expect(hit(const {}), isTrue);
      expect(hit({'match': 'all', 'conditions': <Object?>[]}), isTrue);
      expect(hit({'conditions': 'app_version'}), isTrue);
    });

    test('app version: at least, at most, exactly', () {
      Map<String, Object?> v(String op, String value) => one({'type': 'app_version', 'op': op, 'value': value});
      expect(hit(v('gte', '3.4.0')), isTrue);
      expect(hit(v('gte', '3.4.1')), isFalse);
      expect(hit(v('gte', '3.3.9')), isTrue);
      expect(hit(v('lte', '3.4')), isTrue);
      expect(hit(v('lte', '3.3.99')), isFalse);
      expect(hit(v('eq', '3.4')), isTrue);
      expect(hit(v('eq', '3.4.0.0')), isTrue);
      expect(hit(v('eq', '3.4.1')), isFalse);
      // An op that isn't known, or none, is "exactly"
      expect(hit(v('about', '3.4.0')), isTrue);
      expect(hit(one({'type': 'app_version', 'value': '3.4.0'})), isTrue);
      expect(hit(one({'type': 'app_version', 'value': '3.5'})), isFalse);
    });

    test('versions compare number by number', () {
      expect(Rules.compareVersions('3.10', '3.9'), 1);
      expect(Rules.compareVersions('3.9', '3.10'), -1);
      expect(Rules.compareVersions('3.4', '3.4.0'), 0);
      expect(Rules.compareVersions('10.0', '9.99.99'), 1);
      expect(Rules.compareVersions('2.0.0+15', '2.0.0'), 0);
      expect(Rules.compareVersions('2.1.0-beta', '2.1'), 0);
      expect(Rules.compareVersions('x.y', '0.0'), 0);
      expect(Rules.compareVersions(' 4.2 ', '4.2.0'), 0);
      expect(hit(one({'type': 'app_version', 'op': 'gte', 'value': '3.9'}), version: '3.10.0'), isTrue);
    });

    test('no app version known, or none asked for: not a match', () {
      expect(hit(one({'type': 'app_version', 'op': 'gte', 'value': '1.0'}), version: null), isFalse);
      expect(hit(one({'type': 'app_version', 'op': 'gte'})), isFalse);
      expect(hit(one({'type': 'app_version', 'op': 'gte', 'value': ''})), isFalse);
    });

    test('app language: a base matches every region of it, a region only itself', () {
      Map<String, Object?> lang(List<String> values) => one({'type': 'app_language', 'values': values});
      expect(hit(lang(['yo']), app: 'yo-NG'), isTrue);
      expect(hit(lang(['yo']), app: 'yo'), isTrue);
      expect(hit(lang(['en-NG']), app: 'en'), isFalse);
      expect(hit(lang(['en-NG']), app: 'en-GB'), isFalse);
      expect(hit(lang(['en-NG']), app: 'en-NG'), isTrue);
      expect(hit(lang(['EN_ng']), app: 'en-NG'), isTrue);
      expect(hit(lang(['ha', 'ig']), app: 'ig'), isTrue);
      expect(hit(lang(['pcm']), app: 'en-NG'), isFalse);
      expect(hit(lang([]), app: 'en-NG'), isFalse);
    });

    test('phone language is the phone\'s, not the app\'s', () {
      final c = one({'type': 'phone_language', 'values': ['fr']});
      expect(hit(c, app: 'en', phone: 'fr-FR'), isTrue);
      expect(hit(c, app: 'fr', phone: 'en-NG'), isFalse);
    });

    test('negate turns a condition around', () {
      expect(hit(one({'type': 'app_language', 'values': ['fr'], 'negate': true}), app: 'en'), isTrue);
      expect(hit(one({'type': 'app_language', 'values': ['fr'], 'negate': true}), app: 'fr-CA'), isFalse);
      expect(hit(one({'type': 'app_version', 'op': 'lte', 'value': '2.0', 'negate': true})), isTrue);
      expect(hit(one({'type': 'app_language', 'values': ['fr'], 'negate': 'yes'}), app: 'en'), isFalse);
    });

    test('a type the phone doesn\'t know never matches (negated, it does, as on Android)', () {
      expect(hit(one({'type': 'country', 'values': ['NG']})), isFalse);
      expect(hit(one({'type': 'country', 'values': ['NG'], 'negate': true})), isTrue);
    });

    test('all of them, or any of them', () {
      final en = {'type': 'app_language', 'values': ['en']};
      final fr = {'type': 'phone_language', 'values': ['fr']};
      final newer = {'type': 'app_version', 'op': 'gte', 'value': '3.0'};
      expect(hit({'match': 'all', 'conditions': [en, newer]}), isTrue);
      expect(hit({'match': 'all', 'conditions': [en, fr]}), isFalse);
      expect(hit({'conditions': [en, fr]}), isFalse, reason: 'all is the default');
      expect(hit({'match': 'any', 'conditions': [en, fr]}), isTrue);
      expect(hit({'match': 'any', 'conditions': [fr]}), isFalse);
      expect(hit({'match': 'something', 'conditions': [en, fr]}), isFalse);
    });

    test('items that are not conditions are passed over', () {
      final en = {'type': 'app_language', 'values': ['en']};
      expect(hit({'match': 'all', 'conditions': ['x', 3, en]}), isTrue);
      expect(hit({'match': 'any', 'conditions': ['x', null]}), isFalse);
    });
  });

  group('phone or tablet', () {
    bool on(String device, Map<String, Object?> condition) => rules.conditions({
          'conditions': [condition],
        }, RuleContext(nowMs: 0, appLanguage: 'en', phoneLanguage: 'en', deviceType: device));

    test('the condition matches the device it names, or the other one when negated', () {
      final tablets = {'type': 'device', 'values': ['tablet']};
      expect(on('tablet', tablets), isTrue);
      expect(on('phone', tablets), isFalse);
      expect(on('phone', {...tablets, 'negate': true}), isTrue);
      expect(on('phone', {'type': 'device', 'values': ['phone', 'tablet']}), isTrue);
      expect(on('phone', {'type': 'device', 'values': 'phone'}), isFalse, reason: 'values that aren\'t a list');
      expect(on('tablet', {'type': 'device'}), isFalse);
    });

    test('a phone unless told otherwise', () {
      expect(const RuleContext(nowMs: 0, appLanguage: 'en', phoneLanguage: 'en').deviceType, 'phone');
    });

    test('a tablet\'s screen is at least 600 logical pixels on its shorter side, held either way', () {
      expect(Rules.deviceTypeOf(const Size(390, 844)), 'phone');
      expect(Rules.deviceTypeOf(const Size(844, 390)), 'phone');
      expect(Rules.deviceTypeOf(const Size(599.9, 1000)), 'phone');
      expect(Rules.deviceTypeOf(const Size(600, 960)), 'tablet');
      expect(Rules.deviceTypeOf(const Size(1366, 1024)), 'tablet');
    });
  });
}
