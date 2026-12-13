import 'dart:convert';
import 'dart:typed_data';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/assets/http.dart';
import 'package:clikgate_engage/src/features/features.dart';
import 'package:clikgate_engage/src/runtime/runtime.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/trust/keys.dart';
import 'package:clikgate_engage/src/view/guarded.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../kit.dart' show cardLayout, cardTexts;
import '../support.dart';
import '../trust/signer.dart';

export '../kit.dart' show cardLayout, cardTexts, carouselLayout, carouselTexts, expectNothingEscaped, spoken;
export '../support.dart';
export '../trust/signer.dart' show TestKey, canonical, document, entry;

/// A pairing link's ID and the click of one, as the Clikgate SDK names them after the dashboard's QR code
/// opened the app.
const String pairLink = 'lnk_PAIR0123456789ABCDEFGHJKMN';
const String pairClick = 'clk_00000000000123456789ABCDEF';

/// The ID of the [n]th message of a test.
String messageId(int n) => 'iam_01JE00000000000000000${n.toString().padLeft(5, '0')}';

/// What stands in for Clikgate's SDK API in a test of the whole add-on: it answers the manifest (with an ETag),
/// keeps what was sent to it, and answers every other call as the test says.
class Server {
  Server() {
    transport.answer = _answer;
  }

  final FakeTransport transport = FakeTransport();

  /// The organisation's keys: the app is given the first two; a stranger's signs nothing the app accepts.
  final TestKey live = TestKey.vector('ed25519 live key 1');
  final TestKey backup = TestKey.vector('ed25519 backup key 1');
  final TestKey test = TestKey.vector('ed25519 test key 1');
  final TestKey stranger = TestKey.ed25519(KeyRole.live, Uint8List.fromList(List.filled(32, 0x11)));

  /// The manifest as the next call gets it; [revise] after changing it, so it isn't "nothing new".
  Map<String, Object?> manifest = {
    'schema_version': 1,
    'active': true,
    'reason': null,
    'mode': 'live',
    'refresh_seconds': 300,
    // Generous limits, so that a test of something else never meets one
    'settings': <String, Object?>{
      'limits': {'per_day': 50, 'per_week': 200, 'overlays_per_session': 10},
    },
    'messages': <Object?>[],
    'goals_done': <Object?>[],
    'revocations': <Object?>[],
    'values': <String, Object?>{},
    'show_now': null,
    'limits_reset_at': null,
    'generated_at': '2026-11-29T10:00:00+00:00',
  };
  int revision = 1;

  /// Clikgate's remote switch, as the version answer carries it.
  int? minInterval;

  /// Clikgate's time, as the version answer carries it; null leaves it out.
  String? serverTime;

  /// False: no call gets an answer (the phone is offline).
  bool online = true;

  /// The answers of the other calls, by the last part of their path; null takes the default.
  final Map<String, HttpAnswer? Function(Sent request)> routes = {};

  /// The image files the server has, by checksum.
  final Map<String, Uint8List> files = {};

  List<Map<Object?, Object?>> get messages => (manifest['messages'] as List<Object?>).cast<Map<Object?, Object?>>();

  /// The manifest changed: the next call gets it whole.
  void revise() {
    revision++;
    manifest['generated_at'] = '2026-11-29T10:00:${(revision % 60).toString().padLeft(2, '0')}+00:00';
  }

  /// Adds a message signed by [signers] (the live key when none are named) and returns its manifest entry.
  /// [delivery] is what the manifest says beside the signed text (priority, limits, conditions).
  Map<String, Object?> publish(Map<String, Object?> doc, {List<TestKey>? signers, Map<String, Object?> delivery = const {}}) {
    final listed = {...entry(doc, signers ?? [live]), ...delivery};
    (manifest['messages'] as List<Object?>).add(listed);
    revise();
    return listed;
  }

  /// Every call made so far but the one small check an asleep add-on makes once a launch (the first version
  /// check): a second one is still listed.
  List<Sent> get besidesWakeCheck {
    var skipped = false;
    return [
      for (final request in transport.sent)
        if (skipped || !request.address.path.endsWith('/version') || !(skipped = true)) request,
    ];
  }

  /// The calls made so far whose path ends with [name], oldest first.
  List<Sent> calls(String name) => [
        for (final request in transport.sent)
          if (request.address.path.endsWith('/$name')) request,
      ];

  /// The body of a call, read as JSON.
  static Map<String, Object?> bodyOf(Sent request) =>
      (jsonDecode(utf8.decode(request.body ?? const [])) as Map<Object?, Object?>).cast<String, Object?>();

  /// Every event received so far, in the order sent.
  List<Map<String, Object?>> get events => [
        for (final request in calls('events'))
          for (final event in bodyOf(request)['events'] as List<Object?>) (event as Map<Object?, Object?>).cast<String, Object?>(),
      ];

  /// The events of one type, as `message_id` and whatever else [also] names.
  List<String> eventsOf(String type, [List<String> also = const []]) => [
        for (final event in events)
          if (event['type'] == type) [event['message_id'], for (final key in also) event[key]].join(' '),
      ];

  /// When each call was made, in milliseconds on the add-on's clock that runs on in the background, by the last
  /// part of its path; calls that got no answer too.
  final Map<String, List<int>> at = {};

  HttpAnswer? _answer(Sent request) {
    final path = request.address.path;
    final name = path.substring(path.lastIndexOf('/') + 1);
    at.putIfAbsent(name, () => []).add(MsgClock.raw() ~/ 1000);
    if (!online) return null;
    final route = routes[path.contains('/assets/') ? 'assets' : name];
    if (route != null) return route(request);
    if (path.contains('/assets/')) {
      final file = files[name];
      return file == null ? HttpAnswer(404, Uint8List(0)) : HttpAnswer(200, file);
    }
    switch (name) {
      case 'manifest':
        final etag = '"m$revision"';
        if (request.headers['If-None-Match'] == etag) return HttpAnswer(304, Uint8List(0), etag);
        return HttpAnswer(200, json(manifest).body, etag);
      case 'version':
        // One value that changes whenever the manifest does ([revise])
        return json({'version': 'v$revision', 'min_interval_seconds': minInterval, 'server_time': serverTime});
      case 'events':
        final sent = bodyOf(request)['events'] as List<Object?>;
        return json({'object': 'inapp_events', 'accepted': sent.length, 'duplicates': 0, 'dropped': 0});
      case 'pair':
      case 'pair-by-click':
        return json({
          'object': 'inapp_test_device',
          'paired': false,
          'status': 'waiting_for_confirmation',
          'device_id': 'itd_01JE0000000000000000000001',
          'preview_id': bodyOf(request)['preview_id'],
        });
      case 'arrival':
        return json({'object': 'inapp_arrival', 'message_ids': <Object?>[], 'values': <String, Object?>{}, 'expires_in_seconds': 0});
      case 'unpair':
        return HttpAnswer(204, Uint8List(0));
      default:
        return json({'ok': true});
    }
  }

  static HttpAnswer json(Object? body, [int status = 200]) =>
      HttpAnswer(status, Uint8List.fromList(utf8.encode(jsonEncode(body))));
}

/// The place test stories are made for.
const String storyPlace = 'home_stories';

/// One part of a test story: a heading that says which part it is, and what else [children] holds.
Map<String, Object?> storyPart(String id, {List<Map<String, Object?>> children = const [], int? seconds}) => {
      'id': id,
      'design_mode': 'custom',
      'root': {
        'id': '${id}_root',
        'type': 'container',
        'style': {'background': '#FFFFFF', 'padding': 16, 'spacing': 8},
        'children': [
          {'id': '${id}_title', 'type': 'heading', 'text': 't_$id'},
          ...children,
        ],
      },
      if (seconds != null) 'duration_seconds': seconds,
    };

/// The signed document of story [n]: [parts] (two plain ones when left out), shown in [place] or brought by
/// [trigger], labelled [label].
Map<String, Object?> storyDoc(
  int n, {
  String? place = storyPlace,
  List<Map<String, Object?>>? parts,
  String label = 'Offers',
  Map<String, Object?>? trigger,
  int version = 1,
  Object? preview = false,
  int? notAfter,
  Map<String, Object?>? thumbnail,
  Map<String, Object?> assets = const {},
  Map<String, Object?> words = const {},
}) {
  final list = parts ?? [storyPart('p1'), storyPart('p2')];
  return document(
    id: messageId(n),
    version: version,
    preview: preview,
    notAfter: notAfter,
    message: {
      'schema_version': 2,
      'format': 'story',
      'place_key': place,
      'screen': null,
      'trigger': trigger,
      'schedule': <String, Object?>{},
      'image_overrides': <String, Object?>{},
      'default_language': 'en',
      'language_fallback': 'default',
      'pcm_falls_back_to_english': false,
      'placeholder_fallbacks': <String, Object?>{},
      'content': {
        'schema_version': 2,
        'story': {'label': 't_label', if (thumbnail != null) 'thumbnail': thumbnail},
        'parts': list,
      },
      'translations': {
        'en': {
          't_label': label,
          for (final part in list) 't_${part['id']}': '$label part ${part['id']}',
          't_go': 'Go',
          ...words,
        },
      },
      'assets': assets,
      'links': <String, Object?>{},
    },
  );
}

/// The signed message document for a card, banner or pop-up with the test card's layout and words.
Map<String, Object?> messageDoc(
  int n, {
  String format = 'inline_card',
  String? place = 'home_top',
  int version = 1,
  String mode = 'live',
  Object? preview = false,
  int? notBefore,
  int? notAfter,
  Map<String, Object?>? layout,
  Map<String, Object?>? translations,
  Map<String, Object?>? trigger,
  Map<String, Object?>? schedule,
  Map<String, Object?> more = const {},
}) =>
    document(
      id: messageId(n),
      version: version,
      mode: mode,
      preview: preview,
      notBefore: notBefore,
      notAfter: notAfter,
      message: {
        'schema_version': 1,
        'format': format,
        'place_key': format.startsWith('inline') ? place : null,
        'screen': null,
        'trigger': trigger,
        'schedule': schedule ?? <String, Object?>{},
        'image_overrides': <String, Object?>{},
        'default_language': 'en',
        'language_fallback': 'default',
        'pcm_falls_back_to_english': false,
        'placeholder_fallbacks': <String, Object?>{},
        'content': layout ?? cardLayout(),
        'translations': translations ?? {'en': cardTexts},
        'assets': <String, Object?>{},
        'links': <String, Object?>{},
        ...more,
      },
    );

/// The whole add-on in a test: the real parts on the real core, with the Clikgate SDK, the phone, the disk and
/// the network in the test's hands.
class HubKit {
  HubKit._(this.tester);

  final WidgetTester tester;
  final TestCore core = TestCore();
  final FakeHost host = FakeHost();
  final MemoryFiles files = MemoryFiles();
  final Server server = Server();
  late MessagesRuntime runtime;
  late List<String> log;

  Features get features => Features.of(runtime);

  /// The kit, with nothing launched yet: publish what the server should have, then [launch].
  static HubKit make(WidgetTester tester) {
    final kit = HubKit._(tester);
    addTearDown(() {
      kit.runtime.ambient.stop();
      MessagesRuntime.install = null;
      ErrorNet.remove();
      MsgClock.reset();
    });
    return kit;
  }

  /// The kit with the app launched.
  static Future<HubKit> start(WidgetTester tester, {bool published = true, bool configure = true}) async {
    final kit = make(tester);
    await kit.launch(published: published, configure: configure);
    return kit;
  }

  /// `ClikgateMessages.pair(code)` with the person answering the add-on's question on the phone: "Pair" when
  /// [yes]. Fails the test when no question was asked.
  Future<bool> pairAnswering(String code, {bool yes = true}) async {
    final taken = ClikgateMessages.pair(code);
    await settle();
    expect(runtime.overlay.asked.value, isNotNull, reason: 'the phone asks before it pairs');
    runtime.overlay.answer(yes);
    await settle();
    return taken;
  }

  /// Asks for the manifest now (the server's has changed) and lets it arrive.
  Future<void> refresh() async {
    await features.manifest.fetch();
    await settle();
  }

  /// A fresh launch of the app: nothing in memory, the disk and the server as they are. [published]: the
  /// Clikgate SDK's configuration says a message was published.
  Future<void> launch({bool published = true, bool configure = true, bool referrals = true}) async {
    log = freshStart();
    ErrorNet.remove();
    // Both clocks follow the test's own time
    MsgClock.micros = () => tester.binding.clock.now().microsecondsSinceEpoch;
    MsgClock.raw = MsgClock.micros;
    MsgClock.wallMs = () => tester.binding.clock.now().millisecondsSinceEpoch;
    core.on = published;
    runtime = MessagesRuntime(core: core, host: host, files: files, transport: () => server.transport);
    MessagesRuntime.instance = runtime;
    MessagesRuntime.install = Features.install;
    if (configure) {
      // As `ClikgateMessages.configure` does, without the two later looks at the switches (their timers); and
      // as an app with referrals does, with its way to the referral share sheet ([referrals] false: without)
      final features = Features.of(runtime);
      if (referrals) features.actions.invite = core.invite;
      runtime.attach([server.live.text(), server.backup.text()], later: false);
      await tester.pump();
    }
  }

  /// The app: the host around it and a page with [children] in a list.
  Widget app(List<Widget> children, {String? routeName}) => MaterialApp(
        navigatorObservers: [ClikgateMessages.observer],
        builder: (context, child) => ClikgateMessagesHost(child: child!),
        onGenerateRoute: (settings) => MaterialPageRoute<void>(
          settings: RouteSettings(name: routeName ?? settings.name),
          builder: (_) => Scaffold(body: ListView(children: children)),
        ),
      );

  /// Lets what is on its way arrive (calls, files, the place opening), then [time] passes.
  Future<void> settle([Duration time = const Duration(milliseconds: 400)]) async {
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    var left = time;
    const frame = Duration(milliseconds: 16);
    for (var i = 0; i < 15 && left >= frame; i++) {
      await tester.pump(frame);
      left -= frame;
    }
    await tester.pump(left);
    await tester.pump();
  }

  /// Ends the launch: the add-on is put to sleep, the app is taken off the screen, and every timer that was
  /// still waiting runs out. Call at the end of a test.
  Future<void> end() async {
    // Asleep without anything being remembered for the next launch
    runtime.gate.tripped();
    features.pairing.appAway();
    runtime.ambient.stop();
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 40));
    await tester.pump();
    // What the add-on put under the framework's error handlers while a message was up is taken out again
    ErrorNet.remove();
  }
}
