import '../layout/model.dart';
import '../layout/styles.dart';

/// One question of a Question block.
final class Ask {
  Ask(this.id, this.kind, this.textId, this.required);

  final String id;

  /// single_choice, multiple_choice, rating, short_text (0 to 3).
  final int kind;
  final String textId;
  final bool required;
  final List<Choice> options = [];

  /// The most options that may be chosen (multiple choice), or the most characters of a short answer.
  int most = 0;

  /// A rating of faces (else stars).
  bool faces = false;

  /// The text id of a short answer's placeholder.
  String? hintId;

  /// What a dark design must repeat.
  String get same => '$id $kind $required $most $faces ${[for (final option in options) option.id].join(' ')}';
}

/// One option of a choice.
final class Choice {
  const Choice(this.id, this.textId, this.icon, this.assetId, this.altId);

  final String id;
  final String textId;
  final String? icon;
  final String? assetId;
  final String? altId;
}

/// What makes a block one of the add-on's: a Question, a Reveal, a code, or one of the parts a Question and a code
/// are made of. [type] is the box type of the layout rules.
final class Piece {
  Piece(this.type);

  static const String question = 'question';
  static const String reveal = 'reveal';
  static const String code = 'code';
  static const String closed = 'closed';
  static const String revealed = 'revealed';
  static const String thanks = 'thanks';

  final String type;

  // A Question
  List<Ask> asks = const [];
  String? submitId;
  String? nextId;
  String? skipId;

  /// A Question's thank-you.
  Block? thanksBlock;

  /// Custom design: the style of each part as written (the defaults go under them when the part is laid out).
  Map<String, RawStyle>? styles;

  // A Reveal
  Block? closedBlock;
  Block? revealedBlock;

  /// flip, open, shine, burst (0 to 3).
  int animation = 0;
  bool confetti = false;
  bool haptic = false;

  // A code
  String? copyId;
  String? copiedId;

  // A part
  /// The Question or the code it is a part of.
  Block? of;

  /// It takes taps on its own account: an option, a rating cell, the field, Submit, Skip.
  bool tap = false;

  /// The question it answers ([at], from 0), and which of its options or rating cells it is ([n], from 0; Submit
  /// -1, Skip -2).
  Ask? ask;
  int at = 0;
  int n = 0;

  /// An option: how it differs when chosen (drawing only).
  ResolvedStyle? chosen;

  /// The field and the copy control: how much larger the app's text is (their words are drawn by the add-on).
  double scale = 1;

  /// The block's states, in order.
  List<String> states() => type == reveal
      ? const [closed, revealed]
      : [for (var i = 0; i < asks.length; i++) 'question_${i + 1}', thanks];
}

/// How the add-on's blocks change over time, in milliseconds: a Reveal's animations (flip, open, shine, burst), its
/// one fade when the phone reduces motion, a Question's step, confetti at most, the buttons that waited fading in,
/// how long "Copied" shows, and when what a block was doing is forgotten after its message closes.
abstract final class Times {
  static const int flip = 0;
  static const int open = 1;
  static const int shine = 2;
  static const int burst = 3;
  static const int fade = 4;
  static const int step = 5;
  static const List<int> lengths = [600, 800, 1000, 1000, 200, 200];
  static const int confetti = 1500;
  static const int buttons = 200;
  static const int copied = 2000;
  static const int forget = 1500;
}

/// What a message's block is doing while the message is on screen: the state it shows and the answers so far. It
/// lives with the message's layout, so a message laid out again (the screen turned, a countdown ended) carries on
/// where it was. It is kept in memory only, never written to the phone's disk: a showing closed before the final
/// Submit is forgotten when the next one starts (after [Times.forget]). The answers leave it only at the final
/// Submit, as events like any other, through the event queue.
final class Live {
  /// The state shown; null: the block's first.
  String? state;

  /// By question: the options chosen (one bit each) or the rating; the words typed; skipped.
  final List<int> chosen = [0, 0, 0];
  final List<String?> typed = [null, null, null];
  final List<bool> skipped = [false, false, false];

  /// The showings of the message that are on screen now.
  int shown = 0;

  /// When the last showing closed, by the message clock; null while one is on screen.
  int? closedAt;

  /// Question [i] has an answer.
  @pragma('vm:never-inline')
  bool has(Ask ask, int i) => ask.kind == 3 ? (typed[i] ?? '').trim().isNotEmpty : chosen[i] != 0;

  void clear() {
    state = null;
    for (var i = 0; i < 3; i++) {
      chosen[i] = 0;
      typed[i] = null;
      skipped[i] = false;
    }
  }
}

/// The add-on's block of [block]'s tree, if it has one: a Question or a Reveal.
Block? findBlock(Block? block) {
  if (block == null) return null;
  final piece = block.extra;
  if (piece is Piece && (piece.type == Piece.question || piece.type == Piece.reveal)) return block;
  // (What an add-on block holds is its own: a block is never inside another's state)
  if (piece != null) return null;
  for (final child in block.children) {
    final found = findBlock(child);
    if (found != null) return found;
  }
  return null;
}
