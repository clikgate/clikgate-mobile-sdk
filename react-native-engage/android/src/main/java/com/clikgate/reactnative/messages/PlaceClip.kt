package com.clikgate.reactnative.messages

/**
 * What React Native lets be seen of a place's view, as a rectangle in the view's own coordinates. Arithmetic
 * only: no view is touched here, so it is tested without a phone.
 *
 * Used as: [start], then [room] and one [ancestor] for each parent that cuts, then [end]. After that [cut] says
 * whether anything cuts the view at all, and [left], [top], [right], [bottom] are the part that can be seen
 * (all zero when none of it can).
 *
 * Two rules keep a message whole:
 *  - a pixel is allowed: React Native puts a view's edges on whole pixels by where the view is, so the room a
 *    message was given can end one pixel short of the message, and that isn't a cut;
 *  - edges are rounded outwards, so a part of a pixel that can be seen is never cut off.
 */
internal class PlaceClip {
  var left = 0
    private set
  var top = 0
    private set
  var right = 0
    private set
  var bottom = 0
    private set

  /** False: nothing cuts the view, and it has no clip. */
  var cut = false
    private set

  private var l = 0.0
  private var t = 0.0
  private var r = 0.0
  private var b = 0.0

  fun start() {
    cut = false
    l = Double.NEGATIVE_INFINITY
    t = Double.NEGATIVE_INFINITY
    r = Double.POSITIVE_INFINITY
    b = Double.POSITIVE_INFINITY
  }

  /**
   * The room JavaScript gave the view ([width] by [height]) cuts a place of [placeWidth] by [placeHeight] that
   * is larger than it: a message is laid out at its own size before JavaScript has made room for it. Not when
   * the place is larger by one pixel only.
   */
  fun room(width: Int, height: Int, placeWidth: Int, placeHeight: Int) {
    if (placeWidth <= width + 1 && placeHeight <= height + 1) return
    within(0.0, 0.0, width.toDouble(), height.toDouble())
  }

  /**
   * A parent of [width] by [height] (in its own measure) that cuts what it holds. [dx], [dy]: from the view's
   * corner to the parent's, as the window has them. [scaleX], [scaleY]: how much larger the window draws the
   * view than its own measure says (the scales of the view and of everything above it, multiplied). [innerX],
   * [innerY]: the same for the view and what is between it and this parent only. A scale that is zero or not a
   * number says nothing, and the parent is left out.
   */
  fun ancestor(dx: Int, dy: Int, width: Int, height: Int, scaleX: Float, scaleY: Float, innerX: Float, innerY: Float) {
    if (!usable(scaleX) || !usable(scaleY) || !usable(innerX) || !usable(innerY)) return
    val x1 = dx / scaleX.toDouble()
    val y1 = dy / scaleY.toDouble()
    val x2 = x1 + width / innerX.toDouble()
    val y2 = y1 + height / innerY.toDouble()
    // A scale below zero turns the parent over: its far edge is then the near one
    within(minOf(x1, x2), minOf(y1, y2), maxOf(x1, x2), maxOf(y1, y2))
  }

  /** The edges on whole pixels, rounded outwards; nothing left to see is an empty rectangle at the corner. */
  fun end() {
    if (!cut) return
    left = whole(Math.floor(l))
    top = whole(Math.floor(t))
    right = whole(Math.ceil(r))
    bottom = whole(Math.ceil(b))
    if (right <= left || bottom <= top) {
      left = 0
      top = 0
      right = 0
      bottom = 0
    }
  }

  private fun within(x1: Double, y1: Double, x2: Double, y2: Double) {
    l = maxOf(l, x1)
    t = maxOf(t, y1)
    r = minOf(r, x2)
    b = minOf(b, y2)
    cut = true
  }

  private fun usable(scale: Float): Boolean = !scale.isNaN() && !scale.isInfinite() && scale != 0f

  /** A whole number of pixels no view is ever larger than. */
  private fun whole(value: Double): Int = value.coerceIn(-FAR, FAR).toInt()

  private companion object {
    const val FAR = 1.0e8
  }
}
