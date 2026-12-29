// The app of main_engage.dart that also shows messages with a Question or a Reveal block, as an app turns them on:
// the import and the one call. The difference between the two is the size of the blocks add-on. It is compiled,
// never run.
import 'package:clikgate_engage/blocks.dart';
import 'package:clikgate_engage/clikgate_engage.dart';

import 'main_engage.dart' as engage;

Future<void> main() async {
  await engage.main();
  ClikgateMessages.useBlocks(questionAndRevealBlocks);
}
