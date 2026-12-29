import 'conformance.dart';

/// The shared layout conformance suite, Clikgate Engage by itself: every layout with a Question or a Reveal is
/// refused, with `block_not_drawn`.
void main() => conformance(blocks: false);
