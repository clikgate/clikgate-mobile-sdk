/// The Question and Reveal blocks of in-app messages: questions with choices, ratings and short answers, and
/// rewards that are revealed with a tap. An app shows messages with them after one call, when it starts:
///
/// ```dart
/// import 'package:clikgate_engage/blocks.dart';
///
/// ClikgateMessages.useBlocks(questionAndRevealBlocks);
/// ```
///
/// A library of its own, so an app that doesn't use the blocks carries none of their code.
library;

import 'src/blocks/addon.dart';

/// The Question and Reveal blocks, for `ClikgateMessages.useBlocks`.
const QuestionAndReveal questionAndRevealBlocks = QuestionAndReveal();
