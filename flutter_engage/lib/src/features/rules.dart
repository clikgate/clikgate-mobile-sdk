import 'dart:ui' show Display, Size;

import 'package:flutter/widgets.dart' show WidgetsBinding;

import '../safety/clock.dart';
import '../safety/guard.dart';
import 'contracts.dart';

/// The rules the phone applies itself: a message's schedule, and the conditions of its audience that only the
/// phone knows. Nothing is kept here: every answer comes from what it is handed.
class Rules implements RulesPart {
  const Rules();

  static const int _hourMs = 3600 * 1000;

  static const String phone = 'phone';
  static const String tablet = 'tablet';

  /// A tablet's screen is at least this many logical pixels on its shorter side.
  static const double tabletSide = 600;

  /// `tablet` when the shorter side of a screen [size] logical pixels big is at least [tabletSide], else `phone`.
  static String deviceTypeOf(Size size) => size.shortestSide >= tabletSide ? tablet : phone;

  /// What this device is, by its whole screen: never by the app's window, which may be a part of it (split
  /// screen, a resized window). `phone` when the screen can't be read.
  static String deviceType() {
    try {
      final Display display = WidgetsBinding.instance.platformDispatcher.views.first.display;
      return deviceTypeOf(display.size / display.devicePixelRatio);
    } catch (_) {
      return phone;
    }
  }

  @override
  bool scheduled(Map<Object?, Object?> schedule, RuleContext ctx) =>
      Guard.run(GuardSite.callback, null, false, () => _scheduled(schedule, ctx));

  @override
  int nextHour(Map<Object?, Object?> schedule, RuleContext ctx) =>
      Guard.run(GuardSite.callback, null, 0, () => _nextHour(schedule, ctx));

  @override
  bool conditions(Map<Object?, Object?>? conditions, RuleContext ctx) =>
      Guard.run(GuardSite.callback, null, false, () => _conditions(conditions, ctx));

  static bool _scheduled(Map<Object?, Object?> s, RuleContext ctx) {
    final now = ctx.nowMs;
    final start = Entry.time(s['starts_at']);
    final end = Entry.time(s['ends_at']);
    if (start > 0 && now < start) return false;
    if (end > 0 && now >= end) return false;
    final days = _days(s);
    final from = _hour(s['hours_from']);
    final to = _hour(s['hours_to']);
    if (days.isEmpty && from < 0 && to < 0) return true;
    final local = _local(s, ctx, now);
    // A time zone whose offset isn't known yet: not on until it is
    if (local == null) return false;
    // Monday is 1 and Sunday 7, in the schedule and in Dart alike
    if (days.isNotEmpty && !days.contains(local.weekday)) return false;
    final hour = local.hour;
    final f = from < 0 ? 0 : from;
    final t = to < 0 ? 24 : to;
    // Hours that run past midnight (22 to 6) are allowed from the first hour on, and before the last
    return f <= t ? hour >= f && hour < t : hour >= f || hour < t;
  }

  static int _nextHour(Map<Object?, Object?> s, RuleContext ctx) {
    if (_days(s).isEmpty && _hour(s['hours_from']) < 0 && _hour(s['hours_to']) < 0) return 0;
    final now = ctx.nowMs;
    final offset = _offsetMs(s, ctx, now);
    // An offset not known yet: looked at again on the next hour, unless it arrives before
    final shift = offset ?? 0;
    final local = now + shift;
    return local - local % _hourMs + _hourMs - shift;
  }

  /// The date and time in the schedule's time zone, written as if it were UTC; null while the zone's offset
  /// isn't known.
  static DateTime? _local(Map<Object?, Object?> s, RuleContext ctx, int now) {
    final offset = _offsetMs(s, ctx, now);
    return offset == null ? null : DateTime.fromMillisecondsSinceEpoch(now + offset, isUtc: true);
  }

  /// How far east of UTC the schedule's time zone is at [now], in milliseconds. Without a zone: the phone's own.
  static int? _offsetMs(Map<Object?, Object?> s, RuleContext ctx, int now) {
    final zone = Entry.text(s['timezone']);
    if (zone == null) return DateTime.fromMillisecondsSinceEpoch(now).timeZoneOffset.inMilliseconds;
    final seconds = ctx.offsetOf?.call(zone, now);
    // More than a day either way is no time zone
    return seconds == null || seconds.abs() > 86400 ? null : seconds * 1000;
  }

  static List<int> _days(Map<Object?, Object?> s) => [
        if (s['days_of_week'] case final List<Object?> days)
          for (final day in days.take(7))
            if (day is int) day,
      ];

  static int _hour(Object? value) => value is int && value >= 0 && value <= 24 ? value : -1;

  static bool _conditions(Map<Object?, Object?>? c, RuleContext ctx) {
    final list = c?['conditions'];
    if (list is! List<Object?> || list.isEmpty) return true;
    final all = c?['match'] != 'any';
    var any = false;
    for (final item in list.take(100)) {
      if (item is! Map<Object?, Object?>) continue;
      var hit = switch (item['type']) {
        'app_version' => _version(item, ctx.appVersion),
        'app_language' => languageIn(ctx.appLanguage, Entry.strings(item['values'])),
        'phone_language' => languageIn(ctx.phoneLanguage, Entry.strings(item['values'])),
        // A phone or a tablet, by the device's whole screen
        'device' => Entry.strings(item['values']).contains(ctx.deviceType),
        _ => false,
      };
      if (item['negate'] == true) hit = !hit;
      if (hit) {
        any = true;
      } else if (all) {
        return false;
      }
    }
    return all || any;
  }

  static bool _version(Map<Object?, Object?> item, String? mine) {
    final value = Entry.text(item['value']);
    if (mine == null || value == null) return false;
    final order = compareVersions(mine, value);
    return switch (item['op']) { 'gte' => order >= 0, 'lte' => order <= 0, _ => order == 0 };
  }

  /// `yo` matches `yo` and `yo-NG`; `en-NG` matches only `en-NG`. Case and `_` or `-` don't matter.
  static bool languageIn(String code, List<String> values) {
    final mine = _language(code);
    final base = mine.split('-').first;
    return values.any((value) {
      final wanted = _language(value);
      return wanted == mine || (!wanted.contains('-') && wanted == base);
    });
  }

  static final RegExp _tag = RegExp(r'^[A-Za-z]{2,3}(-[A-Za-z0-9]{1,8})*$');

  static String _language(String code) {
    final text = code.trim().replaceAll('_', '-');
    return (text.length <= 35 && _tag.hasMatch(text) ? text : code).toLowerCase();
  }

  /// Negative, zero or positive, comparing dotted numbers one by one (`3.4` equals `3.4.0`, `3.10` is after
  /// `3.9`). Each part counts by the digits it starts with (`2+15` is 2), and a part without any is 0.
  static int compareVersions(String a, String b) {
    final left = _numbers(a);
    final right = _numbers(b);
    final length = left.length > right.length ? left.length : right.length;
    for (var i = 0; i < length; i++) {
      final x = i < left.length ? left[i] : 0;
      final y = i < right.length ? right[i] : 0;
      if (x != y) return x < y ? -1 : 1;
    }
    return 0;
  }

  static final RegExp _digits = RegExp(r'^\d{1,9}');

  static List<int> _numbers(String version) => [
        for (final part in version.trim().split('.').take(10))
          int.tryParse(_digits.stringMatch(part) ?? '') ?? 0,
      ];
}

