import 'dart:typed_data';

import '../gate/compatibility.dart';
import '../gate/core.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import 'transport.dart';

export 'transport.dart';

/// The add-on's only way to the network: `/v1/sdk/inapp/...` calls on Clikgate's SDK API. Every call first asks
/// whether calls may be made at all (the add-on is awake, and the Clikgate SDK itself may call: no opt-out, no
/// missing consent, no refused key), follows no redirect, has time and size limits, and never throws. Nothing
/// about a call is logged.
///
/// A call says which app and which installation it comes from (the SDK key, the SDK's version, the
/// installation ID) and which add-on is asking, and nothing else. It never carries the identity token or the
/// customer ID the app gave the Clikgate SDK for its own customer: messages are chosen without knowing who the
/// person is. The headers are written out one by one here, and of a caller's own headers only the few named in
/// [_passes] go through, so nothing built on top can add one by mistake.
class MessageHttp {
  MessageHttp(this._core, this._transport, {bool Function()? allowed, CallLog? log})
      : _allowed = allowed,
        _log = log ?? CallLog();

  final CoreAccess _core;
  final MessageTransport _transport;
  final bool Function()? _allowed;
  final CallLog _log;

  static const String prefix = '/v1/sdk/inapp/';

  /// The headers a caller may set itself, as they are sent.
  static const List<String> _passes = [
    'If-None-Match',
    'Content-Type',
    'Clikgate-App-Language',
    'Clikgate-App-Languages',
    'Clikgate-Phone-Language',
    'Clikgate-Layout-Schema',
    'Clikgate-Layout-Blocks',
    'X-Clikgate-Check-Interval',
  ];

  static final RegExp _path = RegExp(r'^/v1/sdk/inapp/[A-Za-z0-9_-]+(/[A-Za-z0-9_-]+)*$');
  static final RegExp _checksum = RegExp(r'^[0-9a-f]{64}$');

  /// What a header may hold: printable ASCII, so no value can start a line of its own.
  static final RegExp _value = RegExp(r'^[\x20-\x7E]*$');

  /// One call. [path] starts with [prefix]. A [body] is sent as JSON unless [contentType] (or a `Content-Type`
  /// among [headers]) says what it is: a form with a picture names its own boundary. Null when no call may be
  /// made, when it didn't finish, when the answer was larger than [maxBytes] or when it sent the call elsewhere
  /// (no redirect is ever followed). Any other answer comes back with its status, 304 included.
  Future<HttpAnswer?> call(
    String method,
    String path, {
    Map<String, String> query = const {},
    List<int>? body,
    String? contentType,
    Map<String, String> headers = const {},
    int maxBytes = 1 << 20,
  }) =>
      _send(method, path, query, body, contentType, headers, maxBytes, true);

  /// The image file whose SHA-256 is [sha256], from the SDK API's own address for it: built here from the
  /// checksum and from nothing a message or a manifest says. Null unless the server had it and it is at most
  /// [maxBytes] long.
  Future<Uint8List?> asset(String sha256, int maxBytes) async {
    if (!_checksum.hasMatch(sha256)) return null;
    final answer = await _send('GET', '${prefix}assets/$sha256', const {}, null, null, const {}, maxBytes, false);
    return answer != null && answer.status == 200 ? answer.body : null;
  }

  Future<HttpAnswer?> _send(String method, String path, Map<String, String> query, List<int>? body, String? contentType,
      Map<String, String> headers, int maxBytes, bool json) async {
    if (!_path.hasMatch(path) || _allowed?.call() == false) return null;
    final ctx = await _core.context();
    // Asked again: the add-on may have been switched off while the SDK was asked
    if (ctx == null || _allowed?.call() == false) return null;
    final Uri address;
    try {
      final base = Uri.parse(ctx.apiBaseUrl.replaceFirst(RegExp(r'/+$'), '') + path);
      // Never in clear text (this device itself and non-release builds aside)
      if (const bool.fromEnvironment('dart.vm.product') && !IoTransport.reachable(base)) return null;
      address = query.isEmpty ? base : base.replace(queryParameters: query);
    } catch (_) {
      return null;
    }
    // Named one by one, never copied from a list of the SDK's: that list also carries the identity token of
    // the business's customer, and whatever the SDK adds to it later
    final out = <String, String>{
      'Clikgate-SDK-Key': ctx.sdkKey,
      'Clikgate-SDK-Version': ctx.sdkVersion,
      'Clikgate-Installation-Id': ctx.installationId,
      'Clikgate-Engage-Version': Compatibility.engage,
      'Clikgate-Engage-Requires-SDK': Compatibility.sdkMin,
    };
    final native = ctx.nativeSdkVersion;
    if (native != null) out['Clikgate-SDK-Native-Version'] = native;
    if (json) out['Accept'] = 'application/json';
    headers.forEach((name, value) {
      for (final pass in _passes) {
        if (pass.toLowerCase() == name.toLowerCase()) out[pass] = value;
      }
    });
    if (contentType != null) out['Content-Type'] = contentType;
    // A body is JSON unless the caller says what it is
    if (body != null) out['Content-Type'] ??= 'application/json; charset=utf-8';
    for (final value in out.values) {
      if (!_value.hasMatch(value)) return null;
    }
    if (!_log.take(path)) return null;
    final answer = await _transport.send(method, address, out, body, maxBytes);
    _log.answered(path, answer);
    if (answer == null || (answer.status >= 300 && answer.status < 400 && answer.status != 304)) return null;
    return answer;
  }
}

/// What the add-on's calls did in this launch, whichever part made them: when one last succeeded, whether
/// Clikgate could be reached, and the recent calls of the paths with an hourly cap. The caps are kept here, where
/// every call is made, so no fault anywhere else can loop past them: 60 version checks, 30 manifests and 240
/// preview waits in any hour.
class CallLog {
  /// When a call last succeeded, on [MsgClock.raw].
  int okAt = -(1 << 52);
  bool _down = false;

  /// Told when a call succeeds after one couldn't be made (the network is back).
  void Function()? onBack;
  final Map<String, List<int>> _recent = {};

  /// False when [path] is at its cap for the last hour; else the call is counted, unless [count] is false (a look
  /// before a call that a full cap should simply skip).
  bool take(String path, [bool count = true]) {
    final most = path.endsWith('/version') ? 60 : (path.endsWith('/preview/wait') ? 240 : (path.endsWith('/manifest') ? 30 : 0));
    if (most == 0) return true;
    final now = MsgClock.raw();
    final recent = _recent.putIfAbsent(path, () => [])..removeWhere((at) => now - at >= 3600000000);
    if (recent.length >= most) return false;
    if (count) recent.add(now);
    return true;
  }

  /// A preview wait that succeeds says nothing of the version, so it doesn't make a version check skip.
  void answered(String path, HttpAnswer? answer) {
    if (answer == null) {
      _down = true;
      return;
    }
    final status = answer.status;
    if (status != 304 && (status < 200 || status >= 300)) return;
    if (!path.endsWith('/wait')) okAt = MsgClock.raw();
    final back = onBack;
    if (_down && back != null) Guard.later(back);
    _down = false;
  }
}
