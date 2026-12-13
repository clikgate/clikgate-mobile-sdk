import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:clikgate_engage/src/assets/transport.dart';
import 'package:clikgate_engage/src/features/contracts.dart';
import 'package:clikgate_engage/src/features/events.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support.dart';
import 'rules_support.dart';

const String folder = '/data/clikgate_engage/live-abc';
const String file = '$folder/${Events.fileName}';

/// The fields of `SdkEventSchema` on the server: an event with any other is refused.
const Set<String> schema = {
  'event_id', 'type', 'message_id', 'version', 'variant', 'slide_id', 'button_id', 'action_type', 'link_id', //
  'detail', 'reason', 'language', 'used_fallback', 'place_key', 'visible_ms', 'visible_percent', 'preview',
  'occurred_at',
};

/// The server as the queue sees it: every batch it was sent, and what it answers.
class Server {
  final List<List<Map<String, Object?>>> batches = [];
  HttpAnswer? Function(List<Map<String, Object?>> batch) answer = (_) => HttpAnswer(200, Uint8List(0));

  /// When set, the answer waits until the test completes it.
  Completer<void>? hold;

  Future<HttpAnswer?> send(List<int> body) async {
    final json = jsonDecode(utf8.decode(body)) as Map<String, Object?>;
    expect(json.keys, ['events']);
    final batch = (json['events']! as List<Object?>).cast<Map<String, Object?>>();
    batches.add(batch);
    final wait = hold;
    if (wait != null) await wait.future;
    return answer(batch);
  }

  List<String> get ids => [
        for (final batch in batches)
          for (final event in batch) event['event_id']! as String,
      ];
}

void main() {
  late MemoryFiles files;
  late Server server;
  late HandTimers timers;
  late Events events;
  late TestClock clock;
  final t0 = DateTime.utc(2026, 12, 1, 10).millisecondsSinceEpoch;

  MessageEvent view(int n, {bool preview = false, int? at}) => MessageEvent(
        MessageEvent.view,
        MessageRef(messageId(n), 3, placeKey: 'home_top', preview: preview),
        atMs: at ?? t0,
        language: 'yo',
        visibleMs: 1250,
        visiblePercent: 80,
      );

  List<Map<String, Object?>> saved() =>
      (jsonDecode(utf8.decode(files.files[file]!)) as List<Object?>).cast<Map<String, Object?>>();

  setUp(() async {
    freshStart();
    clock = TestClock(wallMs: t0);
    files = MemoryFiles();
    server = Server();
    timers = HandTimers();
    events = Events(files, server.send, later: timers.later);
    await events.open(folder);
  });

  group('each event', () {
    test('has an id of its own: 128 random bits in the shape the server takes', () async {
      for (var i = 0; i < 500; i++) {
        events.add(view(1));
      }
      final ids = events.waiting.map((event) => event['event_id']! as String).toList();
      expect(ids.toSet(), hasLength(500));
      for (final id in ids) {
        expect(id, matches(RegExp(r'^[A-Za-z0-9_-]{22}$')));
      }
    });

    test('is exactly the server\'s fields, in their shapes', () async {
      events.add(MessageEvent(
        MessageEvent.tap,
        MessageRef(messageId(7), 4, variant: 'b', placeKey: 'home_top'),
        atMs: DateTime.utc(2026, 12, 1, 9, 30, 15, 250).millisecondsSinceEpoch,
        slideId: 'slide_2',
        buttonId: 'btn_main',
        actionType: 'clikgate_link',
        linkId: 'lnk_${'A' * 26}',
        language: 'pcm',
        usedFallback: true,
      ));
      await events.flush();
      final sent = server.batches.single.single;
      expect(sent.remove('event_id'), isA<String>());
      expect(sent, {
        'type': 'inapp_tap',
        'message_id': messageId(7),
        'occurred_at': '2026-12-01T09:30:15.250Z',
        'preview': false,
        'version': 4,
        'variant': 'b',
        'place_key': 'home_top',
        'slide_id': 'slide_2',
        'button_id': 'btn_main',
        'action_type': 'clikgate_link',
        'link_id': 'lnk_${'A' * 26}',
        'language': 'pcm',
        'used_fallback': true,
      });
    });

    test('a view, a skipped render and a dismissal carry what they have', () async {
      events.add(view(1));
      events.add(MessageEvent(MessageEvent.skipped, MessageRef(messageId(2), 1), atMs: t0,
          reason: 'signature_invalid', detail: 'bad_signature'));
      events.add(MessageEvent(MessageEvent.dismiss, MessageRef(messageId(3), 2), atMs: t0, reason: 'close'));
      events.add(MessageEvent(MessageEvent.slideView, MessageRef(messageId(4), 1, placeKey: 'deals'), atMs: t0,
          slideId: 's1', visibleMs: 1000, visiblePercent: 100));
      await events.flush();
      final batch = server.batches.single;
      for (final event in batch) {
        expect(schema.containsAll(event.keys), isTrue);
        event.remove('event_id');
      }
      final at = '2026-12-01T10:00:00.000Z';
      expect(batch, [
        {
          'type': 'inapp_view', 'message_id': messageId(1), 'occurred_at': at, 'preview': false, 'version': 3, //
          'place_key': 'home_top', 'language': 'yo', 'visible_ms': 1250, 'visible_percent': 80,
        },
        {
          'type': 'inapp_render_skipped', 'message_id': messageId(2), 'occurred_at': at, 'preview': false, //
          'version': 1, 'detail': 'bad_signature', 'reason': 'signature_invalid',
        },
        {
          'type': 'inapp_dismiss', 'message_id': messageId(3), 'occurred_at': at, 'preview': false, 'version': 2,
          'reason': 'close',
        },
        {
          'type': 'inapp_slide_view', 'message_id': messageId(4), 'occurred_at': at, 'preview': false, //
          'version': 1, 'place_key': 'deals', 'slide_id': 's1', 'visible_ms': 1000, 'visible_percent': 100,
        },
      ]);
    });

    test('a story\'s reach, where it was left and that it was watched to its end carry ids only', () async {
      final story = MessageRef(messageId(5), 2);
      events.add(MessageEvent(MessageEvent.storyPart, story, atMs: t0, slideId: 'p1'));
      events.add(MessageEvent(MessageEvent.storyClose, story, atMs: t0, slideId: 'p2'));
      events.add(MessageEvent(MessageEvent.storyComplete, story, atMs: t0));
      await events.flush();
      final batch = server.batches.single;
      for (final event in batch) {
        expect(schema.containsAll(event.keys), isTrue);
        event.remove('event_id');
      }
      final at = '2026-12-01T10:00:00.000Z';
      expect(batch, [
        {'type': 'inapp_story_part_view', 'message_id': messageId(5), 'occurred_at': at, 'preview': false, 'version': 2, 'slide_id': 'p1'},
        {'type': 'inapp_story_close', 'message_id': messageId(5), 'occurred_at': at, 'preview': false, 'version': 2, 'slide_id': 'p2'},
        {'type': 'inapp_story_complete', 'message_id': messageId(5), 'occurred_at': at, 'preview': false, 'version': 2},
      ]);
    });

    test('a preview\'s are marked as a preview\'s', () async {
      events.add(view(1, preview: true));
      await events.flush();
      expect(server.batches.single.single['preview'], isTrue);
    });

    test('a value the server would refuse is left out, never sent', () async {
      events.add(MessageEvent(
        MessageEvent.tap,
        MessageRef(messageId(1), 0, variant: 'treatment', placeKey: 'p' * 61),
        atMs: t0,
        slideId: 's' * 41,
        buttonId: 'b' * 41,
        actionType: 'a' * 21,
        linkId: 'https://example.com/x',
        detail: 'd' * 41,
        reason: 'r' * 201,
        language: 'l' * 36,
        visibleMs: -5,
        visiblePercent: 140,
      ));
      events.add(MessageEvent(MessageEvent.view, MessageRef(messageId(2), 1, variant: 'control'), atMs: t0,
          visiblePercent: -3));
      await events.flush();
      final [tap, viewed] = server.batches.single;
      expect(tap.keys.toSet(), {'event_id', 'type', 'message_id', 'occurred_at', 'preview', 'visible_percent'});
      expect(tap['visible_percent'], 100);
      expect(viewed['variant'], 'control');
      expect(viewed['visible_percent'], 0);
    });

    test('one for a message id or a type the server doesn\'t take is not kept', () {
      events.add(MessageEvent(MessageEvent.view, const MessageRef('iam_short', 1), atMs: t0));
      events.add(MessageEvent(MessageEvent.view, const MessageRef('promo-1', 1), atMs: t0));
      events.add(MessageEvent('inapp_impression', MessageRef(messageId(1), 1), atMs: t0));
      expect(events.waiting, isEmpty);
    });
  });

  group('sending', () {
    test('a little after the first event, in one batch', () async {
      events.add(view(1));
      events.add(view(2));
      expect(server.batches, isEmpty);
      expect(timers.next, Events.firstWait);
      await timers.fire();
      expect(server.batches.single, hasLength(2));
      expect(events.waiting, isEmpty);
      expect(saved(), isEmpty);
      expect(timers.next, isNull);
    });

    test('at once when a batch is full; at most 100 a batch, the rest right after', () async {
      for (var i = 0; i < 250; i++) {
        events.add(view(i));
      }
      await settle();
      expect(server.batches.first, hasLength(100));
      expect(timers.next, Events.nextWait);
      await timers.fire();
      await timers.fire();
      expect(server.batches.map((batch) => batch.length), [100, 100, 50]);
      expect(server.ids.toSet(), hasLength(250));
      expect(events.waiting, isEmpty);
    });

    test('on flush, at once', () async {
      events.add(view(1));
      await events.flush();
      expect(server.batches, hasLength(1));
      expect(timers.next, isNull);
    });

    test('nothing before the folder is open, and nothing waiting is nothing sent', () async {
      final early = Events(files, server.send, later: timers.later);
      early.add(view(1));
      await early.flush();
      expect(server.batches, isEmpty);
      await events.flush();
      expect(server.batches, isEmpty);
    });

    test('events added while a batch is on its way wait for the next', () async {
      events.add(view(1));
      server.hold = Completer<void>();
      final sending = events.flush();
      await settle();
      events.add(view(2));
      await events.flush();
      expect(server.batches, hasLength(1));
      server.hold!.complete();
      await sending;
      expect(events.waiting.single['message_id'], messageId(2));
      expect(timers.next, Events.nextWait);
      server.hold = null;
      await timers.fire();
      expect(server.batches.last.single['message_id'], messageId(2));
      expect(events.waiting, isEmpty);
    });
  });

  group('offline and back', () {
    test('kept while there is no network, sent once it is back, each once', () async {
      server.answer = (_) => null;
      events.add(view(1));
      await timers.fire();
      expect(events.waiting, hasLength(1));
      expect(saved(), hasLength(1));
      final waits = <Duration>[];
      for (var i = 0; i < 8; i++) {
        waits.add(timers.next!);
        await timers.fire();
      }
      expect(waits, [
        const Duration(seconds: 10),
        const Duration(seconds: 20),
        const Duration(seconds: 40),
        const Duration(seconds: 80),
        const Duration(seconds: 160),
        const Duration(minutes: 5),
        const Duration(minutes: 5),
        const Duration(minutes: 5),
      ]);
      server.answer = (_) => HttpAnswer(200, Uint8List(0));
      await timers.fire();
      expect(events.waiting, isEmpty);
      expect(server.ids.toSet(), hasLength(1), reason: 'the same id every time');
      await events.flush();
      expect(server.batches, hasLength(10), reason: 'nothing more to send');
      expect(timers.next, isNull);
    });

    test('the wait starts again from the first after a batch is taken', () async {
      server.answer = (_) => null;
      events.add(view(1));
      await timers.fire();
      await timers.fire();
      expect(timers.next, const Duration(seconds: 20));
      server.answer = (_) => HttpAnswer(200, Uint8List(0));
      await timers.fire();
      server.answer = (_) => null;
      events.add(view(2));
      await timers.fire();
      expect(timers.next, const Duration(seconds: 10));
    });

    test('new events during the wait don\'t cut it short, nor does a full batch', () async {
      server.answer = (_) => HttpAnswer(503, Uint8List(0));
      events.add(view(1));
      await timers.fire();
      for (var i = 0; i < 150; i++) {
        events.add(view(i));
      }
      await settle();
      expect(server.batches, hasLength(1));
      expect(timers.next, const Duration(seconds: 10));
    });

    test('a flush right after a failure waits a few seconds; later it sends at once', () async {
      server.answer = (_) => null;
      events.add(view(1));
      await events.flush();
      await events.flush();
      expect(server.batches, hasLength(1));
      clock.advance(Events.leastWait);
      await events.flush();
      expect(server.batches, hasLength(2));
    });

    test('a refusal that may pass is tried again; one of the batch as it is never', () async {
      for (final status in [500, 503, 429, 408, 401, 403, 404]) {
        server.answer = (_) => HttpAnswer(status, Uint8List(0));
        events.add(view(1));
        await timers.fire();
        expect(events.waiting, isNotEmpty, reason: '$status');
      }
      for (final status in [400, 413, 422]) {
        server.answer = (_) => HttpAnswer(status, Uint8List(0));
        clock.advance(const Duration(minutes: 10));
        await events.flush();
        expect(events.waiting, isEmpty, reason: '$status');
        events.add(view(2));
      }
    });

    test('a send that throws is a failure like any other', () async {
      final broken = Events(files, (_) async => throw StateError('no'), later: timers.later);
      await broken.open('$folder-2');
      broken.add(view(1));
      await timers.fire();
      expect(broken.waiting, hasLength(1));
      expect(timers.next, const Duration(seconds: 10));
    });

    test('an answer for events that are sent again counts each once: the server tells duplicates', () async {
      // The answer is lost on the way back: the batch goes again with the same ids
      server.answer = (_) => null;
      events.add(view(1));
      events.add(view(2));
      await timers.fire();
      server.answer = (batch) => HttpAnswer(
          200, Uint8List.fromList(utf8.encode('{"object":"inapp_events","accepted":0,"duplicates":2,"dropped":0}')));
      await timers.fire();
      expect(server.batches[0].map((e) => e['event_id']), server.batches[1].map((e) => e['event_id']));
      expect(events.waiting, isEmpty);
      await events.flush();
      expect(server.batches, hasLength(2), reason: 'answered for: never sent again');
    });
  });

  group('kept on the phone', () {
    test('a restart sends what waited', () async {
      server.answer = (_) => null;
      events.add(view(1));
      events.add(view(2, preview: true));
      await timers.fire();
      final ids = events.waiting.map((e) => e['event_id']).toList();
      events.stop();
      server.answer = (_) => HttpAnswer(200, Uint8List(0));
      final again = Events(files, server.send, later: timers.later);
      await again.open(folder);
      expect(again.waiting.map((e) => e['event_id']), ids);
      expect(timers.next, Events.firstWait);
      await timers.fire();
      expect(server.batches.last.map((e) => e['event_id']), ids);
      expect(server.batches.last.last['preview'], isTrue);
    });

    test('events added before the file is read are sent with what it held, each once', () async {
      server.answer = (_) => null;
      events.add(view(1));
      await timers.fire();
      events.stop();
      final again = Events(files, server.send, later: timers.later);
      again.add(view(2));
      server.answer = (_) => HttpAnswer(200, Uint8List(0));
      await again.open(folder);
      expect(again.waiting.map((e) => e['message_id']), [messageId(1), messageId(2)]);
      await again.flush();
      expect(server.batches.last.map((e) => e['message_id']), [messageId(1), messageId(2)]);
    });

    test('only the server\'s fields leave the phone, whatever the file holds', () async {
      files.files[file] = Uint8List.fromList(utf8.encode(jsonEncode([
        {
          'event_id': 'abcdefgh12345678', 'type': 'inapp_view', 'message_id': messageId(1), //
          'occurred_at': '2026-12-01T09:00:00.000Z', 'email': 'x@example.com', 'visible_ms': 1200,
          'screen_text': 'Hello', 'preview': false, 'language': null,
        },
        {'event_id': 'short', 'type': 'inapp_view', 'message_id': messageId(2), 'occurred_at': '2026-12-01T09:00:00Z'},
        {'event_id': 'abcdefgh00000000', 'type': 'inapp_seen', 'message_id': messageId(3), 'occurred_at': 'x'},
        'not an event',
      ])));
      final again = Events(files, server.send, later: timers.later);
      await again.open(folder);
      await again.flush();
      expect(server.batches.single, [
        {
          'event_id': 'abcdefgh12345678', 'type': 'inapp_view', 'message_id': messageId(1), //
          'occurred_at': '2026-12-01T09:00:00.000Z', 'visible_ms': 1200, 'preview': false,
        },
      ]);
    });

    test('a damaged file: nothing is sent from it, and it goes', () async {
      files.files[file] = Uint8List.fromList(utf8.encode('[{"event_id": "abc'));
      final again = Events(files, server.send, later: timers.later);
      await again.open(folder);
      expect(again.waiting, isEmpty);
      expect(files.files[file], isNull);
      again.add(view(1));
      await settle();
      expect(saved(), hasLength(1));
    });

    test('at most 2,000 wait: the oldest go first', () async {
      server.answer = (_) => null;
      for (var i = 0; i < Events.kept + 100; i++) {
        events.add(view(i));
      }
      await settle();
      expect(events.waiting, hasLength(Events.kept));
      expect(events.waiting.first['message_id'], messageId(100));
      expect(events.waiting.last['message_id'], messageId(Events.kept + 99));
      expect(saved(), hasLength(Events.kept));
    });

    test('none older than seven days: they are let go before a send', () async {
      server.answer = (_) => null;
      events.add(view(1, at: t0 - 8 * 24 * 3600 * 1000));
      events.add(view(2, at: t0 - 6 * 24 * 3600 * 1000));
      await timers.fire();
      expect(server.batches.single.single['message_id'], messageId(2));
      clock.advance(const Duration(days: 2));
      server.answer = (_) => HttpAnswer(200, Uint8List(0));
      await timers.fire();
      expect(server.batches, hasLength(1), reason: 'nothing young enough was left');
      expect(events.waiting, isEmpty);
    });

    test('another key or mode keeps its own events', () async {
      server.answer = (_) => null;
      events.add(view(1));
      await settle();
      await events.open('/data/clikgate_engage/test-def');
      expect(events.waiting, isEmpty);
      events.add(view(2));
      await settle();
      expect(saved().single['message_id'], messageId(1));
    });
  });

  group('the file is written', () {
    late HandTimers saves;
    late Events paced;

    setUp(() async {
      server.answer = (_) => null;
      saves = HandTimers();
      paced = Events(files, server.send, later: timers.later, saveLater: saves.later);
      await paced.open(folder);
    });

    test('at most once every few seconds while events come one by one, holding each of them', () async {
      final before = files.writes;
      paced.add(view(1));
      await settle();
      expect(files.writes, before + 1, reason: 'the first one is written at once');
      for (var i = 2; i <= 50; i++) {
        clock.advance(const Duration(milliseconds: 50));
        paced.add(view(i));
        await settle();
      }
      expect(files.writes, before + 1, reason: 'the rest wait for the next write');
      expect(saves.next, lessThanOrEqualTo(Events.saveGap));
      await saves.fire();
      expect(files.writes, before + 2);
      expect(saved(), hasLength(50));
      // A few seconds later, the next one is written at once again
      clock.advance(Events.saveGap);
      paced.add(view(51));
      await settle();
      expect(files.writes, before + 3);
      expect(saved(), hasLength(51));
    });

    test('at once when the app leaves the front (a flush) and when the add-on stops', () async {
      paced.add(view(1));
      await settle();
      paced.add(view(2));
      await settle();
      expect(saved(), hasLength(1));
      await paced.flush();
      await settle();
      expect(saved(), hasLength(2));
      paced.add(view(3));
      await settle();
      expect(saved(), hasLength(2));
      paced.stop();
      await settle();
      expect(saved(), hasLength(3));
    });

    test('what a later write was set for still reaches the file after a restart', () async {
      paced.add(view(1));
      await settle();
      paced.add(view(2));
      await settle();
      await saves.fire();
      final again = Events(files, server.send, later: timers.later);
      await again.open(folder);
      expect(again.waiting.map((e) => e['message_id']), [messageId(1), messageId(2)]);
    });
  });

  group('stop', () {
    test('keeps what is waiting and sends nothing more until opened again', () async {
      events.add(view(1));
      events.stop();
      expect(timers.next, isNull);
      events.add(view(2));
      await events.flush();
      expect(server.batches, isEmpty);
      await settle();
      expect(saved(), hasLength(2));
      await events.open(folder);
      expect(timers.next, Events.firstWait);
      await timers.fire();
      expect(server.batches.single, hasLength(2));
    });

    test('an answer that comes after it is still honoured, and nothing more is asked', () async {
      events.add(view(1));
      events.add(view(2));
      server.hold = Completer<void>();
      final sending = events.flush();
      await settle();
      events.add(view(3));
      events.stop();
      server.hold!.complete();
      await sending;
      expect(events.waiting.single['message_id'], messageId(3));
      expect(timers.next, isNull);
      await settle();
      expect(saved().single['message_id'], messageId(3));
    });
  });

  group('nothing throws', () {
    test('a fault inside is swallowed', () async {
      Faults.hook = (site) => throw StateError('broken');
      expect(() => events.add(view(1)), returnsNormally);
      await expectLater(events.flush(), completes);
      expect(() => events.stop(), returnsNormally);
      await expectLater(events.open(folder), completes);
      Faults.hook = null;
    });

    test('a disk that can\'t be written keeps the events in memory and sends them', () async {
      files.failWrites = true;
      events.add(view(1));
      await events.flush();
      expect(server.batches.single, hasLength(1));
      expect(events.waiting, isEmpty);
    });

    test('the debug log has ids and event types only', () async {
      final lines = freshStart();
      TestClock(wallMs: t0);
      final quiet = Events(files, server.send, later: timers.later);
      await quiet.open(folder);
      quiet.add(view(1));
      await quiet.flush();
      expect(lines, ['${messageId(1)}: inapp_view', 'events: 1 sent (200)']);
    });
  });
}
