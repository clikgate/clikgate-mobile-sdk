import 'dart:async';
import 'dart:ui' show Locale;

import '../assets/gate.dart';
import '../host/back.dart';
import '../layout/model.dart';
import '../layout/styles.dart';
import '../runtime/extensions.dart';
import '../runtime/runtime.dart';
import '../runtime/values.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../trust/actions.dart';

/*
 * What the parts of the add-on that are built on its core share: the messages as they were accepted, and the
 * one way each part is asked for what it knows. The parts never call each other: everything goes through the
 * hub that holds them (features.dart), so each can be written, tested and replaced by itself.
 */

/// One message whose signature check passed. Everything that is drawn or done comes from [message], the object
/// the organisation signed: its layout, words, pictures, actions, links, schedule, trigger, format and place.
/// What the manifest says beside it ([delivery]) only decides who sees it and how often: priority, limits, the
/// conditions only a phone knows. Nothing in [delivery] is ever shown, opened or run.
class Entry {
  Entry({
    required this.ref,
    required this.message,
    required this.parsed,
    this.delivery = const {},
    this.notBeforeMs = 0,
    this.notAfterMs = 0,
    this.stamp = '',
    this.policy = const ActionPolicy(),
    this.needs = const {},
    this.story,
  });

  final MessageRef ref;

  /// A story's own layout (its circle's label and picture, and its parts); null for any other message. A story
  /// is a pop-up over the screen ([overlay]), and [parsed] holds the frames of all its parts.
  final ParsedStory? story;

  /// The signed `message` object.
  final Map<Object?, Object?> message;

  /// The manifest's entry around the signed text: `priority`, `limits`, `device_conditions`, `follow_on_only`,
  /// `starts_later`, `goal_reached_at`, `arrival_trigger`.
  final Map<Object?, Object?> delivery;

  /// The layout, read strictly once when the manifest was accepted.
  final ParsedMessage parsed;

  /// The signed start and end in milliseconds since 1970; 0 for none. Before the start and at or after the end
  /// the message is never shown, whatever anything else says.
  final int notBeforeMs;
  final int notAfterMs;

  /// Changes when the signed text does (a draft previewed again keeps its id and version).
  final String stamp;

  /// What this message's buttons may open: the organisation's settings and this message's own signed links.
  final ActionPolicy policy;

  /// The image files this phone needs for it, by asset id.
  final Map<String, AssetNeed> needs;

  String get id => ref.messageId;
  bool get preview => ref.preview;
  bool get overlay => parsed.format.overlay;

  /// The place a banner, card or carousel is made for; null for a pop-up.
  String? get place => text(message['place_key']);

  /// `{type, screen, seconds, goal_key, …}`; null: it shows when the app is opened.
  Map<Object?, Object?>? get trigger => map(message['trigger']);

  /// `app_open`, `screen_view`, `seconds_on_screen`, `goal_reached` or `link_open`; null as `app_open`.
  String? get triggerType => text(trigger?['type']);

  /// `{starts_at, ends_at, days_of_week, hours_from, hours_to, timezone}`.
  Map<Object?, Object?> get schedule => map(message['schedule']) ?? const {};

  /// `{max_per_person, per_day, per_week, stop_after_tap, …}`.
  Map<Object?, Object?> get limits => map(delivery['limits']) ?? const {};

  /// `{match: all | any, conditions: [{type, op, value}]}`: what only the phone knows of the audience.
  Map<Object?, Object?>? get conditions => map(delivery['device_conditions']);

  /// High 2, normal 1, low 0.
  int get priority => switch (delivery['priority']) { 'high' => 2, 'low' => 0, _ => 1 };

  /// It is only ever opened by another message's button.
  bool get followOnOnly => delivery['follow_on_only'] == true;
  bool get startsLater => delivery['starts_later'] == true;

  /// It shows after a link opened the app.
  bool get arrival => delivery['arrival_trigger'] == true || triggerType == 'link_open';

  /// When this person reached the goal that brings the message up; 0 when they haven't.
  int get goalAtMs => time(delivery['goal_reached_at']);

  /// The app's own values this message's words use, as its signed `variables` lists them (`source` "app"),
  /// each with the fallback the team typed; null when it uses none (the app is then never asked). Names and
  /// fallbacks only: the values stay on the phone. [limit]: the most characters of a value shown.
  LocalNames? localNames(int limit) {
    final listed = map(message['variables']);
    if (listed == null) return null;
    final fallbacks = <String, String>{};
    for (final MapEntry(:key, :value) in listed.entries) {
      final about = map(value);
      if (key is! String || about == null || about['source'] != 'app' || !variableName.hasMatch(key)) continue;
      final fallback = about['fallback'];
      fallbacks[key] = fallback is String ? fallback : '';
    }
    return fallbacks.isEmpty ? null : LocalNames(fallbacks, limit: limit);
  }

  /// The fallback the signed `variables` gives [name]; null when it lists none.
  String? variableFallback(String name) {
    final fallback = map(map(message['variables'])?[name])?['fallback'];
    return fallback is String ? fallback : null;
  }

  /// What a variable's name may be: a letter, then up to 39 letters, digits or `_`.
  static final RegExp variableName = RegExp(r'^[A-Za-z][A-Za-z0-9_]{0,39}$');

  /// A text that is there and not empty.
  static String? text(Object? value) => value is String && value.isNotEmpty ? value : null;

  static Map<Object?, Object?>? map(Object? value) => value is Map<Object?, Object?> ? value : null;

  /// An ISO 8601 time as milliseconds since 1970; 0 when it isn't one.
  static int time(Object? value) =>
      value is String ? (DateTime.tryParse(value)?.millisecondsSinceEpoch ?? 0) : 0;

  /// The strings of a list, up to [most] of them.
  static List<String> strings(Object? value, [int most = 1000]) => [
        if (value is List<Object?>)
          for (final item in value.take(most))
            if (item is String) item,
      ];
}

/// A manifest, read. Nothing in it is trusted for what a message says or does: that comes from each message's
/// own signed text. The manifest only says which messages there are for this phone, in which order and how
/// often, the organisation's settings and off switches, and the values for this person.
class Catalog {
  Catalog(Map<Object?, Object?> json, {this.entries = const []})
      : active = json['active'] == true,
        reason = Entry.text(json['reason']),
        _plain = Entry.map(json['settings']) ?? const {},
        _signed = Entry.map(json['signed_settings']) ?? const {},
        revocations = json['revocations'],
        raw = json['messages'],
        showNow = Entry.map(json['show_now']),
        limitsResetAtMs = Entry.time(json['limits_reset_at']),
        generatedAt = Entry.text(json['generated_at']) ?? '',
        values = Entry.map(json['values']) ?? const {},
        goalsDone = {
          if (json['goals_done'] case final Map<Object?, Object?> goals)
            for (final key in goals.keys)
              if (key is String) key,
          ...Entry.strings(json['goals_done']),
        };

  /// False: show nothing; [reason] says why (`paused`, `stopped`, `unavailable`, `nothing_published`).
  final bool active;
  final String? reason;

  /// The organisation's settings in force now. The manifest reader puts both forms there, never a manifest:
  /// [_signed] holds the settings its own signer signed (`settings`) and when they end by the phone's own date
  /// (`until`, in seconds since 1970), when this phone holds signed settings that passed every check. Until that
  /// end they are used whole. After it, and without any, [_plain]: the unsigned ones, as far as they still count.
  Map<Object?, Object?> get settings {
    final until = _signed['until'];
    return until is int && MsgClock.wallMs() < until * 1000 ? Entry.map(_signed['settings']) ?? _plain : _plain;
  }

  final Map<Object?, Object?> _plain;
  final Map<Object?, Object?> _signed;
  final Object? revocations;

  /// The entries as the server listed them, before any check.
  final Object? raw;

  /// What the dashboard asked this phone to show now. It means something on a paired preview phone only.
  final Map<Object?, Object?>? showNow;
  final int limitsResetAtMs;

  /// When the server made this manifest, as it wrote it: tells one manifest from the next.
  final String generatedAt;

  /// The values for this person as they came, not yet looked at: each is used only in the shape its
  /// placeholder allows.
  final Map<Object?, Object?> values;
  final Set<String> goalsDone;

  /// The messages whose signature and layout passed.
  final List<Entry> entries;

  Map<Object?, Object?> get _limits => Entry.map(settings['limits']) ?? const {};
  // At least 1, and never above the most the dashboard lets an organisation set, whatever the manifest says
  static const int maxPerDay = 50;
  static const int maxPerWeek = 200;
  static const int maxPerSession = 5;
  int get perDay => _capped(_limits['per_day'], 1, maxPerDay);
  int get perWeek => _capped(_limits['per_week'], 3, maxPerWeek);
  int get perSession => _capped(_limits['overlays_per_session'], 1, maxPerSession);
  static int _capped(Object? value, int none, int most) => value is int ? value.clamp(1, most) : none;

  /// The places that show several messages as a carousel.
  Set<String> get rotating => Entry.strings(settings['rotating_places']).toSet();
  String? get defaultLanguage => Entry.text(settings['default_language']);

  /// The most characters of a value the app gives that are shown (the organisation's setting, 60 at most).
  int get variableMaxLength {
    final most = settings['variable_max_length'];
    return most is int ? most.clamp(1, LocalValues.maxChars) : LocalValues.maxChars;
  }

  /// How far text on a design frame may grow with the phone's text size.
  double get textScaleCap {
    final cap = settings['text_scale_cap'];
    return (cap is num ? cap.toDouble() : 1.3).clamp(1.15, 1.3);
  }

  static const List<String> defaultQuiet = ['login', 'pin', 'otp', 'password', 'payment'];

  /// True on a screen where no pop-up message may appear: one the organisation listed, or one whose name
  /// holds one of the quiet words. The manifest reader lists the words that count: the built-in ones
  /// ([defaultQuiet]) with the organisation's own added, unless signed settings turned the built-in ones off.
  bool quiet(String? screen) {
    if (screen == null) return false;
    final rules = Entry.map(settings['quiet']);
    if (Entry.strings(rules?['screens']).contains(screen)) return true;
    final words = rules != null && rules.containsKey('words') ? Entry.strings(rules['words']) : defaultQuiet;
    final lowered = screen.toLowerCase();
    return words.any((word) => word.isNotEmpty && lowered.contains(word.toLowerCase()));
  }

  Entry? entry(String id) {
    for (final entry in entries) {
      if (entry.id == id) return entry;
    }
    return null;
  }
}

/// The words of one message as one person sees them.
class TextChoice {
  const TextChoice({
    required this.language,
    required this.texts,
    this.usedFallback = false,
    this.rtl = false,
    this.images = const {},
    this.values = const {},
  });

  /// The language the words are in: the name of the message's own entry they come from.
  final String language;

  /// They are not in the language the app is in, but in the one the message falls back to.
  final bool usedFallback;

  /// Text id to words, every placeholder filled in.
  final Map<String, String> texts;

  /// The language is written from the right: the layout is mirrored.
  final bool rtl;

  /// Block id to asset id, for the images that differ in this language.
  final Map<String, String> images;

  /// The values that fill placeholders in addresses and in what an action hands the app: each has passed the
  /// shape its placeholder allows, or is the message's own signed fallback text.
  final Map<String, String> values;
}

/// Languages and words: which languages the app has and which one it is in, and the words of a message for
/// this person.
abstract class TextsPart {
  /// The app's languages and the one in use, as BCP-47 codes (`en-NG`, `yo`), as the app said.
  List<String> get languages;
  String get language;

  /// The phone's own language.
  String get phoneLanguage;

  /// What the app says at setup; a null leaves that part as it is.
  void configure({List<Locale>? languages, Locale? language});

  /// The app switched language. When it differs from the one in use, [onChanged] is told.
  void setLanguage(Locale language);

  /// Told when the languages or the language in use change: messages on screen are drawn again.
  set onChanged(void Function()? listener);

  /// The app's own text for a key of its language files, in the language the app is in; null when the app
  /// gave no way to ask, or has no text for the key.
  set resolver(String? Function(String key)? resolve);

  /// The words of [entry] for this person, or null when the message has none for them (it is then not shown):
  /// no version in a language they get, or a placeholder with neither a usable value nor a signed fallback.
  /// [values] are the manifest's values for this person, not yet looked at; [goalsDone] the goals they reached.
  TextChoice? choose(Entry entry, Catalog catalog, Map<Object?, Object?> values, Set<String> goalsDone);

  /// `{languages: [...], language: "..."}` for what the app reports about itself.
  Map<String, Object?> report();
}

/// The app's look, and how each kind of block is drawn in it.
abstract class ThemePart {
  /// The colours and corner radius "Match my app" messages are drawn with.
  MessageTheme get tokens;

  /// 0: light or dark as the phone is set. 1: always light. 2: always dark.
  int get appearance;

  /// Changes whenever the theme does, so messages on screen are drawn again.
  String get stamp;

  /// Told when the theme changes.
  set onChanged(void Function()? listener);

  /// Puts the theme into the core: the painter of each kind of block, the app's font and its weights, and
  /// light or dark. Called once, when the add-on first wakes.
  void install(MessagesRuntime runtime);

  /// `{font_family, system_font, weights, colors, corner_radius, mode}` for what the app reports about itself.
  Map<String, Object?> report();
}

/// Which of the app's screens is in front.
abstract class ScreensPart {
  /// The screen in front, as the app named it (its route's name, or what it said); null when none was named.
  String? get screen;

  /// A page without a name is in front while the app names its others: pop-ups wait.
  bool get frontUnnamed;

  /// The app says which screen is in front.
  void setScreen(String? name);

  /// Follows the app's navigator for the names of its pages.
  void attach(RouteWatch routes);

  /// Told each time another screen is in front.
  set onScreen(void Function(String name)? listener);

  /// The screens seen so far (at most 500), and the screen each place was first seen on, for what the app
  /// reports about itself.
  List<String> get seen;
  Map<String, String> get places;

  /// A place came on screen.
  void placeSeen(String placeKey);
}

/// What the app registered for buttons, and carrying a tap out.
abstract class ActionsPart implements ActionPerformer {
  /// An action of the app's own that a button may run by its key.
  void register(String key, FutureOr<void> Function(Map<String, String> values) handler);

  /// The app's pages as path patterns (`/product/:id`, `/offers/*`). With any registered, a path that matches
  /// none opens the button's fallback.
  void registerPaths(List<String> patterns);

  /// The app's handler for a page named by its path; null takes it away.
  set onOpenPath(FutureOr<bool> Function(String path, Map<String, String> data)? handler);

  List<String> get customKeys;
  List<String> get paths;

  /// A button opens another message: told its id and where the tap came from.
  set onFollowOn(void Function(String messageId, ActionSource source)? listener);
}

/// What a rule looks at besides the message and the manifest.
class RuleContext {
  const RuleContext({
    required this.nowMs,
    required this.appLanguage,
    required this.phoneLanguage,
    this.appVersion,
    this.offsetOf,
    this.deviceType = 'phone',
  });

  /// `phone`, or `tablet` when the shorter side of the device's whole screen is at least 600 logical pixels.
  final String deviceType;

  /// Milliseconds since 1970 by the phone's date.
  final int nowMs;
  final String appLanguage;
  final String phoneLanguage;
  final String? appVersion;

  /// How far east of UTC the time zone [zone] (`Africa/Lagos`) is at [atMs], in seconds; null while that isn't
  /// known yet (it is asked for then, and the rules are asked again when it arrives).
  final int? Function(String zone, int atMs)? offsetOf;
}

/// The rules the phone applies itself: the schedule, and the conditions of an audience that only it knows.
abstract class RulesPart {
  /// Inside the schedule's start and end, and on an allowed day and hour in the schedule's time zone. A
  /// schedule in a time zone whose offset isn't known yet is not on.
  bool scheduled(Map<Object?, Object?> schedule, RuleContext ctx);

  /// For a schedule with allowed days or hours: the start of the next hour in its time zone, the earliest
  /// moment its answer can change. 0 for a schedule without them.
  int nextHour(Map<Object?, Object?> schedule, RuleContext ctx);

  /// The audience's conditions only the phone knows: app version, app language, phone language, phone or tablet.
  bool conditions(Map<Object?, Object?>? conditions, RuleContext ctx);
}

/// How often this person has seen and tapped each message, kept on the phone for the app's key and mode.
abstract class LedgerPart {
  /// Reads what was kept in [folder]. Until it has, nothing is blocked and nothing is counted twice.
  Future<void> open(String folder);

  /// Why [entry] may not start a showing now (a word for the debug log), or null when it may. [overlay]: it is
  /// a pop-up, which also counts against the pop-ups of this session. [showing]: it is on the screen now; the
  /// limits that count when a showing starts ("at most N times", "stop after a tap") never end that showing.
  String? blocked(Entry entry, Catalog catalog, int nowMs, {required bool overlay, bool showing = false});

  /// How often this person has seen the message.
  int count(String messageId);

  /// A view of [entry] was counted, it was tapped, or it came up as a pop-up. A preview is never recorded.
  void viewed(Entry entry, int nowMs);
  void tapped(Entry entry, int nowMs);
  void overlayShown(Entry entry, int nowMs);

  /// The dashboard reset this phone's limits at [atMs] (a paired test phone): what was recorded before goes.
  void reset(int atMs);

  /// Forgets messages that are neither in [live] nor were seen in the last 90 days.
  void forget(Set<String> live, int nowMs);

  /// Writes what changed. Never more than one write at a time.
  Future<void> save();
}

/// One thing that happened to a message, as it is reported. Internal ids, codes and counts only: never words
/// of a message, a value, an address or anything about the person.
class MessageEvent {
  const MessageEvent(
    this.type,
    this.ref, {
    required this.atMs,
    this.slideId,
    this.buttonId,
    this.actionType,
    this.linkId,
    this.detail,
    this.reason,
    this.language,
    this.usedFallback = false,
    this.visibleMs,
    this.visiblePercent,
    this.extra,
  });

  static const String view = 'inapp_view';
  static const String tap = 'inapp_tap';
  static const String dismiss = 'inapp_dismiss';
  static const String skipped = 'inapp_render_skipped';
  static const String slideView = 'inapp_slide_view';

  /// A story's part came up for the first time in a showing (its reach); the story was left before its end,
  /// on the part [slideId]; the story was watched to its end. A story sends no [dismiss].
  static const String storyPart = 'inapp_story_part_view';
  static const String storyClose = 'inapp_story_close';
  static const String storyComplete = 'inapp_story_complete';

  final String type;
  final MessageRef ref;
  final int atMs;
  final String? slideId;
  final String? buttonId;
  final String? actionType;
  final String? linkId;

  /// For a signature that didn't hold: which check failed.
  final String? detail;

  /// For a skipped render or a dismissal: its reason code.
  final String? reason;
  final String? language;
  final bool usedFallback;
  final int? visibleMs;
  final int? visiblePercent;

  /// The fields of an optional block's event (an answer, a code copied), already checked by the add-on.
  final Map<String, Object?>? extra;
}

/// Views, taps, dismissals and skipped renders on their way to Clikgate: kept on the phone while it is offline,
/// sent in small batches, each one once.
abstract class EventsPart {
  /// Reads the events still waiting in [folder] and starts sending when there is a network.
  Future<void> open(String folder);

  /// Adds [event]. A preview's events are marked as a preview's, and never counted.
  void add(MessageEvent event);

  /// Sends what is waiting now (the app goes to the background, a batch is full).
  Future<void> flush();

  /// Stops sending and keeps what is waiting (the add-on went to sleep).
  void stop();
}

/// What the app reports about itself, and "Check my setup".
abstract class SetupPart {
  /// Something the app reports changed (a new place, screen, action, path, language or theme): the report is
  /// sent a little later, once, and only when it differs from the one sent last.
  void changed();

  /// Runs "Check my setup" on this phone and sends the result with the report. Each step with whether it
  /// passed, in the order the dashboard lists them. Empty outside a test build: the store app checks nothing.
  Future<Map<String, bool>> check();
}
