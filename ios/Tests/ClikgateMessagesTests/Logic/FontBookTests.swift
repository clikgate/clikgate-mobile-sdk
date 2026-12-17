import CoreText
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Every weight is drawn with exactly one of the family's files, picked by one rule, never by the system's matcher.
final class FontBookTests: XCTestCase {
    private func name(_ font: CTFont) -> String { CTFontCopyPostScriptName(font) as String }

    private func weightOnAxis(_ font: CTFont) -> Double? {
        guard let variation = CTFontCopyVariation(font) as? [NSNumber: NSNumber] else { return nil }
        return variation[NSNumber(value: 0x77676874)]?.doubleValue
    }

    /// The system font's file holds every weight, which makes it a stand-in for an app font of that kind.
    private var fileWithEveryWeight: CTFontDescriptor {
        #if canImport(UIKit)
        return CTFontCopyFontDescriptor(UIFont.systemFont(ofSize: 12) as CTFont)
        #else
        return CTFontCopyFontDescriptor(NSFont.systemFont(ofSize: 12) as CTFont)
        #endif
    }

    func testTheNearestWeightRule() {
        let have = [300, 400, 700]
        XCTAssertEqual(MsgFontBook.nearestWeight(700, in: have), 700, "the exact weight")
        XCTAssertEqual(MsgFontBook.nearestWeight(600, in: have), 700, "above 500: the next heavier")
        XCTAssertEqual(MsgFontBook.nearestWeight(800, in: have), 700, "then the next lighter")
        XCTAssertEqual(MsgFontBook.nearestWeight(350, in: [100, 400]), 100, "below 400: the next lighter")
        XCTAssertEqual(MsgFontBook.nearestWeight(200, in: have), 300, "then the next heavier")
        XCTAssertEqual(MsgFontBook.nearestWeight(500, in: have), 400, "in between: the closest")
        XCTAssertEqual(MsgFontBook.nearestWeight(450, in: [400, 500]), 500, "equally close: the heavier")
        XCTAssertEqual(MsgFontBook.nearestWeight(500, in: [400, 600]), 600, "equally close: the heavier")
        XCTAssertEqual(MsgFontBook.nearestWeight(400, in: [300, 500]), 500, "equally close: the heavier")
        XCTAssertEqual(MsgFontBook.nearestWeight(450, in: [300, 900]), 300, "in between: the closest, however far")
        XCTAssertEqual(MsgFontBook.nearestWeight(600, in: [400]), 400)
        XCTAssertEqual(MsgFontBook.nearestWeight(100, in: [900]), 900)
        XCTAssertNil(MsgFontBook.nearestWeight(400, in: []))
        // The theme resolves a weight the same way, so what is laid out is what is drawn
        XCTAssertEqual(MsgTheme.resolveWeight(450, available: [400, 500]), 500)
        XCTAssertEqual(MsgTheme.resolveWeight(600, available: []), 600, "the system font has every weight")
    }

    func testEachWeightIsDrawnWithTheFamilysOwnFaceOfThatWeight() throws {
        let fonts = MsgFontBook()
        let family = "Helvetica Neue"
        let weights = fonts.weights(of: family)
        try XCTSkipIf(weights.isEmpty, "this machine has no Helvetica Neue")
        XCTAssertEqual(weights, weights.sorted(), "lightest first")
        XCTAssertEqual(Set(weights).count, weights.count, "one face a weight")
        XCTAssertTrue(weights.contains(400) && weights.contains(700), "\(weights)")
        XCTAssertTrue(weights.allSatisfy { (100...900).contains($0) && $0 % 100 == 0 }, "\(weights)")

        let regular = name(fonts.font(MsgFontSpec(family: family, weight: 400, size: 15)))
        let bold = name(fonts.font(MsgFontSpec(family: family, weight: 700, size: 15)))
        XCTAssertEqual(regular, "HelveticaNeue")
        XCTAssertEqual(bold, "HelveticaNeue-Bold", "upright and of normal width: never the italic or the condensed face")
        XCTAssertFalse(fonts.missedFamily)

        // A weight the family doesn't have is drawn with the face the rule picks, at that face's own weight
        for wanted in stride(from: 100, through: 900, by: 100) {
            let pick = try XCTUnwrap(MsgFontBook.nearestWeight(wanted, in: weights))
            XCTAssertEqual(name(fonts.font(MsgFontSpec(family: family, weight: wanted, size: 15))),
                           name(fonts.font(MsgFontSpec(family: family, weight: pick, size: 15))), "\(wanted) draws as \(pick)")
        }
        if !weights.contains(600) {
            XCTAssertEqual(name(fonts.font(MsgFontSpec(family: family, weight: 600, size: 15))), bold, "600 is the bold file, not a thickened regular")
        }
        XCTAssertEqual(name(fonts.font(MsgFontSpec(family: family, weight: 900, size: 15))),
                       name(fonts.font(MsgFontSpec(family: family, weight: weights.last ?? 0, size: 15))), "the heaviest there is")
        // The family's name in any case, and the size asked for
        XCTAssertEqual(name(fonts.font(MsgFontSpec(family: "helvetica neue", weight: 700, size: 15))), bold)
        XCTAssertEqual(Double(CTFontGetSize(fonts.font(MsgFontSpec(family: family, weight: 700, size: 22.5)))), 22.5, accuracy: 1e-6)
    }

    func testFacesGivenOutrightAreUsedInsteadOfTheOnesFound() throws {
        let fonts = MsgFontBook()
        let family = "Helvetica Neue"
        try XCTSkipIf(fonts.weights(of: family).isEmpty, "this machine has no Helvetica Neue")
        let bold = CTFontCopyFontDescriptor(fonts.font(MsgFontSpec(family: family, weight: 700, size: 12)))
        let regular = CTFontCopyFontDescriptor(fonts.font(MsgFontSpec(family: family, weight: 400, size: 12)))

        // Told that the app's font "Brand" has two files, listed under 400 and 600
        fonts.setFaces([MsgFontFace(weight: 400, descriptor: regular), MsgFontFace(weight: 600, descriptor: bold)], family: "Brand")
        XCTAssertEqual(fonts.weights(of: "brand"), [400, 600])
        XCTAssertEqual(name(fonts.font(MsgFontSpec(family: "Brand", weight: 400, size: 15))), "HelveticaNeue")
        XCTAssertEqual(name(fonts.font(MsgFontSpec(family: "Brand", weight: 600, size: 15))), "HelveticaNeue-Bold")
        XCTAssertEqual(name(fonts.font(MsgFontSpec(family: "Brand", weight: 700, size: 15))), "HelveticaNeue-Bold", "above 500 with none heavier: the next lighter")
        XCTAssertEqual(name(fonts.font(MsgFontSpec(family: "Brand", weight: 500, size: 15))), "HelveticaNeue-Bold", "equally close: the heavier")
        XCTAssertEqual(name(fonts.font(MsgFontSpec(family: "Brand", weight: 300, size: 15))), "HelveticaNeue")
        XCTAssertFalse(fonts.missedFamily)

        // Telling it again replaces what it knew, and fonts it kept
        fonts.setFaces([MsgFontFace(weight: 400, descriptor: bold)], family: "BRAND")
        XCTAssertEqual(fonts.weights(of: "Brand"), [400])
        XCTAssertEqual(name(fonts.font(MsgFontSpec(family: "Brand", weight: 400, size: 15))), "HelveticaNeue-Bold")

        // A family with no faces at all is the system font, and noted
        fonts.setFaces([], family: "Empty")
        _ = fonts.font(MsgFontSpec(family: "Empty", weight: 400, size: 15))
        XCTAssertTrue(fonts.missedFamily)
    }

    func testAFileThatHoldsSeveralWeightsIsSetToTheWeightDrawn() throws {
        let file = fileWithEveryWeight
        try XCTSkipIf(CTFontCopyVariationAxes(CTFontCreateWithFontDescriptor(file, 12, nil)) == nil, "the system font here has no weight axis")
        let fonts = MsgFontBook()

        // One file listed under two weights, each with its place on the weight axis (as previews list them)
        fonts.setFaces([MsgFontFace(weight: 400, descriptor: file, variation: ["wght": 400]),
                        MsgFontFace(weight: 700, descriptor: file, variation: ["wght": 700])], family: "Listed")
        let regular = fonts.font(MsgFontSpec(family: "Listed", weight: 400, size: 16))
        let bold = fonts.font(MsgFontSpec(family: "Listed", weight: 700, size: 16))
        XCTAssertEqual(weightOnAxis(bold), 700)
        XCTAssertEqual(weightOnAxis(fonts.font(MsgFontSpec(family: "Listed", weight: 600, size: 16))), 700, "600 draws with the 700 entry, at 700")
        XCTAssertNotEqual(weightOnAxis(regular), 700)

        // A file found with a weight axis draws any weight between its ends at that weight, and the ends beyond
        fonts.setFaces([MsgFontFace(weight: 0, descriptor: file, weightAxis: 200...800)], family: "Ranged")
        XCTAssertEqual(fonts.weights(of: "Ranged"), [200, 300, 400, 500, 600, 700, 800])
        XCTAssertEqual(weightOnAxis(fonts.font(MsgFontSpec(family: "Ranged", weight: 600, size: 16))), 600)
        XCTAssertEqual(weightOnAxis(fonts.font(MsgFontSpec(family: "Ranged", weight: 900, size: 16))), 800)
        XCTAssertEqual(weightOnAxis(fonts.font(MsgFontSpec(family: "Ranged", weight: 100, size: 16))), 200)

        // Heavier really is wider: the axis is applied, not ignored
        let measurer = MsgCoreTextMeasurer(fonts: fonts)
        let text = "Weights are drawn as listed"
        XCTAssertGreaterThan(measurer.width(text, font: MsgFontSpec(family: "Listed", weight: 700, size: 16), letterSpacing: 0),
                             measurer.width(text, font: MsgFontSpec(family: "Listed", weight: 400, size: 16), letterSpacing: 0) + 1)
        XCTAssertEqual(measurer.width(text, font: MsgFontSpec(family: "Listed", weight: 600, size: 16), letterSpacing: 0),
                       measurer.width(text, font: MsgFontSpec(family: "Listed", weight: 700, size: 16), letterSpacing: 0), accuracy: 1e-6)
    }

    func testAFontFileIsReadAsAFace() throws {
        // Any font file of this machine will do: the face comes from the file, with the weight it is listed under
        let fonts = MsgFontBook()
        let known = fonts.font(MsgFontSpec(family: "Helvetica Neue", weight: 400, size: 12))
        let file = CTFontDescriptorCopyAttribute(CTFontCopyFontDescriptor(known), kCTFontURLAttribute) as? URL
        let url = try XCTUnwrap(file, "the font has no file")
        try XCTSkipIf(!FileManager.default.isReadableFile(atPath: url.path), "the font's file can't be read here")
        let face = try XCTUnwrap(MsgFontFace(file: url, weight: 500))
        XCTAssertEqual(face.weight, 500)
        XCTAssertTrue(face.variation.isEmpty)
        fonts.setFaces([face], family: "From a file")
        XCTAssertFalse((CTFontCopyPostScriptName(fonts.font(MsgFontSpec(family: "From a file", weight: 900, size: 14))) as String).isEmpty)
        XCTAssertFalse(fonts.missedFamily)
        XCTAssertNil(MsgFontFace(file: URL(fileURLWithPath: "/nonexistent/font.ttf"), weight: 400))
    }
}
