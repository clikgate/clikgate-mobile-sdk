import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show PlatformDispatcher;

import '../assets/http.dart';
import '../runtime/picture.dart';
import '../runtime/runtime.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/log.dart';

/// "Preview on my phone": a paired phone sends the dashboard a picture of the previewed message alone, with how
/// it came out here (it fits, no text is cut off, every image is drawn) and what the phone is. Only from a
/// phone that is paired with the dashboard, in a test build or in the app from the store; never from a phone
/// that isn't. Each look of a message (light or dark, text size, language, width) is sent once.
class PhonePreviews {
  PhonePreviews(this.runtime, {required this.refetch});

  final MessagesRuntime runtime;

  /// Asks for the manifest again: the message was changed in the dashboard after this phone got it.
  final void Function() refetch;

  static const Duration first = Duration(milliseconds: 600);
  static const Duration again = Duration(milliseconds: 400);
  static const int tries = 8;

  /// The largest picture the server takes.
  static const int maxBytes = 3 * 1024 * 1024;
  static const String _path = '${MessageHttp.prefix}previews';
  static final RegExp _fingerprint = RegExp(r'^[0-9a-f]{64}$');
  static final RegExp _language = RegExp(r'^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8}){0,2}$');
  static final RegExp _word = RegExp(r'[A-Za-z0-9_ ()+/-]');

  /// The looks sent, or on their way.
  final Set<String> _sent = {};

  /// Fingerprints the server said are out of date.
  final Set<String> _stale = {};

  /// The server said this phone may not send previews (it isn't paired): none for the rest of the launch.
  bool _refused = false;

  /// The showing [showId] shows the preview [messageId], whose manifest entry carries [fingerprint], in
  /// [language]. Its picture is taken once the message has settled where it is.
  void ask(String messageId, int showId, String? fingerprint, String? language) {
    if (fingerprint == null || !_fingerprint.hasMatch(fingerprint)) return;
    if (_refused || _stale.contains(fingerprint) || !runtime.gate.isPaired) return;
    _try(messageId, showId, fingerprint, language, 0, first);
  }

  void _try(String messageId, int showId, String fingerprint, String? language, int attempt, Duration wait) {
    Guard.later(() {
      unawaited(Guard.async(GuardSite.background, null, () async {
        final picture = await MessagePictures.take(runtime, showId);
        if (picture == null) {
          // A place still opening, a pop-up coming in: asked again a moment later
          if (attempt + 1 < tries) _try(messageId, showId, fingerprint, language, attempt + 1, again);
          return;
        }
        await _send(messageId, fingerprint, language, picture);
      }));
    }, wait);
  }

  Future<void> _send(String messageId, String fingerprint, String? language, MessagePicture picture) async {
    final facts = runtime.gate.current?.facts;
    final http = runtime.http;
    if (facts == null || http == null || picture.png.length > maxBytes) return;
    final views = PlatformDispatcher.instance.views;
    final screen = views.isEmpty ? picture.width : views.first.physicalSize.width / views.first.devicePixelRatio;
    final system = clean(facts.system, '.', 40);
    final device = <String, Object?>{
      'model': clean(facts.model, '.,', 80) ?? (facts.platform == 'ios' ? 'iPhone' : 'Android'),
      if (system != null) 'os_version': system,
      'screen_width': screen.round().clamp(200, 3000),
      'appearance': picture.dark ? 'dark' : 'light',
      'text_scale': picture.textScale.clamp(0.5, 4.0),
      if (language != null && language.length <= 35 && _language.hasMatch(language)) 'language': language,
    };
    final key = '$messageId$fingerprint${jsonEncode(device)}';
    if (_refused || _stale.contains(fingerprint) || !_sent.add(key)) return;
    final details = jsonEncode({
      'message_id': messageId,
      'fingerprint': fingerprint,
      'framework': 'flutter',
      'device': device,
      'checks': {
        'fits': picture.fits,
        'text_not_cut_off': picture.textNotCutOff,
        'images_loaded': picture.imagesLoaded,
      },
    });
    final random = Random.secure();
    final boundary = 'clikgate${[for (var i = 0; i < 24; i++) random.nextInt(16).toRadixString(16)].join()}';
    final body = BytesBuilder(copy: false)
      ..add(utf8.encode('--$boundary\r\nContent-Disposition: form-data; name="details"\r\n\r\n$details\r\n'))
      ..add(utf8.encode('--$boundary\r\nContent-Disposition: form-data; name="picture"; filename="message.png"\r\n'
          'Content-Type: image/png\r\n\r\n'))
      ..add(picture.png)
      ..add(utf8.encode('\r\n--$boundary--\r\n'));
    // Never from a phone that isn't paired, whatever happened since the picture was taken
    final paired = runtime.gate.isActive && runtime.gate.isPaired;
    final answer = paired
        ? await http.call('POST', _path,
            body: body.takeBytes(), contentType: 'multipart/form-data; boundary=$boundary', maxBytes: 16 * 1024)
        : null;
    final status = paired ? (answer?.status ?? 0) : 403;
    if (status >= 200 && status < 300) {
      if (MsgLog.on) MsgLog.d('phone preview sent');
    } else if (status == 409) {
      // The message was changed in the dashboard after this phone got it: the new one comes with a fresh
      // manifest, and is sent when it is drawn
      _stale.add(fingerprint);
      if (MsgLog.on) MsgLog.d('phone preview out of date: asking for the manifest again');
      refetch();
    } else if (status == 403) {
      _refused = true;
      if (MsgLog.on) MsgLog.d('phone preview refused: this phone is not paired with the dashboard');
    } else {
      // Not sent: a later drawing of the message may try again
      _sent.remove(key);
      if (MsgLog.on) MsgLog.d('phone preview not sent ($status)');
    }
  }

  /// [text] with only ASCII letters, digits, `_`, spaces, `( ) + / -` and [more] kept, at most [most] long;
  /// null when nothing is left.
  static String? clean(String text, String more, int most) {
    final out = StringBuffer();
    for (var i = 0; i < text.length && i < 400; i++) {
      final c = text[i];
      out.write(_word.hasMatch(c) || more.contains(c) ? c : ' ');
    }
    var cut = out.toString().trim();
    if (cut.length > most) cut = cut.substring(0, most).trim();
    return cut.isEmpty ? null : cut;
  }
}
