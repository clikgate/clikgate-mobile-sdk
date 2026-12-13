import 'dart:math' as math;

import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import '../runtime/extensions.dart';
import '../runtime/runtime.dart';
import '../safety/clock.dart';
import '../safety/guard.dart';
import '../view/guarded.dart';
import 'host.dart';

/// What a story's header says: the app's name, the story's label, and whether they are written from the right.
typedef StoryTitle = ({String app, String label, bool rtl});

/// What a story shows over its parts: a bar for each part (the one that is up filling as its time goes), the
/// app's name and the story's label over a shade that keeps them readable on any part, a close button, and
/// next and back buttons while parts don't move on by themselves. Every control is 48 across, a button with a
/// name for a screen reader, reached by a keyboard too, and sits inside the part's column.
///
/// The bars are drawn from what the story says of its time alone ([StoryProgress]): the part's bar moves from
/// where its time stands to its end while the time runs, and stands still when it doesn't. Nothing asks for
/// frames while the story stands still, so nothing runs in the background.
class StoryHeader implements StoryChrome {
  StoryHeader(this.runtime, this.title);

  final MessagesRuntime runtime;

  /// The words of the header of the story [ref]; null leaves them out.
  final StoryTitle? Function(MessageRef ref) title;

  static const double button = 48;
  static const double height = 72;
  static const double bar = 3;
  static const double barTop = 8;
  static const double side = 8;
  static const double gap = 4;

  @override
  Widget build(BuildContext context, StoryView view) =>
      _Header(runtime: runtime, view: view, title: Guard.run<StoryTitle?>(GuardSite.callback, null, null, () => title(view.ref)));
}

class _Header extends StatefulWidget {
  const _Header({required this.runtime, required this.view, required this.title});

  final MessagesRuntime runtime;
  final StoryView view;
  final StoryTitle? title;

  @override
  State<_Header> createState() => _HeaderState();
}

class _HeaderState extends State<_Header> with SingleTickerProviderStateMixin, GuardedState<_Header> {
  /// How much of the bar of the part that is up is filled.
  late final AnimationController _share =
      AnimationController(vsync: this, animationBehavior: AnimationBehavior.preserve);
  StoryProgress? _told;

  StoryView get _view => widget.view;

  /// The story's own session, when the controls are the story's.
  MessageSession? get _session {
    final controls = _view.controls;
    return controls is StoryShowing ? controls.session : null;
  }

  @override
  void initState() {
    super.initState();
    _view.progress.addListener(_progress);
    _progress();
  }

  @override
  void didUpdateWidget(_Header oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.view.progress, _view.progress)) return;
    oldWidget.view.progress.removeListener(_progress);
    _view.progress.addListener(_progress);
    _progress();
  }

  @override
  void dispose() {
    // (A story's progress may have been let go already: taking a listener off is allowed then)
    Guard.release(() => _view.progress.removeListener(_progress));
    _share.dispose();
    super.dispose();
  }

  /// The story's time moved on, stopped or started: the bar of the part that is up follows, from where it is.
  void _progress() => safely(() {
        final now = _view.progress.value;
        final share = now.durationMs <= 0 ? 0.0 : (now.elapsedMs / now.durationMs).clamp(0.0, 1.0);
        _share.stop();
        _share.value = share;
        if (now.running && share < 1) {
          _share.animateTo(1, duration: Duration(milliseconds: math.max(1, now.durationMs - now.elapsedMs)));
        }
        if (_told?.index != now.index || _told?.count != now.count || _told?.assist != now.assist) update(() {});
        _told = now;
      }, _session);

  void _do(void Function() action) => Guard.call(GuardSite.touch, _session, action);

  @override
  Widget build(BuildContext context) {
    final now = _view.progress.value;
    final title = widget.title;
    final words = widget.runtime.words;
    final family = widget.runtime.meter.family;
    final controls = _view.controls;
    Widget body = Stack(children: [
      // The bars and the words are drawn for the eye: the controls are what a screen reader reaches
      Positioned(
        top: 0,
        left: 0,
        right: 0,
        height: StoryHeader.height,
        child: ExcludeSemantics(
          child: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x59000000), Color(0x00000000)],
              ),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(StoryHeader.side, StoryHeader.barTop, StoryHeader.side, 0),
                child: SizedBox(height: StoryHeader.bar, child: _bars(now)),
              ),
              if (title != null)
                SizedBox(
                  height: StoryHeader.button,
                  child: Padding(
                    padding: const EdgeInsetsDirectional.only(start: StoryHeader.side, end: StoryHeader.button),
                    child: Row(children: [
                      Flexible(child: _words(title.app, FontWeight.w600, const Color(0xFFFFFFFF), family)),
                      const SizedBox(width: 2 * StoryHeader.gap),
                      Flexible(flex: 2, child: _words(title.label, FontWeight.w400, const Color(0xCCFFFFFF), family)),
                    ]),
                  ),
                ),
            ]),
          ),
        ),
      ),
      PositionedDirectional(
        top: StoryHeader.barTop + StoryHeader.bar,
        end: 0,
        child: _control(words['close'] ?? 'Close', () => _do(controls.close), const _Cross()),
      ),
      if (now.assist) ...[
        PositionedDirectional(
          start: 0,
          top: 0,
          bottom: 0,
          child: Center(
            child: _control(words['previous_part'] ?? 'Back', () => _do(controls.previous), const _Chevron(false)),
          ),
        ),
        PositionedDirectional(
          end: 0,
          top: 0,
          bottom: 0,
          child: Center(child: _control(words['next_part'] ?? 'Next', () => _do(controls.next), const _Chevron(true))),
        ),
      ],
    ]);
    if (title != null) body = Directionality(textDirection: title.rtl ? TextDirection.rtl : TextDirection.ltr, child: body);
    final session = _session;
    return session == null ? body : GuardScope(session: session, child: body);
  }

  /// One bar for each part: those before the one that is up full, the one that is up filling as its time goes.
  Widget _bars(StoryProgress now) => Row(children: [
        for (var k = 0; k < now.count; k++) ...[
          if (k > 0) const SizedBox(width: StoryHeader.gap),
          Expanded(
            child: ClipRRect(
              borderRadius: const BorderRadius.all(Radius.circular(StoryHeader.bar / 2)),
              child: ColoredBox(
                color: const Color(0x66FFFFFF),
                child: k < now.index
                    ? const SizedBox.expand(child: ColoredBox(color: Color(0xFFFFFFFF)))
                    : k > now.index
                        ? const SizedBox.expand()
                        : AnimatedBuilder(
                            animation: _share,
                            builder: (_, __) => FractionallySizedBox(
                              alignment: AlignmentDirectional.centerStart,
                              widthFactor: _share.value,
                              heightFactor: 1,
                              child: const ColoredBox(color: Color(0xFFFFFFFF)),
                            ),
                          ),
              ),
            ),
          ),
        ],
      ]);

  static Widget _words(String text, FontWeight weight, Color colour, String? family) => Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textScaler: TextScaler.noScaling,
        style: TextStyle(inherit: false, fontFamily: family, fontSize: 14, height: 1.2, fontWeight: weight, color: colour),
      );

  /// Close, next or back: a mark on a round shade, in a target 48 across. A touch on it is the control's, never
  /// a tap on the story.
  static Widget _control(String label, void Function() onTap, Widget mark) => StoryControl(
        child: Semantics(
          container: true,
          button: true,
          label: label,
          onTap: onTap,
          excludeSemantics: true,
          child: Focus(
            includeSemantics: false,
            onKeyEvent: (_, event) {
              if (event is! KeyDownEvent || !_keys.contains(event.logicalKey)) return KeyEventResult.ignored;
              onTap();
              return KeyEventResult.handled;
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: onTap,
              child: SizedBox(
                width: StoryHeader.button,
                height: StoryHeader.button,
                child: Center(
                  child: SizedBox(
                    width: 32,
                    height: 32,
                    child: DecoratedBox(
                      decoration: const BoxDecoration(color: Color(0x66000000), shape: BoxShape.circle),
                      child: Center(child: mark),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  static final Set<LogicalKeyboardKey> _keys = {
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.space,
    LogicalKeyboardKey.select,
  };
}

/// A line of the controls' marks: white, 2 thick, round at its ends.
class _Line extends StatelessWidget {
  const _Line(this.length, this.turns);

  final double length;
  final double turns;

  @override
  Widget build(BuildContext context) => Transform.rotate(
        angle: turns * 2 * math.pi,
        child: SizedBox(
          width: length,
          height: 2,
          child: const DecoratedBox(
            decoration: BoxDecoration(color: Color(0xFFFFFFFF), borderRadius: BorderRadius.all(Radius.circular(1))),
          ),
        ),
      );
}

class _Cross extends StatelessWidget {
  const _Cross();

  @override
  Widget build(BuildContext context) => const Stack(alignment: Alignment.center, children: [_Line(14, 1 / 8), _Line(14, -1 / 8)]);
}

/// A chevron that points the way its button goes, mirrored for a language written from the right.
class _Chevron extends StatelessWidget {
  const _Chevron(this.forward);

  final bool forward;

  @override
  Widget build(BuildContext context) {
    final mirrored = Directionality.maybeOf(context) == TextDirection.rtl;
    final right = forward != mirrored;
    final lean = right ? 1.0 : -1.0;
    return SizedBox(
      width: 12,
      height: 12,
      child: Stack(alignment: Alignment.center, children: [
        Transform.translate(offset: Offset(0, -2.5), child: _Line(8, lean / 8)),
        Transform.translate(offset: Offset(0, 2.5), child: _Line(8, -lean / 8)),
      ]),
    );
  }
}
