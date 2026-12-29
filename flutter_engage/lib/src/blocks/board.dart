import 'dart:async';
import 'dart:ui' as ui show PlatformDispatcher;

import 'package:flutter/semantics.dart' show SemanticsService;
import 'package:flutter/services.dart' show Clipboard, ClipboardData, HapticFeedback;
import 'package:flutter/widgets.dart';

import '../features/contracts.dart' show MessageEvent;
import '../features/features.dart';
import '../layout/model.dart';
import '../layout/plan.dart';
import '../runtime/pipeline.dart';
import '../runtime/runtime.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../trust/actions.dart';
import '../view/guarded.dart';
import '../view/painters.dart' show BlockDrawing;
import '../view/surface.dart';
import 'lay.dart';
import 'parts.dart';
import 'pieces.dart';

/// Where the add-on meets Engage's surface: a message with a block is drawn by a [BoardView], each state of the
/// block a frame Engage draws, and the boxes of its parts get what the add-on adds to them.
abstract final class BlockBoard {
  /// The board each frame the add-on hands Engage belongs to.
  static final Expando<Board> boards = Expando<Board>();

  static Widget? surface(MessageSurface shown) {
    final prepared = shown.prepared;
    // (A frame the add-on made is Engage's to draw)
    if (boards[prepared] != null || shown.frame >= prepared.frames.length) return null;
    final own = stateFrames[prepared.frames[shown.frame].plan];
    return own == null ? null : BoardView(shown, own);
  }

  static Widget leaf(Prepared prepared, PlacedBlock placed, Widget leaf) => boards[prepared]?.leaf(placed, leaf) ?? leaf;
}

/// The words a screen reader says, in the phone's language: the question's place, "Required", "Choose up to #",
/// "# characters at most", the five faces and "# of #".
List<String> said(String language) => switch (language) {
      'fr' => const [
          'Question # sur #', 'Obligatoire', "Choisissez jusqu'à #", '# caractères au maximum', 'Très mécontent', //
          'Mécontent', 'Neutre', 'Content', 'Très content', '# sur #',
        ],
      'pcm' => const [
          'Question # for inside #', 'You must answer', 'Choose reach #', '# letters na the highest', //
          'E no make me happy at all', 'E no make me happy', 'E dey okay', 'E make me happy', 'E make me happy well well',
          '# for #',
        ],
      _ => const [
          'Question # of #', 'Required', 'Choose up to #', '# characters at most', 'Very unhappy', 'Unhappy', 'Neutral', //
          'Happy', 'Very happy', '# of #',
        ],
    };

/// The words that are there of [parts], in order, as a screen reader says them one after another.
@pragma('vm:never-inline')
String joined(List<String?> parts) {
  var out = '';
  for (var i = 0; i < parts.length; i++) {
    final part = parts[i];
    if (part == null || part.isEmpty) continue;
    out = out.isEmpty ? part : '$out, $part';
  }
  return out;
}

/// [word] with its marks filled in by [values], in order.
@pragma('vm:never-inline')
String fill(String word, List<int> values) {
  var out = word;
  for (final value in values) {
    out = out.replaceFirst('#', '$value');
  }
  return out;
}

/// A message's block while it is on screen: what a tap does to it, what a screen reader hears, and the change from
/// one of its states to the next. Nothing is measured here: every state was planned before the message was shown.
/// One for each showing.
class Board {
  Board(this.view, this.own) : live = own.live {
    final base = view.widget.shown.prepared;
    session = base.session;
    preview = base.session.ref.preview;
    // Closed before the final Submit, a later showing starts again (not at once: a message drawn again carries on).
    // A reveal stays revealed, except in a preview, which is tried again
    final gone = live.closedAt;
    if (live.shown <= 0 && gone != null && MsgClock.micros() - gone > Times.forget * 1000 &&
        (preview || live.state != Piece.revealed)) {
      live.clear();
    }
    live.shown++;
    words = said(ui.PlatformDispatcher.instance.locale.languageCode);
    take(base);
    // A message revealed before opens revealed (a preview never remembers)
    if (live.state == null && own.names.first == Piece.closed && !preview && remembers(1)) live.state = Piece.revealed;
  }

  final BoardViewState view;
  StateFrame own;
  final Live live;
  late final MessageSession session;
  late final bool preview;
  late final List<String> words;

  /// Each state's frame, as Engage draws it, and its boxes by block id.
  final Map<String, Prepared> frames = {};
  final Map<String, Map<String, PlacedBlock>> _boxes = {};

  /// Told when what is chosen, what waits or what is shown changes.
  final CalmNotifier<int> changed = CalmNotifier<int>(0);

  /// A change of state is being drawn: nothing takes a tap, and the buttons that waited still wait.
  bool busy = false;

  /// The buttons that waited fade in (once a reveal is done).
  bool fading = false;

  /// The "code copied" event of this showing has been sent; "Copied" is showing.
  bool _copied = false;
  bool copiedShown = false;

  /// A story's time is held for the question.
  bool _held = false;

  /// The fields of the questions, by question.
  final Map<int, FieldState> fields = {};

  SafeAction? _stand;

  String get state => live.state ?? own.names.first;

  /// Takes [base] (the message, laid out again or for the first time) and its states' frames.
  void take(Prepared base) {
    frames.clear();
    _boxes.clear();
    _take(base, base.frames[view.widget.shown.frame]);
    final states = base.states;
    for (var i = 0; i < states.length; i++) {
      _take(base, states[i]);
    }
  }

  @pragma('vm:never-inline')
  void _take(Prepared base, PreparedFrame frame) {
    final of = stateFrames[frame.plan];
    if (of == null) return;
    own = of;
    final actions = Map<String, SafeAction>.of(frame.actions);
    // What the add-on's parts and blocks answer for itself still needs a tap area of Engage's: one stands in
    final areas = frame.plan.hitAreas;
    for (var i = 0; i < areas.length; i++) {
      final id = areas[i].id;
      if (!actions.containsKey(id)) actions[id] = _stand ??= _standIn(frame);
    }
    final made = Prepared(session, base.request, base.around, base.plan,
        [PreparedFrame(frame.plan, actions, null, frame.drawings)], base.imagesLoaded, base.fromApp);
    BlockBoard.boards[made] = this;
    frames[of.state] = made;
    final boxes = <String, PlacedBlock>{};
    final blocks = frame.plan.blocks;
    for (var i = 0; i < blocks.length; i++) {
      boxes[blocks[i].block.id] = blocks[i];
    }
    _boxes[of.state] = boxes;
  }

  static SafeAction _standIn(PreparedFrame frame) {
    for (final action in frame.actions.values) {
      return action;
    }
    return SafeAction.vet(const {'type': 'close'}, const ActionPolicy());
  }

  void dispose() {
    live
      ..shown -= 1
      ..closedAt = MsgClock.micros();
    _closeFields();
    // A story's part left before its question was sent runs on
    if (_held) view.widget.shown.onHold?.call(false);
    changed.dispose();
  }

  /// The box of block [id] in the state shown.
  @pragma('vm:never-inline')
  PlacedBlock? box(String id) => _boxes[state]?[id];

  /// The words of a text id, as they are shown.
  @pragma('vm:never-inline')
  String? text(String? id) {
    final words = id == null ? null : view.widget.shown.prepared.request.texts[id];
    return words == null || words.isEmpty ? null : words;
  }

  @pragma('vm:never-inline')
  void poke() => changed.value++;

  // ------------------------------------------------------------------------------------------------ remembering

  String _key(int kind) => (kind == 1 ? 'r:' : 'q:') + session.ref.messageId;

  /// An event of the block, with [fields]; [remember] 1 keeps that the message was revealed, 2 that its question
  /// was answered. A preview leaves nothing behind.
  @pragma('vm:never-inline')
  void record(String type, Map<String, Object?> fields, int remember) {
    final features = Features.of(MessagesRuntime.instance);
    features.events.add(MessageEvent(type, session.ref, atMs: MsgClock.wallMs(), extra: fields));
    if (remember > 0 && !preview) {
      features.ledger.saw(_key(remember));
      unawaited(features.ledger.save());
    }
  }

  /// True when the message was revealed before on this phone ([kind] 1) or its question answered (2).
  @pragma('vm:never-inline')
  bool remembers(int kind) => Features.of(MessagesRuntime.instance).ledger.seen(_key(kind));

  // ------------------------------------------------------------------------------------------------ what waits

  /// True when the box of [placed] can't be used now.
  @pragma('vm:never-inline')
  bool waits(PlacedBlock placed) {
    final piece = placed.block.extra;
    if (piece is Piece) {
      final ask = piece.ask;
      if (ask == null) return false;
      final bits = live.chosen[piece.at];
      if (piece.type == 'button') return piece.n == -1 && !live.has(ask, piece.at) || busy;
      // With the most chosen, the others wait
      return piece.type == 'option' && ask.kind == 1 && (bits >> piece.n & 1) == 0 && count(bits) >= ask.most;
    }
    return placed.block.kind == BlockKind.button && (busy || frames[state]!.frames.first.plan.dimmed.contains(placed.block.id));
  }

  /// How many bits of [bits] are set.
  static int count(int bits) {
    var n = 0;
    for (var v = bits; v != 0; v >>= 1) {
      n += v & 1;
    }
    return n;
  }

  // ------------------------------------------------------------------------------------------------ taps

  /// A story's part waits from the first touch of its question.
  @pragma('vm:never-inline')
  void hold() {
    if (_held) return;
    _held = true;
    view.widget.shown.onHold?.call(true);
  }

  /// A tap on a tap area of the frame shown.
  @pragma('vm:never-inline')
  void tap(String? id) {
    if (id == null) return;
    final placed = box(id);
    if (placed == null) return;
    final piece = placed.block.extra;
    if (piece is! Piece) {
      // An app button that waits does nothing, however it is tapped
      if (!waits(placed)) view.widget.shown.onTap(id);
      return;
    }
    if (busy) return;
    final ask = piece.ask;
    if (ask == null) {
      piece.type == Piece.code ? _copy(placed) : _reveal(piece);
      return;
    }
    hold();
    final i = piece.at;
    final bits = live.chosen[i];
    switch (piece.type) {
      case 'option':
        final bit = 1 << piece.n;
        if (ask.kind == 0) {
          live.chosen[i] = bit;
        } else if (bits & bit != 0 || count(bits) < ask.most) {
          live.chosen[i] = bits ^ bit;
        }
      case 'button':
        if (!waits(placed)) _move(piece, ask);
        return;
      case 'field':
        fields[i]?.open();
        return;
      default:
        live.chosen[i] = piece.n + 1;
    }
    poke();
  }

  /// A rating of question [i] set to [value] (1 to 5).
  void rate(int i, int value) {
    if (busy) return;
    hold();
    live.chosen[i] = value < 1 ? 1 : (value > 5 ? 5 : value);
    poke();
  }

  /// Return in the field of [piece]'s question: what its Submit or Next does, when that doesn't wait.
  void submit(Piece piece) {
    final of = piece.of;
    final submit = of == null ? null : box('${of.id}\$submit');
    if (submit != null && !waits(submit)) tap(submit.block.id);
  }

  /// Next, Skip and Submit.
  void _move(Piece piece, Ask ask) {
    final i = piece.at;
    final skip = piece.n == -2;
    if (skip) {
      live
        ..chosen[i] = 0
        ..typed[i] = null;
    } else if (!live.has(ask, i)) {
      return;
    }
    live.skipped[i] = skip;
    final asks = (piece.of!.extra! as Piece).asks;
    final last = i == asks.length - 1;
    final name = last ? Piece.thanks : 'question_${i + 2}';
    if (!frames.containsKey(name)) return;
    if (last) {
      // One event a question, in order, and only now: nothing leaves the phone before the final Submit
      for (var k = 0; k < asks.length; k++) {
        // Asked once: by the message
        record('inapp_question_answered', _answer(asks[k], k), k == asks.length - 1 ? 2 : 0);
      }
    }
    _closeFields();
    view.change(name, Times.step, false, false);
    if (last) view.widget.shown.onHold?.call(false);
    _announce([for (final placed in _boxes[name]!.values) placed.block.textId]);
  }

  /// What question [k] ([a]) was answered with.
  @pragma('vm:never-inline')
  Map<String, Object?> _answer(Ask a, int k) {
    final chosen = live.chosen[k];
    if (live.skipped[k] || !live.has(a, k)) return {'question_id': a.id, 'skipped': true};
    if (a.kind == 2) return {'question_id': a.id, 'rating': chosen};
    if (a.kind == 3) return {'question_id': a.id, 'text': (live.typed[k] ?? '').trim()};
    final ids = <String>[];
    for (var n = 0; n < a.options.length; n++) {
      if (chosen >> n & 1 == 1) ids.add(a.options[n].id);
    }
    return {'question_id': a.id, 'option_ids': ids};
  }

  /// Every field's keyboard closes.
  @pragma('vm:never-inline')
  void _closeFields() {
    // (A field taken off the map as it closes doesn't change what is gone through)
    for (var i = 0; i < 3; i++) {
      fields[i]?.close();
    }
  }

  /// The cover was tapped.
  void _reveal(Piece piece) {
    if (!frames.containsKey(Piece.revealed)) return;
    // Stored at the tap, and told once: a message revealed before opens revealed, with no second event
    if (preview || !remembers(1)) record('inapp_reveal', const {}, 1);
    final moving = !view.reduced;
    view.change(Piece.revealed, moving ? piece.animation : Times.fade, moving && piece.confetti, piece.haptic);
  }

  /// The reveal's animation has ended: the reward is there, what waited can be used, and the reward is said once.
  void revealed() {
    fading = true;
    poke();
    final ids = <String?>[];
    var inside = -1;
    for (final placed in _boxes[Piece.revealed]?.values ?? const <PlacedBlock>[]) {
      final piece = placed.block.extra;
      if (inside >= 0 && placed.depth <= inside) break;
      if (piece is Piece && piece.type == Piece.reveal) {
        inside = placed.depth;
      } else if (inside >= 0) {
        ids.add(placed.block.textId);
      }
    }
    _announce(ids);
  }

  @pragma('vm:never-inline')
  void _announce(List<String?> ids) {
    final words = joined([for (var i = 0; i < ids.length; i++) text(ids[i])]);
    if (words.isNotEmpty) unawaited(Guard.quiet(() => SemanticsService.announce(words, view.direction)));
  }

  /// The code was tapped: its words are copied, and its control says so for two seconds.
  void _copy(PlacedBlock placed) {
    // Without the marks that set the direction of text (they are never part of a code)
    final words = (text(placed.block.textId) ?? '').replaceAll(RegExp('[\u200E\u200F\u061C\u202A-\u202E\u2066-\u2069]'), '');
    unawaited(Guard.quiet(() => Clipboard.setData(ClipboardData(text: words))));
    if (!_copied) {
      _copied = true;
      record('inapp_code_copied', {'block_id': placed.block.id}, 0);
    }
    copiedShown = true;
    poke();
    view.copied();
    final piece = box('${placed.block.id}\$copy')?.block.extra;
    final word = piece is Piece ? text(piece.copiedId) : null;
    if (word != null) unawaited(Guard.quiet(() => SemanticsService.announce(word, view.direction)));
  }

  // ------------------------------------------------------------------------------------------------ boxes

  /// What the add-on puts in the box of [placed]: [leaf] as Engage made it, with its look, its taps and its words.
  Widget leaf(PlacedBlock placed, Widget leaf) {
    final block = placed.block;
    final piece = block.extra;
    final id = block.id;
    if (piece is Piece) {
      switch (piece.type) {
        case 'mark':
        case 'star':
        case 'face':
          return ExcludeSemantics(child: Marks(this, placed, piece));
        case 'copy':
          return ExcludeSemantics(child: CopyWord(this, placed, piece));
        case 'field':
          return FieldBox(this, placed, piece, leaf);
        case 'rating':
          return _rating(piece, leaf);
        case Piece.reveal:
          if (state != Piece.closed) return leaf;
          // The cover by its label, else by what it says
          final label = text(block.labelId)?.trim();
          return _button(label != null && label.isNotEmpty ? label : _inside(piece.closedBlock), id, leaf);
        case Piece.code:
          return _button(joined([text(block.textId), text(piece.copyId)]), id, leaf);
        case 'option':
          return _option(placed, piece, leaf);
        case 'button':
          return _dimmed(placed, leaf);
      }
      return leaf;
    }
    if (id.endsWith(r'$text')) {
      final question = box(id.substring(0, id.length - 5))?.block.extra;
      final at = own.names.indexOf(state);
      if (question is Piece && question.type == Piece.question && at >= 0 && at < question.asks.length) {
        return _question(question, at, leaf);
      }
    }
    return block.kind == BlockKind.button ? _dimmed(placed, leaf) : leaf;
  }

  /// An option's words, in the colour it is drawn in while chosen; null for every other box.
  @pragma('vm:never-inline')
  CustomPainter? painter(PlacedBlock placed, BlockDrawing drawing) {
    final id = placed.block.id;
    if (!id.endsWith(r'$label')) return null;
    final option = box(id.substring(0, id.length - 6));
    final chosen = option?.block.extra;
    if (chosen is! Piece || chosen.ask == null) return null;
    return GuardedPainter(session, (canvas, size) {
      final style = chosen.chosen;
      if (live.chosen[chosen.at] >> chosen.n & 1 == 0 || style == null || style.color == option!.style.color) {
        return drawing.paint(canvas, size);
      }
      // The words alone take the colour (what the guard's painter saved ends the layer, also after a failure)
      canvas.saveLayer(null, Paint());
      drawing.paint(canvas, size);
      canvas.drawPaint(Paint()
        ..color = Color(style.color)
        ..blendMode = BlendMode.srcIn);
      canvas.restore();
    }, repaint: changed);
  }

  /// The words of every block inside [block], in order.
  @pragma('vm:never-inline')
  String _inside(Block? block) {
    final out = <String>[];
    void walk(Block b) {
      final words = text(b.textId);
      if (words != null) out.add(words);
      b.children.forEach(walk);
    }

    if (block != null) walk(block);
    return out.join(', ');
  }

  @pragma('vm:never-inline')
  Widget _button(String label, String id, Widget child, {bool? selected, bool enabled = true}) => Semantics(
        container: true,
        button: true,
        enabled: enabled,
        selected: selected,
        label: label,
        onTap: enabled ? () => Guard.call(GuardSite.touch, session, () => tap(id)) : null,
        excludeSemantics: true,
        child: child,
      );

  /// A button that waits is drawn fainter, does nothing, and says so.
  Widget _dimmed(PlacedBlock placed, Widget child) => _watch(child, (inner) {
        final dim = waits(placed);
        return AnimatedOpacity(
          opacity: dim ? FramePlan.dimmedOpacity : 1,
          duration: fading ? const Duration(milliseconds: Times.buttons) : Duration.zero,
          child: _button(text(placed.block.textId) ?? '', placed.block.id, inner, enabled: !dim),
        );
      });

  /// [build] of [child], again each time what is chosen, waits or shows changes; a fault in it ends the message.
  @pragma('vm:never-inline')
  Widget _watch(Widget child, Widget Function(Widget child) build) => ListenableBuilder(
        listenable: changed,
        builder: (_, inner) => view.guarded(session, () => build(inner!)),
        child: child,
      );

  Widget _option(PlacedBlock placed, Piece piece, Widget leaf) {
    final ask = piece.ask!;
    final option = ask.options[piece.n];
    final label = joined([text(option.textId), text(option.altId), fill(words[9], [piece.n + 1, ask.options.length])]);
    return _watch(leaf, (child) {
      final on = live.chosen[piece.at] >> piece.n & 1 == 1;
      final dim = waits(placed);
      Widget drawn = on ? ChosenBox(this, placed, piece.chosen!) : child;
      if (dim) drawn = Opacity(opacity: FramePlan.dimmedOpacity, child: drawn);
      return _button(label, placed.block.id, drawn, selected: on, enabled: !dim);
    });
  }

  /// A question is named by its words, with its step and what it asks for.
  Widget _question(Piece piece, int at, Widget leaf) {
    final one = piece.asks[at];
    final parts = joined([
      piece.asks.length > 1 ? fill(words[0], [at + 1, piece.asks.length]) : null,
      text(one.textId),
      one.required ? words[1] : null,
      one.kind == 1 && one.most < one.options.length ? fill(words[2], [one.most]) : null,
    ]);
    return Semantics(container: true, header: true, label: parts, excludeSemantics: true, child: leaf);
  }

  void _rate(int i, int value) => Guard.call(GuardSite.touch, session, () => rate(i, value));

  /// A rating's row: one value from 1 to 5 for a screen reader, called by its question.
  Widget _rating(Piece piece, Widget leaf) {
    final ask = piece.ask!;
    final i = piece.at;
    // Before a choice the value is "0 of 5": a value and the one an increase gives are always said together
    String? value(int n) => n < 0 || n > 5 ? null : (ask.faces && n > 0 ? words[n + 3] : fill(words[9], [n, 5]));
    return _watch(leaf, (child) {
      final n = live.chosen[i];
      return Semantics(
        container: true,
        slider: true,
        label: text(ask.textId),
        value: value(n),
        increasedValue: value(n + 1),
        decreasedValue: n > 1 ? value(n - 1) : null,
        onIncrease: n < 5 ? () => _rate(i, n + 1) : null,
        onDecrease: n > 1 ? () => _rate(i, n - 1) : null,
        child: child,
      );
    });
  }
}

/// A message with a block on screen: the frame of the state it is in, and while it changes state the two states
/// drawn by [Show].
class BoardView extends StatefulWidget {
  const BoardView(this.shown, this.own, {super.key});

  final MessageSurface shown;
  final StateFrame own;

  @override
  State<BoardView> createState() => BoardViewState();
}

class BoardViewState extends State<BoardView> with GuardedState<BoardView>, SingleTickerProviderStateMixin {
  late final Board board = Board(this, widget.own);
  AnimationController? _motion;

  /// The controller counts "Copied" down, not a change (a code is there only once its change is done).
  bool _copying = false;

  /// The state that is leaving, the kind of change, with confetti, and the haptic still to come.
  String? _from;
  int _kind = Times.step;
  bool _confetti = false;
  bool _haptic = false;
  bool _done = true;

  /// The message's session, read without the board (which is made inside the guard, at the first build).
  MessageSession get _session => widget.shown.prepared.session;

  bool get reduced => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  TextDirection get direction => widget.shown.prepared.request.rtl ? TextDirection.rtl : TextDirection.ltr;

  @override
  void didUpdateWidget(BoardView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.shown.prepared, widget.shown.prepared)) safely(() => board.take(widget.shown.prepared), _session);
  }

  @override
  void dispose() {
    safely(() {
      _motion?.dispose();
      board.dispose();
    }, _session);
    super.dispose();
  }

  /// Shows the block in state [name], changing to it with [kind] (and [confetti], and a [haptic] when the reward
  /// appears).
  void change(String name, int kind, bool confetti, bool haptic) {
    final from = board.state;
    board
      ..busy = true
      ..live.state = name;
    _from = from;
    _kind = kind;
    _confetti = confetti;
    _haptic = haptic;
    _done = false;
    _run(confetti ? Times.confetti : Times.lengths[kind], false);
    update(() {});
    board.poke();
  }

  void _run(int ms, bool copying) {
    _copying = copying;
    (_motion ??= AnimationController(vsync: this, animationBehavior: AnimationBehavior.preserve)..addListener(_tick))
      ..duration = Duration(milliseconds: ms)
      ..forward(from: 0);
  }

  /// Milliseconds since the change began.
  double get elapsed {
    final motion = _motion;
    return motion == null ? 0 : motion.value * motion.duration!.inMilliseconds;
  }

  void _tick() => safely(() {
        final motion = _motion!;
        if (_copying) {
          if (!motion.isCompleted) return;
          _copying = false;
          board
            ..copiedShown = false
            ..poke();
          return;
        }
        final ms = elapsed;
        if (_haptic && ms >= Show.appears(_kind)) {
          _haptic = false;
          unawaited(Guard.quiet(HapticFeedback.mediumImpact));
        }
        if (!_done && (ms >= Times.lengths[_kind] || motion.isCompleted)) {
          _done = true;
          board.busy = false;
          if (_kind == Times.step) {
            board.poke();
          } else {
            board.revealed();
          }
        }
        if (motion.isCompleted && _from != null) update(() => _from = null);
      }, _session);

  /// "Copied" shows for two seconds, from the last tap. A change still drawn (the confetti) ends first: the
  /// controller counts the two seconds now.
  void copied() {
    if (_from != null) update(() => _from = null);
    _haptic = false;
    _run(Times.copied, true);
  }

  MessageSurface _surface(String name) {
    final shown = widget.shown;
    return MessageSurface(
        prepared: board.frames[name] ?? board.frames.values.first,
        frame: 0,
        onTap: board.tap,
        height: shown.height,
        onFocus: shown.onFocus,
        onHold: shown.onHold);
  }

  @override
  Widget build(BuildContext context) => guarded(_session, () {
        final now = _surface(board.state);
        final from = _from;
        final motion = _motion;
        final before = board.frames[from];
        if (from == null || motion == null || before == null) return now;
        final plan = before.frames.first.plan;
        // The block's box, where the change is drawn
        PlacedBlock? holder;
        for (final placed in plan.blocks) {
          final piece = placed.block.extra;
          if (piece is Piece && piece.of == null && piece.type != Piece.code) holder = placed;
        }
        if (holder == null) return now;
        return Show(this, motion, _kind, _confetti, now, _surface(from), holder, plan);
      });
}
