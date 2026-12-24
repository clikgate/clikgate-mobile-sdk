import XCTest
@testable import ClikgateNotificationService

final class ClikgateNotificationServiceTests: XCTestCase {
    private func fixture(_ name: String) -> [String: Any] {
        // ios/Tests/ClikgateNotificationServiceTests/<file> -> repo root
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("shared/fixtures/\(name).json")
        return (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any] ?? [:]
    }

    func testImageOfAClikgatePushSentThroughApns() {
        XCTAssertEqual(ClikgateNotificationService.imageURL(fixture("push_apns_flow"))?.absoluteString,
                       "https://cdn.example.com/basket.png")
    }

    func testImageOfAClikgatePushSentThroughFirebase() {
        var info = fixture("push_fcm_flow")
        info["fcm_options"] = ["image": "https://cdn.example.com/basket.png"]
        XCTAssertEqual(ClikgateNotificationService.imageURL(info)?.absoluteString, "https://cdn.example.com/basket.png")
    }

    func testNoImageForOtherPushes() {
        XCTAssertNil(ClikgateNotificationService.imageURL(fixture("push_fcm_flow")), "no image in the push")
        XCTAssertNil(ClikgateNotificationService.imageURL(fixture("push_apns_uninstall_check")))
        XCTAssertNil(ClikgateNotificationService.imageURL(fixture("push_app_message")))
        XCTAssertNil(ClikgateNotificationService.imageURL(["fcm_options": ["image": "https://cdn.example.com/a.png"]]),
                     "another sender's Firebase push is left to its own helper")
        XCTAssertNil(ClikgateNotificationService.imageURL(["cg": ["t": "uc", "i": "https://cdn.example.com/a.png"]]))
    }

    func testOnlyHttpsImages() {
        for bad in ["http://cdn.example.com/a.png", "file:///etc/passwd", "data:image/png;base64,AA", "https://", "not a url"] {
            XCTAssertNil(ClikgateNotificationService.imageURL(["cg": ["t": "fp", "d": "pdl_x", "i": bad]]), bad)
        }
    }

    func testPushWithoutImageIsShownAsItCame() {
        let content = UNMutableNotificationContent()
        content.title = "Your basket"
        content.userInfo = fixture("push_fcm_flow")
        let request = UNNotificationRequest(identifier: "1", content: content, trigger: nil)
        var shown: UNNotificationContent?
        ClikgateNotificationService.attachImage(to: request) { shown = $0 }
        XCTAssertEqual(shown?.title, "Your basket")
        XCTAssertEqual(shown?.attachments.count, 0)
    }

    // MARK: The download

    private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==")!

    override func setUp() { super.setUp(); ImageStub.reset() }

    private func loader(timeout: Double = 10) -> ImageLoader {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ImageStub.self]
        return ImageLoader(configuration, timeout: timeout)
    }

    private func request(_ image: String = "https://cdn.example.com/basket.png") -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "Your basket"
        content.userInfo = ["cg": ["t": "fp", "d": "pdl_01JABCDEFGHJKMNPQRSTVWXYZ0", "i": image]]
        return UNNotificationRequest(identifier: "1", content: content, trigger: nil)
    }

    /// Runs the download and returns what is shown, checking `completion` comes exactly once.
    private func shown(_ loader: ImageLoader, _ request: UNNotificationRequest, seconds: Double = 5) -> UNNotificationContent? {
        let done = expectation(description: "shown")
        let box = ShownBox()
        ClikgateNotificationService.attachImage(to: request, loader: loader) { box.add($0); done.fulfill() }
        wait(for: [done], timeout: seconds)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(box.count, 1, "completion runs once")
        return box.first
    }

    private func imageFiles() -> Set<String> {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? []
        return Set(names.filter { ImageLoader.types.values.contains(($0 as NSString).pathExtension) })
    }

    func testTheImageHasASessionOfItsOwnThatHoldsBackInLowDataMode() {
        let session = ImageLoader.shared.session!
        XCTAssertFalse(session === URLSession.shared)
        let c = session.configuration
        XCTAssertFalse(c.allowsConstrainedNetworkAccess, "Low Data Mode: the push shows without its image")
        XCTAssertTrue(c.allowsExpensiveNetworkAccess, "mobile data without Low Data Mode: downloaded")
        XCTAssertFalse(c.waitsForConnectivity)
        XCTAssertEqual(c.timeoutIntervalForRequest, 10)
        XCTAssertEqual(c.timeoutIntervalForResource, 20)
        XCTAssertNil(c.httpCookieStorage)
        XCTAssertNil(c.urlCache)
        XCTAssertEqual(ImageLoader.maxBytes, 5_000_000)
    }

    func testAnImageIsAttached() {
        ImageStub.answer = ImageStub.Answer(status: 200, type: "image/png", body: png)
        let content = shown(loader(), request())
        XCTAssertEqual(content?.title, "Your basket")
        XCTAssertEqual(content?.attachments.count, 1)
        XCTAssertEqual(content?.attachments.first?.url.pathExtension, "png")
    }

    func testAPushIsShownAsItCameWhenTheImageIsNotOneToShow() {
        let before = imageFiles()
        let cases: [(String, ImageStub.Answer)] = [
            ("not an image", ImageStub.Answer(status: 200, type: "text/html", body: Data("<html>".utf8))),
            ("an image type iOS doesn't show", ImageStub.Answer(status: 200, type: "image/svg+xml", body: Data("<svg/>".utf8))),
            ("a type with a slash in its name", ImageStub.Answer(status: 200, type: "image/png/../../x", body: png)),
            ("not found", ImageStub.Answer(status: 404, type: "image/png", body: png)),
            ("said to be over 5 MB", ImageStub.Answer(status: 200, type: "image/png", body: png, length: 6_000_000)),
            ("over 5 MB, its size not said", ImageStub.Answer(status: 200, type: "image/png", body: Data(count: 5_000_001), length: -1)),
        ]
        for (name, answer) in cases {
            ImageStub.answer = answer
            let content = shown(loader(), request())
            XCTAssertEqual(content?.title, "Your basket", name)
            XCTAssertEqual(content?.attachments.count, 0, name)
        }
        XCTAssertEqual(imageFiles(), before, "nothing is left in the temporary folder")
    }

    func testAnImageIOSRefusesLeavesNoFileBehind() throws {
        // Over iOS's 10 MB for an image attachment (the download itself stops at 5 MB)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        var big = png
        big.append(Data(count: 11_000_000))
        try big.write(to: file)
        let content = UNMutableNotificationContent()
        ClikgateNotificationService.attach(file, to: content)
        XCTAssertEqual(content.attachments.count, 0)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testAnImageThatArrivesAfterThePushWasShownIsNotKept() throws {
        ImageStub.answer = ImageStub.Answer(status: 200, type: "image/png", body: png, never: true)
        let service = ClikgateNotificationService()
        service.loader = loader()
        let box = ShownBox()
        service.didReceive(request()) { box.add($0) }
        Thread.sleep(forTimeInterval: 0.2)
        service.serviceExtensionTimeWillExpire()
        XCTAssertEqual(box.count, 1)
        // The download had finished a moment before it was stopped: its image comes after the push was handed over
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        try png.write(to: file)
        let late = UNMutableNotificationContent()
        ClikgateNotificationService.attach(file, to: late)
        let kept = try XCTUnwrap(late.attachments.first?.url)
        service.deliver(late)
        XCTAssertEqual(box.count, 1, "handed to the system once")
        XCTAssertFalse(FileManager.default.fileExists(atPath: kept.path), "the image's file is removed")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testADownloadThatNeverAnswersShowsThePushAsItCame() {
        ImageStub.answer = ImageStub.Answer(status: 200, type: "image/png", body: png, never: true)
        let content = shown(loader(timeout: 0.5), request(), seconds: 5)
        XCTAssertEqual(content?.attachments.count, 0)
    }

    func testWhenTheExtensionsTimeRunsOutThePushIsShownOnceAndTheDownloadStops() {
        ImageStub.answer = ImageStub.Answer(status: 200, type: "image/png", body: png, never: true)
        let service = ClikgateNotificationService()
        service.loader = loader()
        let box = ShownBox()
        service.didReceive(request()) { box.add($0) }
        Thread.sleep(forTimeInterval: 0.2)
        service.serviceExtensionTimeWillExpire()
        service.serviceExtensionTimeWillExpire()
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertEqual(box.count, 1, "handed to the system once")
        XCTAssertEqual(box.first?.attachments.count, 0)
        XCTAssertTrue(ImageStub.stopped, "the download is cancelled")
    }
}

final class ShownBox: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [UNNotificationContent] = []
    func add(_ c: UNNotificationContent) { lock.lock(); items.append(c); lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return items.count }
    var first: UNNotificationContent? { lock.lock(); defer { lock.unlock() }; return items.first }
}

/// Answers every image request the same way.
final class ImageStub: URLProtocol, @unchecked Sendable {
    struct Answer {
        var status: Int
        var type: String
        var body: Data
        /// The Content-Length header: nil the body's, below 0 none.
        var length: Int? = nil
        /// Never answers (until the request is stopped).
        var never = false
        /// Any other address than this one answers with a redirect to it.
        var redirect: URL? = nil
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var _answer = Answer(status: 404, type: "text/plain", body: Data())
    nonisolated(unsafe) private static var _stopped = false
    static var answer: Answer {
        get { lock.lock(); defer { lock.unlock() }; return _answer }
        set { lock.lock(); _answer = newValue; lock.unlock() }
    }
    static var stopped: Bool { lock.lock(); defer { lock.unlock() }; return _stopped }
    nonisolated(unsafe) private static var _asked: [URL] = []
    /// Every address that was asked for, in order.
    static var asked: [URL] { lock.lock(); defer { lock.unlock() }; return _asked }
    static func reset() { lock.lock(); _stopped = false; _asked = []; lock.unlock() }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let a = Self.answer
        if a.never { return }
        Self.lock.lock(); Self._asked.append(request.url!); Self.lock.unlock()
        if let target = a.redirect, request.url != target {
            let moved = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: moved)
            // When the session refuses to follow, the redirect itself is the answer
            client?.urlProtocol(self, didReceive: moved, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        var headers = ["Content-Type": a.type]
        if (a.length ?? 0) >= 0 { headers["Content-Length"] = String(a.length ?? a.body.count) }
        let response = HTTPURLResponse(url: request.url!, statusCode: a.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: a.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() { Self.lock.lock(); Self._stopped = true; Self.lock.unlock() }
}
