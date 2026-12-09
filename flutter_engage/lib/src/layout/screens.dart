import 'engine.dart';
import 'model.dart';

/// Where a laid-out message sits in the app's window, in logical pixels from the top-left of the window's safe
/// area. It never moves a box: it says which width the frame is laid out at, where the frame is drawn, and when
/// the message scrolls.
///
/// The window is the space the app's window really has (inside the system bars and cut-outs), never the device's
/// screen: split screen, a foldable and a resizable window give what they have, and a change of it places the
/// message again.
final class Placement {
  const Placement(this.surfaceX, this.surfaceY, this.surfaceWidth, this.surfaceHeight, this.columnX, this.columnWidth,
      this.scale, this.frameX, this.frameWidth, this.contentHeight, this.viewportHeight, this.scrolls);

  /// What the format draws: the place (from 0, 0: the app places it), the sheet, the dialog, or the whole window
  /// (a full-screen message, a story part).
  final double surfaceX;
  final double surfaceY;
  final double surfaceWidth;
  final double surfaceHeight;

  /// The width the message is laid out at, and its left edge in the surface.
  final double columnX;
  final double columnWidth;

  /// The frame as drawn: logical pixels a frame unit, its left edge in the surface, its width and its whole
  /// height.
  final double scale;
  final double frameX;
  final double frameWidth;
  final double contentHeight;

  /// The part of the content on screen at once; the content scrolls inside it when [scrolls].
  final double viewportHeight;
  final bool scrolls;

  /// Content scrolls only when it is taller than its room by more than this.
  static const double scrollTolerance = 0.01;

  /// A message of [format] ([MessageFormat.fullScreen] also for a story part) in design mode [mode], whose frame
  /// is [frameHeight] frame units tall, in a window [windowWidth] by [windowHeight]. A carousel's slides are
  /// placed by [LayoutEngine.track], not here.
  static Placement of(MessageFormat format, DesignMode mode, double windowWidth, double windowHeight, double frameHeight,
      [double? placeRatio]) {
    final surface = LayoutEngine.surfaceWidth(format, windowWidth, placeRatio);
    final column = LayoutEngine.availableWidth(format, windowWidth, placeRatio);
    final scale = mode.fixedFrame ? LayoutEngine.designScale(column, mode) : 1.0;
    final drawn = mode.fixedFrame ? Limits.frameWidth * scale : column;
    final content = frameHeight * scale;
    final columnX = (surface - column) / 2;
    var surfaceX = 0.0;
    var surfaceY = 0.0;
    var viewport = _four(content);
    var scrolls = false;
    if (format.overlay) {
      final most = switch (format) {
        MessageFormat.bottomSheet => LayoutEngine.sheetMaxHeightShare * windowHeight,
        MessageFormat.dialog => windowHeight > 2 * LayoutEngine.dialogMargin ? windowHeight - 2 * LayoutEngine.dialogMargin : 0.0,
        _ => windowHeight,
      };
      scrolls = content > most + scrollTolerance;
      if (scrolls) viewport = _four(most);
      if (format == MessageFormat.bottomSheet) {
        surfaceX = (windowWidth - surface) / 2;
        surfaceY = windowHeight - viewport;
      } else if (format == MessageFormat.dialog) {
        surfaceX = (windowWidth - surface) / 2;
        surfaceY = (windowHeight - viewport) / 2;
      } else {
        // The whole window, the frame at the top of it
        viewport = _four(windowHeight);
      }
    }
    return Placement(_four(surfaceX), _four(surfaceY), _four(surface), viewport, _four(columnX), _four(column), scale,
        _four(columnX + (column - drawn) / 2), _four(drawn), _four(content), viewport, scrolls);
  }

  static double _four(double value) => (value * 10000).roundToDouble() / 10000 + 0.0;
}
