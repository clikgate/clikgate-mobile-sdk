import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show WidgetsBinding;

import '../assets/http.dart';
import '../runtime/picture.dart';
import '../runtime/runtime.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../safety/log.dart';
import 'rules.dart';

/// What a story's preview gathers part by part: each part's checks, and the first picture taken.
class _StoryChecks {
  _StoryChecks(this.messageId, this.fingerprint, this.language, this.count);

  final String messageId;
  final String fingerprint;
  final String? language;
  final int count;
  final Map<String, Map<String, bool>> parts = {};
  MessagePicture? first;
  bool done = false;
}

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

  /// The stories being previewed, by showing.
  final Map<int, _StoryChecks> _stories = {};

  /// Part [index] of [count] ([partId]) of the previewed story [messageId] came up in the showing [showId]: its
  /// picture is taken and its checks kept. Once every part has been checked, or the story leaves early
  /// ([storyLeft]), the first part's picture goes with the checks of each part; the story passes only when
  /// every part was checked and passed.
  void askPart(String messageId, int showId, String? fingerprint, String? language, String partId, int index, int count) {
    if (fingerprint == null || !_fingerprint.hasMatch(fingerprint)) return;
    if (_refused || _stale.contains(fingerprint) || !runtime.gate.isPaired) return;
    final story = _stories[showId] ??= _StoryChecks(messageId, fingerprint, language, count);
    _tryPart(story, showId, partId, index, 0, first);
  }

  /// The previewed story of the showing [showId] left the screen: what was checked of it is sent.
  void storyLeft(int showId) {
    final story = _stories.remove(showId);
    if (story != null) unawaited(Guard.async(GuardSite.background, null, () => _finish(story)));
  }

  void _tryPart(_StoryChecks story, int showId, String partId, int index, int attempt, Duration wait) {
    Guard.later(() {
      unawaited(Guard.async(GuardSite.background, null, () async {
        // Only while that part is the one up: a picture of another part says nothing of this one
        final up = runtime.stories.shown.value;
        if (story.done || up == null || up.showId != showId || up.part != index) return;
        final picture = await MessagePictures.take(runtime, showId);
        if (story.done) return;
        if (picture == null) {
          if (attempt + 1 < tries) _tryPart(story, showId, partId, index, attempt + 1, again);
          return;
        }
        story.parts[partId] = _checks(picture);
        story.first ??= picture;
        if (story.parts.length < story.count) return;
        _stories.remove(showId);
        await _finish(story);
      }));
    }, wait);
  }

  Future<void> _finish(_StoryChecks story) async {
    final picture = story.first;
    if (story.done || picture == null) return;
    story.done = true;
    final passed = story.parts.length >= story.count && story.parts.values.every((checks) => !checks.containsValue(false));
    await _send(story.messageId, story.fingerprint, story.language, picture, parts: story.parts, passed: passed);
  }

  static Map<String, bool> _checks(MessagePicture picture) => {
        'fits': picture.fits,
        'text_not_cut_off': picture.textNotCutOff,
        'images_loaded': picture.imagesLoaded,
      };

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

  /// Sends [picture] with its checks; for a story, with each part's checks ([parts]), the whole passing only when
  /// [passed].
  Future<void> _send(String messageId, String fingerprint, String? language, MessagePicture picture,
      {Map<String, Map<String, bool>>? parts, bool passed = true}) async {
    final facts = runtime.gate.current?.facts;
    final http = runtime.http;
    if (facts == null || http == null || picture.png.length > maxBytes) return;
    final views = WidgetsBinding.instance.platformDispatcher.views;
    final screen = views.isEmpty ? picture.width : views.first.physicalSize.width / views.first.devicePixelRatio;
    final window = views.isEmpty ? null : views.first.physicalSize;
    final system = clean(facts.system, '.', 40);
    final device = <String, Object?>{
      'model': clean(facts.model, '.,', 80) ?? (facts.platform == 'ios' ? 'iPhone' : 'Android'),
      if (system != null) 'os_version': system,
      'screen_width': screen.round().clamp(200, 3000),
      'appearance': picture.dark ? 'dark' : 'light',
      'text_scale': picture.textScale.clamp(0.5, 4.0),
      if (language != null && language.length <= 35 && _language.hasMatch(language)) 'language': language,
      // A phone or a tablet (its whole screen), and how it was held
      'device_type': Rules.deviceType(),
      'orientation': window != null && window.width > window.height ? 'landscape' : 'portrait',
    };
    final key = '$messageId$fingerprint${jsonEncode(device)}${parts?.keys.join(',') ?? ''}';
    if (_refused || _stale.contains(fingerprint) || !_sent.add(key)) return;
    final details = jsonEncode({
      'message_id': messageId,
      'fingerprint': fingerprint,
      'framework': 'flutter',
      'device': device,
      'checks': passed ? _checks(picture) : const {'fits': false, 'text_not_cut_off': false, 'images_loaded': false},
      if (parts != null)
        'parts': [
          for (final part in parts.entries) {'part_id': part.key, 'checks': part.value},
        ],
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
