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
    /// For each line, the mark that sets it in its paragraph's direction (``MsgTextBreaker/mark(of:)``).
    var marks: [String] = []

    var count: Int { lines.count }
    var widest: Double { widths.max() ?? 0 }
}

/// Text as every platform cleans, measures and breaks it, so a design breaks the same way on every phone. The
/// lists below are written out (never the system's own idea of spaces and letters), so every platform has the same:
/// - before layout a text is cleaned once: `\r\n`, `\r`, U+2028, U+2029 and U+0085 start a new line, a tab is a
///   space, and every other control character is dropped;
/// - a line breaks only at a break space (U+0020, U+1680, U+2000 to U+2006, U+2008 to U+200A, U+205F, U+3000); a
///   no-break space, a hyphen and everything else is a letter; break spaces at the end of a line don't count, and a
///   line break in the text starts a new line;
/// - a line holds as many whole words as fit; a word wider than the whole line is broken between clusters: never
///   before a mark, never next to a zero-width joiner, never inside a pair of regional indicators;
/// - widths are measured on the whole line, so kerning between words counts, and are never below 0.
enum MsgTextBreaker {
    static let epsilon = 0.01

    @inline(never)
    static func isBreak(_ value: UInt32) -> Bool {
        switch value {
        case 0x20, 0x1680, 0x2000...0x2006, 0x2008...0x200A, 0x205F, 0x3000: return true
        default: return false
        }
    }

    /// A character that sits on the letter before it (the list can grow).
    static func isMark(_ value: UInt32) -> Bool {
        switch value {
        case 0x300...0x36F, 0x483...0x489, 0x591...0x5BD, 0x64B...0x65F, 0xE31, 0xE34...0xE3A, 0xE47...0xE4E, 0x1AB0...0x1AFF,
             0x1DC0...0x1DFF, 0x20D0...0x20FF, 0xFE00...0xFE0F, 0xFE20...0xFE2F, 0x1F3FB...0x1F3FF, 0xE0020...0xE007F, 0xE0100...0xE01EF:
            return true
        default: return false
        }
    }

    /// The text as it is laid out: line separators become `\n`, a tab a space, other control characters go.
    @inline(never)
    static func clean(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        var afterReturn = false
        for scalar in text.unicodeScalars {
            let value = scalar.value
            defer { afterReturn = value == 0x0D }
            if value == 0x0A, afterReturn { continue }
            switch value {
            case 0x0A, 0x0D, 0x85, 0x2028, 0x2029: out.append("\n")
            case 0x09: out.append(" ")
            case 0...0x1F, 0x7F...0x9F: break
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    /// An invisible direction mark (U+200E, U+200F, U+2066 to U+2069; a placeholder's value is drawn between U+2068
    /// and U+2069): no width, no letter, no cut point.
    static func isDirection(_ value: UInt32) -> Bool { value == 0x200E || value == 0x200F || (value >= 0x2066 && value <= 0x2069) }

    /// `text` in pieces, in order: its clusters, the pieces a long word may be broken between (a letter with its
    /// marks, joined emoji, a flag; a direction mark joins the cluster it touches: an isolate opener the one after it,
    /// the others the one before it, else the other side); or (`words`) its runs of break spaces and runs of letters.
    @inline(never)
    static func pieces(_ text: String, words: Bool = false) -> [String] {
        var out: [String] = []
        var current = String.UnicodeScalarView(), waiting = String.UnicodeScalarView()
        var run = 0, last: UInt32 = 0
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if !words, isDirection(value) {
                if value >= 0x2066 && value <= 0x2068 || current.isEmpty { waiting.append(scalar) } else { current.append(scalar) }
                last = current.isEmpty ? last : value
                continue
            }
            let regional = value >= 0x1F1E6 && value <= 0x1F1FF
            let joins = words ? isBreak(value) == isBreak(last)
                : waiting.isEmpty && (last == 0x200D || value == 0x200D || isMark(value) || (regional && run % 2 == 1))
            if !joins, !current.isEmpty {
                out.append(String(current))
                current = String.UnicodeScalarView()
            }
            if !joins || current.isEmpty {
                current.append(contentsOf: waiting)
                waiting = String.UnicodeScalarView()
            }
            current.append(scalar)
            run = regional ? run + 1 : 0
            last = value
        }
        current.append(contentsOf: waiting)
        if !current.isEmpty { out.append(String(current)) }
        return out
    }

    /// The letters that get letter spacing: one per cluster that isn't only direction marks.
    static func letters(_ text: String) -> Int {
        var count = 0
        for piece in pieces(text) where !isBlank(piece, 2) { count += 1 }
        return count
    }

    /// Nothing but break spaces, line breaks and direction marks (no lines); with `kind` 1 nothing but break spaces, 2
    /// nothing but direction marks.
    @inline(never)
    static func isBlank(_ text: String, _ kind: Int = 0) -> Bool {
        for scalar in text.unicodeScalars {
            let value = scalar.value
            if !(kind == 1 ? isBreak(value) : kind == 2 ? isDirection(value) : value == 10 || isBreak(value) || isDirection(value)) { return false }
        }
        return true
    }

    /// The strong mark a line is drawn after, which sets it in its paragraph's direction however the line itself
    /// starts. A paragraph is set from its first strong character, whatever the direction of the app, the phone or
    /// the language: from the right (U+200F) when its first left-to-right or right-to-left character is a
    /// right-to-left one, from the left (U+200E) otherwise, also when it has none (the characters' own classes
    /// decide, as the Unicode rules for a paragraph's direction say). What stands inside an isolate (U+2066 to
    /// U+2068 … U+2069: a value filled into the text) is passed over.
    @inline(never)
    static func mark(of paragraph: String) -> String {
        var text = paragraph, before = ""
        // (The innermost isolates first, and one that isn't closed to the end)
        while text != before {
            before = text
            text = text.replacingOccurrences(of: "[\u{2066}-\u{2068}][^\u{2066}-\u{2069}]*(?:\u{2069}|$)", with: "", options: .regularExpression)
        }
        return text.range(of: #"^[^\p{bc=L}\p{bc=R}\p{bc=AL}]*[\p{bc=R}\p{bc=AL}]"#, options: .regularExpression) == nil ? "\u{200E}" : "\u{200F}"
    }

    /// A line as it is drawn: after its paragraph's `mark`, and with a value that a line's end cuts closed there and
    /// opened again on the next line (`open`: the values still open before the line, and after it). The marks have
    /// no width: the line is as wide as it was measured.
    @inline(never)
    static func drawn(_ line: String, mark: String, open: inout Int) -> String {
        var out = mark
        for _ in 0..<open { out += "\u{2068}" }
        out += line
        for scalar in line.unicodeScalars {
            if scalar.value >= 0x2066, scalar.value <= 0x2068 { open += 1 } else if scalar.value == 0x2069, open > 0 { open -= 1 }
        }
        for _ in 0..<open { out += "\u{2069}" }
        return out
    }

    /// The code points of `text`.
    @inline(never)
    static func length(_ text: String) -> Int {
        var count = 0
        for _ in text.unicodeScalars { count += 1 }
        return count
    }

    /// Greedy lines of a cleaned `text` at `width` (a paragraph a line at an infinite width, without break spaces at
    /// either end: a label's natural width is the widest); a text of only break spaces and line breaks has none.
    static func lines(_ text: String, width: Double, deadline: MsgDeadline, measure: (String) -> Double) throws -> MsgTextLines {
        guard !isBlank(text) else { return MsgTextLines() }
        let width = max(width, 1)
        var lines: [String] = [], marks: [String] = []
        for paragraph in text.components(separatedBy: "\n") {
            // The break spaces after the line's last word count only once a word follows them
            var line = "", gap = ""
            for token in pieces(paragraph, words: true) {
                try deadline.check()
                if isBlank(token, 1) {
                    if !line.isEmpty { gap = token }
                    continue
                }
                let candidate = line + gap + token
                gap = ""
                if measure(candidate) <= width + epsilon {
                    line = candidate
                    continue
                }
                if !line.isEmpty { lines.append(line) }
                line = ""
                // A word wider than the whole line: as many clusters a line as fit
                for piece in measure(token) > width + epsilon ? pieces(token) : [token] {
                    if !line.isEmpty, measure(line + piece) > width + epsilon {
                        lines.append(line)
                        line = ""
                    }
                    line += piece
                }
            }
            lines.append(line)
            // Every line of a paragraph is set in the paragraph's direction
            let mark = mark(of: paragraph)
            while marks.count < lines.count { marks.append(mark) }
        }
        var widths: [Double] = []
        for line in lines { widths.append(measure(line)) }
        return MsgTextLines(lines: lines, widths: widths, marks: marks)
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
        guard let found = CTFontManagerCreateFontDescriptorsFromURL(file as CFURL), CFArrayGetCount(found) > 0 else { return nil }
        self.init(weight: weight, descriptor: Self.descriptor(found, 0), variation: variation)
    }

    /// The descriptor at `index` of a list CoreText made (read from the list as it is: turning the list into a
    /// Swift array brings a copy routine of its own).
    static func descriptor(_ list: CFArray, _ index: Int) -> CTFontDescriptor {
        Unmanaged<CTFontDescriptor>.fromOpaque(CFArrayGetValueAtIndex(list, index)).takeUnretainedValue()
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
        guard index == out.count || out[index] != weight else { return }
        out.append(weight)
        var move = out.count - 1
        while move > index {
            out[move] = out[move - 1]
            move -= 1
        }
        out[index] = weight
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
        guard let found = CTFontDescriptorCreateMatchingFontDescriptors(wanted, nil) else { return [] }
        var faces: [MsgFontFace] = []
        var best = Int.max
        for index in 0..<CFArrayGetCount(found) {
            let descriptor = MsgFontFace.descriptor(found, index)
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
        return max(0, width + (letterSpacing == 0 ? 0 : letterSpacing * Double(MsgTextBreaker.letters(text))))
    }
}
