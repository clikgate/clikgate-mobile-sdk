// Reaches the shared basics, for tool/dart_size.sh.
import 'dart:io';

import 'package:clikgate_engage/src/safety/clock.dart';
import 'package:clikgate_engage/src/safety/log.dart';
import 'package:clikgate_engage/src/safety/reasons.dart';

void main(List<String> args) {
  final deadline = Deadline(Duration(milliseconds: args.length));
  try {
    deadline.check();
    Faults.at(GuardSite.values[args.length % GuardSite.values.length]);
    if (args.length > 3) throw Refused(SkipReason.values[args.length % SkipReason.values.length]);
  } on Refused catch (e) {
    MsgLog.w(e.reason.code);
  } on BudgetExceeded {
    MsgLog.d('late');
  }
  MainBudget.record(GuardSite.paint, MsgClock.micros());
  stdout.writeln(MainBudget.totalMicros + MsgClock.wallMs());
}
