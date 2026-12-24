import XCTest
@_spi(ClikgateEngage) import Clikgate
@testable import ClikgateEngage

/// The session of the Engage features follows no redirect: its calls carry the SDK key and the identity token,
/// which go to the API's own address only. An answer that points elsewhere is the answer.
final class EngageNoRedirectTests: XCTestCase {
    func testTheSessionOfTheEngageFeaturesFollowsNoRedirect() async throws {
        let delegate = try XCTUnwrap(EngageURLSessionTransport.defaultSession().delegate, "the session has the SDK's answer to redirects")
        XCTAssertTrue(delegate is URLSessionTaskDelegate, "the answer is a declared task delegate, on every system version")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [EngageRedirects.self]
        EngageRedirects.seen = []
        let transport = EngageURLSessionTransport(session: URLSession(configuration: config, delegate: delegate, delegateQueue: nil))
        var request = URLRequest(url: URL(string: "https://sdk.example.com/v1/sdk/referrals/stats")!)
        request.setValue("cg_sdk_test", forHTTPHeaderField: "Clikgate-SDK-Key")
        let (_, answer) = try await transport.send(request)
        XCTAssertEqual(answer.statusCode, 307, "the redirect is the answer")
        XCTAssertEqual(EngageRedirects.seen, ["sdk.example.com"], "nothing was sent to the address of the redirect")
    }
}

/// Answers every request with a redirect to another host, and notes which hosts were asked.
final class EngageRedirects: URLProtocol {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var hosts: [String] = []
    static var seen: [String] {
        get { lock.lock(); defer { lock.unlock() }; return hosts }
        set { lock.lock(); hosts = newValue; lock.unlock() }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        EngageRedirects.lock.lock()
        EngageRedirects.hosts.append(request.url?.host ?? "")
        EngageRedirects.lock.unlock()
        let target = URL(string: "https://elsewhere.example.com/collect")!
        let response = HTTPURLResponse(url: request.url!, statusCode: 307, httpVersion: nil, headerFields: ["Location": target.absoluteString])!
        if request.url?.host != target.host {
            var next = request
            next.url = target
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
        }
        // When the session refuses to follow, the redirect itself is the answer
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
