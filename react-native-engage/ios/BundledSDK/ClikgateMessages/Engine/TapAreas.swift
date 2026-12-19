import Foundation

/// Where one tappable box answers to touches: its own box, grown where the box is smaller than a finger. In
/// layout units from the surface's top-left corner.
struct MsgHitArea: Sendable {
    let box: MsgBox
    var x: Double, y: Double, w: Double, h: Double

    func holds(_ px: Double, _ py: Double) -> Bool { px >= x && px < x + w && py >= y && py < y + h }
}

/// Which boxes of a finished surface take a tap, and the area each answers to. The same arithmetic on every
/// platform, so a tap lands on the same thing everywhere:
/// - A button always takes a tap; any other block takes one when it has a tap whose action passed its check.
/// - From the last box to the first, a box stays tappable unless it overlaps one that stayed (the innermost and
///   the topmost win); of those the first four stay.
/// - An area is at least 44 points on each side: a smaller box grows evenly, is moved back inside the frame, and
///   is the whole frame on a side the frame itself is shorter than that.
/// - Two areas never overlap: where they would, each ends in the middle of the space between the two boxes.
enum MsgTapAreas {
    private typealias Edges = (x1: Double, y1: Double, x2: Double, y2: Double)
    private static let overlap = 0.01

    private static func overlaps(_ a: Edges, _ b: Edges) -> Bool {
        min(a.x2, b.x2) - max(a.x1, b.x1) > overlap && min(a.y2, b.y2) - max(a.y1, b.y1) > overlap
    }

    private static func edges(_ box: MsgBox) -> Edges { (box.x, box.y, box.x + box.w, box.y + box.h) }

    /// Of `candidates` (in box order) the ones that stay tappable, and the ids of the others.
    static func resolve(_ candidates: ContiguousArray<MsgBox>) -> (kept: ContiguousArray<MsgBox>, dropped: [String]) {
        var kept = ContiguousArray<MsgBox>()
        for box in candidates.reversed() where !kept.contains(where: { overlaps(edges(box), edges($0)) }) { kept.append(box) }
        kept.reverse()
        if kept.count > MsgLimits.maxTaps { kept.removeLast(kept.count - MsgLimits.maxTaps) }
        var dropped: [String] = []
        for box in candidates where !kept.contains(where: { $0 === box }) { dropped.append(box.id) }
        return (kept, dropped)
    }

    private static func grow(_ low: Double, _ size: Double, _ least: Double, _ extent: Double) -> (Double, Double) {
        var start = low, end = low + size
        if size < least {
            start = low - (least - size) / 2
            end = start + least
        }
        if end - start >= extent { return (0, max(0, extent)) }
        if start < 0 {
            end -= start
            start = 0
        } else if end > extent {
            start -= end - extent
            end = extent
        }
        return (start, end)
    }

    /// The area of each of `boxes` (resolved already, in box order) on a frame of `width` × `height` units drawn at
    /// `scale` points a unit.
    static func areas(_ boxes: ContiguousArray<MsgBox>, width: Double, height: Double, scale: Double) -> ContiguousArray<MsgHitArea> {
        let least = scale > 0 ? MsgLimits.minTap / scale : MsgLimits.minTap
        var grown: [[Double]] = []
        for box in boxes {
            let across = grow(box.x, box.w, least, width), down = grow(box.y, box.h, least, height)
            grown.append([across.0, down.0, across.1, down.1])
        }
        var cut = grown
        for i in boxes.indices {
            for j in boxes.indices where j > i {
                let one = grown[i], two = grown[j]
                guard overlaps((one[0], one[1], one[2], one[3]), (two[0], two[1], two[2], two[3])) else { continue }
                let a = edges(boxes[i]), b = edges(boxes[j])
                let sideways = max(b.x1 - a.x2, a.x1 - b.x2) >= max(b.y1 - a.y2, a.y1 - b.y2)
                // Along the axis with the bigger space between the boxes: the one that starts first ends at the middle
                let aLow = sideways ? a.x1 : a.y1, aHigh = sideways ? a.x2 : a.y2
                let bLow = sideways ? b.x1 : b.y1, bHigh = sideways ? b.x2 : b.y2
                let aFirst = aLow + aHigh <= bLow + bHigh
                let middle = aFirst ? (aHigh + bLow) / 2 : (bHigh + aLow) / 2
                let first = aFirst ? i : j, second = aFirst ? j : i
                let axis = sideways ? 0 : 1
                cut[first][axis + 2] = min(cut[first][axis + 2], middle)
                cut[second][axis] = max(cut[second][axis], middle)
            }
        }
        var out = ContiguousArray<MsgHitArea>()
        for (index, box) in boxes.enumerated() {
            let area = cut[index]
            out.append(MsgHitArea(box: box, x: area[0], y: area[1], w: area[2] - area[0], h: area[3] - area[1]))
        }
        return out
    }
}

extension MsgSurfaceLayout {
    /// Works out which boxes take a tap and where. `untappable`: the blocks whose tap failed its check (with
    /// `prefix` before a rotating place's ids).
    func resolveTaps(untappable: [String], prefix: String) {
        var candidates = ContiguousArray<MsgBox>()
        for box in boxes where box.kind == .button || (box.block.tap != nil && !untappable.has(prefix + box.id)) { candidates.append(box) }
        // An add-on's block has taps of its own, and decides what else takes one around it
        if MsgBlockHost.installed?.taps(self, candidates) == true { return }
        settle(candidates, candidates, [])
    }

    /// Of `candidates`, the `eligible` ones that keep their tap (the others are dropped), and where those and
    /// `parts` (boxes that take a tap that is never dropped or counted) each answer to touches.
    @_spi(ClikgateBlocks) public func settle(_ candidates: ContiguousArray<MsgBox>, _ eligible: ContiguousArray<MsgBox>, _ parts: ContiguousArray<MsgBox>) {
        let kept = MsgTapAreas.resolve(eligible).kept
        var dropped: [String] = []
        for box in candidates where !kept.contains(where: { $0 === box }) { dropped.append(box.id) }
        tapDropped = dropped
        var taking = ContiguousArray<MsgBox>()
        for box in boxes where kept.contains(where: { $0 === box }) || parts.contains(where: { $0 === box }) { taking.append(box) }
        hits = MsgTapAreas.areas(taking, width: width, height: height, scale: scale)
    }

    /// The tappable box whose area holds a point (layout units).
    func hit(_ x: Double, _ y: Double) -> MsgBox? {
        for area in hits where area.holds(x, y) { return area.box }
        return nil
    }
}

extension MsgLayout {
    /// The tappable blocks whose action fails its check with this person's values (each id behind its slide's
    /// prefix): they are drawn without a tap, and the message shows all the same.
    func untappable(policy: MsgActionPolicy, values: [String: String]?) -> [String] {
        var out: [String] = []
        func walk(_ block: MsgBlock?, _ prefix: String, _ values: [String: String]?) {
            guard let block = block else { return }
            if let tap = block.tap, (try? MsgActionSafety.check(tap, policy: policy, values: values)) == nil { out.append(prefix + block.id) }
            for child in block.children { walk(child, prefix, values) }
        }
        guard !taps.isEmpty else { return out }
        walk(root, "", values)
        walk(darkRoot, "", values)
        for slide in slides {
            walk(slide.root, slide.prefix, slide.values ?? values)
            walk(slide.darkRoot, slide.prefix, slide.values ?? values)
        }
        return out
    }
}
