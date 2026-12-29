import 'dart:convert';

import 'engine.dart';
import 'model.dart';
import 'parser.dart';
import 'plan.dart';
import 'styles.dart';

/// What takes a tap on a frame with an add-on's block: the boxes that are counted among the frame's tappable
/// ones, those of them that may keep their tap, where the kept ones and the block's own parts answer to taps
/// (given the kept ones, in box order), and the boxes that can't be used yet.
typedef BlockTaps = (List<HitArea>, List<HitArea>, List<HitArea> Function(List<HitArea> kept), List<String>);

/// The optional blocks an add-on draws (layout schema version 3): a Question and a Reveal. Clikgate Engage draws
/// neither. While no add-on is in use, a layout that holds one is refused whole, before anything else, and
/// nothing of this is used. The add-on is a library of this package of its own (`package:clikgate_engage/blocks.dart`),
/// so an app that doesn't use it carries none of it.
abstract class MessageBlocks {
  const MessageBlocks();

  /// The add-on, once the app has given it to `ClikgateMessages.useBlocks`.
  static MessageBlocks? installed;

  /// The block types it draws, as the manifest request names them: lower case, comma-separated.
  String get names;

  /// A block of a type Engage doesn't draw, read through [walk] as strictly as Engage's own; null for a type the
  /// add-on doesn't know either. Throws `Refused` as the parser does.
  Block? read(Map<String, Object?> node, LayoutWalk walk, int depth, DesignMode mode, bool layered);

  /// The rules of a whole message (a story's parts: [story]) once it is read: the message as it is used. Throws
  /// `Refused` when one is broken.
  ParsedMessage check(ParsedMessage message, bool story);

  /// The plan of a message with one of its blocks, in the state the block is in now; [one] plans the message in
  /// a state (the state's name, and its place among the block's states). Null for a message without such a block.
  MessagePlan? plan(RenderInput input, MessagePlan Function(String? state, int at) one);

  /// The plans of the other states of [plan]'s block, for the pictures and drawings each state shows; empty
  /// without.
  List<FramePlan> states(MessagePlan plan);

  /// The box of one of its blocks or parts, or null for a part laid out as the kind of block it is.
  PlacedBlock? lay(Block block, LayoutPass pass, ResolvedStyle style, double maxW, double fixedW, double fixedH);

  /// What takes a tap on a frame with one of its blocks ([blocks] in box order; [candidates]: the boxes that
  /// would take one without it), or null for a frame without one.
  BlockTaps? taps(List<PlacedBlock> blocks, List<HitArea> candidates);

  /// The optional block in [content] that isn't drawn here, `question` before `reveal`; null when there is none.
  /// Any object anywhere whose type is one of the two counts, wherever it sits.
  static String? missing(Object? content) {
    // (In the layout as JSON, an object's type is written exactly so, and nothing else is.) A layout read from
    // JSON always writes back; one made otherwise that can't (a number that isn't finite) holds no block here
    final String text;
    try {
      text = jsonEncode(content);
    } catch (_) {
      return null;
    }
    final drawn = installed?.names ?? '';
    for (final name in const ['question', 'reveal']) {
      if (text.contains('"type":"$name"') && !drawn.contains(name)) return name;
    }
    return null;
  }
}
