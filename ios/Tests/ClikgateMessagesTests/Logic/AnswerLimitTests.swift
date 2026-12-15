import Foundation
import XCTest
@_spi(ClikgateBlocks) @testable import ClikgateMessages

/// Answers with a body that never ends, a piece at a time, until the session stops asking.
final class EndlessProtocol: URLProtocol {
    static let sent = Locked(0)
    static let stopped = Locked(false)
    private let stop = Locked(false)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [:]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let client = self.client, stop = self.stop
        let me = self
        DispatchQueue.global().async {
            // Gives up by itself after 50 MB, so a test that fails doesn't run for ever
            while !stop.value, EndlessProtocol.sent.value < 50_000_000 {
                client?.urlProtocol(me, didLoad: Data(count: 4_096))
                EndlessProtocol.sent.value += 4_096
                usleep(200)
            }
        }
    }

    override func stopLoading() {
        stop.value = true
        EndlessProtocol.stopped.value = true
    }
}

/// The message calls' answers are held to their limits while they arrive, as images are (the same loader).
final class AnswerLimitTests: XCTestCase {
    private let url = URL(string: "https://sdk.example.com/v1/sdk/inapp/manifest")!

    override func setUp() {
        super.setUp()
        StubProtocol.answers.value = [:]
        StubProtocol.seen.value = []
        EndlessProtocol.sent.value = 0
        EndlessProtocol.stopped.value = false
    }

    private func loader(_ protocolClass: AnyClass = StubProtocol.self) -> MsgURLSessionAssetFetcher {
        MsgURLSessionAssetFetcher(makeRequest: { _, done in done(nil) }, protocolClasses: [protocolClass])
    }

    private func load(_ loader: MsgURLSessionAssetFetcher, limit: Int = 1_000, timeout: Double = 10) -> MsgHTTPResponse? {
        let done = expectation(description: "answered")
        let result = Locked<MsgHTTPResponse?>(nil)
        loader.load(URLRequest(url: url), limit: limit) { answer in
            result.value = answer
            done.fulfill()
        }
        wait(for: [done], timeout: timeout)
        return result.value
    }

    func testAnAnswerWithinTheLimitIsHandedOnWithItsStatusAndETag() throws {
        let body = Data(repeating: 7, count: 1_000)
        StubProtocol.answers.value[url.path] = .init(headers: ["ETag": "\"v1\""], body: body)
        let answer = try XCTUnwrap(load(loader()))
        XCTAssertEqual(answer.status, 200)
        XCTAssertEqual(answer.etag, "\"v1\"")
        XCTAssertEqual(answer.body, body)
        // An unchanged manifest and an error answer come through too: the module reads them
        StubProtocol.answers.value[url.path] = .init(status: 304)
        XCTAssertEqual(load(loader())?.status, 304)
        StubProtocol.answers.value[url.path] = .init(status: 401, body: Data("{\"error\":{\"code\":\"invalid_sdk_key\"}}".utf8))
        XCTAssertEqual(load(loader())?.errorCode, "invalid_sdk_key")
    }

    func testADeclaredLengthOverTheLimitIsRefusedBeforeTheBody() {
        StubProtocol.answers.value[url.path] = .init(headers: ["Content-Length": "5000000"], body: Data(count: 100))
        XCTAssertNil(load(loader()))
    }

    func testABodyLongerThanTheLimitIsDroppedWhileItArrives() {
        StubProtocol.answers.value[url.path] = .init(body: Data(count: 1_001))
        XCTAssertNil(load(loader()))
    }

    func testABodyThatNeverEndsIsCancelledOnceItPassesTheLimit() {
        XCTAssertNil(load(loader(EndlessProtocol.self), limit: 64 * 1_024, timeout: 20))
        // (The answer comes as soon as the call is given up; the loading system stops the sender a moment later)
        let deadline = Date().addingTimeInterval(5)
        while !EndlessProtocol.stopped.value, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        XCTAssertTrue(EndlessProtocol.stopped.value, "the call was cancelled, not read to its end")
        XCTAssertLessThan(EndlessProtocol.sent.value, 10_000_000)
    }

    func testACallHasATimeLimitAndRedirectsAreRefused() {
        let loader = loader()
        XCTAssertEqual(loader.liveSession().configuration.timeoutIntervalForResource, 60)
        XCTAssertEqual(loader.liveSession().configuration.timeoutIntervalForRequest, 20)
        StubProtocol.answers.value[url.path] = .init(redirect: URL(string: "https://elsewhere.example.com/x")!)
        StubProtocol.answers.value["/x"] = .init(body: Data(count: 10))
        XCTAssertNotEqual(load(loader)?.status, 200)
        XCTAssertFalse(StubProtocol.seen.value.contains { $0.url?.host == "elsewhere.example.com" })
    }
}
