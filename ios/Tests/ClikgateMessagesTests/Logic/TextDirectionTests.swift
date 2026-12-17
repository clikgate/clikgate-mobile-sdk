import CoreText
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The direction a text is set in: every paragraph from its first strong character, whatever the app's, the
/// phone's or the language's direction, and a value filled into the text kept apart as a piece of its own, also
/// where a line's end cuts it.
final class TextDirectionTests: XCTestCase {
    private let left = "\u{200E}", right = "\u{200F}"
    private let arabic = "\u{645}\u{631}\u{62D}\u{628}\u{627}", hebrew = "\u{5E9}\u{5DC}\u{5D5}\u{5DD}"

    func testAParagraphIsSetFromItsFirstStrongCharacter() {
        func mark(_ paragraph: String) -> String { MsgTextBreaker.mark(of: paragraph) }
        // From the left: a Latin letter first, no letter at all, nothing
        for paragraph in ["Hello \(arabic)", "Fund your wallet", "!!!", "123", "", " ", "50% \(arabic)x".replacingOccurrences(of: arabic, with: ""),
                          "\u{1F600} Hello", "\u{4E2D}\u{6587} \(arabic)", "\u{E01}\u{E32} \(hebrew)", "\u{200E}\(arabic)"] {
            XCTAssertEqual(mark(paragraph), left, paragraph)
        }
        // From the right: a right-to-left letter first (digits, signs and spaces before it take no side)
        for paragraph in ["\(arabic) Hello", "\(hebrew) Hello", "123 \(arabic)", "\u{1F600} \(arabic) Hello", "(\(hebrew))", "\u{200F}Hello", "\u{61C}Hello",
                          "\u{7D0}\u{7D1}", "\u{FB50} x", "\u{FE8D} x", "\u{1E900} x", "\u{10840} x"] {
            XCTAssertEqual(mark(paragraph), right, paragraph)
        }
        // The numbers of the Arabic script take no side: the first letter decides
        XCTAssertEqual(mark("\u{663} items"), left)
        XCTAssertEqual(mark("\u{663} \(arabic)"), right)
        XCTAssertEqual(mark("\u{600}\u{66B}\u{66C} x"), left)
        // What stands inside an isolate (a value filled into the text) is passed over
        XCTAssertEqual(mark("\u{2068}\(arabic)\u{2069} sent you a gift"), left)
        XCTAssertEqual(mark("\u{2068}Ada\u{2069} \(arabic)"), right)
        XCTAssertEqual(mark("\u{2067}\(arabic)\u{2068}\(hebrew)\u{2069} x\u{2069} Hello"), left, "isolates nest")
        XCTAssertEqual(mark("\u{2069}\(arabic)"), right, "a closing mark without its opening one is nothing")
        XCTAssertEqual(mark("\u{2068}\(arabic)"), left, "what an unclosed isolate holds is passed over to the end")
        // The characters' own classes decide: a mark on a letter and a comma take no side, the digits of Devanagari are
        // set from the left
        XCTAssertEqual(mark("\u{301}\(arabic)"), right)
        XCTAssertEqual(mark("\u{60C} and"), left)
        XCTAssertEqual(mark("\u{967}\u{968} \(arabic)"), left)
    }

    func testEveryLineOfAParagraphIsSetInTheParagraphsDirection() throws {
        func lines(_ text: String, width: Double = 50) throws -> MsgTextLines {
            try MsgTextBreaker.lines(text, width: width, deadline: .none) { Double($0.unicodeScalars.count) * 5 }
        }
        let first = "Hello \(arabic) again \(hebrew) and more", second = "\(arabic) Hello there friend"
        let one = try lines(first), two = try lines(second)
        // The first paragraph's lines are all from the left, also the one that starts with Arabic; the second's all
        // from the right, also those that start with Latin letters
        XCTAssertEqual(one.lines, ["Hello", arabic, "again \(hebrew)", "and more"])
        XCTAssertEqual(one.marks, [left, left, left, left])
        XCTAssertEqual(two.lines, [arabic, "Hello", "there", "friend"])
        XCTAssertEqual(two.marks, [right, right, right, right])
        // In one text: each paragraph by itself, an empty line and a line of digits from the left
        let laid = try lines(first + "\n" + second + "\n\n123")
        XCTAssertEqual(laid.lines, one.lines + two.lines + ["", "123"])
        XCTAssertEqual(laid.marks, one.marks + two.marks + [left, left])
        // A text without lines has no marks, and a label's one-line measure has one a paragraph
        XCTAssertEqual(try lines(" \n ").marks, [])
        XCTAssertEqual(try lines("a\n\(arabic)", width: .infinity).marks, [left, right])
    }

    func testAValueCutByALinesEndIsKeptApartOnBothLines() {
        var open = 0
        // No value: the line after its mark
        XCTAssertEqual(MsgTextBreaker.drawn("Fund now", mark: left, open: &open), "\u{200E}Fund now")
        XCTAssertEqual(open, 0)
        // A value that starts on one line and ends on the next
        XCTAssertEqual(MsgTextBreaker.drawn("Hi \u{2068}Black", mark: left, open: &open), "\u{200E}Hi \u{2068}Black\u{2069}")
        XCTAssertEqual(open, 1)
        XCTAssertEqual(MsgTextBreaker.drawn("Friday\u{2069} sale", mark: right, open: &open), "\u{200F}\u{2068}Friday\u{2069} sale")
        XCTAssertEqual(open, 0)
        // A value on three lines; a value whole on a line; a closing mark without its opening one changes nothing
        XCTAssertEqual(MsgTextBreaker.drawn("\u{2068}one", mark: left, open: &open), "\u{200E}\u{2068}one\u{2069}")
        XCTAssertEqual(MsgTextBreaker.drawn("two", mark: left, open: &open), "\u{200E}\u{2068}two\u{2069}")
        XCTAssertEqual(MsgTextBreaker.drawn("three\u{2069} \u{2068}Ada\u{2069}\u{2069}", mark: left, open: &open),
                       "\u{200E}\u{2068}three\u{2069} \u{2068}Ada\u{2069}\u{2069}")
        XCTAssertEqual(open, 0)
    }

    /// The order CoreText draws a line's characters in (their places in the string, left to right on the screen).
    private func order(_ line: String) -> [Int] {
        let font = CTFontCreateWithName("Helvetica" as CFString, 15, nil)
        let attributes = NSDictionary(object: font, forKey: kCTFontAttributeName as NSString)
        guard let text = CFAttributedStringCreate(nil, line as CFString, attributes) else { return [] }
        var places: [Int] = []
        for run in CTLineGetGlyphRuns(CTLineCreateWithAttributedString(text)) as? [CTRun] ?? [] {
            var indices = [CFIndex](repeating: 0, count: CTRunGetGlyphCount(run))
            CTRunGetStringIndices(run, CFRangeMake(0, 0), &indices)
            places += indices
        }
        return places
    }

    func testALineIsDrawnInItsParagraphsDirectionHoweverItStarts() {
        // The second line of a left-to-right paragraph, which starts with an Arabic word and ends with "x!"
        let line = "\u{645}\u{631} x!"
        let length = line.utf16.count
        XCTAssertEqual(order(line).first, length - 1, "by itself the line would be set from the right, its last sign first")
        var open = 0
        let drawn = MsgTextBreaker.drawn(line, mark: MsgTextBreaker.mark(of: "abc " + line), open: &open)
        XCTAssertEqual(order(drawn).last, drawn.utf16.count - 1, "in its paragraph the sign is the last thing on the line")
        // And a line of a right-to-left paragraph that starts with Latin letters: its last sign stands at the left
        let other = "abc \u{645}\u{631}!"
        XCTAssertEqual(order(other).last, other.utf16.count - 1)
        let turned = MsgTextBreaker.drawn(other, mark: MsgTextBreaker.mark(of: "\u{645}\u{631} " + other), open: &open)
        XCTAssertEqual(order(turned).first, turned.utf16.count - 1)
        // The marks have no width
        let measurer = MsgCoreTextMeasurer()
        let spec = MsgFontSpec(family: nil, weight: 400, size: 15)
        for spacing in [0.0, 2.0] {
            XCTAssertEqual(measurer.width(drawn, font: spec, letterSpacing: spacing), measurer.width(line, font: spec, letterSpacing: spacing), accuracy: 0.001)
            let cut = "Hi \u{2068}Black"
            XCTAssertEqual(measurer.width(MsgTextBreaker.drawn(cut, mark: left, open: &open), font: spec, letterSpacing: spacing),
                           measurer.width(cut, font: spec, letterSpacing: spacing), accuracy: 0.001)
            open = 0
        }
    }
}
