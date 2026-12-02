import 'dart:async';

import '../runtime/extensions.dart';
import '../runtime/runtime.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/log.dart';
import '../safety/reasons.dart';
import '../trust/actions.dart';
import 'contracts.dart';

/// What the app registered for buttons, and carrying out a tap.
///
/// - **A page of the app, a link on the app's own scheme, a web page:** through the runtime's opener and nowhere
///   else. The opener hands a path to the app's own handler, and opens the button's fallback when nothing took it.
/// - **Another message:** handed to whoever shows it ([onFollowOn]).
/// - **The referral invite:** asked of [invite], which the app gives when it uses referrals. Without it a
///   message with such a button isn't shown.
/// - **A custom action:** the app's handler, in a turn of its own just after the tap, with the action's values.
/// - **Close:** nothing more.
///
/// What the app's own handlers throw is the app's: it goes on to the app's error handlers (in the zone the
/// handler was registered from), the tap is reported as `action_failed`, and the message stays. A tap that opens
/// nothing, nor its fallback, is reported the same way. A pop-up closes after a tap; a message in a place stays.
class ActionsFeature implements ActionsPart {
  ActionsFeature(this.runtime);

  static const int maxKeys = 200;
  static const int maxPaths = 500;
  static final RegExp _key = RegExp(r'^[a-z][a-z0-9_]{0,59}$');

  final MessagesRuntime runtime;

  Future<bool> Function(String? programId)? _invite;

  /// Opens the referral share sheet with this person's link in the programme named (null: the app's default
  /// one). True when it opened. Null until the app gives it.
  Future<bool> Function(String? programId)? get invite => _invite;

  set invite(Future<bool> Function(String? programId)? handler) => Guard.call(GuardSite.callback, null, () {
        final had = _invite != null;
        _invite = handler;
        if (had != (handler != null)) _changed();
      });

  final Map<String, (Zone, FutureOr<void> Function(Map<String, String>))> _handlers = {};
  final List<String> _paths = [];
  Zone _pathZone = Zone.root;
  void Function(String messageId, ActionSource source)? _followOn;

  /// Told when a custom action or a path was registered for the first time: what the app reports about itself
  /// has changed, and a message set aside for want of it may be tried again.
  void Function()? onNew;

  @override
  List<String> get customKeys => List.unmodifiable(_handlers.keys);

  @override
  List<String> get paths => List.unmodifiable(_paths);

  @override
  set onFollowOn(void Function(String messageId, ActionSource source)? listener) => _followOn = listener;

  @override
  void register(String key, FutureOr<void> Function(Map<String, String> values) handler) =>
      Guard.call(GuardSite.callback, null, () {
        if (!_key.hasMatch(key)) return;
        final fresh = !_handlers.containsKey(key);
        if (fresh && _handlers.length >= maxKeys) return;
        _handlers[key] = (Zone.current, handler);
        if (fresh) _changed();
      });

  @override
  void registerPaths(List<String> patterns) => Guard.call(GuardSite.callback, null, () {
        var fresh = false;
        for (final pattern in patterns) {
          final cut = pattern.indexOf('?');
          final path = (cut < 0 ? pattern : pattern.substring(0, cut)).trim();
          if (_paths.length >= maxPaths) break;
          if (!path.startsWith('/') || path.startsWith('//') || path.length > 200 || _paths.contains(path)) continue;
          _paths.add(path);
          fresh = true;
        }
        runtime.opener.paths = List.unmodifiable(_paths);
        if (fresh) _changed();
      });

  @override
  set onOpenPath(FutureOr<bool> Function(String path, Map<String, String> data)? handler) =>
      Guard.call(GuardSite.callback, null, () {
        // The app's handler runs in the app's own zone, so what it leaves running reports to the app
        final zone = _pathZone = Zone.current;
        runtime.opener.onPath = handler == null ? null : (path, data) => zone.run(() => handler(path, data));
      });

  void _changed() {
    final listener = onNew;
    if (listener != null) Guard.call(GuardSite.callback, null, listener);
  }

  @override
  Future<bool> perform(SafeAction action, Map<String, String> values, ActionSource source) async {
    final ref = source.ref;
    final popUp = ref.placeKey == null;
    switch (action.kind) {
      case ActionKind.appPath:
      case ActionKind.appLink:
      case ActionKind.web:
        var opened = false;
        try {
          opened = await runtime.opener.open(action, values);
        } catch (error, stack) {
          // The app's path handler threw: its error is the app's
          _pathZone.handleUncaughtError(error, stack);
        }
        if (!opened) _failed(ref, 'opened nothing');
      case ActionKind.message:
        final listener = _followOn;
        final id = action.target;
        if (listener == null || id == null || !Guard.call(GuardSite.callback, null, () => listener(id, source))) {
          _failed(ref, 'no follow-on');
        }
      case ActionKind.referralInvite:
        // The share sheet takes its time: the tap doesn't wait for it
        unawaited(_share(action.target, ref));
      case ActionKind.custom:
        final held = _handlers[action.target];
        if (held == null) {
          _failed(ref, 'no handler');
        } else {
          final given = action.filled(values);
          Guard.later(() => Guard.call(GuardSite.action, null, () => _custom(held.$1, held.$2, given, ref)));
        }
      case ActionKind.close:
        break;
    }
    return popUp;
  }

  /// The app's handler, run in the zone it was registered from. Whatever it throws, now or later, is reported
  /// for the message and handed on to that zone's error handler.
  void _custom(
      Zone zone, FutureOr<void> Function(Map<String, String>) handler, Map<String, String> values, MessageRef ref) {
    void failed(Object error, StackTrace stack) {
      _failed(ref, 'custom action threw');
      zone.handleUncaughtError(error, stack);
    }

    zone.run(() {
      try {
        final result = handler(values);
        if (result is Future) result.then((_) {}, onError: failed);
      } catch (error, stack) {
        failed(error, stack);
      }
    });
  }

  Future<void> _share(String? program, MessageRef ref) async {
    var shared = false;
    try {
      final ask = invite;
      shared = ask != null && await ask(program);
    } catch (_) {
      // No link, or no share sheet: reported below
    }
    if (!shared) _failed(ref, 'no referral share');
  }

  static void _failed(MessageRef ref, String why) {
    if (MsgLog.on) MsgLog.d('${ref.messageId}: tap $why (${SkipReason.actionFailed.code})');
    Safety.note(ref, SkipReason.actionFailed);
  }
}
