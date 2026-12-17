import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

final class ImageDecoderTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        super.setUp()
        MsgFault.disarmAll()
        folder = TestFiles.folder(self)
    }

    override func tearDown() {
        MsgFault.disarmAll()
        super.tearDown()
    }

    func testTheSizeIsReadFromTheHeader() throws {
        let file = TestImages.file(in: folder, width: 640, height: 320)
        let size = try MsgImageDecoder.pixelSize(file.url)
        XCTAssertEqual(size.width, 640)
        XCTAssertEqual(size.height, 320)
    }

    func testALargeImageIsDecodedAtTheSizeItIsShownNeverInFull() throws {
        let file = TestImages.file(in: folder, width: 2_160, height: 1_080)
        let decoder = MsgImageDecoder()
        let shown = try decoder.decode(file.url, checksum: file.sha256, boxWidth: 656, boxHeight: 328, fit: .cover)
        XCTAssertEqual(shown.pixelWidth, 656)
        XCTAssertEqual(shown.pixelHeight, 328)
        XCTAssertEqual(shown.bytes, 656 * 328 * 4)
        XCTAssertLessThan(shown.bytes, 2_160 * 1_080 * 4 / 8)
        XCTAssertEqual(decoder.budget.usedBytes, shown.bytes)
    }

    func testCoverFillsTheBoxAndContainFitsInsideIt() {
        // A 1000 × 500 picture in a 200 × 200 box
        XCTAssertEqual(MsgImageDecoder.decodeSide(width: 1_000, height: 500, boxWidth: 200, boxHeight: 200, fit: .cover), 400)
        XCTAssertEqual(MsgImageDecoder.decodeSide(width: 1_000, height: 500, boxWidth: 200, boxHeight: 200, fit: .contain), 200)
        // Never larger than the file, never larger than the decode limit
        XCTAssertEqual(MsgImageDecoder.decodeSide(width: 100, height: 50, boxWidth: 900, boxHeight: 900, fit: .cover), 100)
        XCTAssertEqual(MsgImageDecoder.decodeSide(width: 4_000, height: 4_000, boxWidth: 9_000, boxHeight: 9_000, fit: .cover), MsgLimits.maxDecodedSide)
    }

    func testASmallImageIsNeverScaledUp() throws {
        let file = TestImages.file(in: folder, width: 40, height: 20)
        let shown = try MsgImageDecoder().decode(file.url, checksum: file.sha256, boxWidth: 800, boxHeight: 400, fit: .cover)
        XCTAssertEqual(shown.pixelWidth, 40)
        XCTAssertEqual(shown.pixelHeight, 20)
    }

    func testJpegIsDecodedToo() throws {
        let file = TestImages.file(in: folder, width: 800, height: 600, type: "public.jpeg")
        let shown = try MsgImageDecoder().decode(file.url, checksum: file.sha256, boxWidth: 200, boxHeight: 150, fit: .contain)
        XCTAssertEqual(shown.pixelWidth, 200)
        XCTAssertEqual(shown.pixelHeight, 150)
    }

    func testPicturesAsTheApiEncodesThemDecode() throws {
        // WebP for opaque pictures, PNG for ones with transparency (ImageIO reads WebP from iOS 14 and macOS 11)
        for (name, width, height) in [("picture.webp", 240, 120), ("picture.png", 120, 120)] {
            let data = try TestFiles.fixture(name)
            let url = folder.appendingPathComponent(name)
            try data.write(to: url)
            let size = try MsgImageDecoder.pixelSize(url)
            XCTAssertEqual(size.width, width, name)
            XCTAssertEqual(size.height, height, name)
            let shown = try MsgImageDecoder().decode(url, checksum: name, boxWidth: width / 2, boxHeight: height / 2, fit: .cover)
            XCTAssertEqual(shown.pixelWidth, width / 2, name)
            // The same file with its last bytes missing is refused, although ImageIO would draw most of it
            try data.dropLast(7).write(to: url)
            XCTAssertThrowsError(try MsgImageDecoder.pixelSize(url), name) {
                XCTAssertTrue([.imageDecodeFailed, .imageFormatUnsupported].contains($0 as? MsgSkipReason), "\(name): \($0)")
            }
        }
    }

    func testOtherFormatsAndAnimationsAreRefusedBeforeAnythingIsDecoded() {
        let decoder = MsgImageDecoder()
        let tiff = TestImages.file(in: folder, width: 50, height: 50, type: "public.tiff")
        XCTAssertThrowsError(try decoder.decode(tiff.url, checksum: tiff.sha256, boxWidth: 50, boxHeight: 50, fit: .cover)) {
            XCTAssertEqual($0 as? MsgSkipReason, .imageFormatUnsupported)
        }
        let animated = TestImages.file(in: folder, width: 50, height: 50, type: "com.compuserve.gif", frames: 3)
        XCTAssertThrowsError(try decoder.decode(animated.url, checksum: animated.sha256, boxWidth: 50, boxHeight: 50, fit: .cover)) {
            XCTAssertEqual($0 as? MsgSkipReason, .imageFormatUnsupported)
        }
        XCTAssertEqual(decoder.budget.usedBytes, 0)
    }

    func testBrokenFilesAreRefusedWithoutACrash() throws {
        let decoder = MsgImageDecoder()
        let good = TestImages.data(width: 300, height: 200)
        let cases: [(String, Data)] = [
            ("empty", Data()), ("text", Data("<html>not an image</html>".utf8)), ("cut short", good.prefix(good.count / 3)),
            ("header only", good.prefix(24)), ("noise", Data((0..<4_096).map { UInt8(($0 * 37) & 0xFF) })),
            ("damaged in the middle", good.prefix(60) + Data(count: 200) + good.dropFirst(260)),
        ]
        for (name, data) in cases {
            let url = folder.appendingPathComponent(name.replacingOccurrences(of: " ", with: "-"))
            try data.write(to: url)
            XCTAssertThrowsError(try decoder.decode(url, checksum: name, boxWidth: 100, boxHeight: 100, fit: .cover), name) { error in
                XCTAssertTrue([.imageDecodeFailed, .imageFormatUnsupported].contains(error as? MsgSkipReason), "\(name): \(error)")
            }
        }
        XCTAssertThrowsError(try decoder.decode(folder.appendingPathComponent("missing"), checksum: "x", boxWidth: 10, boxHeight: 10, fit: .cover))
        XCTAssertEqual(decoder.budget.usedBytes, 0, "nothing stays reserved after a failure")
    }

    func testImagesWithTooManyPixelsAreRefusedFromTheHeaderAlone() {
        let decoder = MsgImageDecoder()
        // 3000 × 3000 = 9 megapixels: over the limit, though each side is within it
        let many = TestImages.file(in: folder, width: 3_000, height: 3_000)
        XCTAssertThrowsError(try decoder.decode(many.url, checksum: many.sha256, boxWidth: 100, boxHeight: 100, fit: .cover)) {
            XCTAssertEqual($0 as? MsgSkipReason, .imageTooLarge)
        }
        let long = TestImages.file(in: folder, width: MsgLimits.maxSourceSide + 1, height: 8)
        XCTAssertThrowsError(try MsgImageDecoder.pixelSize(long.url)) { XCTAssertEqual($0 as? MsgSkipReason, .imageTooLarge) }
        XCTAssertEqual(decoder.budget.usedBytes, 0)
    }

    func testABoxWithNoSizeIsRefused() {
        let file = TestImages.file(in: folder, width: 10, height: 10)
        XCTAssertThrowsError(try MsgImageDecoder().decode(file.url, checksum: file.sha256, boxWidth: 0, boxHeight: 10, fit: .cover))
    }

    func testMemoryIsGivenBackWhenTheImageIsLetGo() throws {
        let file = TestImages.file(in: folder, width: 400, height: 400)
        let decoder = MsgImageDecoder(recentLimit: 0)
        var image: MsgDecodedImage? = try decoder.decode(file.url, checksum: file.sha256, boxWidth: 400, boxHeight: 400, fit: .cover)
        XCTAssertEqual(decoder.budget.usedBytes, 400 * 400 * 4)
        XCTAssertNotNil(image)
        image = nil
        XCTAssertEqual(decoder.budget.usedBytes, 0)
    }

    func testTheSameImageAtTheSameSizeIsDecodedOnce() throws {
        let file = TestImages.file(in: folder, width: 400, height: 400)
        let decoder = MsgImageDecoder()
        let first = try decoder.decode(file.url, checksum: file.sha256, boxWidth: 200, boxHeight: 200, fit: .cover)
        let second = try decoder.decode(file.url, checksum: file.sha256, boxWidth: 200, boxHeight: 200, fit: .cover)
        XCTAssertTrue(first === second)
        XCTAssertEqual(decoder.budget.usedBytes, 200 * 200 * 4)
        let other = try decoder.decode(file.url, checksum: file.sha256, boxWidth: 100, boxHeight: 100, fit: .cover)
        XCTAssertFalse(first === other)
    }

    func testDecodingStopsAtTheMemoryBudget() throws {
        let budget = MsgImageBudget(limit: 1_000_000)
        let decoder = MsgImageDecoder(budget: budget, recentLimit: 0)
        let file = TestImages.file(in: folder, width: 400, height: 400)   // 640,000 bytes decoded
        let other = TestImages.file(in: folder, width: 401, height: 400)
        let held = try decoder.decode(file.url, checksum: file.sha256, boxWidth: 400, boxHeight: 400, fit: .cover)
        XCTAssertThrowsError(try decoder.decode(other.url, checksum: other.sha256, boxWidth: 401, boxHeight: 400, fit: .cover)) {
            XCTAssertEqual($0 as? MsgSkipReason, .memoryLow)
        }
        XCTAssertEqual(budget.usedBytes, held.bytes)
    }

    func testAnImageIsCountedAsLargeAsItIsInMemoryAtTheSizeItIsDecodedTo() throws {
        // A picture with sixteen bits a channel takes eight bytes a pixel once it is decoded
        let deep = TestImages.file(in: folder, width: 800, height: 800, depth: 16)
        XCTAssertEqual(try MsgImageDecoder.pixelSize(deep.url).deep, true)
        XCTAssertEqual(try MsgImageDecoder.pixelSize(TestImages.file(in: folder, width: 8, height: 8).url).deep, false)
        // At 400 × 400 it is 1,280,000 bytes, which a budget of a million has no room for (a picture of eight
        // bits a channel fits, with 640,000): refused before a pixel is decoded, and nothing stays reserved
        let small = MsgImageBudget(limit: 1_000_000)
        XCTAssertThrowsError(try MsgImageDecoder(budget: small).decode(deep.url, checksum: deep.sha256, boxWidth: 400, boxHeight: 400, fit: .cover)) {
            XCTAssertEqual($0 as? MsgSkipReason, .memoryLow)
        }
        XCTAssertEqual(small.usedBytes, 0)
        // With room for it, it counts what its pixels take, and gives all of that back
        let budget = MsgImageBudget(limit: 2_000_000)
        let decoder = MsgImageDecoder(budget: budget, recentLimit: 0)
        var shown: MsgDecodedImage? = try decoder.decode(deep.url, checksum: deep.sha256, boxWidth: 400, boxHeight: 400, fit: .cover)
        let image = try XCTUnwrap(shown?.image)
        XCTAssertEqual(image.width, 400)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(shown?.bytes), image.bytesPerRow * image.height)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(shown?.bytes), 400 * 400 * 8)
        XCTAssertEqual(budget.usedBytes, shown?.bytes)
        XCTAssertLessThanOrEqual(budget.usedBytes, 2_000_000)
        shown = nil
        XCTAssertEqual(budget.usedBytes, 0)
        // Whatever the size and the depth, never less than the rows it holds
        for (width, depth) in [(333, 8), (501, 8), (37, 16), (250, 16)] {
            let file = TestImages.file(in: folder, width: width, height: 60, depth: depth)
            let decoded = try MsgImageDecoder().decode(file.url, checksum: file.sha256, boxWidth: width, boxHeight: 60, fit: .cover)
            XCTAssertGreaterThanOrEqual(decoded.bytes, decoded.image.bytesPerRow * decoded.image.height, "\(width) at \(depth) bits")
            XCTAssertGreaterThanOrEqual(decoded.bytes, width * 60 * depth / 2, "\(width) at \(depth) bits")
        }
    }

    func testImagesThatAreNoLongerShownMakeRoomForNewOnes() throws {
        let budget = MsgImageBudget(limit: 1_000_000)
        let decoder = MsgImageDecoder(budget: budget, recentLimit: 4)
        let file = TestImages.file(in: folder, width: 400, height: 400)
        let other = TestImages.file(in: folder, width: 401, height: 400)
        _ = try decoder.decode(file.url, checksum: file.sha256, boxWidth: 400, boxHeight: 400, fit: .cover)   // kept only by the decoder
        let shown = try decoder.decode(other.url, checksum: other.sha256, boxWidth: 401, boxHeight: 400, fit: .cover)
        // Only the new one is counted: as large as it is in memory (the system may make its rows a little longer
        // than 401 pixels)
        XCTAssertEqual(budget.usedBytes, shown.bytes)
        XCTAssertEqual(shown.bytes, max(401 * 400 * 4, shown.image.bytesPerRow * 400))
        XCTAssertLessThan(shown.bytes, 401 * 400 * 4 + 400 * 64)
    }

    func testALowMemoryWarningLetsGoOfWhatIsNotShownAndDecodesLessForAWhile() throws {
        let clock = ManualClock()
        let budget = MsgImageBudget(limit: 4_000_000, clock: clock)
        let decoder = MsgImageDecoder(budget: budget)
        let file = TestImages.file(in: folder, width: 500, height: 500)   // 1,000,000 bytes decoded
        _ = try decoder.decode(file.url, checksum: file.sha256, boxWidth: 500, boxHeight: 500, fit: .cover)
        XCTAssertEqual(budget.usedBytes, 1_000_000)
        decoder.handleLowMemory()
        XCTAssertEqual(budget.usedBytes, 0)
        XCTAssertEqual(budget.currentLimit, 1_000_000)
        let big = TestImages.file(in: folder, width: 600, height: 500)
        XCTAssertThrowsError(try decoder.decode(big.url, checksum: big.sha256, boxWidth: 600, boxHeight: 500, fit: .cover)) {
            XCTAssertEqual($0 as? MsgSkipReason, .memoryLow)
        }
        clock.advance(milliseconds: MsgImageBudget.lowMemorySeconds * 1_000 + 1)
        XCTAssertEqual(budget.currentLimit, 4_000_000)
        XCTAssertNoThrow(try decoder.decode(big.url, checksum: big.sha256, boxWidth: 600, boxHeight: 500, fit: .cover))
    }

    func testAPassedDeadlineStopsBeforeDecoding() {
        let clock = ManualClock()
        let deadline = MsgDeadline(milliseconds: 10, reason: .prepareTimeout, clock: clock)
        clock.advance(milliseconds: 11)
        let file = TestImages.file(in: folder, width: 100, height: 100)
        let decoder = MsgImageDecoder()
        XCTAssertThrowsError(try decoder.decode(file.url, checksum: file.sha256, boxWidth: 100, boxHeight: 100, fit: .cover, deadline: deadline)) {
            XCTAssertEqual($0 as? MsgSkipReason, .prepareTimeout, "out of time, which says nothing against the image")
        }
        XCTAssertEqual(decoder.budget.usedBytes, 0)
    }

    func testFaultsWhileDecoding() {
        let file = TestImages.file(in: folder, width: 100, height: 100)
        let decoder = MsgImageDecoder()
        MsgFault.arm(.imageDecode, .error(nil), times: 1)
        XCTAssertThrowsError(try decoder.decode(file.url, checksum: file.sha256, boxWidth: 100, boxHeight: 100, fit: .cover)) {
            XCTAssertEqual($0 as? MsgSkipReason, .faultInjected)
        }
        MsgFault.arm(.imageDecode, .corrupt, times: 1)
        XCTAssertThrowsError(try decoder.decode(file.url, checksum: file.sha256, boxWidth: 100, boxHeight: 100, fit: .cover)) {
            XCTAssertEqual($0 as? MsgSkipReason, .imageDecodeFailed)
        }
        XCTAssertEqual(decoder.budget.usedBytes, 0)
        XCTAssertNoThrow(try decoder.decode(file.url, checksum: file.sha256, boxWidth: 100, boxHeight: 100, fit: .cover))
    }

    func testManyDecodesInARowStayWithinTheBudget() throws {
        // A carousel's worth of large pictures, again and again: memory in use never passes the budget
        let budget = MsgImageBudget(limit: 8_000_000)
        let decoder = MsgImageDecoder(budget: budget, recentLimit: 3)
        let files = (0..<8).map { TestImages.file(in: folder, width: 1_000 + $0, height: 600) }
        var peak = 0
        for round in 0..<6 {
            for file in files {
                autoreleasepool {
                    _ = try? decoder.decode(file.url, checksum: file.sha256, boxWidth: 984 - round, boxHeight: 600, fit: .cover)
                    peak = max(peak, budget.usedBytes)
                }
            }
        }
        XCTAssertLessThanOrEqual(peak, 8_000_000)
        decoder.dropRecent()
        XCTAssertEqual(budget.usedBytes, 0)
    }
}
