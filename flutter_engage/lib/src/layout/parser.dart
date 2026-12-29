import '../safety/clock.dart';
import '../safety/reasons.dart';
import 'blocks.dart';
import 'model.dart';

/// Reads a layout description (schema version 1 to 3; 3 only with the blocks add-on) into checked, typed blocks, with the same rules and limits
/// as the API that saved it. Anything it doesn't know stops the whole message: a newer schema version, an unknown
/// block type, an unknown field anywhere (so nothing, least of all an action, can hide in a field this package
/// ignores), a value of the wrong type or out of range, or more blocks, nesting, buttons, images or slides than
/// allowed.
///
/// One thing never stops a message: a block's `tap` (and the name of a tap on the whole message). A `tap` this
/// package can't read whole leaves that block drawn as it is, without a tap ([Block.tapIgnored]); nothing of it
/// is kept, so nothing of it can ever be carried out.
///
/// It throws [Refused] with the reason to report; whoever calls it runs it inside the guard. Recursion is bounded
/// by the nesting limit.
abstract final class LayoutParser {
  /// The fixed icon set every platform draws with its own vectors.
  static const List<String> icons = [
    'arrow_right', 'bell', 'calendar', 'check', 'clock', 'close', 'gift', 'heart', 'info', 'lock', 'megaphone', //
    'phone', 'shield', 'shopping_bag', 'star', 'tag', 'ticket', 'trophy', 'user', 'users', 'wallet', 'warning',
  ];

  /// The layout [content] of a message of the format named [format], read and checked.
  static ParsedMessage parse(String format, Object? content) {
    Faults.at(GuardSite.parse);
    _drawn(content);
    final json = _map(content);
    final version = json['schema_version'];
    if (version is! num) _bad();
    if (version != Limits.schemaVersion && version != Limits.tapsSchemaVersion && !_three(version)) {
      throw const Refused(SkipReason.schemaVersionUnsupported);
    }
    final messageFormat = MessageFormat.of(format) ?? _bad();
    final carousel = messageFormat == MessageFormat.inlineCarousel;
    _only(json, _top, carousel ? _top.length : _top.length - 2, SkipReason.unknownField);

    final walk = LayoutWalk();
    final frames = <ParsedFrame>[];
    CarouselSettings? settings;
    if (carousel) {
      final slides = json['slides'];
      if (slides is! List<Object?>) _bad();
      if (slides.length < Limits.minSlides || slides.length > Limits.maxSlides) _tooMuch();
      for (final slide in slides) {
        final frame = walk.slide(slide);
        for (final other in frames) {
          if (other.slideId == frame.slideId) _bad();
        }
        frames.add(frame);
      }
      // A carousel's own root, dark design and tap action (the fields of a single message) are never read
      // The carousel's settings never stop a carousel (so a setting saved for newer phones still shows here): a key
      // it doesn't know is left alone, a slide size it doesn't know is "peek", and any other value that isn't one
      // it knows, or a number that isn't whole or in its range, is its default
      final c = json['carousel'];
      final o = c is Map<String, Object?> ? c : const <String, Object?>{};
      final auto = _known(o, 'movement', const ['auto', 'swipe']) == 0;
      final interval = _whole(o['interval_seconds'], 3, 8, 5).toInt();
      final loop = o['loop'];
      final size = _word(const ['full', 'peek', 'centered_peek'], _or(o, 'slide_size', 'full'));
      settings = CarouselSettings(
        size != 0,
        auto,
        interval == 7 ? 5 : interval,
        // A carousel that only moves by hand doesn't loop unless the layout says so
        loop is bool ? loop : auto,
        _known(o, 'indicator', CarouselSettings.indicators),
        _known(o, 'order', const ['fixed', 'priority']) == 1,
        size == 2,
        _whole(o['slide_gap'], 0, 32, 8),
        _whole(o['side_inset'], 16, 64, size == 2 ? 24 : 32),
        _whole(o['slide_corner_radius'], 0, 24, 0),
      );
    } else {
      final mode = _mode(json);
      final root = walk.tree(json['root'], mode, Limits.maxImages);
      final dark = walk.dark(json, mode, Limits.maxImages);
      Map<String, Object?>? tap;
      if (json['tap_action'] != null) {
        if (messageFormat != MessageFormat.inlineBanner && messageFormat != MessageFormat.inlineCard) _bad();
        tap = walk.action(json['tap_action']);
      }
      // What a screen reader calls the tap on the whole message: only with one, and never a reason to refuse
      final label = json['tap_label'];
      frames.add(ParsedFrame(null, mode, root, dark, tap, false, 0, 0, null, 0,
          tapLabelId: tap != null && label is String && RegExp(LayoutWalk._textId).hasMatch(label) ? label : null));
    }
    final shrink = _pick(json, 'text_overflow', const ['wrap', 'shrink'], 0) == 1;
    // How a pop-up is closed
    final rules = _mapOrNone(json['dismiss']);
    _only(rules, _dismissKeys, 3, SkipReason.unknownField);
    final dismiss = Dismiss(
      _flag(rules, _dismissKeys[0], true),
      _flag(rules, _dismissKeys[1], messageFormat != MessageFormat.fullScreen),
      _flag(rules, _dismissKeys[2], messageFormat == MessageFormat.bottomSheet),
    );
    // A full-screen message always has a visible close button
    if (messageFormat == MessageFormat.fullScreen && !dismiss.closeButton) _bad();
    // Every action in the document is one that was read above: none sits in a part nothing looks at
    if (_actionsIn(json, 0) != walk.actions) _bad();
    final out = ParsedMessage(messageFormat, frames, dismiss, shrink, settings, version: version.toInt());
    return MessageBlocks.installed?.check(out, false) ?? out;
  }

  /// Before anything else: a layout that holds an optional block this phone doesn't draw is refused whole, with
  /// the block's type.
  static void _drawn(Object? content) {
    final missing = MessageBlocks.missing(content);
    if (missing != null) throw Refused(SkipReason.blockNotDrawn, missing);
  }

  /// Version 3 is read while the blocks add-on is in use.
  static bool _three(num version) => version == Limits.newestSchemaVersion && MessageBlocks.installed != null;

  /// The layout [content] of a story, read and checked: its circle's label and picture, and 1 to
  /// [Limits.maxParts] parts, each a full-screen layout of its own with at most one button. A story is read
  /// strictly, like any layout: anything it doesn't know stops the whole story.
  static ParsedStory parseStory(Object? content) {
    Faults.at(GuardSite.parse);
    _drawn(content);
    final json = _map(content);
    final version = json['schema_version'];
    if (version is! num) _bad();
    // Stories came with version 2
    if (version != Limits.tapsSchemaVersion && !_three(version)) throw const Refused(SkipReason.schemaVersionUnsupported);
    _only(json, const ['schema_version', 'story', 'parts'], 3, SkipReason.unknownField);
    final listed = json['parts'];
    if (listed is! List<Object?>) _bad();
    if (listed.isEmpty || listed.length > Limits.maxParts) _tooMuch();
    final walk = LayoutWalk();
    final parts = <ParsedPart>[];
    for (final item in listed) {
      final node = _map(item);
      _only(node, _partKeys, _partKeys.length, SkipReason.unknownField);
      final id = _id(node['id'], LayoutWalk._blockId);
      for (final other in parts) {
        if (other.id == id) _bad();
      }
      final mode = _mode(node);
      final root = walk.tree(node['root'], mode, Limits.maxImages, Limits.maxPartButtons);
      final dark = walk.dark(node, mode, Limits.maxImages, Limits.maxPartButtons);
      final seconds = _or(node, 'duration_seconds', Limits.partSeconds);
      if (seconds is! num || seconds % 1 != 0 || seconds < Limits.minPartSeconds || seconds > Limits.maxPartSeconds) {
        _bad();
      }
      final background = node['background'] == null ? 0 : _hex(node['background']);
      final shrink = _pick(node, 'text_overflow', const ['wrap', 'shrink'], 0) == 1;
      parts.add(ParsedPart(
        id,
        ParsedMessage(
          MessageFormat.fullScreen,
          [ParsedFrame(null, mode, root, dark, null, false, 0, 0, null, background)],
          // A story is closed by its own close button, a pull down and Back
          const Dismiss(true, false, true),
          shrink,
          null,
          version: version.toInt(),
        ),
        seconds.toInt(),
        background,
      ));
    }
    final story = _map(json['story']);
    _only(story, const ['label', 'thumbnail'], 2, SkipReason.unknownField);
    final label = _id(story['label'], LayoutWalk._textId);
    String? asset;
    String? part;
    if (story['thumbnail'] != null) {
      final thumbnail = _map(story['thumbnail']);
      if (thumbnail.length != 1) _bad();
      if (thumbnail.containsKey('asset_id')) {
        asset = _id(thumbnail['asset_id'], LayoutWalk._assetId);
      } else {
        part = _id(thumbnail['part'], LayoutWalk._blockId);
        if (!parts.any((one) => one.id == part)) _bad();
      }
    }
    if (_actionsIn(json, 0) != walk.actions) _bad();
    // The rules of the optional blocks, over every part at once
    MessageBlocks.installed?.check(
        ParsedMessage(MessageFormat.fullScreen, [for (final one in parts) ...one.message.frames], const Dismiss(true, false, true),
            false, null, version: version.toInt()),
        true);
    return ParsedStory(label, asset, part, parts);
  }

  static const List<String> _partKeys = [
    'id', 'design_mode', 'root', 'dark', 'duration_seconds', 'background', 'text_overflow', //
  ];

  /// What a layout may carry: the last two only when it is a carousel.
  static const List<String> _top = [
    'schema_version', 'design_mode', 'root', 'dark', 'tap_action', 'dismiss', 'text_overflow', 'tap_label', //
    'carousel', 'slides',
  ];
  static const List<String> _slideKeys = [
    'id', 'design_mode', 'layout', 'root', 'dark', 'tap_action', 'starts_at', 'ends_at', 'hide_when_goal', //
    'background',
  ];
  static const List<String> _dismissKeys = ['close_button', 'tap_outside', 'swipe'];

  static DesignMode _mode(Map<String, Object?> holder) => DesignMode.values[_pick(holder, 'design_mode', DesignMode.wires, 0)];

  /// How many actions [node] holds anywhere inside it: every `action` and `tap_action` that isn't null. What an
  /// action itself holds isn't looked into (a custom action may carry a value of that name), nor what a `tap`
  /// holds: a block's tap is read in one place, which keeps its action or nothing of it.
  static int _actionsIn(Object? node, int depth) {
    if (depth > 64) _bad();
    var found = 0;
    if (node is Map<String, Object?>) {
      for (final key in node.keys) {
        final value = node[key];
        if (key == 'action' || key == 'tap_action') {
          if (value != null) found++;
        } else if (key != 'tap') {
          found += _actionsIn(value, depth + 1);
        }
      }
    } else if (node is List<Object?>) {
      for (final value in node) {
        found += _actionsIn(value, depth + 1);
      }
    }
    return found;
  }
}

/// One layout being read: what it has used of the limits, and how many actions it has taken in. The blocks
/// add-on reads its blocks through it.
final class LayoutWalk {
  int actions = 0;
  int _blocks = 0;
  int _buttons = 0;
  int _images = 0;
  final Set<String> _ids = {};

  /// What the blocks add-on keeps while one tree (a root, a dark root, a slide's, a part's) is read.
  Object? blocks;

  /// The buttons read so far in this tree.
  int get buttons => _buttons;

  /// A block's `id`: a block id not used before in the tree.
  String id(Object? value) {
    final id = _id(value, _blockId);
    if (!_ids.add(id)) _bad();
    return id;
  }

  /// A text id, an asset id, a block id: text of exactly that shape.
  static String textId(Object? value) => _id(value, _textId);
  static String assetId(Object? value) => _id(value, _assetId);
  static String? blockId(Object? value) => value is String && RegExp(_blockId).hasMatch(value) ? value : null;

  /// The style at [value], read as [_style] reads one, with [reads] (bit n: the nth of [styles]) the keys it may
  /// hold; [size] is the font size letter spacing is held to when the style sets none.
  static RawStyle style(Object? value, bool exact, bool layered, int reads, double size) =>
      _styleWith(value, exact, layered, reads, size);

  /// Every style there is, in the order of the bits of [style]'s `reads`.
  static List<String> get styles => _styles;

  /// What each kind of block may carry, in the order of the kinds.
  static const List<List<String>> _keys = [
    ['id', 'type', 'style', 'direction', 'children', 'tap'],
    _textKeys,
    _textKeys,
    ['id', 'type', 'style', 'asset_id', 'alt', 'fit', 'aspect', 'tap'],
    ['id', 'type', 'style', 'text', 'variant', 'action'],
    _textKeys,
    ['id', 'type', 'style', 'name', 'tap'],
    ['id', 'type', 'style'],
    ['id', 'type', 'style', 'size'],
    ['id', 'type', 'style', 'to', 'label', 'on_end', 'tap'],
    ['id', 'type', 'style', 'goal_keys', 'label', 'tap'],
  ];
  static const List<String> _textKeys = ['id', 'type', 'style', 'text', 'translation_key', 'tap'];
  static const List<String> _tapKeys = ['action', 'label', 'press_effect'];

  /// A block's `tap` (schema version 2): `{"action": {...}, "label": text id, "press_effect": "default" | "none"}`.
  /// The block is tappable only when all of it can be read: an object with nothing this package doesn't know, an
  /// action that is an object, a label (what a screen reader calls it), and a press effect it knows. Anything
  /// else leaves the block without a tap, and never stops the message: a tap written by a newer editor must not
  /// hide what the person can still read.
  static void _tap(Block block, Object? value) {
    if (value == null) return;
    block.tapIgnored = true;
    if (value is! Map<String, Object?>) return;
    for (final key in value.keys) {
      if (!_tapKeys.contains(key)) return;
    }
    final action = value['action'];
    final label = value['label'];
    final effect = value['press_effect'] ?? 'default';
    if (action is! Map<String, Object?> || label is! String || !RegExp(_textId).hasMatch(label)) return;
    if (effect != 'default' && effect != 'none') return;
    block
      ..tapAction = action
      ..tapLabelId = label
      ..pressEffect = effect == 'default'
      ..tapIgnored = false;
  }

  /// The kinds an Image banner may hold besides its image: containers, buttons and spacers.
  static const List<bool> _inImageBanner = [true, false, false, true, true, false, false, false, true, false, false];

  static const String _blockId = r'^[A-Za-z0-9_-]{1,40}$';
  static const String _textId = r'^[a-z0-9_]{1,40}$';
  static const String _assetId = r'^ias_[0-9A-Za-z]{26}$';

  // ---------------------------------------------------------------------------------------------- frames

  Block tree(Object? value, DesignMode mode, int maxImages, [int maxButtons = Limits.maxButtons]) {
    final node = _map(value);
    if (node['type'] != BlockKind.wires[0]) _bad();
    _blocks = 0;
    _buttons = 0;
    _images = 0;
    _ids.clear();
    blocks = null;
    final root = readBlock(node, 1, mode, false);
    if (_buttons > maxButtons || _images > maxImages) _tooMuch();
    if (mode == DesignMode.imageBanner && _images < 1) _bad();
    return root;
  }

  /// A separate dark design: Custom design only, `{"mode": "same" | "custom", "root": …}`.
  Block? dark(Map<String, Object?> holder, DesignMode mode, int maxImages, [int maxButtons = Limits.maxButtons]) {
    final value = holder['dark'];
    if (value == null) return null;
    if (mode != DesignMode.custom) _bad();
    final dark = _map(value);
    _only(dark, const ['mode', 'root'], 2, SkipReason.unknownField);
    return _pick(dark, 'mode', const ['same', 'custom'], 0) == 1 ? tree(dark['root'], mode, maxImages, maxButtons) : null;
  }

  ParsedFrame slide(Object? value) {
    final node = _map(value);
    _only(node, LayoutParser._slideKeys, LayoutParser._slideKeys.length, SkipReason.unknownField);
    final id = _id(node['id'], _blockId);
    final mode = LayoutParser._mode(node);
    final root = tree(node['root'], mode, Limits.maxImagesPerSlide);
    final background = node['background'];
    return ParsedFrame(
      id,
      mode,
      root,
      dark(node, mode, Limits.maxImagesPerSlide),
      node['tap_action'] == null ? null : action(node['tap_action']),
      _pick(node, 'layout', const ['card', 'banner'], 0) == 1,
      _time(node['starts_at'], true),
      _time(node['ends_at'], true),
      _idOrNone(node, 'hide_when_goal', _textId),
      background == null ? 0 : _hex(background),
    );
  }

  /// An action as written: an object, kept for the check every action passes before it can ever be carried out.
  Map<String, Object?> action(Object? value) {
    actions++;
    return _map(value);
  }

  // ---------------------------------------------------------------------------------------------- blocks

  /// A block of Engage's own at [depth], with everything inside it; a block of a type it doesn't draw goes to the
  /// blocks add-on.
  Block readBlock(Map<String, Object?> node, int depth, DesignMode mode, bool layered) {
    if (++_blocks > Limits.maxBlocks) _tooMuch();
    final type = _word(BlockKind.wires, node['type']);
    if (type < 0) return MessageBlocks.installed?.read(node, this, depth, mode, layered) ?? (throw const Refused(SkipReason.unknownBlock));
    _only(node, _keys[type], 9, SkipReason.unknownField);
    final id = _id(node['id'], _blockId);
    if (!_ids.add(id)) _bad();
    if (mode == DesignMode.imageBanner && !_inImageBanner[type]) _bad();
    final kind = BlockKind.values[type];
    final direction = kind == BlockKind.container ? _pick(node, 'direction', const ['vertical', 'horizontal', 'layered'], 0) : 0;
    final block = Block(id, kind, _style(node['style'], mode, layered, kind, direction));
    // (A kind that has no `tap` was refused above for the field)
    _tap(block, node['tap']);
    switch (kind) {
      case BlockKind.container:
        if (depth > Limits.maxDepth) _tooMuch();
        if (direction == 2 && mode == DesignMode.matchApp) _bad();
        block.direction = Direction.values[direction];
        final children = node['children'];
        if (children is! List<Object?> || children.isEmpty || children.length > Limits.maxBlocks) _bad();
        block.children = [for (final child in children) readBlock(_map(child), depth + 1, mode, direction == 2)];
      case BlockKind.heading:
      case BlockKind.text:
      case BlockKind.badge:
        block.textId = _id(node['text'], _textId);
        block.translationKey = _idOrNone(node, 'translation_key', r'^[A-Za-z0-9_.-]{1,120}$');
      case BlockKind.image:
        _images++;
        block.assetId = _id(node['asset_id'], _assetId);
        // Every image has a description for screen readers
        block.altId = _id(node['alt'], _textId);
        block.cover = _pick(node, 'fit', const ['cover', 'contain'], 0) == 0;
        if (node['aspect'] != null) block.aspect = _number(node['aspect'], 0.1, 10);
      case BlockKind.button:
        _buttons++;
        block.textId = _id(node['text'], _textId);
        block.variant = _pick(node, 'variant', const ['primary', 'secondary', 'text'], 0);
        block.action = action(node['action']);
      case BlockKind.icon:
        final name = node['name'];
        if (name is! String) _bad();
        if (!LayoutParser.icons.contains(name)) throw const Refused(SkipReason.unknownIcon);
        block.icon = name;
      case BlockKind.spacer:
        block.size = _pick(node, 'size', _sizes, 1);
      case BlockKind.countdown:
        block.toMs = _time(node['to'], false);
        block.labelId = _idOrNone(node, 'label', _textId);
        block.hideAtEnd = _pick(node, 'on_end', const ['hide', 'show_zero'], 0) == 0;
      case BlockKind.progress:
        final goals = node['goal_keys'];
        if (goals is! List<Object?> || goals.isEmpty || goals.length > 10) _bad();
        block.goalKeys = [for (final goal in goals) _id(goal, _textId)];
        // Each goal is counted once
        if (block.goalKeys.toSet().length != block.goalKeys.length) _bad();
        block.labelId = _idOrNone(node, 'label', _textId);
      case BlockKind.divider:
        break;
    }
    return block;
  }

  // ---------------------------------------------------------------------------------------------- styles

  /// Every style there is. The first five are one word out of a few (in the order of [RawStyle.choices]), the
  /// next eight one number (in the order of [RawStyle.numbers]); the others are read one by one.
  static const List<String> _styles = [
    'align', 'text_align', 'size', 'emphasis', 'corner', //
    'font_size', 'line_height', 'letter_spacing', 'spacing', 'corner_radius', 'opacity', 'width', 'height', //
    'color', 'background', 'font_weight', 'padding', 'border', 'shadow', 'position', 'justify',
  ];

  /// The styles "Match my app" has.
  static const List<String> _matchStyles = ['align', 'size', 'emphasis', 'corner', 'color', 'background', 'justify'];

  /// The styles each kind of block reads, in the order of the kinds: Custom design and Image banners first, then
  /// "Match my app". A style a block doesn't read is refused, so nothing in a layout is ignored on the phone. A
  /// container reads `justify` only when it is horizontal, and a layered one reads no `padding` or `spacing`.
  // (As bits of [_styles], worked out once: the test of the parser checks them against the names)
  static const List<int> customReads = [
    0x1f5f11, 0xffef3, 0xffef3, 0xe5e11, 0xffef3, 0xffef3, 0xe7e15, 0xe5e11, 0x80000, 0xeeef3, 0xe6e11, //
  ];
  static const List<int> matchReads = [0x104015, 0x201d, 0x201d, 0x11, 0x6015, 0x6015, 0x2015, 0x11, 0, 0x2011, 0x2011];

  /// The font size a block's letter spacing is measured against when its style sets none, by kind.
  static const List<double> _defaultFontSizes = [15, 22, 15, 15, 15, 12, 15, 15, 15, 28, 15];

  /// Letters never overlap: a letter spacing below this share of the font size, negated, is refused.
  static const double _tightest = 0.1;
  static const List<List<String>> _choiceWords = [
    _aligns, _aligns, _sizes, ['low', 'normal', 'high'], ['square', 'rounded', 'pill'], //
  ];
  static const List<String> _justify = ['start', 'center', 'end', 'between'];
  static const List<String> _aligns = ['start', 'center', 'end'];
  static const List<String> _sizes = ['small', 'medium', 'large'];

  /// The least and the most each of the eight numbers may be.
  static const List<double> _bounds = [8, 96, 0.8, 3, -5, 20, 0, 200, 0, 200, 0, 1, 1, 2000, 1, 2000];

  // The parts of a style that are objects: what each may hold (its numbers first), and for each number the
  // least, the most and what it is when it isn't written.
  static const List<String> _borderKeys = ['width', 'color'];
  static const List<double> _borderBounds = [0, 20, 1];
  static const List<String> _shadowKeys = ['x', 'y', 'blur', 'spread', 'color'];
  static const List<double> _shadowBounds = [-50, 50, 0, -50, 50, 0, 0, 100, 0, -50, 50, 0];
  static const List<String> _positionKeys = ['x', 'y', 'w', 'h', 'z'];
  static const List<double> _positionBounds = [
    0, Limits.frameWidth, 0, 0, Limits.maxFrameHeight, 0, //
    1, Limits.frameWidth, double.nan, 1, Limits.maxFrameHeight, double.nan,
  ];

  /// The style of a block of [kind] in [mode]; [direction] is a container's (0 vertical, 1 horizontal, 2
  /// layered), and [layered] says whether the block sits in a layered container.
  static RawStyle _style(Object? value, DesignMode mode, bool layered, BlockKind kind, int direction) {
    final exact = mode != DesignMode.matchApp;
    var reads = (exact ? customReads : matchReads)[kind.index];
    if (kind == BlockKind.container) {
      if (direction != 1) reads &= ~0x100000; // justify
      if (direction == 2) reads &= ~0x10100; // padding, spacing
    }
    return _styleWith(value, exact, layered, reads, _defaultFontSizes[kind.index]);
  }

  static RawStyle _styleWith(Object? value, bool exact, bool layered, int reads, double size) {
    if (value == null) return RawStyle.empty;
    final o = _map(value);
    final s = RawStyle();
    for (final key in o.keys) {
      final at = _styles.indexOf(key);
      // A style this design mode doesn't have, and above all any font: a message always uses the app's own.
      // Then a style this block doesn't read
      if (at < 0 || (!exact && !_matchStyles.contains(key)) || reads & (1 << at) == 0) {
        throw const Refused(SkipReason.unknownStyle);
      }
      final v = o[key];
      if (at == 20) {
        s.choices[5] = _choice(v, _justify);
      } else if (at < 5) {
        s.choices[at] = _choice(v, _choiceWords[at]);
      } else if (at < 13) {
        s.numbers[at - 5] = _number(v, _bounds[at * 2 - 10], _bounds[at * 2 - 9]);
      } else {
        switch (at) {
          case 13:
            s.color = _color(v, exact);
          case 14:
            _fill(v, exact, s);
          case 15:
            // A whole number by value: 700 and 700.0 are the same weight (a JSON reader can't tell them apart)
            if (v is! num || v.isNaN || v < 100 || v > 900 || v % 100 != 0) _bad();
            s.fontWeight = v.toInt();
          case 16:
            // One, two or four numbers, in CSS order, as top, right, bottom, left
            final list = v is List<Object?> ? v : [v];
            final count = list.length;
            if (count != 1 && count != 2 && count != 4) _bad();
            for (var side = 0; side < 4; side++) {
              s.numbers[RawStyle.padding + side] = _number(list[side % count], 0, 200);
            }
          case 17:
            s.borderColor = _hex(_part(v, s, RawStyle.border, _borderKeys, _borderBounds)['color']);
          case 18:
            final color = _part(v, s, RawStyle.shadow, _shadowKeys, _shadowBounds)['color'];
            if (color != null) s.shadowColor = _hex(color);
          default:
            // A place of its own: only inside a layered container
            if (!layered) _bad();
            final z = _or(_part(v, s, RawStyle.position, _positionKeys, _positionBounds), 'z', 0);
            // A whole number by value, like a font weight
            if (z is! num || z.isNaN || z < 0 || z > 30 || z % 1 != 0) _bad();
            s.z = z.toInt();
            s.positioned = true;
            // A layer ends inside the frame: across within its 360 units, down within its height limit; one
            // without a width starts inside it
            final x = s.positionX;
            if (s.positionW.isNaN ? x >= Limits.frameWidth : x + s.positionW > Limits.frameWidth) _bad();
            if (!s.positionH.isNaN && s.positionY + s.positionH > Limits.maxFrameHeight) _bad();
        }
      }
    }
    final spacing = s.letterSpacing;
    if (exact && !spacing.isNaN && spacing < -_tightest * (s.fontSize.isNaN ? size : s.fontSize)) _bad();
    return s;
  }

  /// An object inside a style (a border, a shadow, a position): it has the fields in [keys] and no others, so
  /// nothing (least of all an action) can sit there unread. Its numbers (the first fields of [keys], three
  /// [bounds] each: the least, the most, and what it is when it isn't written) go into [s] from [base].
  static Map<String, Object?> _part(Object? v, RawStyle s, int base, List<String> keys, List<double> bounds) {
    final o = _map(v);
    _only(o, keys, keys.length, SkipReason.unknownStyle);
    for (var i = 0; i * 3 < bounds.length; i++) {
      final key = keys[i];
      s.numbers[base + i] = o.containsKey(key) ? _number(o[key], bounds[i * 3], bounds[i * 3 + 1]) : bounds[i * 3 + 2];
    }
    return o;
  }

  static int _color(Object? v, bool exact) {
    if (exact) return _hex(v);
    final token = _word(ColorValue.tokens, v);
    return token >= 0 ? ColorValue.token(token) : _bad();
  }

  /// A background: a colour, a gradient or an image fill (the last two in exact designs only).
  static void _fill(Object? v, bool exact, RawStyle s) {
    if (v is! Map<String, Object?>) {
      s.background = _color(v, exact);
      return;
    }
    if (!exact) _bad();
    if (v.containsKey('gradient')) {
      _only(v, const ['gradient'], 1, SkipReason.unknownStyle);
      final gradient = _map(v['gradient']);
      _only(gradient, const ['angle', 'stops'], 2, SkipReason.unknownStyle);
      final stops = gradient['stops'];
      if (stops is! List<Object?> || stops.length < 2 || stops.length > 5) _bad();
      final list = <GradientStop>[];
      for (var i = 0; i < stops.length; i++) {
        final stop = _map(stops[i]);
        _only(stop, const ['color', 'at'], 2, SkipReason.unknownStyle);
        // A stop without a place is spread evenly between the first and the last, as CSS does
        final at = stop.containsKey('at') ? _number(stop['at'], 0, 1) : i / (stops.length - 1);
        // Kept in the order of their places (and of the layout where two share one)
        var before = list.length;
        while (before > 0 && list[before - 1].at > at) {
          before--;
        }
        list.insert(before, GradientStop(_hex(stop['color']), at));
      }
      // The CSS angle: 0 upwards, 90 to the right; top to bottom when the design sets none
      s.gradient = Gradient(gradient.containsKey('angle') ? _number(gradient['angle'], 0, 360) % 360 : 180, list);
    } else if (v.containsKey('image')) {
      _only(v, const ['image'], 1, SkipReason.unknownStyle);
      s.backgroundImage = _id(v['image'], _assetId);
    } else {
      _bad();
    }
  }
}

// -------------------------------------------------------------------------------------------------- values

Never _bad() => throw const Refused(SkipReason.invalidLayout);

Never _tooMuch() => throw const Refused(SkipReason.limitExceeded);

@pragma('vm:never-inline')
Map<String, Object?> _map(Object? v) => v is Map<String, Object?> ? v : _bad();

/// An object, or an empty one when nothing is written.
@pragma('vm:never-inline')
Map<String, Object?> _mapOrNone(Object? v) => v == null ? const {} : _map(v);

/// What [o] holds under [key], or [fallback] when it doesn't have the key at all (a null that is written counts
/// as a value, and a wrong one).
@pragma('vm:never-inline')
Object? _or(Map<String, Object?> o, String key, Object? fallback) => o.containsKey(key) ? o[key] : fallback;

/// Every field of [o] is one of the first [count] of [allowed]: a field this package doesn't know stops the
/// message with [reason].
@pragma('vm:never-inline')
void _only(Map<String, Object?> o, List<String> allowed, int count, SkipReason reason) {
  for (final key in o.keys) {
    final at = allowed.indexOf(key);
    if (at < 0 || at >= count) throw Refused(reason);
  }
}

/// Where [v] is among [words], or -1 when it is none of them or not text.
@pragma('vm:never-inline')
int _word(List<String> words, Object? v) => v is String ? words.indexOf(v) : -1;

@pragma('vm:never-inline')
int _choice(Object? v, List<String> options) {
  final at = _word(options, v);
  return at >= 0 ? at : _bad();
}

/// Which of [options] [o] names under [key], or [fallback] when it doesn't have the key.
@pragma('vm:never-inline')
int _pick(Map<String, Object?> o, String key, List<String> options, int fallback) =>
    o.containsKey(key) ? _choice(o[key], options) : fallback;

/// True or false under [key], or [fallback] when [o] doesn't have the key.
@pragma('vm:never-inline')
bool _flag(Map<String, Object?> o, String key, bool fallback) {
  final v = _or(o, key, fallback);
  return v is bool ? v : _bad();
}

/// A real number from [least] to [most]: not text, not true or false, not NaN.
@pragma('vm:never-inline')
double _number(Object? v, double least, double most) {
  if (v is! num) _bad();
  final d = v.toDouble();
  if (!(d >= least && d <= most)) _bad();
  return d;
}

/// Which of [words] [o] names under [key]: the first (the default) when it names none of them.
@pragma('vm:never-inline')
int _known(Map<String, Object?> o, String key, List<String> words) {
  final at = _word(words, o[key]);
  return at < 0 ? 0 : at;
}

/// [v] when it is a whole number from [least] to [most] (`8.0` is 8), else [fallback]: never refuses.
@pragma('vm:never-inline')
double _whole(Object? v, int least, int most, int fallback) =>
    (v is num && v % 1 == 0 && v >= least && v <= most ? v : fallback).toDouble();

/// Text that is exactly of the shape [pattern] describes (an id, a key).
@pragma('vm:never-inline')
String _id(Object? v, String pattern) => v is String && RegExp(pattern).hasMatch(v) ? v : _bad();

/// The same under [key] of [o], or null when nothing is written there.
@pragma('vm:never-inline')
String? _idOrNone(Map<String, Object?> o, String key, String pattern) {
  final v = o[key];
  return v == null ? null : _id(v, pattern);
}

/// `#RRGGBB` or `#RRGGBBAA` as ARGB.
@pragma('vm:never-inline')
int _hex(Object? v) {
  final text = _id(v, r'^#([0-9a-fA-F]{6}|[0-9a-fA-F]{8})$');
  final value = int.parse(text.substring(1), radix: 16);
  return text.length == 7 ? 0xFF000000 | value : ((value & 0xFF) << 24) | (value >> 8);
}

/// A date and time in its one stored form, `2026-12-25T09:00:00Z` (UTC, to the second), as milliseconds since
/// 1970. Any other form is refused: the API converts every date to this form when a message is saved. With
/// [optional], nothing written is zero.
@pragma('vm:never-inline')
int _time(Object? v, bool optional) {
  if (v == null && optional) return 0;
  final text = _id(v, r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$');
  int part(int from, int to) => int.parse(text.substring(from, to));
  final year = part(0, 4);
  final month = part(5, 7);
  final day = part(8, 10);
  final hour = part(11, 13);
  final minute = part(14, 16);
  final second = part(17, 19);
  final moment = DateTime.utc(year, month, day, hour, minute, second);
  // A day, an hour, a minute or a second that doesn't exist (`2026-02-30`, `24:00:00`) is not a date
  if (year < 1 || moment.year != year || moment.month != month || moment.day != day || hour > 23 || minute > 59 ||
      second > 59) {
    _bad();
  }
  return moment.millisecondsSinceEpoch;
}
