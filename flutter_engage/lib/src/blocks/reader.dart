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

/// Each key of [o] is one of [keys] (space-separated).
void _only(Map<String, Object?> o, String keys) {
  final allowed = keys.split(' ');
  for (final key in o.keys) {
    if (!allowed.contains(key)) throw const Refused(SkipReason.unknownField);
  }
}

Map<String, Object?> _map(Object? v) => v is Map<String, Object?> ? v : _bad();

/// Reads the add-on's blocks as strictly as Engage reads its own, with the rules of the API that saved them.
abstract final class Reader {
  // The style keys each block and part reads, as bits of the parser's style words
  static const int _look = 0x64610; // background corner corner_radius border shadow opacity
  static const int _words = 0xa0e2; // text_align color font_size font_weight line_height letter_spacing
  static const List<String> kinds = ['single_choice', 'multiple_choice', 'rating', 'short_text'];
  static const List<String> _askKeys = [' options', ' options max_choices', ' scale', ' placeholder max_length'];
  static const List<String> animations = ['flip', 'open', 'shine', 'burst'];
  static const int maxPictures = 8;
  static const int maxAnswer = 280;

  static bool _none(Map<String, Object?> o, String key) => o[key] == null;

  /// A whole number from 1 to [most]; [fallback] when absent.
  static int _whole(Map<String, Object?> o, String key, int fallback, int most) {
    final value = o[key];
    if (value == null) return fallback;
    if (value is! num || value != value.roundToDouble() || value < 1 || value > most) _bad();
    return value.toInt();
  }

  static bool _flag(Map<String, Object?> o, String key, bool fallback) {
    final value = o[key];
    if (value == null) return fallback;
    return value is bool ? value : _bad();
  }

  /// Words a part draws: a message without them isn't shown.
  static Block words(String? id) => Block('', BlockKind.text, RawStyle.empty)..textId = id;

  static Block? read(Map<String, Object?> node, LayoutWalk w, int depth, DesignMode mode, bool layered) {
    final type = node['type'];
    final code = type == Piece.code;
    final question = type == Piece.question;
    if (!code && !question && type != Piece.reveal) return null;
    final seen = (w.blocks ??= _Seen()) as _Seen;
    // Never in an Image banner. (Inside a block that takes a tap it is laid out all the same: that block loses its tap)
    if (mode == DesignMode.imageBanner) _bad();
    final id = w.id(node['id']);
    final match = mode == DesignMode.matchApp;
    final exact = !match;
    final piece = Piece(type as String);
    Block made(int reads, double size) =>
        Block(id, BlockKind.container, LayoutWalk.style(node['style'], exact, layered, reads, size))..extra = piece;
    // (A `tap` on one of these is never read, and never refuses the message)
    if (code) {
      // Only in a reward, once
      if (seen.within != 2 || seen.code) _bad();
      seen.code = true;
      _only(node, 'id type style tap text copy copied');
      final block = made(match ? 0x6011 : 0xfeff3, 17);
      block.textId = LayoutWalk.textId(node['text']);
      piece.copyId = LayoutWalk.textId(node['copy']);
      piece.copiedId = LayoutWalk.textId(node['copied']);
      return block
        ..direction = Direction.horizontal
        ..children = [words(piece.copyId), words(piece.copiedId)];
    }
    // One in a message, and never inside a state of another
    if (seen.within != 0 || seen.block) _bad();
    seen.block = true;
    if (!question) {
      _only(node, 'id type style tap animation confetti haptic label closed revealed');
      final block = made(match ? 0x1 : 0x80801, 15);
      piece.animation = animations.indexOf(node['animation'] is String ? node['animation'] as String : '');
      if (piece.animation < 0) _bad();
      piece.confetti = _flag(node, 'confetti', false);
      piece.haptic = _flag(node, 'haptic', false);
      // What a screen reader calls the cover
      block.labelId = LayoutWalk.textId(node['label']);
      final buttons = w.buttons;
      final cover = _state(node, Piece.closed, 1, depth, mode, w, seen);
      // The whole cover is the one thing to tap: it holds no button
      if (w.buttons != buttons) _bad();
      final reward = _state(node, Piece.revealed, 2, depth, mode, w, seen);
      piece.closedBlock = cover;
      piece.revealedBlock = reward;
      return block..children = [cover, reward];
    }
    _only(node, 'id type style tap questions submit next skip thanks styles');
    final block = made(match ? 0x4015 : 0xf4f11, 15);
    // What the block's own parts say and show, for everything that reads a message's texts and pictures
    final holds = <Block>[];
    final list = node['questions'];
    if (list is! List<Object?> || list.isEmpty || list.length > 3) _bad();
    final asks = <Ask>[];
    var optional = false;
    for (final item in list) {
      final q = _map(item);
      final kind = kinds.indexOf(q['kind'] is String ? q['kind'] as String : '');
      if (kind < 0) _bad();
      _only(q, 'id kind text required${_askKeys[kind]}');
      final qid = LayoutWalk.blockId(q['id']) ?? _bad();
      final ask = Ask(qid, kind, LayoutWalk.textId(q['text']), _flag(q, 'required', true));
      if (!seen.asks.add(ask.id)) _bad();
      holds.add(words(ask.textId));
      optional = optional || !ask.required;
      switch (kind) {
        case 0:
        case 1:
          final options = q['options'];
          if (options is! List<Object?> || options.length < 2 || options.length > 8) _bad();
          for (final raw in options) {
            final option = _option(_map(raw), w, seen, holds);
            for (final other in ask.options) {
              if (other.id == option.id) _bad();
            }
            ask.options.add(option);
          }
          if (kind == 1) ask.most = _whole(q, 'max_choices', options.length, options.length);
        case 2:
          final scale = q['scale'] ?? 'stars';
          if (scale == 'faces') {
            ask.faces = true;
          } else if (scale != 'stars') {
            _bad();
          }
        default:
          ask.most = _whole(q, 'max_length', maxAnswer, maxAnswer);
          if (!_none(q, 'placeholder')) {
            ask.hintId = LayoutWalk.textId(q['placeholder']);
            // A placeholder without words is an empty one (like a caption)
            holds.add(Block('', BlockKind.text, RawStyle.empty)..labelId = ask.hintId);
          }
      }
      asks.add(ask);
    }
    piece.asks = asks;
    piece.submitId = LayoutWalk.textId(node['submit']);
    holds.add(words(piece.submitId));
    if (asks.length > 1 || !_none(node, 'next')) {
      piece.nextId = LayoutWalk.textId(node['next']);
      holds.add(words(piece.nextId));
    }
    if (optional || !_none(node, 'skip')) {
      piece.skipId = LayoutWalk.textId(node['skip']);
      holds.add(words(piece.skipId));
    }
    final thanks = _state(node, Piece.thanks, 3, depth, mode, w, seen);
    piece.thanksBlock = thanks;
    holds.add(thanks);
    if (!_none(node, 'styles')) {
      // Match my app styles a question by itself
      if (match) _bad();
      final styles = _map(node['styles']);
      final read = <String, RawStyle>{};
      // In the order of their names (the first thing wrong is the one reported)
      for (final part in styles.keys.toList()..sort()) {
        final reads = switch (part) {
          'text' => _words,
          'option' => _look | _words | 0x10100,
          'selected' => 0x26000,
          'field' || 'submit' || 'skip' => _look | _words | 0x10000,
          'rating' || 'progress' => 0x2000,
          _ => throw const Refused(SkipReason.unknownField),
        };
        final style = LayoutWalk.style(styles[part], true, false, reads, part == 'text' ? 18 : 15);
        read[part] = style;
        // A part's picture fill is one of the message's pictures
        if (style.backgroundImage != null) holds.add(Block('', BlockKind.container, style));
      }
      piece.styles = read;
    }
    if (!match) piece.styles ??= {};
    return block..children = holds;
  }

  /// A state's design: a container on its block's own nesting level.
  static Block _state(Map<String, Object?> node, String name, int within, int depth, DesignMode mode, LayoutWalk w, _Seen seen) {
    final root = node[name];
    if (root is! Map<String, Object?> || root['type'] != 'container') _bad();
    seen.within = within;
    final block = w.readBlock(root, depth, mode, false);
    seen.within = 0;
    return block;
  }

  static Choice _option(Map<String, Object?> o, LayoutWalk w, _Seen seen, List<Block> holds) {
    _only(o, 'id text icon asset_id alt');
    String? icon;
    String? asset;
    String? alt;
    if (!_none(o, 'icon')) {
      final name = o['icon'];
      if (name is! String || !LayoutParser.icons.contains(name) || !_none(o, 'asset_id')) _bad();
      icon = name;
    }
    if (!_none(o, 'asset_id')) {
      asset = LayoutWalk.assetId(o['asset_id']);
      alt = LayoutWalk.textId(o['alt']);
      // Small pictures, not counted among the message's three: at most eight of them
      if (++seen.pictures > maxPictures) _bad();
      holds.add(Block('', BlockKind.image, RawStyle.empty)
        ..assetId = asset
        ..altId = alt);
    } else if (!_none(o, 'alt')) {
      _bad();
    }
    final id = LayoutWalk.blockId(o['id']) ?? _bad();
    final choice = Choice(id, LayoutWalk.textId(o['text']), icon, asset, alt);
    holds.add(words(choice.textId));
    return choice;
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
    for (final frame in message.frames) {
      final light = findBlock(frame.root);
      // A dark design repeats the block: the same type, and the same questions and options
      if (frame.darkRoot != null && _same(light) != _same(findBlock(frame.darkRoot))) _bad();
      if (light == null) {
        frames.add(frame);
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
      frames.add(ParsedFrame(frame.slideId, frame.mode, frame.root, frame.darkRoot, null, frame.banner, frame.startsAtMs,
          frame.endsAtMs, frame.hideWhenGoal, frame.background));
    }
    // Version 3 is written exactly for a layout with one of the blocks (in a story: in one of its parts)
    if (found == null) {
      if (version == Limits.newestSchemaVersion) _bad();
      return message;
    }
    return ParsedMessage(message.format, frames, message.dismiss, message.shrinkText, message.carousel, version: version);
  }
}
