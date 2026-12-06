package com.clikgate.messages.internal.layout

/**
 * Which boxes of a laid-out frame take a tap, and the area each one answers to (layout rulebook L82 to L85). All in
 * frame units, on the frame after right-to-left mirroring; no box ever moves.
 *
 * - L82: a frame keeps at most four tappable boxes. Going from the last box to the first, a box stays tappable
 *   unless it overlaps one that stayed (the innermost and the topmost win), then the first four stay.
 * - L83: every area is at least 44 device units on each axis (`44 / scale` frame units), grown evenly.
 * - L84: an area lies inside its frame: moved, never shrunk; one as long as the frame is the frame.
 * - L85: two areas never overlap: the space between their boxes is split down the middle, on the axis with the
 *   bigger gap, from the uncut areas, so the order of the pairs never matters.
 */
internal object TapAreas {
    /** A box or an area: its block id and its rectangle. */
    class Area(@JvmField val id: String, @JvmField val x: Double, @JvmField val y: Double, @JvmField val w: Double, @JvmField val h: Double)

    /** The least tap area, in device units. */
    const val MIN_TAP = 44.0
    /** Tappable things a frame keeps, buttons included. */
    const val MAX_TAPPABLE = 4
    /** L82, L85: two rectangles overlap only when they share more than this on both axes (L64). */
    private const val OVERLAP = 0.01

    private fun overlap(a: DoubleArray, b: DoubleArray): Boolean =
        minOf(a[2], b[2]) - maxOf(a[0], b[0]) > OVERLAP && minOf(a[3], b[3]) - maxOf(a[1], b[1]) > OVERLAP

    private fun edges(b: Area) = doubleArrayOf(b.x, b.y, b.x + b.w, b.y + b.h)

    /** L82: the boxes of [candidates] (in box order) that stay tappable, in that order. */
    fun resolve(candidates: List<Area>): List<Area> {
        val kept = ArrayList<Area>()
        for (i in candidates.indices.reversed()) {
            val box = candidates[i]
            if (kept.none { overlap(edges(box), edges(it)) }) kept.add(box)
        }
        kept.reverse()
        return if (kept.size > MAX_TAPPABLE) kept.subList(0, MAX_TAPPABLE).toList() else kept
    }

    /** L83, L84 on one axis: from [low], [size] long, grown to [least], then moved inside 0..[extent]. */
    private fun grow(low: Double, size: Double, least: Double, extent: Double): DoubleArray {
        var start: Double
        var end: Double
        if (size >= least) {
            start = low
            end = low + size
        } else {
            start = low - (least - size) / 2
            end = start + least
        }
        if (end - start >= extent) return doubleArrayOf(0.0, maxOf(0.0, extent))
        if (start < 0) {
            end -= start
            start = 0.0
        } else if (end > extent) {
            start -= end - extent
            end = extent
        }
        return doubleArrayOf(start, end)
    }

    /** L83 to L85: the area of each of [boxes] (resolved, in box order) on a frame [width] by [height], drawn at [scale]. */
    fun areas(boxes: List<Area>, width: Double, height: Double, scale: Double): List<Area> {
        val least = if (scale > 0) MIN_TAP / scale else MIN_TAP
        val grown = boxes.map { b ->
            val x = grow(b.x, b.w, least, width)
            val y = grow(b.y, b.h, least, height)
            doubleArrayOf(x[0], y[0], x[1], y[1])
        }
        val cut = grown.map { it.copyOf() }
        for (i in boxes.indices) {
            for (j in i + 1 until boxes.size) {
                if (!overlap(grown[i], grown[j])) continue
                val a = edges(boxes[i])
                val b = edges(boxes[j])
                val gapX = maxOf(b[0] - a[2], a[0] - b[2])
                val gapY = maxOf(b[1] - a[3], a[1] - b[3])
                val axis = if (gapX >= gapY) 0 else 1
                // The box nearer the start of that axis, by its centre (a tie: the one listed first)
                val firstIsI = a[axis] + a[axis + 2] <= b[axis] + b[axis + 2]
                val first = if (firstIsI) i else j
                val second = if (firstIsI) j else i
                val near = edges(boxes[first])
                val far = edges(boxes[second])
                val middle = (near[axis + 2] + far[axis]) / 2
                cut[first][axis + 2] = minOf(cut[first][axis + 2], middle)
                cut[second][axis] = maxOf(cut[second][axis], middle)
            }
        }
        return boxes.mapIndexed { k, b -> Area(b.id, cut[k][0], cut[k][1], cut[k][2] - cut[k][0], cut[k][3] - cut[k][1]) }
    }
}
