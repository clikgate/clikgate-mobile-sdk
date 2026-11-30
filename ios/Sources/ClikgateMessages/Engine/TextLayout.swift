import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A font by what the layout asks for. `family` nil: the phone's system font.
struct MsgFontSpec: Hashable, Sendable {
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

        for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = ""
            for token in tokens(paragraph) {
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

/// Finds the app's fonts. Thread-safe; fonts are kept, so each is looked up once.
///
/// Messages always use the app's own font (or the phone's system font), at the weights the app includes. A family
/// the app doesn't have falls back to the system font, and ``missedFamily`` records it for "Check my setup".
final class MsgFontBook: @unchecked Sendable {
    private let lock = NSLock()
    private var fonts: [MsgFontSpec: CTFont] = [:]
    private var missed = false

    /// The CoreText weight for a CSS-style weight (100 to 900).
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

    /// True when a family that was asked for isn't in the app.
    var missedFamily: Bool {
        lock.lock(); defer { lock.unlock() }
        return missed
    }

    func font(_ spec: MsgFontSpec) -> CTFont {
        lock.lock(); defer { lock.unlock() }
        if let found = fonts[spec] { return found }
        let size = CGFloat(min(max(spec.size, 1), 400))
        var made: CTFont?
        if let family = spec.family, !family.isEmpty {
            let attributes: [CFString: Any] = [
                kCTFontFamilyNameAttribute: family,
                kCTFontTraitsAttribute: [kCTFontWeightTrait: Self.weightTrait(spec.weight)],
            ]
            let candidate = CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes(attributes as CFDictionary), size, nil)
            if (CTFontCopyFamilyName(candidate) as String).caseInsensitiveCompare(family) == .orderedSame {
                made = candidate
            } else {
                missed = true
            }
        }
        let font = made ?? Self.system(size: size, weight: spec.weight)
        if fonts.count > 96 { fonts.removeAll() }
        fonts[spec] = font
        return font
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
        let attributes = [kCTFontAttributeName: fonts.font(font)] as CFDictionary
        guard let attributed = CFAttributedStringCreate(nil, text as CFString, attributes) else { return 0 }
        let width = Double(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed), nil, nil, nil))
        guard width.isFinite else { return 0 }
        return width + (letterSpacing == 0 ? 0 : letterSpacing * Double(MsgTextBreaker.letters(text)))
    }
}
