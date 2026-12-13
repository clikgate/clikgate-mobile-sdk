import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart' show BuildContext, Widget;

import '../assets/gate.dart' show AssetNeed;
import '../layout/model.dart';
import '../layout/plan.dart';
import '../layout/styles.dart';
import '../safety/guard.dart';
import '../trust/actions.dart';
import 'values.dart';

/*
 * Where the rest of the add-on plugs into the safety layer and the renderer core. Everything here is called
 * inside the guard, on the screen's isolate.
 */

/// One message to draw: which one, and everything the layout engine and the action check need. Everything in
/// it comes from the message's signed text, except what is picked for this person (the language's words, the
/// values that fill placeholders) and what the app itself says (its theme).
class RenderRequest {
  const RenderRequest({
    required this.ref,
    required this.message,
    required this.texts,
    required this.policy,
    this.assets,
    this.values = const {},
    this.theme,
    this.rtl = false,
    this.goalsDone = const {},
    this.textScaleCap = RenderEnvironment.maxTextScale,
    this.look = '',
    this.images = const {},
    this.local,
  });

  /// The names in [texts] that the app itself gives values for, just before the message is drawn, with what
  /// stands in for a value it doesn't give. Null when the message lists none (the app is then never asked).
  final LocalNames? local;

  /// Block id to asset id, for the images that differ in the language shown (signed with the message, like
  /// every other image): such a block shows that image in place of its own.
  final Map<String, String> images;

  final MessageRef ref;

  /// The layout, read and checked once when the manifest was taken in.
  final ParsedMessage message;

  /// Text id to words in the language picked for this person, placeholders filled in.
  final Map<String, String> texts;

  /// What this app can open, with the message's own signed links: every action is checked against it before the
  /// message is drawn.
  final ActionPolicy policy;

  /// The signed message's `assets`: the only source of an image's checksum and size.
  final Object? assets;

  /// The values that fill placeholders in addresses at the tap (already in their accepted shapes).
  final Map<String, String> values;
  final MessageTheme? theme;
  final bool rtl;
  final Set<String> goalsDone;

  /// How far text may grow with the phone's text size (the organisation's setting, 1.15 to 1.3).
  final double textScaleCap;

  /// Whatever else decides how the same message is drawn and isn't in this request's own fields (a stamp of
  /// the theme, of a draft's edit): when it changes, a place draws the message again where it is.
  final String look;
}

/// What a place shows: one message, several as a carousel ("Show eligible messages as a carousel"), or the
/// circles of its stories.
class PlaceContent {
  const PlaceContent(this.requests, {this.rotation, this.stories});

  final List<RenderRequest> requests;

  /// How several messages rotate; null for a single message.
  final CarouselSettings? rotation;

  /// The circles of the place's stories: a place that has stories to show shows them alone, and showing them
  /// is no view of any message.
  final StoryRow? stories;
}

/// One story's circle: the story, its label in the person's language, whether the person has opened it before,
/// and its picture (stored and verified; null: the label's first letter is drawn).
class StoryCircle {
  const StoryCircle(this.ref, this.label, {this.seen = false, this.picture});

  final MessageRef ref;
  final String label;
  final bool seen;
  final AssetNeed? picture;
}

/// The circles of a place's stories, in the order they are shown (not seen first, then by priority). [open]
/// opens the story of a circle, with the rest of the row to move through.
class StoryRow {
  const StoryRow(this.circles, {required this.open, this.theme, this.rtl = false, this.textScaleCap = 1.3});

  /// A place shows at most this many stories.
  static const int most = 8;

  final List<StoryCircle> circles;
  final void Function(int index) open;

  /// The ring of a story not seen yet is in the theme's primary colour.
  final MessageTheme? theme;
  final bool rtl;

  /// How far the labels may grow with the phone's text size (the organisation's setting).
  final double textScaleCap;

  /// What decides how the row looks: the same key, the same row.
  String get key => '${[
        for (final circle in circles) '${circle.ref.key}:${circle.seen}:${circle.label}:${circle.picture?.sha256}',
      ].join('|')}~${theme?.light.first}/${theme?.dark.first}~$rtl~$textScaleCap';
}

/// Picks what each place shows. Decides audiences on the phone, schedules, limits, priority and language.
abstract class MessageSource {
  /// What the place named [placeKey] shows now; null when nothing is eligible (the place then takes no space).
  FutureOr<PlaceContent?> forPlace(String placeKey);
}

/// Where a tap came from.
class ActionSource {
  const ActionSource(this.ref, this.showId, this.frame, this.block, [this.partId]);

  /// The part of a story the tap was on; null anywhere else.
  final String? partId;

  final MessageRef ref;
  final int showId;
  final FramePlan frame;

  /// The button or tappable block tapped; null for a tap on the whole message or slide.
  final PlacedBlock? block;
}

/// Carries out a checked action.
abstract class ActionPerformer {
  /// Does what [action] says. It has passed the safety check; its placeholders are filled with
  /// `action.resolved(values)`, which checks the filled address again. Answers true when the message should
  /// close afterwards. An error here is reported as `action_failed` and never takes the message down.
  FutureOr<bool> perform(SafeAction action, Map<String, String> values, ActionSource source);
}

/// What a story's own controls can do. They may be called from a tap.
abstract class StoryControls {
  /// The next part; after the last one, the next story of the row the person hasn't seen, else the story closes.
  void next();

  /// The part before; on a story's first part, the story before it in the row.
  void previous();
  void close();
}

/// How a story is getting on: part [index] of [count] is up, [elapsedMs] of its [durationMs] gone, and its time
/// is [running] or standing still. While it runs, time goes on by the clock from [elapsedMs]: nothing ticks.
class StoryProgress {
  const StoryProgress(this.index, this.count, this.durationMs, this.elapsedMs, this.running, this.assist);

  final int index;
  final int count;
  final int durationMs;
  final int elapsedMs;
  final bool running;

  /// Parts don't move on by themselves (animations are off on the phone, or a screen reader or another way of
  /// getting around without touch is in use): next and back buttons must be on show, and reachable.
  final bool assist;
}

/// A story that is up, for whoever draws what lies over its parts.
class StoryView {
  const StoryView(this.ref, this.progress, this.controls);

  final MessageRef ref;
  final ValueListenable<StoryProgress> progress;
  final StoryControls controls;
}

/// Draws what a story shows over its parts: the progress bars, the header, the close button, and next and back
/// when [StoryProgress.assist] says so. Built inside the story's frame, in a box as wide as the part's column
/// and as tall as the window's safe area; whatever in it takes a tap is wrapped in a `StoryControl`, so a touch
/// on it is never read as a tap on the story.
abstract class StoryChrome {
  Widget build(BuildContext context, StoryView view);
}

/// Hears what happens to messages on screen, to report events. One showing has one `showId`, however often it
/// is drawn again; pop-ups and places share one counter of showings.
abstract class DisplayListener {
  void onShown(MessageRef ref, int showId) {}
  void onHidden(MessageRef ref, int showId, String reason) {}

  /// A message that is up was drawn again as it is now (another language or theme, light or dark, a new
  /// width): the same showing. Nothing was hidden and nothing new is shown.
  void onRedrawn(MessageRef ref, int showId) {}

  /// The slide of a carousel that is in front: the first one when the carousel comes up, then each one moved to.
  void onSlide(MessageRef ref, int showId, String? slideId, int index) {}

  /// A view: the message (or, with [slideId], that slide of it) was at least half visible, in front and not
  /// under a pop-up for a full second, measured by the clock. Told once per showing and slide. [visibleMs] is
  /// the time measured.
  void onViewed(MessageRef ref, int showId, String? slideId, int visibleMs, int visiblePercent) {}

  /// A button, a tappable block, or the whole message or slide, was tapped and its action is about to be
  /// carried out.
  void onTapped(SafeAction action, ActionSource source) {}

  /// Part [index] of [count] of the story [ref] came up. [first]: this showing of the story hadn't got as far
  /// before (the part's reach). No word of a story and nothing about the person is in any of these.
  void onStoryPart(MessageRef ref, int showId, String partId, int index, int count, bool first) {}

  /// The story left the screen while part [index] was up, for [reason] (`close`, `back`, `swipe`, `action`,
  /// `end`, `next`, `previous`, `gone`). [watched]: its last part had run to its end, or the person had tapped
  /// on past it. Told just before [onHidden].
  void onStoryLeft(MessageRef ref, int showId, String? partId, int index, String reason, bool watched) {}
}
