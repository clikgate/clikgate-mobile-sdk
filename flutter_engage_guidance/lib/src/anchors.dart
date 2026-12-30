import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// The shape of an anchor name (the API drops names of any other shape).
final RegExp anchorNamePattern = RegExp(r'^[a-z][a-z0-9_]{0,59}$');

/// Where an anchor is now: its frame in the window's logical coordinates, and whether any of it is on screen.
@immutable
class AnchorFrame {
  const AnchorFrame(this.rect, {required this.visible});

  final Rect rect;
  final bool visible;

  @override
  bool operator ==(Object other) => other is AnchorFrame && other.rect == rect && other.visible == visible;

  @override
  int get hashCode => Object.hash(rect, visible);

  @override
  String toString() => 'AnchorFrame($rect, visible: $visible)';
}

/// One marked widget in the tree: how to find its render box.
abstract interface class AnchorHandle {
  RenderObject? get renderObject;

  /// Where the widget is in the tree (for the overlay and the page a bubble belongs to); null once it left.
  BuildContext? get context;
}

/// The anchors currently in the widget tree, by name: what `ClikgateAnchor` marks, and nothing else. It reads no
/// text, no pixels and no other widget.
class Anchors extends ChangeNotifier {
  Anchors();

  /// The one registry `ClikgateAnchor` widgets join.
  static final Anchors instance = Anchors();

  final Map<String, List<AnchorHandle>> _byName = {};

  /// The names of the anchors in the tree now (laid out or not).
  Set<String> get names => _byName.keys.toSet();

  /// Adds a marked widget. A name of the wrong shape is never added. Listeners hear when a name appears.
  void add(String name, AnchorHandle handle) {
    if (!anchorNamePattern.hasMatch(name)) return;
    final handles = _byName.putIfAbsent(name, () => []);
    if (handles.contains(handle)) return;
    handles.add(handle);
    if (handles.length == 1) _changed();
  }

  /// Removes a marked widget. Listeners hear when the last widget of a name goes.
  void remove(String name, AnchorHandle handle) {
    final handles = _byName[name];
    if (handles == null || !handles.remove(handle)) return;
    if (handles.isEmpty) {
      _byName.remove(name);
      _changed();
    }
  }

  void _changed() {
    // Widgets join and leave while the tree is built: tell listeners after the frame, never during it
    final binding = SchedulerBinding.instance;
    if (binding.schedulerPhase == SchedulerPhase.idle) {
      notifyListeners();
    } else {
      binding.addPostFrameCallback((_) => notifyListeners());
    }
  }

  /// The tree position of the first laid-out widget named [name]; null when none is.
  BuildContext? contextOf(String name) {
    for (final handle in _byName[name] ?? const <AnchorHandle>[]) {
      final box = handle.renderObject;
      if (box is RenderBox && box.attached && box.hasSize && !box.size.isEmpty) return handle.context;
    }
    return null;
  }

  /// Where the anchor [name] is: the first of its widgets that is laid out with a size, preferring one that is on
  /// a [screen] of this size (logical pixels, origin at the top left). Null when none is laid out, attached and
  /// larger than nothing: the anchor is then "not found", and its position is never guessed.
  AnchorFrame? frame(String name, {required Size screen}) {
    AnchorFrame? found;
    for (final handle in _byName[name] ?? const <AnchorHandle>[]) {
      final box = handle.renderObject;
      if (box is! RenderBox || !box.attached || !box.hasSize || box.size.isEmpty) continue;
      final rect = MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size);
      if (rect.isEmpty || !rect.isFinite) continue;
      final frame = AnchorFrame(rect, visible: rect.overlaps(Offset.zero & screen));
      if (frame.visible) return frame;
      found ??= frame;
    }
    return found;
  }
}
