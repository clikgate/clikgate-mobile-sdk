import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// The off-main half of showing a message, end to end: the asset gate, the layout engine and image decoding.
final class PreparerTests: XCTestCase {
    private var folder: URL!
    private var services: MsgServices!
    private var reports: SkipCollector!
    private let message = MsgRef(id: TestIds.make("iam_", "P"), version: 1)
    private let asset = TestIds.make("ias_", "W")

    override func setUp() {
        super.setUp()
        MsgFault.disarmAll()
        folder = TestFiles.folder(self)
        services = MsgServices(host: FakeHost(activated: true), assetDirectory: folder.appendingPathComponent("assets"),
                               stateDirectory: folder.appendingPathComponent("state")).withKeys()
        services.gate.setRemote(.active)
        reports = SkipCollector()
        services.guardian.setReporter(reports)
    }

    override func tearDown() {
        MsgFault.disarmAll()
        super.tearDown()
    }

    private func layout(images: Bool = true) throws -> MsgLayout {
        var children: [[String: Any]] = [["id": "h", "type": "heading", "text": "t_title"]]
        if images { children.insert(["id": "pic", "type": "image", "asset_id": asset, "alt": "t_alt"], at: 0) }
        return try MsgLayoutParser.parse(["schema_version": 1, "design_mode": "custom",
                                          "root": ["id": "root", "type": "container", "children": children]], format: "inline_card")
    }

    private func request(_ layout: MsgLayout, assets: [String: MsgAssetRef] = [:], width: Double = 328) -> MsgPrepareRequest {
        var env = MsgLayoutEnvironment(width: width)
        env.texts = ["t_title": "Fund your wallet", "t_alt": "A wallet"]
        return MsgPrepareRequest(message: message, layout: layout, env: env, assets: assets, screenScale: 3)
    }

    /// Stores a picture as a downloaded image and returns its reference.
    private func stored(width: Int = 1_080, height: Int = 540) -> MsgAssetRef {
        let data = TestImages.data(width: width, height: height)
        let ref = MsgAssetRef(sha256: MsgDigest.sha256Hex(data), bytes: data.count)!
        XCTAssertEqual(services.store.store(data, as: ref), .stored)
        return ref
    }

    private func reason(_ request: MsgPrepareRequest) -> MsgSkipReason? {
        do {
            _ = try services.preparer.prepare(request, deadline: .none)
            return nil
        } catch {
            return error as? MsgSkipReason
        }
    }

    // MARK: What a phone preview checks

    func testAPreparedMessageSaysWhetherATextIsCutOffAndWhetherItsImagesAreThere() throws {
        func prepared(_ root: [String: Any], _ words: [String: String], width: Double = 328) throws -> MsgPrepared {
            let layout = try MsgLayoutParser.parse(["schema_version": 1, "design_mode": "custom", "root": root], format: "inline_card")
            var env = MsgLayoutEnvironment(width: width)
            env.texts = words
            return try services.preparer.prepare(MsgPrepareRequest(message: message, layout: layout, env: env, screenScale: 3), deadline: .none)
        }
        let short = ["t": "Fund your wallet"], long = ["t": String(repeating: "Fund your wallet today and get more. ", count: 12)]
        func text(_ style: [String: Any]) -> [String: Any] {
            ["id": "root", "type": "container", "children": [["id": "h", "type": "text", "text": "t", "style": style]]]
        }
        // Text that takes the room it needs is whole, however long it is
        XCTAssertTrue(try prepared(text([:]), short).checks.text)
        XCTAssertTrue(try prepared(text([:]), long).checks.text)
        // A box with a height of its own in the design: whole while the words fit it, cut off once they don't
        XCTAssertTrue(try prepared(text(["height": 60]), short).checks.text)
        XCTAssertFalse(try prepared(text(["height": 60]), long).checks.text)
        // The same at a fixed place in a layered design
        func placed(_ height: Double) -> [String: Any] {
            ["id": "root", "type": "container", "direction": "layered", "style": ["height": 200], "children": [
                ["id": "h", "type": "text", "text": "t", "style": ["position": ["x": 16, "y": 16, "w": 200, "h": height]]],
            ]]
        }
        XCTAssertTrue(try prepared(placed(60), short).checks.text)
        XCTAssertFalse(try prepared(placed(60), long).checks.text)
        // A button's label in a box of its own height
        func button(_ height: Double) -> [String: Any] {
            ["id": "root", "type": "container", "children": [
                ["id": "go", "type": "button", "text": "t", "action": ["type": "close"], "style": ["width": 280, "height": height]],
            ]]
        }
        XCTAssertTrue(try prepared(button(48), short).checks.text)
        XCTAssertFalse(try prepared(button(48), long).checks.text)

        // Images: every one the layout shows has its picture
        let ref = stored()
        let whole = try services.preparer.prepare(request(layout(), assets: [asset: ref]), deadline: .none)
        XCTAssertTrue(whole.checks.images)
        XCTAssertTrue(whole.checks.text)
        let without = MsgPrepared(message: message, layout: whole.layout, surfaces: whole.surfaces, env: whole.env, screenScale: 3)
        XCTAssertFalse(without.checks.images, "an image box with nothing to draw")
        XCTAssertTrue(try prepared(text([:]), short).checks.images, "no image, nothing missing")
        // A carousel with a slide left out until its picture is on the phone: not every image is there
        let waiting = MsgPrepared(message: message, layout: whole.layout.keeping(whole.layout.slides, assetIds: whole.layout.assetIds),
                                  surfaces: whole.surfaces, images: whole.images, env: whole.env, screenScale: 3)
        XCTAssertTrue(waiting.checks.images)
        waiting.layout.imagesWaiting = true
        XCTAssertFalse(waiting.checks.images, "a slide waits for its picture")
        XCTAssertTrue(waiting.checks.text)
    }

    func testAMessageIsPreparedWithEveryBoxPlacedAndEveryImageDecodedAtTheSizeShown() throws {
        let ref = stored()
        let prepared = try services.preparer.prepare(request(layout(), assets: [asset: ref]), deadline: .none)
        let surface = try XCTUnwrap(prepared.surfaces.first)
        XCTAssertEqual(surface.boxes.map { $0.id }, ["root", "pic", "h"])
        // The picture keeps its shape (2:1) and fills the frame's width
        XCTAssertEqual(surface.boxes[1].w, 360)
        XCTAssertEqual(surface.boxes[1].h, 180)
        let image = try XCTUnwrap(prepared.image(surface: 0, blockId: "pic"))
        XCTAssertEqual(image.pixelWidth, 984)    // 328 points × 3 pixels a point, not the file's 1,080
        XCTAssertEqual(image.pixelHeight, 492)
        XCTAssertEqual(prepared.decodedBytes, 984 * 492 * 4)
        XCTAssertNil(prepared.image(surface: 0, blockId: "h"))
    }

    func testAMessageWhoseImageIsNotStoredIsNeverPrepared() throws {
        let data = TestImages.data(width: 100, height: 50)
        let missing = MsgAssetRef(sha256: MsgDigest.sha256Hex(data), bytes: data.count)!
        XCTAssertEqual(reason(request(try layout(), assets: [asset: missing])), .assetMissing)
        // The manifest didn't list the image at all
        XCTAssertEqual(reason(request(try layout())), .assetMissing)
        // Without images there is nothing to wait for
        XCTAssertNil(reason(request(try layout(images: false))))
    }

    func testAStoredImageThatNoLongerMatchesItsChecksumStopsTheMessage() throws {
        let ref = stored()
        try Data("not the picture".utf8).write(to: services.store.fileURL(ref.sha256))
        let fresh = MsgServices(host: FakeHost(activated: true), assetDirectory: folder.appendingPathComponent("assets"),
                                stateDirectory: folder.appendingPathComponent("state")).withKeys()
        XCTAssertThrowsError(try fresh.preparer.prepare(request(layout(), assets: [asset: ref]), deadline: .none)) {
            XCTAssertEqual($0 as? MsgSkipReason, .assetCorrupt)
        }
        XCTAssertFalse(fresh.store.has(ref.sha256), "deleted, to be fetched again")
    }

    func testAnImageThatCannotBeDecodedStopsTheWholeMessage() throws {
        // The right checksum for bytes that aren't a picture (a server-side mistake): never a blank box
        let junk = Data("GIF89a-not-really".utf8) + Data(count: 300)
        let ref = MsgAssetRef(sha256: MsgDigest.sha256Hex(junk), bytes: junk.count)!
        XCTAssertEqual(services.store.store(junk, as: ref), .stored)
        let why = reason(request(try layout(), assets: [asset: ref]))
        XCTAssertTrue([.imageDecodeFailed, .imageFormatUnsupported].contains(why), "\(String(describing: why))")
    }

    func testAnImageBackgroundIsDecodedForItsBox() throws {
        let ref = stored(width: 600, height: 600)
        let layout = try MsgLayoutParser.parse(["schema_version": 1, "design_mode": "custom", "root": [
            "id": "root", "type": "container", "style": ["background": ["image": asset], "padding": 20],
            "children": [["id": "h", "type": "heading", "text": "t_title"]],
        ]], format: "dialog")
        let prepared = try services.preparer.prepare(request(layout, assets: [asset: ref], width: 360), deadline: .none)
        let image = try XCTUnwrap(prepared.image(surface: 0, blockId: "root"))
        XCTAssertLessThanOrEqual(image.pixelWidth, 600)
        XCTAssertGreaterThan(image.pixelWidth, 0)
    }

    func testAMessageThatWouldTakeTooMuchMemoryIsNotPrepared() throws {
        let ref = stored()
        // A phone short of memory: the picture (2.3 MB decoded) doesn't fit what is left
        let budget = MsgImageBudget(limit: 1_000_000)
        let tight = MsgPreparer(engine: services.engine, store: services.store, decoder: MsgImageDecoder(budget: budget))
        XCTAssertThrowsError(try tight.prepare(request(layout(), assets: [asset: ref], width: 360), deadline: .none)) {
            XCTAssertEqual($0 as? MsgSkipReason, .memoryLow)
        }
        XCTAssertEqual(budget.usedBytes, 0)
        // With room, the same message is prepared and its memory is given back when it is let go
        let roomy = MsgImageBudget(limit: 4_000_000)
        let decoder = MsgImageDecoder(budget: roomy, recentLimit: 0)
        var prepared: MsgPrepared? = try MsgPreparer(engine: services.engine, store: services.store, decoder: decoder)
            .prepare(request(layout(), assets: [asset: ref], width: 360), deadline: .none)
        XCTAssertEqual(roomy.usedBytes, prepared?.decodedBytes)
        prepared = nil
        XCTAssertEqual(roomy.usedBytes, 0)
    }

    func testAfterRepeatedCrashesNothingIsPrepared() throws {
        for _ in 0..<2 {
            let earlier = MsgCrashSentinel(directory: folder.appendingPathComponent("state"))
            earlier.load()
            earlier.willDraw()
        }
        services.sentinel.load()
        XCTAssertEqual(reason(request(try layout(images: false))), .previousCrash)
    }

    func testPreparingNotesThatDrawingIsAboutToStart() throws {
        services.sentinel.load()
        _ = try services.preparer.prepare(request(layout(images: false)), deadline: .none)
        // The app ends here, before the draw settled: the next launch counts a strike
        XCTAssertTrue(MsgCrashSentinel(directory: folder.appendingPathComponent("state")).load())
    }

    func testTheWholePathRunsInTheBackgroundInsideTheGuard() throws {
        let ref = stored()
        let layout = try layout()
        let request = request(layout, assets: [asset: ref])
        let preparer = services.preparer
        let done = expectation(description: "prepared")
        services.queue.run(.layout, message, limitMilliseconds: MsgLimits.prepareMilliseconds, { deadline in
            XCTAssertFalse(Thread.isMainThread)
            return try preparer.prepare(request, deadline: deadline)
        }, completion: { prepared in
            XCTAssertNotNil(prepared)
            done.fulfill()
        })
        wait(for: [done], timeout: 10)
        XCTAssertEqual(reports.count, 0)
    }

    func testAFaultAtAnyStepOffTheMainThreadHidesTheMessageAndReportsIt() throws {
        let layout = try layout()
        let picture = TestImages.data(width: 1_080, height: 540)
        let ref = try XCTUnwrap(MsgAssetRef(sha256: MsgDigest.sha256Hex(picture), bytes: picture.count))
        // Every background step, each with a thrown error, with broken data and with a slow phone
        let sites: [MsgSite] = [.assetRead, .imageDecode, .style, .textMeasure, .layout]
        for site in sites {
            for kind in [MsgFault.Kind.error(nil), .corrupt, .delay(seconds: 0.01)] {
                MsgFault.disarmAll()
                reports.clear()
                let home = folder.appendingPathComponent(UUID().uuidString)
                let fresh = MsgServices(host: FakeHost(activated: true), assetDirectory: home.appendingPathComponent("assets"),
                                        stateDirectory: home.appendingPathComponent("state")).withKeys()
                fresh.guardian.setReporter(reports)
                XCTAssertEqual(fresh.store.store(picture, as: ref), .stored)
                // A new session: the stored file is checked again when it is first used
                let session = MsgServices(host: FakeHost(activated: true), assetDirectory: home.appendingPathComponent("assets"),
                                          stateDirectory: home.appendingPathComponent("state")).withKeys()
                session.guardian.setReporter(reports)
                MsgFault.arm(site, kind, times: 1)
                let request = request(layout, assets: [asset: ref])
                let preparer = session.preparer
                let done = expectation(description: "\(site.rawValue) \(kind)")
                let result = Locked<MsgPrepared?>(nil)
                session.queue.run(.layout, message, limitMilliseconds: MsgLimits.prepareMilliseconds, { deadline in
                    try preparer.prepare(request, deadline: deadline)
                }, completion: { prepared in
                    result.value = prepared
                    done.fulfill()
                })
                wait(for: [done], timeout: 10)
                switch kind {
                case .delay:
                    XCTAssertNotNil(result.value, "\(site.rawValue): a slow step still finishes")
                    XCTAssertEqual(reports.count, 0, site.rawValue)
                case .error:
                    XCTAssertNil(result.value, "\(site.rawValue): nothing is shown")
                    XCTAssertEqual(reports.reasons, [.faultInjected], site.rawValue)
                case .corrupt:
                    // Broken data is either caught and reported, or the step has no data of its own to break
                    if result.value == nil { XCTAssertEqual(reports.count, 1, site.rawValue) }
                }
                XCTAssertGreaterThan(MsgFault.hitCount(site), 0, "\(site.rawValue) was never reached")
                XCTAssertFalse(session.breaker.isOpen)
            }
        }
    }
}
