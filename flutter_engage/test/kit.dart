import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clikgate_engage/clikgate_engage.dart';
import 'package:clikgate_engage/src/assets/gate.dart';
import 'package:clikgate_engage/src/assets/http.dart';
import 'package:clikgate_engage/src/layout/model.dart' show BlockKind, CarouselSettings;
import 'package:clikgate_engage/src/layout/parser.dart';
import 'package:clikgate_engage/src/layout/plan.dart';
import 'package:clikgate_engage/src/runtime/extensions.dart';
import 'package:clikgate_engage/src/runtime/runtime.dart';
import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/guard.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';
import 'package:clikgate_engage/src/trust/actions.dart';
import 'package:clikgate_engage/src/view/guarded.dart';
import 'package:clikgate_engage/src/view/painters.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'plain_painter.dart';
import 'support.dart';

export 'support.dart';

/// What the tests' source answers for each place.
class FakeSource implements MessageSource {
  final Map<String, PlaceContent?> places = {};
  int asked = 0;

  /// How long the source takes to answer (it may have to read something).
  Duration? delay;

  @override
  FutureOr<PlaceContent?> forPlace(String placeKey) {
    asked++;
    final wait = delay;
    if (wait == null) return places[placeKey];
    return Future<PlaceContent?>.delayed(wait, () => places[placeKey]);
  }
}

/// A widget test with the add-on awake: [body] gets the tester and the kit. The app-wide error hooks are put
/// back before the test ends, as the test framework asks.
void messageTest(String description, Future<void> Function(WidgetTester tester, Kit kit) body,
    {bool published = true, bool awake = true}) {
  testWidgets(description, (tester) async {
    final semantics = tester.ensureSemantics();
    final kit = await Kit.start(tester, published: published, awake: awake);
    try {
      await body(tester, kit);
    } finally {
      ErrorNet.remove();
      semantics.dispose();
    }
  });
}

/// Everything the display listener heard, in order.
class Heard extends DisplayListener {
  final List<String> events = [];

  List<String> of(String kind) => [
        for (final event in events)
          if (event.startsWith('$kind ')) event,
      ];

  @override
  void onShown(MessageRef ref, int showId) => events.add('shown ${ref.messageId} #$showId');

  @override
  void onHidden(MessageRef ref, int showId, String reason) => events.add('hidden ${ref.messageId} #$showId $reason');

  @override
  void onRedrawn(MessageRef ref, int showId) => events.add('redrawn ${ref.messageId} #$showId');

  @override
  void onSlide(MessageRef ref, int showId, String? slideId, int index) =>
      events.add('slide ${ref.messageId} #$showId ${slideId ?? '-'} $index');

  @override
  void onViewed(MessageRef ref, int showId, String? slideId, int visibleMs, int visiblePercent) =>
      events.add('viewed ${ref.messageId} #$showId ${slideId ?? '-'} ${visibleMs}ms');

  @override
  void onTapped(SafeAction action, ActionSource source) =>
      events.add('tapped ${source.ref.messageId} #${source.showId} ${source.block?.block.id ?? '-'} ${action.kind.name}');

  @override
  void onStoryPart(MessageRef ref, int showId, String partId, int index, int count, bool first) =>
      events.add('part ${ref.messageId} #$showId $partId ${index + 1}/$count${first ? ' first' : ''}');

  @override
  void onStoryLeft(MessageRef ref, int showId, String? partId, int index, String reason, bool watched) =>
      events.add('left ${ref.messageId} #$showId ${partId ?? '-'} $reason${watched ? ' watched' : ''}');
}

/// A performer that does what the test says.
class FakePerformer implements ActionPerformer {
  final List<String> done = [];
  bool closes = true;
  Object? throws;

  /// While set, a tap isn't finished until this completes (the app's page takes its time to open).
  Future<void>? busy;

  @override
  FutureOr<bool> perform(SafeAction action, Map<String, String> values, ActionSource source) {
    done.add('${action.kind.name} ${action.target ?? ''}'.trim());
    final error = throws;
    if (error != null) throw error;
    final wait = busy;
    return wait == null ? closes : wait.then((_) => closes);
  }
}

/// The add-on awake in a widget test: published, keys given, every outside thing a fake, the clock the test's.
class Kit {
  Kit._(this.tester);

  final WidgetTester tester;
  final TestCore core = TestCore();
  final FakeHost host = FakeHost();
  final MemoryFiles files = MemoryFiles();
  final FakeTransport transport = FakeTransport();
  final FakeSource source = FakeSource();
  final Heard heard = Heard();
  final FakePerformer performer = FakePerformer();
  final List<String> reports = [];
  late final MessagesRuntime runtime;
  late final List<String> log;
  int _spun = 0;

  /// What reached the app's own error handlers (nothing of a message ever should).
  final List<Object> escaped = [];

  static Future<Kit> start(WidgetTester tester, {bool published = true, bool awake = true}) async {
    final kit = Kit._(tester);
    kit.log = freshStart();
    ErrorNet.remove();
    // Both clocks follow the test's own time; spin() adds what a slow piece of code would take
    MsgClock.micros = () => tester.binding.clock.now().microsecondsSinceEpoch + kit._spun;
    MsgClock.wallMs = () => tester.binding.clock.now().millisecondsSinceEpoch + kit._spun ~/ 1000;
    kit.core.on = published;
    final runtime = kit.runtime = MessagesRuntime(core: kit.core, host: kit.host, files: kit.files, transport: () => kit.transport);
    MessagesRuntime.instance = runtime;
    runtime
      ..source = kit.source
      ..display = kit.heard
      ..actions = kit.performer;
    // The core's tests draw with a plain painter of their own (the add-on's finished painters come with its theme)
    for (final kind in BlockKind.values) {
      runtime.painters.register(kind, const PlainPainter());
    }
    Safety.setReporter((ref, reason, detail) => kit.reports.add('${ref.messageId}:${reason.code}'));
    addTearDown(() {
      runtime.ambient.stop();
      ErrorNet.remove();
      MsgClock.reset();
    });
    if (awake) {
      runtime.attach(const ['cgpk_test_key'], later: false);
      await tester.pump();
    }
    return kit;
  }

  /// The messages noted on the disk as being drawn right now (what the next launch would blame if this one
  /// ended here), as they are stored; empty when there is none.
  String get noted {
    final text = utf8.decode(files.files['/durable/clikgate_messages/state.json'] ?? const []);
    final state = text.isEmpty ? const <String, Object?>{} : jsonDecode(text) as Map<String, Object?>;
    return state['drawing'] == null ? '' : jsonEncode(state['drawing']);
  }

  /// Time that passes inside one piece of code (a slow painter): the clock moves, nothing else runs.
  void spin(Duration time) => _spun += time.inMicroseconds;

  /// The app with a host around it and [children] in a scrolling page.
  Widget app(List<Widget> children, {bool withHost = true, List<Widget> after = const []}) => MaterialApp(
        navigatorObservers: [runtime.routes],
        builder: (context, child) {
          final page = Stack(children: [child!, ...after]);
          return withHost ? ClikgateMessagesHost(child: page) : page;
        },
        home: Scaffold(body: ListView(children: children)),
      );

  /// Lets everything that is on its way arrive: work that waits, the place opening, the second on screen. As on
  /// a phone, frames are drawn while something opens (the first quarter of a second), then the rest of [time]
  /// passes.
  Future<void> settle([Duration time = const Duration(milliseconds: 400)]) async {
    for (var i = 0; i < 8; i++) {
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
}

/// A layout: a card in exact design with a heading, a text and a button that closes.
Map<String, Object?> cardLayout({
  String mode = 'custom',
  List<Map<String, Object?>>? children,
  Map<String, Object?>? rootStyle,
  Map<String, Object?>? extra,
}) =>
    {
      'schema_version': 1,
      'design_mode': mode,
      'root': {
        'id': 'root',
        'type': 'container',
        'style': rootStyle ?? (mode == 'custom' ? {'background': '#FFFFFF', 'padding': 16, 'spacing': 8} : null),
        'children': children ??
            [
              {'id': 'title', 'type': 'heading', 'text': 't_title'},
              {'id': 'body', 'type': 'text', 'text': 't_body'},
              {
                'id': 'go',
                'type': 'button',
                'text': 't_go',
                'action': {'type': 'close'},
              },
            ],
      },
      ...?extra,
    };

const Map<String, String> cardTexts = {'t_title': 'Welcome', 't_body': 'A short line of text.', 't_go': 'Got it'};

/// A carousel of [slides] slides, each a heading.
Map<String, Object?> carouselLayout(int slides, {Map<String, Object?>? carousel}) => {
      'schema_version': 1,
      'slides': [
        for (var i = 0; i < slides; i++)
          {
            'id': 's$i',
            'design_mode': 'custom',
            'root': {
              'id': 'root',
              'type': 'container',
              'style': {'background': '#FFFFFF', 'padding': 12},
              'children': <Object?>[
                <String, Object?>{'id': 'h', 'type': 'heading', 'text': 't_s$i'},
              ],
            },
          },
      ],
      if (carousel != null) 'carousel': carousel,
    };

Map<String, String> carouselTexts(int slides) => {for (var i = 0; i < slides; i++) 't_s$i': 'Slide $i'};

/// A request for the message [id], as the part that reads manifests would make it.
RenderRequest requestOf(
  String id, {
  String format = 'inline_card',
  Map<String, Object?>? layout,
  Map<String, String>? texts,
  int version = 1,
  bool preview = false,
  String look = '',
  bool rtl = false,
  ActionPolicy policy = const ActionPolicy(),
}) =>
    RenderRequest(
      ref: MessageRef(id, version, preview: preview),
      message: LayoutParser.parse(format, layout ?? cardLayout()),
      texts: texts ?? cardTexts,
      policy: policy,
      look: look,
      rtl: rtl,
    );

PlaceContent one(RenderRequest request) => PlaceContent([request]);

PlaceContent several(List<RenderRequest> requests) =>
    PlaceContent(requests, rotation: const CarouselSettings(false, true, 5, true, 0, false));

/// What a screen reader would read, in its order.
List<String> spoken(WidgetTester tester) => [
      for (final node in tester.semantics.simulatedAccessibilityTraversal())
        if (node.label.isNotEmpty) node.label,
    ];

/// Fails the test when anything reaches the app's error handlers or an error widget is on the screen.
void expectNothingEscaped(WidgetTester tester) {
  expect(tester.takeException(), isNull);
  expect(find.byType(ErrorWidget), findsNothing);
}

/// The reasons reported for [id].
List<String> reasonsFor(Kit kit, String id) => [
      for (final report in kit.reports)
        if (report.startsWith('$id:')) report.substring(id.length + 1),
    ];

SkipReason? reasonNamed(String code) {
  for (final reason in SkipReason.values) {
    if (reason.code == code) return reason;
  }
  return null;
}

/// A painter the test can break: its drawings paint as the plain ones do until told to throw or to be slow.
class BreakablePainter implements BlockPainter {
  BreakablePainter(this.kit);

  final Kit kit;

  /// What the next paint (and every one after it) does: null paints normally.
  Object? throwInPaint;
  Duration? slowPaint;
  Object? throwInPrepare;
  int paints = 0;

  @override
  BlockDrawing? prepare(PlacedBlock placed, DrawContext ctx) {
    final error = throwInPrepare;
    if (error != null) throw error;
    return _Breakable(this, PlainDrawing(placed, ctx));
  }
}

class _Breakable extends BlockDrawing {
  _Breakable(this.owner, this.inner);

  final BreakablePainter owner;
  final PlainDrawing inner;

  @override
  String? get label => inner.label;

  @override
  bool get heading => inner.heading;

  @override
  void paint(Canvas canvas, Size size) {
    owner.paints++;
    final slow = owner.slowPaint;
    if (slow != null) owner.kit.spin(slow);
    final error = owner.throwInPaint;
    if (error != null) {
      // Leaves the canvas in a state of its own, as a drawing that fails half way does
      canvas.save();
      canvas.translate(500, 500);
      throw error;
    }
    inner.paint(canvas, size);
  }

  @override
  void dispose() => inner.dispose();
}

/// A stored picture for a message: the file is put into the add-on's store the way a download does it, and
/// what comes back is the message's signed `assets` naming it.
Future<Map<String, Object?>> storedPicture(Kit kit, {String id = 'ias_01JFIXTURESQUARE0000000000', String file = 'picture.png'}) async {
  final bytes = File('test/image/fixtures/$file').readAsBytesSync();
  final sha = shaOf(bytes);
  kit.transport.answer = (request) => HttpAnswer(200, request.address.path.endsWith(sha) ? bytes : Uint8List(0));
  final assets = <String, Object?>{
    id: {
      'width': 120,
      'height': 120,
      'variants': {
        '1x': {'sha256': sha, 'bytes': bytes.length, 'content_type': 'image/png', 'width': 120, 'height': 120},
      },
    },
  };
  final need = AssetNeed.from(assets, id, 3)!;
  await kit.runtime.assets!.sync([AssetsOf([need], liveNow: true)]);
  await kit.runtime.assets!.settled;
  return assets;
}

/// A layout with a picture and a line of text.
Map<String, Object?> pictureLayout({String id = 'ias_01JFIXTURESQUARE0000000000'}) => cardLayout(children: [
      {'id': 'pic', 'type': 'image', 'asset_id': id, 'alt': 't_alt', 'style': {'width': 120, 'height': 120}},
      {'id': 'title', 'type': 'heading', 'text': 't_title'},
    ]);

/// Lets work that needs real time (a picture being decoded) arrive, with frames in between.
Future<void> settleReal(WidgetTester tester, Kit kit) async {
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
    await tester.pump(const Duration(milliseconds: 5));
  }
  await kit.settle();
}
