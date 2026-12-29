import 'dart:math' as math;

import '../layout/blocks.dart';
import '../layout/engine.dart';
import '../layout/model.dart';
import '../layout/plan.dart';
import '../layout/styles.dart';
import '../safety/reasons.dart';
import 'pieces.dart';

/// A planned frame of a message with a block: the block's states, the one it is in, and the answers so far.
final class StateFrame {
  StateFrame(this.names, this.plans, this.state, this.live);

  final List<String> names;
  final List<MessagePlan> plans;
  final String state;
  final Live live;

  /// The frame of the state [name] (the message's first frame in it).
  FramePlan? frame(String name) {
    final at = names.indexOf(name);
    return at < 0 ? null : plans[at].frames.first;
  }
}

/// What the add-on keeps beside Engage's own objects (never stored, gone with them).
final Expando<Live> lives = Expando<Live>();
final Expando<StateFrame> stateFrames = Expando<StateFrame>();

/// The answers of [message]'s block while it is on screen.
Live liveOf(ParsedMessage message) => lives[message] ??= Live();

/// The block of a planned message, and the plans of each of its states.
MessagePlan? planStates(RenderInput input, MessagePlan Function(String? state, int at) one) {
  Block? block;
  final frames = input.message.frames;
  for (var i = 0; i < frames.length; i++) {
    block ??= findBlock(frames[i].root);
  }
  if (block == null) return null;
  final names = (block.extra! as Piece).states();
  final live = liveOf(input.message);
  // Every state in order, so the first one that can't be shown says why; each must fit
  final plans = <MessagePlan>[];
  for (var i = 0; i < names.length; i++) {
    _add(plans, one(names[i], i));
  }
  for (var i = 0; i < plans.length; i++) {
    final frames = plans[i].frames;
    for (var n = 0; n < frames.length; n++) {
      stateFrames[frames[n]] = StateFrame(names, plans, names[i], live);
    }
  }
  final at = names.indexOf(live.state ?? '');
  return plans[at < 0 ? 0 : at];
}

/// The frames of the other states of [plan]'s block.
List<FramePlan> otherStates(MessagePlan plan) {
  final own = plan.frames.isEmpty ? null : stateFrames[plan.frames.first];
  if (own == null) return const [];
  final frames = <FramePlan>[];
  for (var i = 0; i < own.plans.length; i++) {
    final other = own.plans[i];
    if (!identical(other, plan)) frames.addAll(other.frames);
  }
  return frames;
}

/// Adds [item] to [list] (one copy of the code that grows a list).
@pragma('vm:never-inline')
void _add<T>(List<T> list, T item) => list.add(item);

/// A style of a part's own (one copy of the code that makes one).
@pragma('vm:never-inline')
ResolvedStyle _fresh() => ResolvedStyle();

@pragma('vm:never-inline')
PlacedBlock _placed(Block block, ResolvedStyle style, double w, double h) => PlacedBlock(block, style, w, h);

@pragma('vm:never-inline')
RawStyle _raw() => RawStyle();

@pragma('vm:never-inline')
double _max(double a, double b) => math.max(a, b);

@pragma('vm:never-inline')
double _min(double a, double b) => math.min(a, b);

/// Two boxes share more than 0.01 on both axes.
bool _overlap(PlacedBlock a, PlacedBlock b) =>
    _min(a.x + a.w, b.x + b.w) - _max(a.x, b.x) > 0.01 && _min(a.y + a.h, b.y + b.h) - _max(a.y, b.y) > 0.01;

bool _overAny(PlacedBlock box, List<PlacedBlock> parts) {
  for (var i = 0; i < parts.length; i++) {
    if (_overlap(box, parts[i])) return true;
  }
  return false;
}

/// One of [areas] is [id]'s.
@pragma('vm:never-inline')
bool _named(List<HitArea> areas, String id) {
  for (var i = 0; i < areas.length; i++) {
    if (areas[i].id == id) return true;
  }
  return false;
}

HitArea _area(PlacedBlock b) => HitArea(b.block.id, b.x, b.y, b.w, b.h);

/// What takes a tap on a frame with a block: see `MessageBlocks.taps`.
BlockTaps? blockTaps(List<PlacedBlock> blocks, List<HitArea> candidates) {
  var found = false;
  var closed = false;
  String? asking;
  // Everything inside a closed cover: no tap of its own
  var cover = -1;
  final parts = <PlacedBlock>[];
  final own = <PlacedBlock>[];
  for (var i = 0; i < blocks.length; i++) {
    final box = blocks[i];
    final depth = box.depth;
    if (depth <= cover) cover = -1;
    final piece = box.block.extra;
    if (piece is Piece && piece.tap) {
      _add(parts, box);
      continue;
    }
    final next = i + 1 < blocks.length ? blocks[i + 1].block : null;
    final type = piece is Piece && piece.of == null ? piece.type : null;
    if (type == Piece.question) {
      found = true;
      if (!identical(next, (piece! as Piece).thanksBlock)) asking = '${box.block.id}\$submit';
      continue;
    }
    if (type == Piece.reveal) {
      found = true;
      if (!identical(next, (piece! as Piece).closedBlock)) continue;
      closed = true;
      cover = depth;
    } else if (type != Piece.code && (cover >= 0 || !_named(candidates, box.block.id))) {
      continue;
    }
    _add(own, box);
  }
  if (!found) return null;
  // A Question's parts are never dropped and never counted, and a box over one of them loses its tap
  final counted = <HitArea>[];
  final eligible = <HitArea>[];
  final buttons = <String>[];
  for (var i = 0; i < blocks.length; i++) {
    final block = blocks[i].block;
    if (block.kind == BlockKind.button && (closed || block.id == asking)) _add(buttons, block.id);
  }
  for (var i = 0; i < own.length; i++) {
    final box = own[i];
    final area = _area(box);
    _add(counted, area);
    if (!_overAny(box, parts)) _add(eligible, area);
  }
  return (
    counted,
    eligible,
    (List<HitArea> kept) {
      final taking = <HitArea>[];
      for (var i = 0; i < blocks.length; i++) {
        final box = blocks[i];
        if (_named(kept, box.block.id) || parts.contains(box)) _add(taking, _area(box));
      }
      return taking;
    },
    buttons,
  );
}

/// The colours a part falls back to.
const int _ink = 0xFF1A1A1A;
const int _faint = 0xFFE0E0E0;
const int _badgeFill = 0xFFF0F0F0;
const int _gold = 0xFFF5B700;

/// The boxes of a Question, a Reveal and a code, by the rules every renderer shares.
abstract final class Lay {
  static double _own(ResolvedStyle style, double maxW, double fixedW) {
    if (!fixedW.isNaN) return fixedW;
    final width = style.width;
    return width.isNaN ? maxW : _min(width, maxW);
  }

  static PlacedBlock? lay(Block block, LayoutPass pass, ResolvedStyle style, double maxW, double fixedW, double fixedH) {
    final piece = block.extra;
    if (piece is! Piece) return null;
    if (piece.of != null) {
      // The field and the step bar are boxes of a fixed size, or across their space
      final kind = block.kind;
      if (kind != BlockKind.text && kind != BlockKind.progress) return null;
      final height = style.height;
      final box = _placed(block, style, _own(style, maxW, fixedW), !fixedH.isNaN ? fixedH : (height.isNaN ? 0 : height));
      if (kind == BlockKind.progress) {
        box
          ..done = piece.at + 1
          ..total = piece.n;
      }
      return box;
    }
    final width = _own(style, maxW, fixedW);
    final least = fixedH.isNaN ? 0.0 : fixedH;
    return switch (piece.type) {
      Piece.question => _question(pass, piece, block, style, width, least),
      Piece.reveal => _reveal(pass, piece, block, style, width, least),
      Piece.code => _code(pass, piece, block, style, maxW, fixedW, fixedH),
      _ => null,
    };
  }

  /// A state root in its block's box: it takes the box's height, and what it holds moves to the middle.
  static void _centre(PlacedBlock item, double height) {
    final slack = height - item.h;
    if (!(slack > 0)) return;
    final children = item.children ?? const <PlacedBlock>[];
    for (var i = 0; i < children.length; i++) {
      children[i].y += slack / 2;
    }
    item.h = height;
  }

  static PlacedBlock _root(LayoutPass pass, Block? block, double width, bool root) =>
      pass.layBlock(block ?? (throw const Refused(SkipReason.invalidLayout)), width, Direction.vertical, width, double.nan, root);

  /// As tall as the taller of its two states, in both.
  static PlacedBlock _reveal(LayoutPass pass, Piece piece, Block block, ResolvedStyle style, double width, double least) {
    final cover = _root(pass, piece.closedBlock, width, true);
    final reward = _root(pass, piece.revealedBlock, width, true);
    final out = _placed(block, style, width, _max(_max(cover.h, reward.h), least));
    final shown = pass.state == Piece.revealed ? reward : cover;
    _centre(shown, out.h);
    out.children = [shown];
    return out;
  }

  /// As tall as its tallest state; the buttons at the bottom of that, the thank-you in the middle.
  static PlacedBlock _question(LayoutPass pass, Piece piece, Block block, ResolvedStyle style, double width, double least) {
    final at = math.max(0, piece.states().indexOf(pass.state ?? ''));
    if (piece.styles != null && block.style.spacing.isNaN) style.spacing = 12;
    var height = least;
    PlacedBlock? shown;
    for (var i = 0; i < piece.asks.length; i++) {
      final step = _step(pass, piece, block, style, width, i);
      height = _max(height, step.h);
      if (i == at) shown = step;
    }
    final inner = _inner(style, width);
    final thanks = _root(pass, piece.thanksBlock, inner, false);
    final pads = style.padTop + style.padBottom;
    height = _max(height, thanks.h + pads);
    final out = _placed(block, style, width, height);
    if (shown != null) {
      final parts = shown.children!;
      final kept = parts.length - (piece.asks[at].required ? 1 : 2);
      final drop = height - shown.h;
      for (var n = math.max(kept, 0); n < parts.length; n++) {
        parts[n].y += drop;
      }
      out.children = parts;
    } else {
      _centre(thanks, height - pads);
      thanks
        ..x = style.padLeft
        ..y = style.padTop;
      out.children = [thanks];
    }
    return out;
  }

  /// The width inside [style]'s padding.
  static double _inner(ResolvedStyle style, double width) => _max(width - style.padLeft - style.padRight, 0.0);

  static ResolvedStyle _probe(LayoutPass pass, BlockKind kind, RawStyle? raw, int variant) =>
      pass.style(Block('', kind, raw ?? RawStyle.empty)..variant = variant);

  static bool _setColor(int value) => value != ColorValue.none;

  /// The box an option, a field and a code share where the design sets none: padding 12 and [side], 12 between its
  /// parts, corners of 12.
  static void _box(ResolvedStyle s, RawStyle? raw, double side) {
    if (raw == null || raw.numbers[RawStyle.padding].isNaN) _pad(s, 12, side);
    if (raw == null || raw.spacing.isNaN) s.spacing = 12;
    if (raw == null || raw.cornerRadius.isNaN && raw.corner < 0) {
      s
        ..cornerRadius = 12
        ..pill = false;
    }
  }

  static void _pad(ResolvedStyle s, double v, double h) {
    s
      ..padTop = v
      ..padBottom = v
      ..padLeft = h
      ..padRight = h;
  }

  // The parts of a Question, by the names of their styles
  static const int _text = 0;
  static const int _option = 1;
  static const int _field = 2;
  static const int _submit = 3;
  static const int _skip = 4;
  static const int _rating = 5;
  static const int _progress = 6;
  static const List<String> _names = ['text', 'option', 'field', 'submit', 'skip', 'rating', 'progress'];

  /// The font size, weight and line height the design leaves unset.
  @pragma('vm:never-inline')
  static void _under(ResolvedStyle s, RawStyle? raw, double size, int weight, double line) {
    if (raw == null || raw.fontSize.isNaN) s.fontSize = size;
    if (raw == null || raw.fontWeight == 0) s.fontWeight = weight;
    if (raw == null || raw.lineHeight.isNaN) s.lineHeight = line;
  }

  /// The style of one part of a Question (a new one each time).
  @pragma('vm:never-inline')
  static ResolvedStyle _look(LayoutPass pass, Piece piece, Block block, int part) {
    final button = part == _submit ? 0 : (part == _skip ? 2 : -1);
    final styles = piece.styles;
    if (styles != null) {
      // Custom design: the part's style over its defaults, on the block it is closest to
      final raw = styles[_names[part]];
      final s = _probe(pass, button >= 0 ? BlockKind.button : (part == _progress ? BlockKind.progress : BlockKind.text), raw,
          math.max(button, 0));
      if (part == _text) {
        _under(s, raw, 18, 600, 1.3);
      } else if (part <= _field) {
        final option = part == _option;
        if (option && (raw == null || raw.fontWeight == 0)) s.fontWeight = 500;
        _box(s, raw, option ? 16 : 12);
        if (raw == null || raw.numbers[RawStyle.border].isNaN) {
          s
            ..borderWidth = 1
            ..borderColor = _faint;
        }
        if (option) s.minHeight = 44;
      } else if (part == _rating) {
        if (raw == null || !_setColor(raw.color)) s.color = _gold;
      }
      return s;
    }
    // Match my app: by the block's size and the theme
    final size = block.style.size < 0 ? 1 : block.style.size;
    if (button >= 0) return _probe(pass, BlockKind.button, _raw()..choices[2] = size, button);
    if (part == _progress) return _probe(pass, BlockKind.progress, null, 0);
    final s = _fresh();
    if (part == _rating) {
      s.color = _probe(pass, BlockKind.icon, null, 0).color;
      return s;
    }
    if (part == _text) {
      s
        ..fontSize = 15 + 2.0 * size
        ..fontWeight = 600
        ..lineHeight = 1.3;
    } else {
      final button = _probe(pass, BlockKind.button, null, 0);
      s
        ..fontSize = 13 + 2.0 * size
        ..cornerRadius = button.cornerRadius
        ..borderWidth = 1;
      if (part == _option) {
        _pad(s, size == 0 ? 8 : (size == 1 ? 12 : 14), 12 + 4.0 * size);
        s
          ..spacing = 12
          ..minHeight = 36 + 8.0 * size;
      } else {
        _pad(s, 12, 12);
      }
      s.borderColor = _probe(pass, BlockKind.divider, null, 0).background;
    }
    s.color = _probe(pass, BlockKind.text, null, 0).color;
    return s;
  }

  /// A part of [of] with the id `base$name`: a [type] of the layout rules, or none.
  @pragma('vm:never-inline')
  static Block _part(String base, String name, BlockKind kind, ResolvedStyle look, String? type, Block of, String? text) {
    // (A width of its own keeps a part from sharing a row's space)
    final block = Block('$base\$$name', kind, look.width.isNaN ? RawStyle.empty : (_raw()..numbers[6] = look.width))
      ..look = look
      ..textId = text;
    if (type != null) block.extra = Piece(type)..of = of;
    return block;
  }

  /// A box [side] by [side] that keeps its size (a mark, a rating cell, an option's picture).
  @pragma('vm:never-inline')
  static ResolvedStyle _square(double side, int? color) {
    final s = _fresh()
      ..width = side
      ..height = side
      ..textAlign = Align.start;
    if (color != null) s.color = color;
    return s;
  }

  /// Copies the font size, weight, line height and letter spacing of [from].
  static void _font(ResolvedStyle s, ResolvedStyle from) {
    s
      ..fontSize = from.fontSize
      ..fontWeight = from.fontWeight
      ..lineHeight = from.lineHeight
      ..letterSpacing = from.letterSpacing;
  }

  /// Says which question, and which option or cell of it, a part is.
  @pragma('vm:never-inline')
  static Piece _mark(Block part, Ask ask, int n, int index, bool tap) => (part.extra! as Piece)
    ..ask = ask
    ..n = n
    ..at = index
    ..tap = tap;

  /// A part's lines follow the block's own alignment unless the part says otherwise.
  static Align _align(Map<String, RawStyle>? custom, String part, Align otherwise) =>
      custom?[part]?.textAlign ?? otherwise;

  /// Question [index] as a column: the step bar, the question, its answer, the buttons.
  static PlacedBlock _step(LayoutPass pass, Piece piece, Block block, ResolvedStyle style, double width, int index) {
    final id = block.id;
    final ask = piece.asks[index];
    final across = style.align ?? Align.start;
    final custom = piece.styles;
    final count = piece.asks.length;
    final parts = <Block>[];
    if (count > 1) {
      final bar = _look(pass, piece, block, _progress)
        ..height = PlacedBlock.progressBar
        ..textAlign = across;
      final made = _part(id, 'progress', BlockKind.progress, bar, 'progress', block, null);
      (made.extra! as Piece)
        ..at = index
        ..n = count;
      _add(parts, made);
    }
    final text = _look(pass, piece, block, _text)..textAlign = _align(custom, 'text', across);
    _add(parts, _part(id, 'text', BlockKind.heading, text, null, block, ask.textId));
    final kind = ask.kind;
    if (kind < 2) {
      for (var n = 0; n < ask.options.length; n++) {
        _add(parts, _choice(pass, piece, block, ask, index, n, across));
      }
    } else if (kind == 2) {
      final row = _fresh()
        ..spacing = 4
        ..textAlign = across
        ..justify = Justify.center;
      final colour = _look(pass, piece, block, _rating).color;
      final cells = <Block>[];
      final base = '$id\$r';
      for (var n = 0; n < 5; n++) {
        final cell = _part(base, const ['1', '2', '3', '4', '5'][n], BlockKind.icon, _square(44, colour), ask.faces ? 'face' : 'star', block, null);
        _mark(cell, ask, n, index, true);
        _add(cells, cell);
      }
      final made = _part(id, 'rating', BlockKind.container, row, 'rating', block, null)
        ..children = cells
        ..direction = Direction.horizontal;
      _mark(made, ask, 0, index, false);
      _add(parts, made);
    } else {
      final field = _look(pass, piece, block, _field)..textAlign = _align(custom, 'field', across);
      // Three lines tall
      field.height = 3 * field.fontSize * pass.textScale * field.lineHeight + field.padTop + field.padBottom;
      final made = _part(id, 'field', BlockKind.text, field, 'field', block, null)..labelId = ask.hintId;
      _mark(made, ask, 0, index, true).scale = pass.textScale;
      _add(parts, made);
    }
    final submitStyle = _look(pass, piece, block, _submit)..width = _inner(style, width);
    final submit =
        _part(id, 'submit', BlockKind.button, submitStyle, 'button', block, index == count - 1 ? piece.submitId : piece.nextId);
    _mark(submit, ask, -1, index, true);
    _add(parts, submit);
    if (!ask.required) {
      final skipStyle = _look(pass, piece, block, _skip)..align = Align.center;
      final skip = _part(id, 'skip', BlockKind.button, skipStyle, 'button', block, piece.skipId)..variant = 2;
      _mark(skip, ask, -2, index, true);
      _add(parts, skip);
    }
    return pass.container(Block(id, BlockKind.container, RawStyle.empty)..children = parts, style, width, double.nan);
  }

  /// Option [n] of question [index]: a row of its mark, its icon or picture, and its words.
  static Block _choice(LayoutPass pass, Piece piece, Block block, Ask ask, int index, int n, Align across) {
    final option = ask.options[n];
    final row = _look(pass, piece, block, _option);
    row
      ..height = row.minHeight
      ..textAlign = across;
    final ink = row.color;
    final made = _part('${block.id}\$o', option.id, BlockKind.container, row, 'option', block, null)
      ..direction = Direction.horizontal;
    final oid = made.id;
    final tick = _part(oid, 'mark', BlockKind.icon, _square(20, ink), 'mark', block, null);
    _mark(tick, ask, n, index, false);
    final inside = <Block>[tick];
    if (option.icon != null) {
      _add(inside, _part(oid, 'media', BlockKind.icon, _square(double.nan, ink), null, block, null)..icon = option.icon);
    } else if (option.assetId != null) {
      _add(inside, _part(oid, 'media', BlockKind.image, _square(40, null)..cornerRadius = 8, null, block, null)
        ..altId = option.altId
        ..assetId = option.assetId);
    }
    final words = _fresh();
    _font(words, row);
    words
      ..textAlign = _align(piece.styles, 'option', Align.start)
      ..color = ink;
    _add(inside, _part(oid, 'label', BlockKind.text, words, null, block, option.textId));
    made.children = inside;
    final p = _mark(made, ask, n, index, true);
    // How the row differs when chosen: the `selected` style over its own, or its words' colour around it
    final chosen = _look(pass, piece, block, _option);
    final selected = piece.styles?['selected'];
    if (selected != null) {
      final drawn = _probe(pass, BlockKind.container, selected, 0);
      if (_setColor(selected.color)) chosen.color = drawn.color;
      if (_setColor(selected.background) || selected.gradient != null || selected.backgroundImage != null) {
        chosen
          ..background = drawn.background
          ..gradient = drawn.gradient
          ..backgroundImage = drawn.backgroundImage;
      }
      if (!selected.numbers[RawStyle.border].isNaN) {
        chosen
          ..borderWidth = drawn.borderWidth
          ..borderColor = drawn.borderColor;
      }
    } else {
      chosen
        ..borderWidth = _max(chosen.borderWidth, 2)
        ..borderColor = chosen.color;
    }
    p.chosen = chosen;
    return made;
  }

  /// The code's words and, at the end of the same row, the word that copies them.
  static PlacedBlock _code(
      LayoutPass pass, Piece piece, Block block, ResolvedStyle style, double maxW, double fixedW, double fixedH) {
    final raw = block.style;
    if (pass.mode == DesignMode.matchApp) {
      style
        ..fontSize = 17
        ..fontWeight = 700
        ..lineHeight = 1.25
        ..letterSpacing = 1
        ..spacing = 12;
      _pad(style, 12, 16);
      if (raw.corner < 0) style.cornerRadius = _probe(pass, BlockKind.button, null, 0).cornerRadius;
      style.color = _probe(pass, BlockKind.text, raw, 0).color;
      if (style.background == 0) {
        style
          ..borderWidth = 1
          ..borderColor = _probe(pass, BlockKind.divider, null, 0).background;
      }
    } else {
      // The Custom design's defaults, under what the design sets
      _under(style, raw, 17, 700, 1.25);
      if (raw.letterSpacing.isNaN) style.letterSpacing = 1;
      if (!_setColor(raw.color)) style.color = _ink;
      if (!_setColor(raw.background) && raw.gradient == null && raw.backgroundImage == null) style.background = _badgeFill;
      _box(style, raw, 16);
    }
    // Its `text_align` is its words', not its box's
    final wordsAlign = raw.textAlign;
    style
      ..textAlign = null
      ..height = 44;
    final ink = style.color;
    final words = _fresh();
    _font(words, style);
    words
      ..textAlign = wordsAlign ?? Align.start
      ..color = ink;
    // As wide as the wider of its two words, so "Copied" never moves a box
    final size = 13 * pass.textScale;
    final label = _fresh()
      ..fontSize = 13
      ..fontWeight = 600
      ..lineHeight = 1.25
      ..textAlign = Align.center
      ..width = _max(pass.width(piece.copyId, size, 600), pass.width(piece.copiedId, size, 600))
      ..color = ink;
    final id = block.id;
    final copy = _part(id, 'copy', BlockKind.badge, label, 'copy', block, piece.copyId);
    (copy.extra! as Piece)
      ..scale = pass.textScale
      ..copyId = piece.copyId
      ..copiedId = piece.copiedId;
    final row = Block(id, BlockKind.container, RawStyle.empty)
      ..direction = Direction.horizontal
      ..children = [_part(id, 'text', BlockKind.text, words, null, block, block.textId), copy];
    final laid = pass.container(row, style, _own(style, maxW, fixedW), fixedH);
    return _placed(block, style, laid.w, laid.h)..children = laid.children;
  }
}
