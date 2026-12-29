import '../layout/model.dart';
import '../layout/parser.dart';
import '../safety/reasons.dart';
import 'pieces.dart';

/// What is known of one tree while it is read.
final class _Seen {
  bool block = false;
  bool code = false;

  /// The state being read: 0 none, 1 a cover, 2 a reward, 3 a thank-you.
  int within = 0;
  int pictures = 0;
  final Set<String> asks = {};
}

Never _bad() => throw const Refused(SkipReason.invalidLayout);

/// Each key of [o] is one of [allowed].
@pragma('vm:never-inline')
void _only(Map<String, Object?> o, List<String> allowed) {
  for (final key in o.keys) {
    if (!allowed.contains(key)) throw const Refused(SkipReason.unknownField);
  }
}

/// Adds [item] to [list] (one copy of the code that grows a list).
@pragma('vm:never-inline')
void _add<T>(List<T> list, T item) => list.add(item);

@pragma('vm:never-inline')
Map<String, Object?> _map(Object? v) => v is Map<String, Object?> ? v : _bad();

/// Where [v] is among [words]; refused when it is none of them.
@pragma('vm:never-inline')
int _pick(Object? v, List<String> words) {
  final at = v is String ? words.indexOf(v) : -1;
  return at < 0 ? _bad() : at;
}

/// The text id under [key] of [o].
@pragma('vm:never-inline')
String _text(Map<String, Object?> o, String key) => LayoutWalk.textId(o[key]);

/// The block id under [key] of [o].
@pragma('vm:never-inline')
String _key(Map<String, Object?> o, String key) => LayoutWalk.blockId(o[key]) ?? _bad();

@pragma('vm:never-inline')
RawStyle _style(Object? v, bool exact, bool layered, int reads, double size) =>
    LayoutWalk.style(v, exact, layered, reads, size);

@pragma('vm:never-inline')
bool _none(Map<String, Object?> o, String key) => o[key] == null;

/// A whole number from 1 to [most]; [fallback] when absent (a null that is written is a wrong value).
@pragma('vm:never-inline')
int _whole(Map<String, Object?> o, String key, int fallback, int most) {
  if (!o.containsKey(key)) return fallback;
  final value = o[key];
  if (value is! num || value != value.roundToDouble() || value < 1 || value > most) _bad();
  return value.toInt();
}

/// True or false; [fallback] when absent (a null that is written is a wrong value).
@pragma('vm:never-inline')
bool _flag(Map<String, Object?> o, String key, bool fallback) {
  if (!o.containsKey(key)) return fallback;
  final value = o[key];
  return value is bool ? value : _bad();
}

/// A block that only holds what a part says or shows, for everything that reads a message's texts and pictures.
@pragma('vm:never-inline')
void _hold(
        List<Block> holds, BlockKind kind, RawStyle style, String? text, String? label, String? asset, String? alt) =>
    _add(holds, Block('', kind, style)
      ..textId = text
      ..labelId = label
      ..assetId = asset
      ..altId = alt);

/// Reads the add-on's blocks as strictly as Engage reads its own, with the rules of the API that saved them.
abstract final class Reader {
  static const List<String> _types = [Piece.question, Piece.reveal, Piece.code];
  static const List<List<String>> _keys = [
    ['id', 'type', 'style', 'tap', 'questions', 'submit', 'next', 'skip', 'thanks', 'styles'],
    ['id', 'type', 'style', 'tap', 'animation', 'confetti', 'haptic', 'label', 'closed', 'revealed'],
    ['id', 'type', 'style', 'tap', 'text', 'copy', 'copied'],
  ];

  // The style keys each block reads (Match my app, then Custom design), as bits of the parser's style words
  static const List<int> _reads = [0x4015, 0xf4f11, 0x1, 0x80801, 0x6011, 0xfeff3];

  // The style keys each part reads: background corner corner_radius border shadow opacity (0x64610), text_align
  // color font_size font_weight line_height letter_spacing (0xa0e2)
  static const List<String> _parts = ['field', 'option', 'progress', 'rating', 'selected', 'skip', 'submit', 'text'];
  static const List<int> _partReads = [0x7e6f2, 0x7e7f2, 0x2000, 0x2000, 0x26000, 0x7e6f2, 0x7e6f2, 0xa0e2];
  static const List<String> kinds = ['single_choice', 'multiple_choice', 'rating', 'short_text'];
  static const List<List<String>> _askKeys = [
    ['id', 'kind', 'text', 'required', 'options'],
    ['id', 'kind', 'text', 'required', 'options', 'max_choices'],
    ['id', 'kind', 'text', 'required', 'scale'],
    ['id', 'kind', 'text', 'required', 'placeholder', 'max_length'],
  ];
  static const List<String> animations = ['flip', 'open', 'shine', 'burst'];
  static const int maxPictures = 8;
  static const int maxAnswer = 280;

  /// Words a part draws: a message without them isn't shown.
  static void words(List<Block> holds, String? id) =>
      _hold(holds, BlockKind.text, RawStyle.empty, id, null, null, null);

  static Block? read(Map<String, Object?> node, LayoutWalk w, int depth, DesignMode mode, bool layered) {
    final type = node['type'];
    final at = type is String ? _types.indexOf(type) : -1;
    if (at < 0) return null;
    final seen = (w.blocks ??= _Seen()) as _Seen;
    // Never in an Image banner. (Inside a block that takes a tap it is laid out all the same: that block loses its tap)
    if (mode == DesignMode.imageBanner) _bad();
    final id = w.id(node['id']);
    final match = mode == DesignMode.matchApp;
    final piece = Piece(type as String);
    if (at == 2) {
      // Only in a reward, once
      if (seen.within != 2 || seen.code) _bad();
      seen.code = true;
    } else {
      // One in a message, and never inside a state of another
      if (seen.within != 0 || seen.block) _bad();
      seen.block = true;
    }
    // (A `tap` on one of these is never read, and never refuses the message)
    _only(node, _keys[at]);
    final block = Block(id, BlockKind.container,
        _style(node['style'], !match, layered, _reads[2 * at + (match ? 0 : 1)], at == 2 ? 17 : 15))
      ..extra = piece;
    final holds = <Block>[];
    block.children = holds;
    if (at == 2) {
      block.textId = _text(node, 'text');
      words(holds, piece.copyId = _text(node, 'copy'));
      words(holds, piece.copiedId = _text(node, 'copied'));
      return block..direction = Direction.horizontal;
    }
    if (at == 1) {
      piece.animation = _pick(node['animation'], animations);
      piece.confetti = _flag(node, 'confetti', false);
      piece.haptic = _flag(node, 'haptic', false);
      // What a screen reader calls the cover
      block.labelId = _text(node, 'label');
      final buttons = w.buttons;
      final cover = _state(node, Piece.closed, 1, depth, mode, w, seen);
      // The whole cover is the one thing to tap: it holds no button
      if (w.buttons != buttons) _bad();
      _add(holds, piece.closedBlock = cover);
      _add(holds, piece.revealedBlock = _state(node, Piece.revealed, 2, depth, mode, w, seen));
      return block;
    }
    // What the block's own parts say and show, for everything that reads a message's texts and pictures
    final list = node['questions'];
    if (list is! List<Object?> || list.isEmpty || list.length > 3) _bad();
    final asks = <Ask>[];
    var optional = false;
    for (var i = 0; i < list.length; i++) {
      final q = _map(list[i]);
      final kind = _pick(q['kind'], kinds);
      _only(q, _askKeys[kind]);
      final ask = Ask(_key(q, 'id'), kind, _text(q, 'text'), _flag(q, 'required', true));
      if (!seen.asks.add(ask.id)) _bad();
      words(holds, ask.textId);
      optional = optional || !ask.required;
      if (kind < 2) {
        final options = q['options'];
        if (options is! List<Object?> || options.length < 2 || options.length > 8) _bad();
        for (var n = 0; n < options.length; n++) {
          _option(_map(options[n]), seen, holds, ask.options);
        }
        if (kind == 1) ask.most = _whole(q, 'max_choices', options.length, options.length);
      } else if (kind == 2) {
        ask.faces = _pick(q.containsKey('scale') ? q['scale'] : 'stars', const ['stars', 'faces']) == 1;
      } else {
        ask.most = _whole(q, 'max_length', maxAnswer, maxAnswer);
        if (!_none(q, 'placeholder')) {
          // A placeholder without words is an empty one (like a caption)
          _hold(holds, BlockKind.text, RawStyle.empty, null, ask.hintId = _text(q, 'placeholder'), null, null);
        }
      }
      _add(asks, ask);
    }
    piece.asks = asks;
    words(holds, piece.submitId = _text(node, 'submit'));
    if (asks.length > 1 || !_none(node, 'next')) words(holds, piece.nextId = _text(node, 'next'));
    if (optional || !_none(node, 'skip')) words(holds, piece.skipId = _text(node, 'skip'));
    _add(holds, piece.thanksBlock = _state(node, Piece.thanks, 3, depth, mode, w, seen));
    if (!_none(node, 'styles')) {
      // Match my app styles a question by itself
      if (match) _bad();
      piece.styles = _styles(_map(node['styles']), holds);
    }
    if (!match) piece.styles ??= {};
    return block;
  }

  /// A Custom design's styles of the parts of a Question.
  @pragma('vm:never-inline')
  static Map<String, RawStyle> _styles(Map<String, Object?> styles, List<Block> holds) {
    final read = <String, RawStyle>{};
    // In the order of their names (the first thing wrong is the one reported)
    for (final part in styles.keys.toList()..sort()) {
      final at = _parts.indexOf(part);
      if (at < 0) throw const Refused(SkipReason.unknownField);
      final style = _style(styles[part], true, false, _partReads[at], at == 7 ? 18 : 15);
      read[part] = style;
      // A part's picture fill is one of the message's pictures
      if (style.backgroundImage != null) _hold(holds, BlockKind.container, style, null, null, null, null);
    }
    return read;
  }

  /// A state's design: a container on its block's own nesting level.
  static Block _state(
      Map<String, Object?> node, String name, int within, int depth, DesignMode mode, LayoutWalk w, _Seen seen) {
    final root = node[name];
    if (root is! Map<String, Object?> || root['type'] != 'container') _bad();
    seen.within = within;
    final block = w.readBlock(root, depth, mode, false);
    seen.within = 0;
    return block;
  }

  static void _option(Map<String, Object?> o, _Seen seen, List<Block> holds, List<Choice> options) {
    _only(o, const ['id', 'text', 'icon', 'asset_id', 'alt']);
    String? icon;
    String? asset;
    String? alt;
    final picture = !_none(o, 'asset_id');
    if (!_none(o, 'icon')) {
      final name = o['icon'];
      if (name is! String || !LayoutParser.icons.contains(name) || picture) _bad();
      icon = name;
    }
    if (picture) {
      asset = LayoutWalk.assetId(o['asset_id']);
      alt = _text(o, 'alt');
      // Small pictures, not counted among the message's three: at most eight of them
      if (++seen.pictures > maxPictures) _bad();
      _hold(holds, BlockKind.image, RawStyle.empty, null, null, asset, alt);
    } else if (!_none(o, 'alt')) {
      _bad();
    }
    final choice = Choice(_key(o, 'id'), _text(o, 'text'), icon, asset, alt);
    words(holds, choice.textId);
    for (var i = 0; i < options.length; i++) {
      if (options[i].id == choice.id) _bad();
    }
    _add(options, choice);
  }

  static String? _same(Block? block) {
    final piece = block?.extra;
    return piece is Piece ? piece.type + [for (final ask in piece.asks) ask.same].join(',') : null;
  }

  /// The rules of the whole message ([story]: every part of a story at once): the message as it is used.
  static ParsedMessage check(ParsedMessage message, bool story) {
    Block? found;
    final version = message.version;
    final frames = <ParsedFrame>[];
    final all = message.frames;
    for (var i = 0; i < all.length; i++) {
      final frame = all[i];
      final light = findBlock(frame.root);
      // A dark design repeats the block: the same type, and the same questions and options
      if (frame.darkRoot != null && _same(light) != _same(findBlock(frame.darkRoot))) _bad();
      if (light == null) {
        _add(frames, frame);
        continue;
      }
      if (found != null) _bad();
      found = light;
      final reveal = (light.extra as Piece).type == Piece.reveal;
      // The blocks came with schema version 3; where each may be
      final format = message.format;
      if (version < Limits.newestSchemaVersion ||
          format == MessageFormat.inlineCarousel ||
          reveal && (story || format == MessageFormat.inlineBanner)) {
        _bad();
      }
      // Its block has taps of its own, and nothing else is a tap on the whole message
      _add(frames, ParsedFrame(frame.slideId, frame.mode, frame.root, frame.darkRoot, null, frame.banner,
          frame.startsAtMs, frame.endsAtMs, frame.hideWhenGoal, frame.background));
    }
    // Version 3 is written exactly for a layout with one of the blocks (in a story: in one of its parts)
    if (found == null) {
      if (version == Limits.newestSchemaVersion) _bad();
      return message;
    }
    return ParsedMessage(message.format, frames, message.dismiss, message.shrinkText, message.carousel,
        version: version);
  }
}
