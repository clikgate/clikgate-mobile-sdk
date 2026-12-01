import 'dart:async';
import 'dart:ui' as ui;

import '../assets/gate.dart';
import '../image/decoder.dart';
import '../layout/engine.dart';
import '../layout/plan.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/reasons.dart';
import '../safety/state.dart';
import '../trust/actions.dart';
import '../view/painters.dart';
import 'extensions.dart';
import 'runtime.dart';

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
  Prepared(this.session, this.request, this.around, this.plan, this.frames, this.imagesLoaded);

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
    return Guard.async<Prepared?>(GuardSite.plan, session, () => _prepare(session, request, around)).then((prepared) {
      late.cancel();
      // A result that comes after its session ended is dropped: what it holds went back with the session
      return session.alive ? prepared : null;
    });
  }

  Future<Prepared?> _prepare(MessageSession session, RenderRequest request, Surroundings around) async {
    final ref = session.ref;
    final gate = runtime.gate;
    if (!Safety.mayShow(ref) || !gate.mayShow) {
      if (Safety.tripped) Safety.note(ref, SkipReason.circuitOpen);
      session.close();
      return null;
    }
    if (gate.sentinel?.isBlocked(ref) ?? false) throw const Refused(SkipReason.previousCrash);
    final assets = runtime.assets;
    final store = runtime.store;
    final memory = runtime.memory;
    if (assets == null || store == null || memory == null) throw const Refused(SkipReason.internalError);
    final message = request.message;
    final single = message.frames.length == 1 && message.carousel == null;

    // Every action, before anything is drawn. A slide whose button this app can't open is left out
    final leaveOut = <String>[];
    final actions = <String?, Map<String, SafeAction>>{};
    final taps = <String?, SafeAction>{};
    for (final frame in message.frames) {
      try {
        Faults.at(GuardSite.actionCheck);
        final checked = <String, SafeAction>{};
        for (final block in frame.blocks) {
          final action = block.action;
          if (action != null) checked[block.id] = SafeAction.vet(action, request.policy);
        }
        actions[frame.slideId] = checked;
        final tap = frame.tapAction;
        if (tap != null) taps[frame.slideId] = SafeAction.vet(tap, request.policy);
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

    // The plan, in slices
    final meter = runtime.meter;
    final input = RenderInput(
      message: message,
      texts: request.texts,
      images: sizes,
      env: RenderEnvironment(
        availableWidth: around.width,
        textScaleFixed: RenderEnvironment.textScale(around.textScale, request.textScaleCap),
        textScaleMatch: RenderEnvironment.textScale(around.textScale, request.textScaleCap),
        rtl: request.rtl,
        dark: around.dark,
        clockMs: MsgClock.wallMs(),
        goalsDone: request.goalsDone,
      ),
      theme: request.theme,
      meter: meter,
      leaveOut: leaveOut,
      swaps: request.images,
    );
    MessagePlan? plan;
    var left = Deadline.plan.inMicroseconds;
    for (var pass = 0; plan == null; pass++) {
      if (pass >= maxPasses || left <= 0) throw const BudgetExceeded();
      final start = MsgClock.micros();
      meter.beginSlice();
      final sliced = Guard.run<Object?>(GuardSite.plan, session, null, () {
        try {
          return LayoutEngine.plan(input, Deadline(Duration(microseconds: left)));
        } on SliceEnd {
          return const SliceEnd();
        }
      });
      left -= MsgClock.micros() - start;
      if (sliced is MessagePlan) {
        plan = sliced;
      } else if (sliced == null || !session.alive) {
        return null;
      } else {
        await _turn();
        if (!session.alive) return null;
      }
    }
    if (plan.frames.isEmpty) {
      session.close();
      return null;
    }

    // The pictures, decoded at the size they are shown
    final images = MessageImages(session, memory);
    final pictures = <String, ui.Image>{};
    var loaded = !plan.slidesWaiting;
    for (final frame in plan.frames) {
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
    for (final frame in plan.frames) {
      final ctx = DrawContext(session, frame, plan.env, request.texts, pictures, meter.family);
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
      frames.add(PreparedFrame(frame, actions[frame.slideId] ?? const {}, taps[frame.slideId], drawings));
    }

    // Noted as "being drawn" until it has been on screen for a moment, or has left
    final sentinel = gate.sentinel;
    if (sentinel != null) {
      if (!await sentinel.arm(ref)) throw const Refused(SkipReason.internalError);
      session.hold(() => sentinel.disarm(ref));
    }
    return Prepared(session, request, around, plan, frames, loaded);
  }

  /// The message's widgets are on screen. Once it has stayed there for a moment, the note that it is "being
  /// drawn" is removed.
  void shown(MessageSession session) {
    final sentinel = runtime.gate.sentinel;
    if (sentinel != null) Guard.later(() => sentinel.disarm(session.ref), CrashSentinel.settle);
  }

  static Future<void> _turn() => Future<void>.delayed(Duration.zero);
}
