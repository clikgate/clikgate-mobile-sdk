// The app of main_base.dart with guidance, as an app turns it on: the one call and a marked widget. The difference
// between the two is the size of the add-on. It is compiled, never run.
import 'package:clikgate_engage_guidance/clikgate_engage_guidance.dart';
import 'package:flutter/widgets.dart';

import 'main_base.dart' as app;

Future<void> main() async {
  ClikgateGuidance.install();
  await app.main();
  runApp(const ClikgateAnchor(name: 'deposit_button', child: app.EngageApp()));
}
