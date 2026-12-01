import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A font by what the layout asks for. `family` nil: the phone's system font.
struct MsgFontSpec: Sendable {
    var family: String?
    var weight: Int
    var size: Double
}

/// Measures one line of text. The engine does its own line breaking on top of this, off the main thread.
protocol MsgTextMeasuring: Sendable {
    /// The width of `text` on one line in `font`, plus `letterSpacing` after every letter.
    func width(_ text: String, font: MsgFontSpec, letterSpacing: Double) -> Double
}

/// Text broken into lines, with each line's width.
struct MsgTextLines: Sendable {
    var lines: [String] = []
    var widths: [Double] = []

    var count: Int { lines.count }
    var widest: Double { widths.max() ?? 0 }
}

/// Line breaking, the same on every platform so a design breaks the same way on every phone:
/// - a line holds as many whole words as fit (spaces at the end of a line don't count); a line break in the text
///   starts a new line;
/// - a word wider than the whole line is broken between letters;
/// - widths are measured on the whole line, so kerning between words counts.
enum MsgTextBreaker {
    static let epsilon = 0.01
    static let maxLines = 200

    static func lines(_ text: String, width: Double, deadline: MsgDeadline, measure: (String) -> Double) throws -> MsgTextLines {
        let text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        guard text.contains(where: { !$0.isWhitespace }) else { return MsgTextLines() }
        let width = max(width, 1)
        var lines: [String] = []

        func emit(_ line: String) throws {
            guard lines.count < maxLines else { throw MsgSkipReason.limitExceeded }
            var trimmed = Substring(line)
            while let last = trimmed.last, last.isWhitespace { trimmed.removeLast() }
            lines.append(String(trimmed))
        }

        for paragraph in text.components(separatedBy: "\n") {
            var line = ""
            for token in tokens(paragraph[...]) {
                try deadline.check()
                if token.first?.isWhitespace == true {
                    if !line.isEmpty { line += token }
                    continue
                }
                let candidate = line + token
                if measure(candidate) <= width + epsilon {
                    line = candidate
                    continue
                }
                if line.contains(where: { !$0.isWhitespace }) {
                    try emit(line)
                    line = ""
                }
                if measure(String(token)) > width + epsilon {
                    let chunks = breakWord(token, width: width, measure: measure)
                    for chunk in chunks.dropLast() { try emit(chunk) }
                    line = chunks.last ?? ""
                } else {
                    line = String(token)
                }
            }
            try emit(line)
        }
        return MsgTextLines(lines: lines, widths: lines.map(measure))
    }

    /// Runs of whitespace and runs of everything else, in order.
    private static func tokens(_ paragraph: Substring) -> [Substring] {
        var out: [Substring] = []
        var start = paragraph.startIndex
        var index = start
        while index < paragraph.endIndex {
            let space = paragraph[index].isWhitespace
            var end = paragraph.index(after: index)
            while end < paragraph.endIndex, paragraph[end].isWhitespace == space { end = paragraph.index(after: end) }
            out.append(paragraph[start..<end])
            start = end
            index = end
        }
        return out
    }

    private static func breakWord(_ word: Substring, width: Double, measure: (String) -> Double) -> [String] {
        var chunks: [String] = []
        var current = ""
        for character in word {
            if !current.isEmpty, measure(current + String(character)) > width + epsilon {
                chunks.append(current)
                current = String(character)
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    /// Letters that get letter spacing: every character except combining marks.
    static func letters(_ text: String) -> Int {
        var count = 0
        for scalar in text.unicodeScalars where !(0x0300..<0x0370).contains(scalar.value) { count += 1 }
        return count
    }
}

/// One face of the app's font: the weight it is listed under and the file it is drawn from.
struct MsgFontFace {
    let weight: Int
    let descriptor: CTFontDescriptor
    /// Where this weight sits on the axes of a file that holds several weights ("wght": 700). Empty for a file
    /// with one weight.
    var variation: [String: Double] = [:]
    /// A file found in the app that holds every weight between two ends.
    var weightAxis: ClosedRange<Double>?

    /// The face read from a font file, for callers that are told each weight's file.
    init?(file: URL, weight: Int, variation: [String: Double] = [:]) {
        guard let found = CTFontManagerCreateFontDescriptorsFromURL(file as CFURL) as? [CTFontDescriptor], let first = found.first else { return nil }
        self.init(weight: weight, descriptor: first, variation: variation)
    }

    init(weight: Int, descriptor: CTFontDescriptor, variation: [String: Double] = [:], weightAxis: ClosedRange<Double>? = nil) {
        self.weight = weight
        self.descriptor = descriptor
        self.variation = variation
        self.weightAxis = weightAxis
    }
}

/// Finds the app's fonts. Thread-safe; fonts are kept, so each is looked up once.
///
/// Messages always use the app's own font (or the phone's system font), at the weights the app includes. Every
/// weight is drawn with exactly one of the family's files: the file of that weight, or the nearest one by
/// ``nearestWeight(_:in:)``. The system never picks a face for the SDK and never thickens one to imitate a bold.
/// A family the app doesn't have falls back to the system font, and ``missedFamily`` records it for "Check my
/// setup".
final class MsgFontBook: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [(spec: MsgFontSpec, font: CTFont)] = []
    private var families: [(name: String, faces: [MsgFontFace])] = []
    private var missed = false

    /// The CoreText weight for a CSS-style weight (100 to 900). Only the system font is asked for by weight.
    static func weightTrait(_ weight: Int) -> CGFloat {
        switch weight {
        case ..<150: return -0.8
        case ..<250: return -0.6
        case ..<350: return -0.4
        case ..<450: return 0
        case ..<550: return 0.23
        case ..<650: return 0.3
        case ..<750: return 0.4
        case ..<850: return 0.56
        default: return 0.62
        }
    }

    /// The weight drawn for `wanted` out of the weights there are: the exact weight; above 500 the next heavier,
    /// then the next lighter; below 400 the next lighter, then the next heavier; otherwise the closest (the heavier
    /// of two equally close). Nil when there are none.
    static func nearestWeight(_ wanted: Int, in available: [Int]) -> Int? {
        var lighter: Int?
        var heavier: Int?
        for weight in available {
            if weight == wanted { return wanted }
            if weight < wanted {
                if weight > lighter ?? Int.min { lighter = weight }
            } else if weight < heavier ?? Int.max {
                heavier = weight
            }
        }
        guard let low = lighter else { return heavier }
        guard let high = heavier else { return low }
        if wanted > 500 { return high }
        if wanted < 400 { return low }
        return wanted - low < high - wanted ? low : high
    }

    /// True when a family that was asked for isn't in the app.
    var missedFamily: Bool {
        lock.lock(); defer { lock.unlock() }
        return missed
    }

    /// Tells the book each weight's file of a family outright, instead of the faces it finds in the app.
    func setFaces(_ faces: [MsgFontFace], family: String) {
        lock.lock(); defer { lock.unlock() }
        var others: [(name: String, faces: [MsgFontFace])] = []
        for entry in families where entry.name.caseInsensitiveCompare(family) != .orderedSame { others.append(entry) }
        others.append((family, faces))
        families = others
        kept.removeAll()
    }

    /// The weights (100 to 900) the family is drawn with, lightest first; empty when the app doesn't have it.
    func weights(of family: String) -> [Int] {
        lock.lock(); defer { lock.unlock() }
        var out: [Int] = []
        for face in facesLocked(family) {
            if let axis = face.weightAxis {
                for weight in stride(from: 100, through: 900, by: 100) where axis.contains(Double(weight)) { Self.add(weight, to: &out) }
            } else {
                Self.add(face.weight, to: &out)
            }
        }
        return out
    }

    private static func add(_ weight: Int, to out: inout [Int]) {
        var index = 0
        while index < out.count, out[index] < weight { index += 1 }
        if index == out.count || out[index] != weight { out.insert(weight, at: index) }
    }

    func font(_ spec: MsgFontSpec) -> CTFont {
        lock.lock(); defer { lock.unlock() }
        for entry in kept where entry.spec.size == spec.size && entry.spec.weight == spec.weight && entry.spec.family == spec.family { return entry.font }
        let size = CGFloat(min(max(spec.size, 1), 400))
        var made: CTFont?
        if let family = spec.family, !family.isEmpty {
            made = Self.draw(spec.weight, from: facesLocked(family), size: size)
            if made == nil { missed = true }
        }
        let font = made ?? Self.system(size: size, weight: spec.weight)
        if kept.count > 96 { kept.removeAll() }
        kept.append((spec, font))
        return font
    }

    private func facesLocked(_ family: String) -> [MsgFontFace] {
        for entry in families where entry.name.caseInsensitiveCompare(family) == .orderedSame { return entry.faces }
        let found = Self.find(family)
        families.append((family, found))
        return found
    }

    /// The font of the face that ``nearestWeight(_:in:)`` picks, at that face's own weight. A file that holds
    /// every weight is set to the weight asked for (within its ends).
    private static func draw(_ wanted: Int, from faces: [MsgFontFace], size: CGFloat) -> CTFont? {
        var weights: [Int] = []
        for face in faces { weights.append(drawnWeight(wanted, face)) }
        guard let pick = nearestWeight(wanted, in: weights), let index = weights.firstIndex(of: pick) else { return nil }
        let face = faces[index]
        var descriptor = face.descriptor
        var axes = face.variation
        if face.weightAxis != nil { axes["wght"] = Double(pick) }
        for (tag, value) in axes {
            var number: UInt32 = 0
            for byte in tag.utf8 { number = number << 8 | UInt32(byte) }
            descriptor = CTFontDescriptorCreateCopyWithVariation(descriptor, NSNumber(value: number), CGFloat(value))
        }
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }

    private static func drawnWeight(_ wanted: Int, _ face: MsgFontFace) -> Int {
        guard let axis = face.weightAxis else { return face.weight }
        return Int(min(max(Double(wanted), axis.lowerBound), axis.upperBound).rounded())
    }

    /// The faces of a family among the fonts the app registered: upright ones of normal width when there are any.
    private static func find(_ family: String) -> [MsgFontFace] {
        let wanted = CTFontDescriptorCreateWithAttributes(NSDictionary(object: family, forKey: kCTFontFamilyNameAttribute as NSString))
        guard let found = CTFontDescriptorCreateMatchingFontDescriptors(wanted, nil) as? [CTFontDescriptor] else { return [] }
        var faces: [MsgFontFace] = []
        var best = Int.max
        for descriptor in found {
            let font = CTFontCreateWithFontDescriptor(descriptor, 12, nil)
            guard (CTFontCopyFamilyName(font) as String).caseInsensitiveCompare(family) == .orderedSame else { continue }
            let traits = CTFontGetSymbolicTraits(font)
            let rank = (traits.contains(.traitItalic) ? 2 : 0) + (traits.contains(.traitCondensed) || traits.contains(.traitExpanded) ? 1 : 0)
            if rank > best { continue }
            if rank < best { faces.removeAll() }
            best = rank
            let axis = weightAxis(font)
            let weight = axis == nil ? fileWeight(font) : 0
            // One face a weight, and one file that holds them all
            if faces.contains(where: { axis == nil ? $0.weight == weight : $0.weightAxis != nil }) { continue }
            faces.append(MsgFontFace(weight: weight, descriptor: descriptor, weightAxis: axis))
        }
        return faces
    }

    /// The weight a font file says it has (its OS/2 table), which is what font tools and browsers go by.
    private static func fileWeight(_ font: CTFont) -> Int {
        if let table = CTFontCopyTable(font, CTFontTableTag(kCTFontTableOS2), []) as Data?, table.count >= 6 {
            let weight = Int(table[4]) << 8 | Int(table[5])
            if (1...1000).contains(weight) { return min(900, max(100, (weight + 50) / 100 * 100)) }
        }
        let traits = CTFontCopyTraits(font) as NSDictionary
        let trait = (traits[kCTFontWeightTrait] as? NSNumber)?.doubleValue ?? 0
        var nearest = 400
        for weight in stride(from: 100, through: 900, by: 100) where abs(Double(weightTrait(weight)) - trait) < abs(Double(weightTrait(nearest)) - trait) { nearest = weight }
        return nearest
    }

    /// The ends of the weight axis of a file that holds every weight.
    private static func weightAxis(_ font: CTFont) -> ClosedRange<Double>? {
        guard let axes = CTFontCopyVariationAxes(font) as? [NSDictionary] else { return nil }
        for axis in axes where (axis[kCTFontVariationAxisIdentifierKey] as? NSNumber)?.intValue == 0x77676874 {
            guard let low = (axis[kCTFontVariationAxisMinimumValueKey] as? NSNumber)?.doubleValue,
                  let high = (axis[kCTFontVariationAxisMaximumValueKey] as? NSNumber)?.doubleValue, low < high else { return nil }
            return low...high
        }
        return nil
    }

    private static func system(size: CGFloat, weight: Int) -> CTFont {
        #if canImport(UIKit)
        return UIFont.systemFont(ofSize: size, weight: UIFont.Weight(weightTrait(weight))) as CTFont
        #elseif canImport(AppKit)
        return NSFont.systemFont(ofSize: size, weight: NSFont.Weight(weightTrait(weight))) as CTFont
        #else
        return CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
        #endif
    }
}

/// Measures with CoreText, the system's own text engine. Safe on any thread.
final class MsgCoreTextMeasurer: MsgTextMeasuring, @unchecked Sendable {
    let fonts: MsgFontBook

    init(fonts: MsgFontBook = MsgFontBook()) {
        self.fonts = fonts
    }

    func width(_ text: String, font: MsgFontSpec, letterSpacing: Double) -> Double {
        guard !text.isEmpty else { return 0 }
        let attributes = NSDictionary(object: fonts.font(font), forKey: kCTFontAttributeName as NSString)
        guard let attributed = CFAttributedStringCreate(nil, text as CFString, attributes) else { return 0 }
        let width = Double(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed), nil, nil, nil))
        guard width.isFinite else { return 0 }
        return width + (letterSpacing == 0 ? 0 : letterSpacing * Double(MsgTextBreaker.letters(text)))
    }
}
