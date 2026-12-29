import 'dart:async';
import 'dart:ui' as ui;

import '../assets/gate.dart';
import '../image/decoder.dart';
import '../layout/blocks.dart';
import '../layout/engine.dart';
import '../layout/model.dart' show Block, Limits;
import '../layout/plan.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/reasons.dart';
import '../safety/state.dart';
import '../trust/actions.dart';
import '../view/painters.dart';
import 'extensions.dart';
import 'runtime.dart';
import 'values.dart';

/// Where a message is about to be drawn: the width it gets and what the phone's settings say.
class Surroundings {
  const Surroundings(this.width, this.devicePixelRatio, this.textScale, this.dark);

  /// The width the message gets, in logical pixels.
  final double width;
  final double devicePixelRatio;

  /// The phone's text size setting (1 is the default size).
  final double textScale;
  final bool dark;

  /// Two drawings made for the same surroundings look the same.
  String get stamp => '${width.toStringAsFixed(1)}|$devicePixelRatio|${textScale.toStringAsFixed(2)}|$dark';
}

/// One frame of a message ready to be put on the screen: its plan, its checked actions and its drawings.
class PreparedFrame {
  PreparedFrame(this.plan, this.actions, this.tap, this.drawings);

  final FramePlan plan;

  /// The checked action of each button, by block id; and of a tap on the whole frame.
  final Map<String, SafeAction> actions;
  final SafeAction? tap;

  /// One for each placed block, in painting order; null where a block draws nothing.
  final List<BlockDrawing?> drawings;
}

/// A message ready to be put on the screen: planned, every action checked, every picture decoded at the size it
/// is shown, every drawing made. Nothing is left to wait for, and nothing in it is measured again.
class Prepared {
  Prepared(this.session, this.request, this.around, this.plan, this.frames, this.imagesLoaded,
      [this.fromApp = const {}, this.states = const []]);

  /// The message in the other states of its optional block, ready the same way; empty without one.
  final List<PreparedFrame> states;

  /// The ids of the texts that hold a value the app gave for this drawing (never the values): a picture of the
  /// message taken for somebody else covers the blocks that draw them.
  final Set<String> fromApp;

  final MessageSession session;
  final RenderRequest request;
  final Surroundings around;
  final MessagePlan plan;
  final List<PreparedFrame> frames;

  /// Every image block and image fill has its picture, and no slide was left out for a picture that isn't on
  /// the phone yet.
  final bool imagesLoaded;

  /// No text had to make its box taller than its design gave it, and no text box reaches outside its frame.
  bool get textWhole {
    for (final frame in plan.frames) {
      for (final placed in frame.blocks) {
        if (placed.text == null && placed.caption == null) continue;
        if (placed.text?.overflowed ?? false) return false;
        if (placed.x < -0.01 || placed.y < -0.01) return false;
        if (placed.x + placed.w > frame.widthUnits + 0.01 || placed.y + placed.h > frame.heightUnits + 0.01) return false;
      }
    }
    return true;
  }
}

/// What was found for a message before it is planned: what the layout engine gets, the stored images by
/// asset id, and every checked action by slide.
class _Ready {
  _Ready(this.input, this.needs, this.actions, this.taps, this.texts, this.fromApp);

  /// The message's words as they are drawn: the request's, with the app's own values filled in.
  final Map<String, String> texts;
  final Set<String> fromApp;

  final RenderInput input;
  final Map<String, AssetNeed> needs;
  final Map<String?, Map<String, SafeAction>> actions;
  final Map<String?, SafeAction> taps;
}

/// Everything that happens to a message before the screen sees it, within a time limit: every action is
/// checked, the images are looked up in the store, the frame is planned (in slices, because text can only be
/// measured on the screen's isolate), every picture is decoded at the size it will be shown within the memory
/// limits, the drawings are made, and the message is noted as "being drawn" for the crash sentinel. Only then
/// is the result handed over, and what is left for the frame is putting finished things where the plan says.
///
/// If any step fails or runs out of time, the session ends with the reason and nothing reaches the screen.
class MessagePipeline {
  MessagePipeline(this.runtime);

  final MessagesRuntime runtime;

  /// The most passes one plan may take (each makes at least one new measurement).
  static const int maxPasses = 2000;

  /// Prepares [request] for [session]. Completes with null when the session ended on the way (it failed, was
  /// closed, or there is nothing to show now: a carousel whose slides are all hidden).
  Future<Prepared?> prepare(MessageSession session, RenderRequest request, Surroundings around) {
    final late = Limit(Deadline.prepare, () => session.fail(SkipReason.prepareTimeout, expected: true));
    return Guard.async<Prepared?>(GuardSite.plan, session, () async {
      final ready = await _before(session, request, around);
      if (ready == null) return null;
      final plan = await _sliced<MessagePlan>(session, () => session.alive, (deadline) => LayoutEngine.plan(ready.input, deadline));
      if (plan == null) return null;
      return _after(session, request, around, ready, plan);
    }).then((prepared) {
      late.cancel();
      // A result that comes after its session ended is dropped: what it holds went back with the session
      return session.alive ? prepared : null;
    });
  }

  /// Prepares the messages a place rotates, together: each is checked and planned on its own, one that can't
  /// be drawn is left out with its own reason while the others show, and those shown share the tallest one's
  /// height. [sessions] and [requests] go by position; at most [LayoutEngine.maxRotation] are shown and the rest
  /// are closed. What comes back are the ones ready to show, in order; every other session has ended.
  Future<List<Prepared>> prepareSeveral(List<MessageSession> sessions, List<RenderRequest> requests, Surroundings around) async {
    final late = Limit(Deadline.prepare, () {
      for (final session in sessions) {
        session.fail(SkipReason.prepareTimeout, expected: true);
      }
    });
    final out = <Prepared>[];
    final ready = <int, _Ready>{};
    for (var i = 0; i < sessions.length; i++) {
      final session = sessions[i];
      if (i >= LayoutEngine.maxRotation) {
        session.close();
        continue;
      }
      final checked = await Guard.async<_Ready?>(GuardSite.plan, session, () => _before(session, requests[i], around));
      if (checked != null && session.alive) ready[i] = checked;
    }
    final order = ready.keys.toList();
    bool alive() => order.any((i) => sessions[i].alive);
    if (order.isNotEmpty) {
      RotationPlan? rotation;
      try {
        rotation = await _sliced<RotationPlan>(
            null, alive, (deadline) => LayoutEngine.planRotation([for (final i in order) ready[i]!.input], deadline));
      } catch (error) {
        // Together they break a limit, or ran out of time: none of them shows
        for (final i in order) {
          Guard.failed(GuardSite.plan, sessions[i], error);
        }
      }
      for (var n = 0; rotation != null && n < order.length; n++) {
        final i = order[n];
        final session = sessions[i];
        final plan = rotation.plans[n];
        final refused = rotation.refused[n];
        if (plan == null) {
          Guard.failed(GuardSite.plan, session, refused ?? const Refused(SkipReason.layoutFailed));
          continue;
        }
        final prepared =
            await Guard.async<Prepared?>(GuardSite.plan, session, () => _after(session, requests[i], around, ready[i]!, plan));
        if (prepared != null && session.alive) out.add(prepared);
      }
    }
    late.cancel();
    // Whatever happened on the way (a step that was skipped, a plan that never came): a session that isn't
    // among the ones ready to show has ended, so nothing of it is held
    for (final session in sessions) {
      if (session.alive && !out.any((prepared) => identical(prepared.session, session))) session.close();
    }
    return out;
  }

  /// Looks at a message without getting it ready: every action is checked, every picture is on the phone and
  /// the frame is planned, without decoding or drawing anything. True when [request] can be
  /// drawn as things are; else [session] has ended with the reason. For what is shown in several steps (a
  /// story's parts), so that it only starts when all of it can be shown. The app is not asked for its values.
  Future<bool> vet(MessageSession session, RenderRequest request, Surroundings around) {
    final late = Limit(Deadline.prepare, () => session.fail(SkipReason.prepareTimeout, expected: true));
    return Guard.async<bool>(GuardSite.plan, session, () async {
      final ready = await _before(session, request, around, ask: false);
      if (ready == null) return false;
      final plan = await _sliced<MessagePlan>(session, () => session.alive, (deadline) => LayoutEngine.plan(ready.input, deadline));
      return plan != null && plan.frames.isNotEmpty;
    }).then((ok) {
      late.cancel();
      return (ok ?? false) && session.alive;
    });
  }

  /// Everything before the plan: the gates, the app's own values, every action, and the images that are stored.
  /// Null when the session ended (there is nothing to show now).
  Future<_Ready?> _before(MessageSession session, RenderRequest request, Surroundings around, {bool ask = true}) async {
    final ref = session.ref;
    final gate = runtime.gate;
    if (!Safety.mayShow(ref) || !gate.mayShow) {
      if (Safety.tripped) Safety.note(ref, SkipReason.circuitOpen);
      session.close();
      return null;
    }
    if (gate.sentinel?.isBlocked(ref) ?? false) throw const Refused(SkipReason.previousCrash);
    final assets = runtime.assets;
    if (assets == null || runtime.store == null || runtime.memory == null) throw const Refused(SkipReason.internalError);
    final message = request.message;
    final single = message.frames.length == 1 && message.carousel == null;

    // The one moment the app is asked for its own values: now, as the message is about to be drawn. They go
    // into the words and nowhere else; everything below that decides what a tap does reads the signed layout
    var texts = request.texts;
    var fromApp = const <String>{};
    final local = request.local;
    if (local != null && ask) {
      final filled = await LocalValues.fill(texts, local);
      if (!session.alive) return null;
      if (filled != null) {
        texts = filled.words;
        fromApp = filled.fromApp;
      }
    }

    // Every action, before anything is drawn. A slide whose button this app can't open is left out; a block
    // whose tap this app may not or can't open is drawn without its tap
    final leaveOut = <String>[];
    final noTap = <Block>{};
    final actions = <String?, Map<String, SafeAction>>{};
    final taps = <String?, SafeAction>{};
    for (final frame in message.frames) {
      try {
        Faults.at(GuardSite.actionCheck);
        final checked = <String, SafeAction>{};
        for (final block in frame.blocksFor(around.dark)) {
          final action = block.action;
          if (action != null) checked[block.id] = SafeAction.vet(action, request.policy);
          final tap = block.tapAction;
          if (tap != null) {
            try {
              checked[block.id] = SafeAction.vet(tap, request.policy);
            } on Refused catch (refusal) {
              noTap.add(block);
              checked.remove(block.id);
              Safety.note(ref, refusal.reason, '$tapDetail${block.id}');
            }
          } else if (block.tapIgnored) {
            Safety.note(ref, SkipReason.unknownField, '$tapDetail${block.id}');
          }
        }
        actions[frame.slideId] = checked;
        final tap = frame.tapAction;
        if (tap != null) {
          try {
            taps[frame.slideId] = SafeAction.vet(tap, request.policy);
          } on Refused catch (refusal) {
            // From layout version 2 a kind of tap this package doesn't know leaves the frame without its tap
            if (message.version < Limits.tapsSchemaVersion || refusal.reason != SkipReason.unknownAction) rethrow;
            Safety.note(ref, refusal.reason, '${tapDetail}message');
          }
        }
      } on Refused catch (refusal) {
        final slide = frame.slideId;
        if (single || slide == null || refusal.reason != SkipReason.actionUnavailable) rethrow;
        leaveOut.add(slide);
      }
    }

    // The images: only what is stored whole and matches its signed checksum counts as there
    final sizes = <String, ImageSize>{};
    final needs = <String, AssetNeed>{};
    final lowMemory = gate.current?.facts.lowMemory ?? false;
    for (final frame in message.frames) {
      for (final block in frame.blocks) {
        final other = request.images[block.id];
        for (final own in [block.assetId, block.style.backgroundImage]) {
          final id = own == null ? null : other ?? own;
          if (id == null || needs.containsKey(id)) continue;
          Faults.at(GuardSite.asset);
          final need = AssetNeed.from(request.assets, id, around.devicePixelRatio, lowMemory: lowMemory);
          if (need == null) throw const Refused(SkipReason.assetMissing);
          if (need.tooLarge) throw const Refused(SkipReason.imageTooLarge);
          if (await assets.ready([need])) {
            needs[id] = need;
            sizes[id] = need.size;
          } else {
            // Asked for again in the background, never fetched now: nothing shows half-loaded
            assets.again(need.sha256);
            if (single) throw const Refused(SkipReason.assetMissing);
          }
        }
      }
    }
    if (!session.alive) return null;

    final input = RenderInput(
      message: message,
      texts: texts,
      images: sizes,
      env: RenderEnvironment(
        availableWidth: around.width,
        // A design frame grows with the phone's text size up to the organisation's cap; "Match my app" as the
        // app's own text does
        textScaleFixed: RenderEnvironment.textScale(around.textScale, request.textScaleCap),
        textScaleMatch: RenderEnvironment.matchTextScale(around.textScale),
        rtl: request.rtl,
        dark: around.dark,
        clockMs: MsgClock.wallMs(),
        goalsDone: request.goalsDone,
      ),
      theme: request.theme,
      meter: runtime.meter,
      leaveOut: leaveOut,
      swaps: request.images,
      noTap: noTap,
    );
    return _Ready(input, needs, actions, taps, texts, fromApp);
  }

  /// Before a block's id, in the detail of a report about its tap.
  static const String tapDetail = 'tap:';

  /// Plans in slices, because text can only be measured on the screen's isolate: [run] is called again after
  /// each slice until it gives its plan (what was measured is remembered). Null when whoever it is for ended on
  /// the way; throws what [run] throws, and [BudgetExceeded] when the planning time is used up.
  Future<T?> _sliced<T extends Object>(MessageSession? session, bool Function() alive, T Function(Deadline deadline) run) async {
    final meter = runtime.meter;
    var left = Deadline.plan.inMicroseconds;
    for (var pass = 0;; pass++) {
      if (pass >= maxPasses || left <= 0) throw const BudgetExceeded();
      final start = MsgClock.micros();
      meter.beginSlice();
      Object? failure;
      final sliced = Guard.run<Object?>(GuardSite.plan, session, null, () {
        try {
          return run(Deadline(Duration(microseconds: left)));
        } on SliceEnd {
          return const SliceEnd();
        } catch (error) {
          // For several messages at once there is no one session to end: whoever asked hears of it
          if (session != null) rethrow;
          failure = error;
          return null;
        }
      });
      left -= MsgClock.micros() - start;
      final thrown = failure;
      if (thrown != null) throw thrown;
      if (sliced is T) return sliced;
      if (sliced == null || !alive()) return null;
      await _turn();
      if (!alive()) return null;
    }
  }

  /// Everything after the plan: every picture decoded at the size it is shown, every drawing made, and the note
  /// that the message is being drawn.
  Future<Prepared?> _after(
      MessageSession session, RenderRequest request, Surroundings around, _Ready ready, MessagePlan plan) async {
    final store = runtime.store;
    final memory = runtime.memory;
    if (store == null || memory == null) throw const Refused(SkipReason.internalError);
    if (plan.frames.isEmpty) {
      session.close();
      return null;
    }
    final meter = runtime.meter;
    final needs = ready.needs;

    // The pictures, decoded at the size they are shown
    final images = MessageImages(session, memory);
    final pictures = <String, ui.Image>{};
    var loaded = !plan.slidesWaiting;
    // (The other states of an optional block have their own pictures and drawings)
    final states = MessageBlocks.installed?.states(plan) ?? const <FramePlan>[];
    final all = states.isEmpty ? plan.frames : [...plan.frames, ...states];
    for (final frame in all) {
      for (final need in frame.images(around.devicePixelRatio)) {
        final asset = needs[need.assetId];
        if (asset == null) {
          loaded = false;
          continue;
        }
        Faults.at(GuardSite.decode);
        final bytes = await store.load(asset.sha256, asset.bytes);
        final picture = await images.load(need, bytes, sha256: asset.sha256);
        if (!session.alive) return null;
        pictures['${frame.index}/${need.key}'] = picture;
      }
    }

    // The drawings, a slice at a time
    final frames = <PreparedFrame>[];
    var sliceEnd = MsgClock.micros() + MainBudget.sliceMicros;
    for (final frame in all) {
      final ctx = DrawContext(session, frame, plan.env, ready.texts, pictures, meter.family);
      final drawings = <BlockDrawing?>[];
      for (final placed in frame.blocks) {
        if (MsgClock.micros() >= sliceEnd) {
          await _turn();
          if (!session.alive) return null;
          sliceEnd = MsgClock.micros() + MainBudget.sliceMicros;
        }
        final drawing = Guard.run<BlockDrawing?>(
            GuardSite.mount, session, null, () => runtime.painters.of(placed.block.kind).prepare(placed, ctx));
        if (!session.alive) return null;
        if (drawing != null) session.hold(drawing.dispose);
        drawings.add(drawing);
      }
      frames.add(PreparedFrame(frame, ready.actions[frame.slideId] ?? const {}, ready.taps[frame.slideId], drawings));
    }

    // This showing is noted as "being drawn" until it has been on screen for a moment, or has left
    if (!await _note(session)) throw const Refused(SkipReason.internalError);
    session.hold(() => rest(session));
    final shown = states.isEmpty ? frames : frames.sublist(0, plan.frames.length);
    return Prepared(session, request, around, plan, shown, loaded, ready.fromApp, frames.sublist(shown.length));
  }

  Future<bool> _note(MessageSession session) async => await runtime.gate.sentinel?.arm(session.ref, session) ?? true;

  /// Notes [session] as being drawn again: it was made ahead and set aside ([rest]), and is about to go on
  /// the screen. False when it can't be (the session has then ended).
  Future<bool> wake(MessageSession session) => Guard.async<bool>(GuardSite.plan, session, () async {
        if (!await _note(session)) throw const Refused(SkipReason.internalError);
        return session.alive;
      }).then((ok) => ok ?? false);

  /// Takes the note of [session] off: it has left, or it is ready and set aside with nothing of it being drawn.
  void rest(MessageSession session) => runtime.gate.sentinel?.disarm(session.ref, session);

  /// The message's widgets are on screen. Once it has stayed there for a moment, the note that it is "being
  /// drawn" is removed.
  void shown(MessageSession session) => Guard.later(() => rest(session), CrashSentinel.settle);

  static Future<void> _turn() => Future<void>.delayed(Duration.zero);
}
