import 'dart:async';
import 'dart:isolate';

import 'clock.dart';
import 'guard.dart';
import 'reasons.dart';

/// Work in the background isolate ended without an answer (it threw, or the isolate couldn't be started).
class WorkFailed implements Exception {
  const WorkFailed();
}

/// Everything heavy that isn't drawing runs here, off the screen's isolate: reading a manifest, checking
/// signatures, checksums. Each piece of work gets an isolate of its own for as long as it runs (none exists
/// while nothing is asked), has a time limit, and is stopped for good when it passes it: unlike work on the
/// screen's isolate, it can be ended from outside, so it can never hang on.
abstract final class Work {
  /// Tests only: run the work where it is asked for, so a test needs no real waiting.
  static bool inline = false;

  /// How many isolates were started in this launch. The startup check reads it.
  static int spawned = 0;

  /// Runs [job] (a top-level or static function) on [request] in a background isolate and completes with its
  /// answer. Fails with [BudgetExceeded] when it takes longer than [limit] and with [WorkFailed] when it
  /// throws; the caller's guard turns both into a reason.
  static Future<R> run<Q, R>(R Function(Q) job, Q request, {Duration limit = Deadline.background}) {
    if (inline) return Future<R>.sync(() => job(request));
    spawned++;
    final done = Completer<R>();
    final port = RawReceivePort();
    Isolate? isolate;
    Limit? timer;
    void finish(void Function() complete) {
      if (done.isCompleted) return;
      timer?.cancel();
      port.close();
      complete();
    }

    // One item: the answer. Anything else: the isolate ended without one (an error is a list of two texts)
    port.handler = (Object? message) => finish(() {
          if (message is List<Object?> && message.length == 1) {
            done.complete(message[0] as R);
          } else {
            done.completeError(const WorkFailed());
          }
        });
    timer = Limit(limit, () {
      isolate?.kill(priority: Isolate.immediate);
      finish(() => done.completeError(const BudgetExceeded()));
    });
    Isolate.spawn(_entry<Q, R>, (job, request, port.sendPort), onError: port.sendPort, onExit: port.sendPort).then(
      (started) {
        isolate = started;
        // The limit passed while it was starting
        if (done.isCompleted) started.kill(priority: Isolate.immediate);
      },
      onError: (Object _) => finish(() => done.completeError(const WorkFailed())),
    );
    return done.future;
  }

  static void _entry<Q, R>((R Function(Q), Q, SendPort) message) {
    // Nothing here blocks a frame
    MainBudget.enforce = false;
    Isolate.exit(message.$3, [message.$1(message.$2)]);
  }
}
